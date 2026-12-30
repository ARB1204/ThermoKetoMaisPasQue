# ThermoKeto — Strict 16-key recipe store, normalization, atomic persistence & checkpointing.
# Copyright (c) 2026 Arnaud B. — Licensed under GNU GPL-3.0.

Set-StrictMode -Version Latest

$script:ValidCategories = @(
    'Soupes & Potages',
    'Poissons & Varoma',
    'Plats Cétogènes',
    'Gâteaux & Desserts Classiques',
    'Pains & Pâtes',
    'Autres'
)

$script:ValidIllustrations = @(
    'plat',
    'soupe',
    'poisson',
    'cake',
    'chocolat',
    'millefeuille',
    'pain',
    'beurre'
)

$script:ValidDifficulties = @(
    'Facile',
    'Moyen',
    'Difficile'
)

$script:RequiredRecipeKeys = @(
    'id', 'title', 'category', 'tags', 'source',
    'isKeto', 'isVaroma', 'illustration', 'servings',
    'prepTimeMin', 'cookTimeMin', 'restTimeMin', 'difficulty',
    'nutrition', 'ingredients', 'steps'
)

$script:NutritionKeys = @('calories', 'netCarbsG', 'fatG', 'proteinG')

$script:TitleStopWords = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@('de','du','des','la','le','les','un','une','au','aux','a','l','d','et','avec','en','pour','sur','sans','ou','facile','rapide'),
    [System.StringComparer]::Ordinal
)

function Get-PropValue {
    param($Obj, [string]$Name, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $Default
    }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -ne $prop) { return $prop.Value }
    return $Default
}

function ConvertTo-RecipeSlug {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $s = $Text.Replace('œ', 'oe').Replace('Œ', 'oe').Replace('æ', 'ae').Replace('Æ', 'ae')
    $normalized = $s.Normalize([System.Text.NormalizationForm]::FormD)
    $sb = [System.Text.StringBuilder]::new($normalized.Length)
    foreach ($ch in $normalized.ToCharArray()) {
        $cat = [System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch)
        if ($cat -ne [System.Globalization.UnicodeCategory]::NonSpacingMark) {
            [void]$sb.Append($ch)
        }
    }
    $ascii = $sb.ToString().ToLowerInvariant()
    $slug = [regex]::Replace($ascii, '[^a-z0-9]+', '-')
    $slug = [regex]::Replace($slug, '-{2,}', '-').Trim('-')
    return $slug
}

function Get-CanonicalRecipeTitleKey {
    param([AllowNull()][string]$Title)
    $slug = ConvertTo-RecipeSlug -Text $Title
    if (-not $slug) { return '' }
    $toks = [System.Collections.Generic.List[string]]::new()
    foreach ($rawTok in ($slug -split '-')) {
        if (-not $rawTok -or $script:TitleStopWords.Contains($rawTok)) { continue }
        $tok = $rawTok
        if ($tok -eq 'st') {
            $tok = 'saint'
        } elseif ($tok -eq 'ste') {
            $tok = 'sainte'
        } elseif ($tok.Length -ge 4 -and ($tok.EndsWith('s') -or $tok.EndsWith('x'))) {
            $tok = $tok.Substring(0, $tok.Length - 1)
        }
        $toks.Add($tok)
    }
    if ($toks.Count -eq 0) { return $slug }
    return ($toks -join '-')
}

function Parse-QuantityValue {
    param($Raw)
    if ($null -eq $Raw -or $Raw -is [bool]) { return 0 }
    if ($Raw -is [int] -or $Raw -is [long]) {
        return [int][math]::Max(0, [double]$Raw)
    }
    if ($Raw -is [double] -or $Raw -is [float] -or $Raw -is [decimal]) {
        $d = [double]$Raw
        if ([double]::IsNaN($d) -or [double]::IsInfinity($d) -or $d -lt 0) { return 0 }
        if ([math]::Abs($d - [math]::Truncate($d)) -lt 1e-9) { return [int][math]::Truncate($d) }
        return [math]::Round($d, 2)
    }
    $s = ([string]$Raw).Trim().Replace([char]0x00A0, ' ')
    if (-not $s -or $s.StartsWith('-')) { return 0 }

    $fracMap = @{ '½' = ' 1/2 '; '¼' = ' 1/4 '; '¾' = ' 3/4 '; '⅓' = ' 1/3 '; '⅔' = ' 2/3 '; '⅛' = ' 1/8 ' }
    foreach ($k in $fracMap.Keys) {
        if ($s.Contains($k)) { $s = $s.Replace($k, $fracMap[$k]).Trim() }
    }

    if ($s -match '^\s*(\d+)\s+(\d+)\s*/\s*(\d+)') {
        $den = [int]$Matches[3]
        if ($den -ne 0) {
            $val = [int]$Matches[1] + ([double]$Matches[2] / $den)
            if ([math]::Abs($val - [math]::Truncate($val)) -lt 1e-9) { return [int][math]::Truncate($val) }
            return [math]::Round($val, 2)
        }
    }
    if ($s -match '^\s*(\d+)\s*/\s*(\d+)') {
        $den = [int]$Matches[2]
        if ($den -ne 0) {
            $val = [double]$Matches[1] / $den
            if ([math]::Abs($val - [math]::Truncate($val)) -lt 1e-9) { return [int][math]::Truncate($val) }
            return [math]::Round($val, 2)
        }
    }
    if ($s -match '(-?\d+(?:[.,]\d+)?)') {
        $numStr = $Matches[1].Replace(',', '.')
        $parsed = 0.0
        if ([double]::TryParse($numStr, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed)) {
            if ([double]::IsNaN($parsed) -or [double]::IsInfinity($parsed) -or $parsed -lt 0) { return 0 }
            if ([math]::Abs($parsed - [math]::Truncate($parsed)) -lt 1e-9) { return [int][math]::Truncate($parsed) }
            return [math]::Round($parsed, 2)
        }
    }
    return 0
}

function ConvertTo-BoolValue {
    param($Raw, [bool]$Default = $false)
    if ($Raw -is [bool]) { return $Raw }
    if ($Raw -is [int] -or $Raw -is [long] -or $Raw -is [double]) { return ([double]$Raw -ne 0) }
    if ($Raw -is [string]) {
        $low = $Raw.Trim().ToLowerInvariant()
        if ($low -in @('true','oui','yes','1','vrai')) { return $true }
        if ($low -in @('false','non','no','0','faux','')) { return $false }
    }
    return $Default
}

function ConvertTo-IntValue {
    param($Raw, [int]$Default = 0, [int]$Minimum = 0)
    $val = Parse-QuantityValue $Raw
    $isExplicitZero = ($Raw -eq 0 -or $Raw -eq 0.0 -or ([string]$Raw).Trim() -eq '0')
    if ($val -eq 0 -and -not $isExplicitZero) {
        return [int][math]::Max($Minimum, $Default)
    }
    return [int][math]::Max($Minimum, [math]::Round([double]$val))
}

function Round-Culinary5 {
    param([double]$Val)
    if ($Val -lt 15) { return [int][math]::Max(1, [math]::Round($Val)) }
    return [int][math]::Max(5, [math]::Round($Val / 5.0) * 5)
}

function Normalize-UnitAndQty {
    param($Qty, [AllowNull()][string]$Unit)
    $uRaw = if ($null -eq $Unit) { '' } else { $Unit.Trim() }
    $u = $uRaw.ToLowerInvariant().TrimEnd('.')
    if (-not $u) { return @($Qty, '') }

    $qNum = [double]$Qty
    switch ($u) {
        { $_ -in @('lb','lbs','pound','pounds') } { return @($(if ($qNum -gt 0) { Round-Culinary5 ($qNum * 453.6) } else { 0 }), 'g') }
        { $_ -in @('fl oz','fl. oz','fluid ounce','fluid ounces') } { return @($(if ($qNum -gt 0) { Round-Culinary5 ($qNum * 29.57) } else { 0 }), 'ml') }
        { $_ -in @('oz','ounce','ounces') } { return @($(if ($qNum -gt 0) { Round-Culinary5 ($qNum * 28.35) } else { 0 }), 'g') }
        { $_ -in @('cup','cups','c') } { return @($(if ($qNum -gt 0) { Round-Culinary5 ($qNum * 240.0) } else { 0 }), 'ml') }
        { $_ -in @('tbsp','tbs','tablespoon','tablespoons','cs','c.s','c. à s') } { return @($Qty, 'c. à soupe') }
        { $_ -in @('tsp','teaspoon','teaspoons','cc','c.c','c. à c') } { return @($Qty, 'c. à café') }
        { $_ -in @('clove','cloves') } { return @($Qty, $(if ($qNum -gt 1) { 'gousses' } else { 'gousse' })) }
        { $_ -in @('slice','slices') } { return @($Qty, $(if ($qNum -gt 1) { 'tranches' } else { 'tranche' })) }
        { $_ -in @('pinch','pinches') } { return @($Qty, $(if ($qNum -gt 1) { 'pincées' } else { 'pincée' })) }
        { $_ -in @('can','cans') } { return @($Qty, $(if ($qNum -gt 1) { 'boîtes' } else { 'boîte' })) }
        { $_ -in @('bunch','bunches') } { return @($Qty, $(if ($qNum -gt 1) { 'bottes' } else { 'botte' })) }
        { $_ -in @('stalk','stalks') } { return @($Qty, $(if ($qNum -gt 1) { 'branches' } else { 'branche' })) }
        { $_ -in @('sprig','sprigs') } { return @($Qty, $(if ($qNum -gt 1) { 'brins' } else { 'brin' })) }
        { $_ -in @('piece','pieces','unit','units','whole') } { return @($Qty, $(if ($qNum -gt 1) { 'pièces' } else { 'pièce' })) }
        default { return @($Qty, $uRaw) }
    }
}

function Infer-Category {
    param($RawCat, [string]$Title, [bool]$IsKeto, [bool]$IsVaroma)
    if ($RawCat -is [string] -and $script:ValidCategories -contains $RawCat.Trim()) {
        return $RawCat.Trim()
    }
    $probe = ConvertTo-RecipeSlug ("$RawCat $Title")
    foreach ($k in @('soupe','potage','veloute','bouillon','creme-de','gaspacho','minestrone')) {
        if ($probe.Contains($k)) { return 'Soupes & Potages' }
    }
    foreach ($k in @('poisson','saumon','cabillaud','thon','crevette','moule','varoma','vapeur','dorade','truite','bar-')) {
        if ($probe.Contains($k)) { return 'Poissons & Varoma' }
    }
    foreach ($k in @('gateau','dessert','cake','tarte','mousse','creme-brulee','fondant','brownie','cookie','muffin','millefeuille','chocolat','flan','clafoutis','sorbet','glace','biscuit','cheesecake','tiramisu')) {
        if ($probe.Contains($k)) { return 'Gâteaux & Desserts Classiques' }
    }
    foreach ($k in @('pain','brioche','pate-','pates','pizza','focaccia','baguette','wrap','tortilla','naan','crackers','blini','crepe')) {
        if ($probe.Contains($k)) { return 'Pains & Pâtes' }
    }
    if ($IsVaroma) { return 'Poissons & Varoma' }
    if ($IsKeto) { return 'Plats Cétogènes' }
    return 'Autres'
}

function Infer-Illustration {
    param($RawIllus, [string]$Category, [string]$Title, [object[]]$Ingredients)
    $probeTitle = ConvertTo-RecipeSlug $Title
    $ingNames = @($Ingredients | Select-Object -First 5 | ForEach-Object { Get-PropValue $_ 'name' '' })
    $ingProbe = ConvertTo-RecipeSlug ($ingNames -join ' ')
    $fishKw = @('saumon','cabillaud','truite','thon','sardine','hareng','dorade','sole','poisson','crevette','gambas','moule','colin','merlu','sashimi')
    $meatKw = @('poulet','dinde','canard','magret','porc','bacon','jambon','saucisse','boeuf','agneau','veau','viande','steak','burger','boulette')

    $hasFish = $false
    foreach ($k in $fishKw) { if ($probeTitle.Contains($k) -or $ingProbe.Contains($k)) { $hasFish = $true; break } }
    $hasMeat = $false
    foreach ($k in $meatKw) { if ($probeTitle.Contains($k)) { $hasMeat = $true; break } }

    foreach ($k in @('soupe','potage','veloute','bouillon','bisque','gaspacho')) { if ($probeTitle.Contains($k)) { return 'soupe' } }
    foreach ($k in @('chocolat','cacao','brownie','fondant','truffe')) { if ($probeTitle.Contains($k)) { return 'chocolat' } }
    foreach ($k in @('millefeuille','pate-feuilletee','napoleon','galette')) { if ($probeTitle.Contains($k)) { return 'millefeuille' } }
    foreach ($k in @('beurre','ghee','mayonnaise','bearnaise','hollandaise','sauce','pesto','houmous','hummus')) { if ($probeTitle.Contains($k)) { return 'beurre' } }
    if ($hasFish -and -not $hasMeat) { return 'poisson' }
    if ($hasMeat) { return 'plat' }

    if ($RawIllus -is [string]) {
        $cand = $RawIllus.Trim().ToLowerInvariant()
        if ($script:ValidIllustrations -contains $cand) {
            if ($cand -eq 'poisson' -and -not $hasFish) { return 'plat' }
            return $cand
        }
    }
    switch ($Category) {
        'Soupes & Potages' { return 'soupe' }
        'Gâteaux & Desserts Classiques' { return 'cake' }
        'Pains & Pâtes' { return 'pain' }
        default { return 'plat' }
    }
}

function Normalize-Difficulty {
    param($RawDiff)
    if ($RawDiff -is [string]) {
        $cleaned = $RawDiff.Trim()
        if ($script:ValidDifficulties -contains $cleaned) { return $cleaned }
        $low = ConvertTo-RecipeSlug $cleaned
        if ($low.Contains('difficile') -or $low.Contains('expert') -or $low.Contains('avance')) { return 'Difficile' }
        if ($low.Contains('moyen') -or $low.Contains('intermediaire')) { return 'Moyen' }
    }
    return 'Facile'
}

function ConvertTo-NormalizedRecipe {
    param(
        [Parameter(Mandatory)]$RawRecipe,
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$NotebookTag
    )
    if ($null -eq $RawRecipe) { return $null }

    $title = ([string](Get-PropValue $RawRecipe 'title' '')).Trim()
    if ($title.Length -lt 2) { return $null }

    $rawIngs = @(Get-PropValue $RawRecipe 'ingredients' @())
    $normIngs = [System.Collections.Generic.List[object]]::new()
    foreach ($ing in $rawIngs) {
        if ($null -eq $ing) { continue }
        $ingName = ([string](Get-PropValue $ing 'name' '')).Trim()
        if (-not $ingName) { continue }
        $section = ([string](Get-PropValue $ing 'section' 'Principal')).Trim()
        if (-not $section) { $section = 'Principal' }
        $qty = Parse-QuantityValue (Get-PropValue $ing 'qty' 0)
        $unit = ([string](Get-PropValue $ing 'unit' '')).Trim()
        $pair = Normalize-UnitAndQty -Qty $qty -Unit $unit
        $normIngs.Add([ordered]@{
            section = $section
            name    = $ingName
            qty     = $pair[0]
            unit    = $pair[1]
        })
    }
    if ($normIngs.Count -eq 0) { return $null }

    $rawSteps = @(Get-PropValue $RawRecipe 'steps' @())
    $normSteps = [System.Collections.Generic.List[object]]::new()
    foreach ($st in $rawSteps) {
        if ($null -eq $st) { continue }
        $instr = ([string](Get-PropValue $st 'instruction' '')).Trim()
        if (-not $instr) { continue }
        $timeSec = ConvertTo-IntValue (Get-PropValue $st 'timeSec' 0) -Default 0 -Minimum 0
        $temp = ([string](Get-PropValue $st 'temp' '')).Trim()
        $speed = ([string](Get-PropValue $st 'speed' '')).Trim()
        $reverse = ConvertTo-BoolValue (Get-PropValue $st 'reverse' $false) -Default $false
        $normSteps.Add([ordered]@{
            instruction = $instr
            timeSec     = $timeSec
            temp        = $temp
            speed       = $speed
            reverse     = $reverse
        })
    }
    if ($normSteps.Count -eq 0) { return $null }

    $rawId = ([string](Get-PropValue $RawRecipe 'id' '')).Trim()
    $id = ConvertTo-RecipeSlug $(if ($rawId) { $rawId } else { $title })
    if (-not $id) { $id = ConvertTo-RecipeSlug $title }
    if (-not $id) { return $null }

    $isKeto = ConvertTo-BoolValue (Get-PropValue $RawRecipe 'isKeto' ($NotebookTag -eq 'Notebook Keto')) -Default ($NotebookTag -eq 'Notebook Keto')
    $hasVaromaStep = $false
    foreach ($st in $normSteps) {
        if ($st.temp -match 'varoma' -or $st.instruction -match 'varoma') { $hasVaromaStep = $true; break }
    }
    $isVaroma = ConvertTo-BoolValue (Get-PropValue $RawRecipe 'isVaroma' $hasVaromaStep) -Default $hasVaromaStep

    $category = Infer-Category -RawCat (Get-PropValue $RawRecipe 'category' '') -Title $title -IsKeto $isKeto -IsVaroma $isVaroma
    $illustration = Infer-Illustration -RawIllus (Get-PropValue $RawRecipe 'illustration' '') -Category $category -Title $title -Ingredients @($normIngs)
    $difficulty = Normalize-Difficulty (Get-PropValue $RawRecipe 'difficulty' 'Facile')

    $tagSet = [System.Collections.Generic.List[string]]::new()
    $rawTags = @(Get-PropValue $RawRecipe 'tags' @())
    foreach ($t in $rawTags) {
        $ts = ([string]$t).Trim()
        if ($ts -and -not $tagSet.Contains($ts)) { $tagSet.Add($ts) }
    }
    if ($NotebookTag -and -not $tagSet.Contains($NotebookTag)) { $tagSet.Add($NotebookTag) }

    $rawNut = Get-PropValue $RawRecipe 'nutrition' @{}
    $nutrition = [ordered]@{
        calories  = Parse-QuantityValue (Get-PropValue $rawNut 'calories' 0)
        netCarbsG = Parse-QuantityValue (Get-PropValue $rawNut 'netCarbsG' 0)
        fatG      = Parse-QuantityValue (Get-PropValue $rawNut 'fatG' 0)
        proteinG  = Parse-QuantityValue (Get-PropValue $rawNut 'proteinG' 0)
    }

    return [ordered]@{
        id           = $id
        title        = $title
        category     = $category
        tags         = @($tagSet)
        source       = $Source
        isKeto       = $isKeto
        isVaroma     = $isVaroma
        illustration = $illustration
        servings     = ConvertTo-IntValue (Get-PropValue $RawRecipe 'servings' 4) -Default 4 -Minimum 1
        prepTimeMin  = ConvertTo-IntValue (Get-PropValue $RawRecipe 'prepTimeMin' 0) -Default 0 -Minimum 0
        cookTimeMin  = ConvertTo-IntValue (Get-PropValue $RawRecipe 'cookTimeMin' 0) -Default 0 -Minimum 0
        restTimeMin  = ConvertTo-IntValue (Get-PropValue $RawRecipe 'restTimeMin' 0) -Default 0 -Minimum 0
        difficulty   = $difficulty
        nutrition    = $nutrition
        ingredients  = @($normIngs)
        steps        = @($normSteps)
    }
}

function Test-RecipeSchema {
    param($Recipe)
    $errors = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Recipe) {
        $errors.Add('recipe is null')
        return ,$errors.ToArray()
    }

    $keys = if ($Recipe -is [System.Collections.IDictionary]) {
        @($Recipe.Keys | ForEach-Object { [string]$_ })
    } else {
        @($Recipe.PSObject.Properties | ForEach-Object { $_.Name })
    }
    if ($keys.Count -ne $script:RequiredRecipeKeys.Count) {
        $errors.Add("expected $($script:RequiredRecipeKeys.Count) keys, got $($keys.Count)")
    }
    foreach ($req in $script:RequiredRecipeKeys) {
        if ($keys -notcontains $req) { $errors.Add("missing key '$req'") }
    }

    $id = [string](Get-PropValue $Recipe 'id' '')
    if (-not $id -or $id -notmatch '^[a-z0-9]+(?:-[a-z0-9]+)*$') { $errors.Add('invalid id slug') }
    $title = [string](Get-PropValue $Recipe 'title' '')
    if ([string]::IsNullOrWhiteSpace($title)) { $errors.Add('empty title') }

    $cat = [string](Get-PropValue $Recipe 'category' '')
    if ($script:ValidCategories -notcontains $cat) { $errors.Add("invalid category '$cat'") }
    $illus = [string](Get-PropValue $Recipe 'illustration' '')
    if ($script:ValidIllustrations -notcontains $illus) { $errors.Add("invalid illustration '$illus'") }
    $diff = [string](Get-PropValue $Recipe 'difficulty' '')
    if ($script:ValidDifficulties -notcontains $diff) { $errors.Add("invalid difficulty '$diff'") }

    $ings = @(Get-PropValue $Recipe 'ingredients' @())
    if ($ings.Count -eq 0) { $errors.Add('ingredients must be non-empty') }
    $steps = @(Get-PropValue $Recipe 'steps' @())
    if ($steps.Count -eq 0) { $errors.Add('steps must be non-empty') }

    $nut = Get-PropValue $Recipe 'nutrition' $null
    if ($null -eq $nut) {
        $errors.Add('missing nutrition')
    } else {
        foreach ($nk in $script:NutritionKeys) {
            $nv = Get-PropValue $nut $nk $null
            if ($null -eq $nv -or $nv -is [bool]) { $errors.Add("invalid nutrition.$nk") }
        }
    }

    return ,$errors.ToArray()
}

function Write-Utf8Atomic {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content
    )
    $parent = Split-Path -Path $Path -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $tmpPath = "$Path.tmp.$([guid]::NewGuid().ToString('N').Substring(0,8))"
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    try {
        [System.IO.File]::WriteAllText($tmpPath, $Content, $utf8NoBom)
        [System.IO.File]::Move($tmpPath, $Path, $true)
    } finally {
        if (Test-Path -LiteralPath $tmpPath) {
            Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-WithRecipesLock {
    param(
        [Parameter(Mandatory)][string]$RecipesPath,
        [Parameter(Mandatory)][scriptblock]$Action,
        [int]$TimeoutMs = 10000
    )
    $parent = Split-Path -Path $RecipesPath -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $fileName = Split-Path -Path $RecipesPath -Leaf
    $lockPath = if ($parent) { Join-Path $parent ".$fileName.lock" } else { ".$fileName.lock" }

    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
    $lockStream = $null
    while ($null -eq $lockStream) {
        try {
            $lockStream = [System.IO.FileStream]::new(
                $lockPath,
                [System.IO.FileMode]::OpenOrCreate,
                [System.IO.FileAccess]::ReadWrite,
                [System.IO.FileShare]::None
            )
        } catch [System.IO.IOException] {
            if ([DateTime]::UtcNow -ge $deadline) {
                throw "Timed out waiting for exclusive lock on $lockPath"
            }
            Start-Sleep -Milliseconds 100
        }
    }

    try {
        return (& $Action)
    } finally {
        $lockStream.Dispose()
    }
}

function Read-RecipeDatabase {
    param([Parameter(Mandatory)][string]$RecipesPath)
    if (-not (Test-Path -LiteralPath $RecipesPath)) { return ,[object[]]@() }
    $raw = [System.IO.File]::ReadAllText($RecipesPath, [System.Text.Encoding]::UTF8).Trim()
    if (-not $raw) { return ,[object[]]@() }
    $parsed = ConvertFrom-Json -InputObject $raw -AsHashtable -Depth 20 -NoEnumerate
    if ($parsed -is [System.Collections.IDictionary]) {
        return ,[object[]]@($parsed)
    }
    return ,[object[]]@($parsed)
}

function Add-RecipesAtomic {
    param(
        [Parameter(Mandatory)][string]$RecipesPath,
        [AllowEmptyCollection()][object[]]$NewRecipes = @()
    )
    return Invoke-WithRecipesLock -RecipesPath $RecipesPath -Action {
        $existing = [System.Collections.Generic.List[object]]::new()
        $loadedDb = Read-RecipeDatabase -RecipesPath $RecipesPath
        foreach ($r in $loadedDb) {
            if ($null -ne $r) { $existing.Add($r) }
        }

        $seenIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        $seenSourceTitles = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($r in $existing) {
            $rid = [string](Get-PropValue $r 'id' '')
            if ($rid) { [void]$seenIds.Add($rid) }
            $rTitle = [string](Get-PropValue $r 'title' '')
            $rSrc = [string](Get-PropValue $r 'source' '')
            if ($rTitle) {
                $ck = "$(ConvertTo-RecipeSlug $rSrc)|$(Get-CanonicalRecipeTitleKey $rTitle)"
                [void]$seenSourceTitles.Add($ck)
            }
        }

        $added = 0
        $skipped = 0
        foreach ($rec in $NewRecipes) {
            $errs = Test-RecipeSchema $rec
            if ($errs.Count -gt 0) {
                $skipped++
                continue
            }
            $rid = [string](Get-PropValue $rec 'id' '')
            $ckTitle = Get-CanonicalRecipeTitleKey ([string](Get-PropValue $rec 'title' ''))
            $stKey = "$(ConvertTo-RecipeSlug ([string](Get-PropValue $rec 'source' '')))|$ckTitle"
            if ($seenIds.Contains($rid) -or ($ckTitle -and $seenSourceTitles.Contains($stKey))) {
                $skipped++
                continue
            }
            [void]$seenIds.Add($rid)
            if ($ckTitle) { [void]$seenSourceTitles.Add($stKey) }
            $existing.Add($rec)
            $added++
        }

        if ($added -gt 0 -or -not (Test-Path -LiteralPath $RecipesPath)) {
            $json = if ($existing.Count -eq 0) { '[]' } else { @($existing) | ConvertTo-Json -Depth 12 -AsArray }
            Write-Utf8Atomic -Path $RecipesPath -Content ($json + "`n")
        }

        return [pscustomobject]@{
            Added   = $added
            Skipped = $skipped
            Total   = $existing.Count
        }
    }
}

function Get-LegacyFileFingerprint {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $item = Get-Item -LiteralPath $Path
    if ($item.PSIsContainer) {
        $nested = @(Get-ChildItem -LiteralPath $Path -File -Filter '*.epub' -ErrorAction SilentlyContinue | Sort-Object Name)
        if ($nested.Count -gt 0) {
            $item = $nested[0]
        }
    }
    $unixMtime = [int64][DateTimeOffset]::new($item.LastWriteTimeUtc).ToUnixTimeSeconds()
    $len = if ($item.PSIsContainer) { 0 } else { $item.Length }
    return "${len}:${unixMtime}"
}

function Get-FileFingerprint {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 'missing' }
    $item = Get-Item -LiteralPath $Path
    if ($item.PSIsContainer) {
        $rootFull = $item.FullName.TrimEnd('/\')
        $files = @(Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue | Sort-Object FullName)
        $totalBytes = 0L
        $inc = [System.Security.Cryptography.IncrementalHash]::CreateHash([System.Security.Cryptography.HashAlgorithmName]::SHA256)
        try {
            foreach ($f in $files) {
                $totalBytes += $f.Length
                $rel = $f.FullName.Substring($rootFull.Length + 1).Replace('\', '/')
                $metaBytes = [System.Text.Encoding]::UTF8.GetBytes("${rel}:$($f.Length)`n")
                $inc.AppendData($metaBytes)
                $sampleLen = [int][math]::Min($f.Length, 4096L)
                if ($sampleLen -gt 0) {
                    $buf = [byte[]]::new($sampleLen)
                    $fs = [System.IO.File]::OpenRead($f.FullName)
                    try {
                        $r = $fs.Read($buf, 0, $sampleLen)
                        if ($r -gt 0) { $inc.AppendData($buf, 0, $r) }
                    } finally {
                        $fs.Dispose()
                    }
                }
            }
            $digest = $inc.GetHashAndReset()
        } finally {
            $inc.Dispose()
        }
        $hex = ([System.BitConverter]::ToString($digest).Replace('-', '').ToLowerInvariant()).Substring(0, 16)
        return "dir:$($files.Count):${totalBytes}:${hex}"
    }
    $len = $item.Length
    $sampleLen = [int][math]::Min($len, 65536L)
    $buf = [byte[]]::new($sampleLen)
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $read = 0
        while ($read -lt $sampleLen) {
            $n = $fs.Read($buf, $read, $sampleLen - $read)
            if ($n -le 0) { break }
            $read += $n
        }
    } finally {
        $fs.Dispose()
    }
    $sha = [System.Security.Cryptography.SHA256]::HashData($buf)
    $hex = ([System.BitConverter]::ToString($sha).Replace('-', '').ToLowerInvariant()).Substring(0, 16)
    return "${len}:${hex}"
}

function Read-PipelineCheckpoint {
    param([Parameter(Mandatory)][string]$CheckpointPath)
    $empty = [ordered]@{
        version          = 2
        drivePendingSync = $false
        files            = [ordered]@{}
    }
    if (-not (Test-Path -LiteralPath $CheckpointPath)) { return $empty }

    $raw = [System.IO.File]::ReadAllText($CheckpointPath, [System.Text.Encoding]::UTF8).Trim()
    if (-not $raw) { return $empty }

    try {
        $parsed = ConvertFrom-Json -InputObject $raw -AsHashtable -Depth 12
        if ($parsed -is [System.Collections.IDictionary] -and $parsed.Contains('files') -and $parsed['files'] -is [System.Collections.IDictionary]) {
            if (-not $parsed.Contains('version')) { $parsed['version'] = 2 }
            if (-not $parsed.Contains('drivePendingSync')) { $parsed['drivePendingSync'] = $false }
            return $parsed
        }
    } catch {
        # Fall through to corrupt backup
    }

    $ts = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
    $backup = "$CheckpointPath.corrupt.$ts"
    Copy-Item -LiteralPath $CheckpointPath -Destination $backup -Force
    return $empty
}

function Save-PipelineCheckpointAtomic {
    param(
        [Parameter(Mandatory)][string]$CheckpointPath,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Checkpoint
    )
    $json = ConvertTo-Json -InputObject $Checkpoint -Depth 12
    Write-Utf8Atomic -Path $CheckpointPath -Content ($json + "`n")
}

function Import-LegacyCheckpoint {
    param(
        [Parameter(Mandatory)][string]$LegacyPath,
        [Parameter(Mandatory)][string]$TargetCheckpointPath,
        [string]$SourceRoot = ''
    )
    $cp = Read-PipelineCheckpoint -CheckpointPath $TargetCheckpointPath
    if (-not (Test-Path -LiteralPath $LegacyPath)) {
        Save-PipelineCheckpointAtomic -CheckpointPath $TargetCheckpointPath -Checkpoint $cp
        return $cp
    }

    $raw = [System.IO.File]::ReadAllText($LegacyPath, [System.Text.Encoding]::UTF8).Trim()
    if ($raw) {
        $legacy = ConvertFrom-Json -InputObject $raw -AsHashtable -Depth 10
        if ($legacy -is [System.Collections.IDictionary]) {
            foreach ($relKey in $legacy.Keys) {
                $entry = $legacy[$relKey]
                if (-not ($entry -is [System.Collections.IDictionary])) { continue }
                $legacyStatus = [string](Get-PropValue $entry 'status' 'in_progress')
                $stage = if ($legacyStatus -eq 'completed') { 'completed' } else { 'extracting' }
                $legacyFp = [string](Get-PropValue $entry 'fingerprint' '')

                # Normalize Apple Books wrapper key 'keto/Outer.epub/Inner.epub' -> 'keto/Outer.epub'
                $normKey = [string]$relKey
                if ($normKey -match '^(.+?\.epub)/[^/]+\.epub$') {
                    $normKey = $Matches[1]
                }

                $computedFp = $legacyFp
                if ($SourceRoot) {
                    $candPath = Join-Path $SourceRoot $normKey
                    if (Test-Path -LiteralPath $candPath) {
                        $computedFp = Get-FileFingerprint -Path $candPath
                    }
                }

                $cp.files[$normKey] = [ordered]@{
                    stage             = $stage
                    fingerprint       = $computedFp
                    legacyFingerprint = $legacyFp
                    totalUnits        = [int](Get-PropValue $entry 'total_units' 0)
                    lastUnitIndex     = [int](Get-PropValue $entry 'last_unit_index' -1)
                    ocrPages          = @(Get-PropValue $entry 'ocr_pages' @())
                    recipesExtracted  = [int](Get-PropValue $entry 'recipes_extracted' 0)
                    updatedAtUtc      = [string](Get-PropValue $entry 'updated_at' ([DateTime]::UtcNow.ToString('o')))
                }
            }
        }
    }

    Save-PipelineCheckpointAtomic -CheckpointPath $TargetCheckpointPath -Checkpoint $cp
    return $cp
}

Export-ModuleMember -Variable @(
    'ValidCategories',
    'ValidIllustrations',
    'ValidDifficulties',
    'RequiredRecipeKeys',
    'NutritionKeys'
) -Function @(
    'ConvertTo-RecipeSlug',
    'Get-CanonicalRecipeTitleKey',
    'ConvertTo-NormalizedRecipe',
    'Test-RecipeSchema',
    'Write-Utf8Atomic',
    'Invoke-WithRecipesLock',
    'Read-RecipeDatabase',
    'Add-RecipesAtomic',
    'Get-LegacyFileFingerprint',
    'Get-FileFingerprint',
    'Read-PipelineCheckpoint',
    'Save-PipelineCheckpointAtomic',
    'Import-LegacyCheckpoint'
)
