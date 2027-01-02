# ThermoKeto — Bilingual 1-to-1 photo matching, cwebp optimization & atomic photos/manifest.json.
# Copyright (c) 2026 Arnaud B. — Licensed under GNU GPL-3.0.

Set-StrictMode -Version Latest

if (-not (Get-Module -Name 'RecipeStore')) {
    Import-Module (Join-Path $PSScriptRoot 'RecipeStore.psm1') -Global
}
if (-not (Get-Module -Name 'EpubReader')) {
    Import-Module (Join-Path $PSScriptRoot 'EpubReader.psm1') -Global
}

$script:PhotoStopWords = [System.Collections.Generic.HashSet[string]]::new(
    [string[]]@(
        'de','du','des','la','le','les','un','une','au','aux','a','en','et','ou','avec','sans',
        'sur','sous','pour','par','dans','mon','ma','mes','son','sa','ses','facile','rapide',
        'maison','keto','cetogene','cetogenes','recette','recettes','thermomix','minute','classique',
        'the','and','with','for','from','easy','quick','style','low','carb','recipe',
        'los','las','del','una','con','sin','para','por','receta','recetas','facil','rapido','agua','aceite','pimienta',
        'sel','poivre','eau','huile','selon','gout','pincee','cuillere','soupe','cafe'
    ),
    [System.StringComparer]::Ordinal
)

$script:EnToFrFood = @{
    'avocado' = 'avocat'; 'egg' = 'oeuf'; 'eggs' = 'oeuf'; 'spinach' = 'epinard'; 'chicken' = 'poulet'
    'salmon' = 'saumon'; 'shrimp' = 'crevette'; 'prawn' = 'crevette'; 'beef' = 'boeuf'; 'pork' = 'porc'
    'cheese' = 'fromage'; 'broccoli' = 'brocoli'; 'cauliflower' = 'choufleur'; 'zucchini' = 'courgette'
    'mushroom' = 'champignon'; 'chocolate' = 'chocolat'; 'lemon' = 'citron'; 'lime' = 'citron'
    'strawberry' = 'fraise'; 'blueberry' = 'myrtille'; 'raspberry' = 'framboise'; 'coconut' = 'coco'
    'almond' = 'amande'; 'butter' = 'beurre'; 'cream' = 'creme'; 'garlic' = 'ail'; 'onion' = 'oignon'
    'soup' = 'soupe'; 'salad' = 'salade'; 'cake' = 'gateau'; 'bread' = 'pain'; 'waffle' = 'gaufre'
    'asparagus' = 'asperge'; 'cabbage' = 'chou'; 'mustard' = 'moutarde'; 'tuna' = 'thon'; 'lamb' = 'agneau'
    'duck' = 'canard'; 'turkey' = 'dinde'; 'veal' = 'veau'; 'ham' = 'jambon'; 'sausage' = 'saucisse'
    'tomato' = 'tomate'; 'pepper' = 'poivron'; 'cucumber' = 'concombre'; 'celery' = 'celeri'
    'pumpkin' = 'potiron'; 'squash' = 'courge'; 'walnut' = 'noix'; 'peanut' = 'arachide'
    'cinnamon' = 'cannelle'; 'vanilla' = 'vanille'; 'coffee' = 'cafe'; 'shake' = 'frappe'
    'stew' = 'ragout'; 'meatball' = 'boulette'; 'wing' = 'aile'; 'rib' = 'cote'; 'baked' = 'four'
    'roasted' = 'roti'; 'grilled' = 'grille'; 'fried' = 'frit'; 'stuffed' = 'farci'; 'creamy' = 'cremeux'
    'casserole' = 'gratin'; 'dip' = 'trempette'; 'pie' = 'tarte'; 'tart' = 'tarte'; 'mousse' = 'mousse'
    # Spanish -> French culinary equivalents
    'aguacate' = 'avocat'; 'huevo' = 'oeuf'; 'huevos' = 'oeuf'; 'espinaca' = 'epinard'; 'pollo' = 'poulet'
    'gamba' = 'crevette'; 'langostino' = 'crevette'; 'ternera' = 'boeuf'; 'cerdo' = 'porc'
    'queso' = 'fromage'; 'coliflor' = 'choufleur'; 'calabacin' = 'courgette'; 'seta' = 'champignon'
    'champinon' = 'champignon'; 'limon' = 'citron'; 'fresa' = 'fraise'; 'arandano' = 'myrtille'
    'frambuesa' = 'framboise'; 'almendra' = 'amande'; 'mantequilla' = 'beurre'; 'nata' = 'creme'
    'ajo' = 'ail'; 'cebolla' = 'oignon'; 'sopa' = 'soupe'; 'ensalada' = 'salade'; 'tarta' = 'tarte'
    'bizcocho' = 'gateau'; 'pan' = 'pain'; 'esparrago' = 'asperge'; 'atun' = 'thon'; 'cordero' = 'agneau'
    'pato' = 'canard'; 'pavo' = 'dinde'; 'jamon' = 'jambon'; 'salchicha' = 'saucisse'; 'pimiento' = 'poivron'
    'pepino' = 'concombre'; 'apio' = 'celeri'; 'calabaza' = 'potiron'; 'nuez' = 'noix'; 'canela' = 'cannelle'
    'vainilla' = 'vanille'; 'arroz' = 'riz'; 'patata' = 'pomme'; 'pescado' = 'poisson'; 'merluza' = 'colin'
    'bacalao' = 'morue'; 'pulpo' = 'poulpe'; 'mejillon' = 'moule'; 'almeja' = 'palourde'; 'manzana' = 'pomme'
    'naranja' = 'orange'; 'platano' = 'banane'; 'leche' = 'lait'; 'harina' = 'farine'; 'azucar' = 'sucre'
    'albondiga' = 'boulette'; 'guiso' = 'ragout'; 'relleno' = 'farci'; 'crema' = 'creme'
}

function Get-PhotoKind {
    param([int]$Width, [int]$Height)
    if ($Width -ge 320 -and $Height -ge 220) { return 'full' }
    return 'thumb'
}

function Get-CulinaryTokens {
    param([AllowNull()][string]$Text)
    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    if ([string]::IsNullOrWhiteSpace($Text)) { return ,$set }
    $slug = (ConvertTo-RecipeSlug $Text).Replace('chou-fleur', 'choufleur')
    foreach ($tok in ($slug -split '-')) {
        if ($tok.Length -lt 3 -or $tok -match '^\d+$') { continue }
        $base = if ($tok.Length -ge 5 -and ($tok.EndsWith('s') -or $tok.EndsWith('x'))) { $tok.Substring(0, $tok.Length - 1) } else { $tok }
        if ($script:PhotoStopWords.Contains($tok) -or $script:PhotoStopWords.Contains($base)) { continue }
        $mapped = if ($script:EnToFrFood.ContainsKey($tok)) {
            $script:EnToFrFood[$tok]
        } elseif ($script:EnToFrFood.ContainsKey($base)) {
            $script:EnToFrFood[$base]
        } else {
            $base
        }
        [void]$set.Add($mapped)
    }
    return ,$set
}

function Get-SetIntersectionCount {
    param(
        [System.Collections.Generic.HashSet[string]]$A,
        [System.Collections.Generic.HashSet[string]]$B
    )
    $count = 0
    foreach ($item in $A) {
        if ($B.Contains($item)) { $count++ }
    }
    return $count
}

function Test-IsNoiseTitleHint {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $true }
    $t = $Text.Trim()
    if ($t -match '(?i)https?://|www\.|@|©|\b[a-z0-9-]+\.(?:fr|com|es|net|org)\b') { return $true }
    if ($t -match '(?i)^[\*\°•\|:\-\s]*(?:vorwerk|thermomix|sommaire|table\s+des|chapitre|chapter|tous\s+droits|recettes?\s+de\s+cuisine|conseils?|astuces?|variantes?|sugerencias?|notas?|tiempo\b|temps\b|famille\s+gastronomique)') { return $true }
    $slug = ConvertTo-RecipeSlug $t
    if (-not $slug) { return $true }
    if ($slug -in @(
        'entrees','entrees-soupes','entrees-et-soupes','plats','plats-principaux','desserts','desserts-boissons',
        'boissons','soupes','sauces','pains','pains-pates','aperitifs','accompagnements','conseils','conseil',
        'italie','espagne','france','maroc','grece','inde','chine','japon','mexique','thailande','liban',
        'turquie','allemagne','portugal','bresil','etats-unis','russie','pologne','suede','australie','tunisie',
        'vietnam','coree','perou','argentine','belgique','suisse','autriche','angleterre','irlande','ecosse',
        'mediterranee','asie','europe','afrique','amerique','moyen-orient','italia','espana','francia','polonia'
    )) {
        return $true
    }
    return $false
}

function Measure-CandidateRecipeScore {
    param(
        [string]$CandSlug,
        [string]$CandAllSlug = '',
        [bool]$CandTitleIsNoise = $false,
        [System.Collections.Generic.HashSet[string]]$CandTitleToks,
        [System.Collections.Generic.HashSet[string]]$CandAllToks,
        [string]$RecId = '',
        [string]$RecSlug,
        [System.Collections.Generic.HashSet[string]]$RecTitleToks,
        [System.Collections.Generic.HashSet[string]]$RecIdToks = $null,
        [System.Collections.Generic.HashSet[string]]$RecIngToks
    )
    if (-not $CandTitleIsNoise -and $CandSlug) {
        if ($RecSlug -and ($RecSlug -eq $CandSlug -or ($RecSlug.Length -ge 10 -and $CandSlug.Contains($RecSlug)))) {
            return 1.25
        }
        if ($RecId -and ($RecId -eq $CandSlug -or ($RecId.Length -ge 10 -and $CandSlug.Contains($RecId)))) {
            return 1.25
        }
    }

    $ingScore = 0.0
    if ($RecIngToks.Count -gt 0 -and $CandAllToks.Count -gt 0) {
        $ingInter = Get-SetIntersectionCount $RecIngToks $CandAllToks
        $denom = [math]::Min($RecIngToks.Count, 6)
        $ingScore = [math]::Min(1.0, [double]$ingInter / $denom)
    }

    $hasValidTitleHint = (-not $CandTitleIsNoise) -and ($CandTitleToks.Count -gt 0)

    $hintTitleScore = 0.0
    if ($hasValidTitleHint) {
        if ($RecTitleToks.Count -gt 0) {
            $inter = Get-SetIntersectionCount $RecTitleToks $CandTitleToks
            if ($inter -gt 0) {
                $recall = [double]$inter / $RecTitleToks.Count
                $precision = [double]$inter / $CandTitleToks.Count
                $hintTitleScore = (2.0 * $recall * $precision) / ($recall + $precision)
            }
        }
        if ($null -ne $RecIdToks -and $RecIdToks.Count -gt 0) {
            $interId = Get-SetIntersectionCount $RecIdToks $CandTitleToks
            if ($interId -gt 0) {
                $recallId = [double]$interId / $RecIdToks.Count
                $precisionId = [double]$interId / $CandTitleToks.Count
                $idHintScore = (2.0 * $recallId * $precisionId) / ($recallId + $precisionId)
                if ($idHintScore -gt $hintTitleScore) { $hintTitleScore = $idHintScore }
            }
        }
    }

    $textTitleScore = 0.0
    if (-not $hasValidTitleHint -and $CandAllToks.Count -gt 0) {
        if ($RecSlug.Length -ge 8 -and $CandAllSlug -and ("-$CandAllSlug-").Contains("-$RecSlug-")) {
            if ($RecTitleToks.Count -ge 2 -or $ingScore -ge 0.33) {
                $textTitleScore = 0.95
            }
        }
        if ($textTitleScore -eq 0.0 -and $RecId.Length -ge 8 -and $CandAllSlug -and ("-$CandAllSlug-").Contains("-$RecId-")) {
            if (($null -ne $RecIdToks -and $RecIdToks.Count -ge 2) -or $ingScore -ge 0.33) {
                $textTitleScore = 0.95
            }
        }
        if ($textTitleScore -eq 0.0 -and $RecTitleToks.Count -gt 0) {
            $interAll = Get-SetIntersectionCount $RecTitleToks $CandAllToks
            if ($interAll -gt 0 -and ($RecTitleToks.Count -ge 2 -or $ingScore -ge 0.33)) {
                $textTitleScore = 0.72 * ([double]$interAll / $RecTitleToks.Count)
            }
        }
        if ($null -ne $RecIdToks -and $RecIdToks.Count -gt 0) {
            $interIdAll = Get-SetIntersectionCount $RecIdToks $CandAllToks
            if ($interIdAll -gt 0 -and ($RecIdToks.Count -ge 2 -or $ingScore -ge 0.33)) {
                $idTextScore = 0.72 * ([double]$interIdAll / $RecIdToks.Count)
                if ($idTextScore -gt $textTitleScore) { $textTitleScore = $idTextScore }
            }
        }
    }

    $titleScore = [math]::Max($hintTitleScore, $textTitleScore)

    if ($titleScore -gt 0.0) {
        return (0.72 * $titleScore) + (0.28 * $ingScore)
    }
    if (-not $hasValidTitleHint -and $ingScore -ge 0.65) {
        return 0.80 * $ingScore
    }
    return 0.0
}

function Resolve-PhotoRecipeMatches {
    param(
        [AllowEmptyCollection()][object[]]$Candidates = @(),
        [AllowEmptyCollection()][object[]]$Recipes = @(),
        [double]$MinScore = 0.48
    )
    $preCands = [System.Collections.Generic.List[object]]::new()
    for ($ci = 0; $ci -lt $Candidates.Count; $ci++) {
        $c = $Candidates[$ci]
        $nt = [string]$c.NearbyTitle
        $nx = [string]$c.NearbyText
        $allText = "$nt $nx"
        $preCands.Add([pscustomobject]@{
            Index        = $ci
            Cand         = $c
            Slug         = ConvertTo-RecipeSlug $nt
            AllSlug      = ConvertTo-RecipeSlug $allText
            TitleIsNoise = Test-IsNoiseTitleHint $nt
            TitleToks    = Get-CulinaryTokens $nt
            AllToks      = Get-CulinaryTokens $allText
        })
    }

    $preRecipes = [System.Collections.Generic.List[object]]::new()
    foreach ($r in $Recipes) {
        $rid = if ($r -is [System.Collections.IDictionary]) { [string]$r['id'] } else { [string]$r.id }
        if (-not $rid) { continue }
        $rTitle = if ($r -is [System.Collections.IDictionary]) { [string]$r['title'] } else { [string]$r.title }
        $rIngs = if ($r -is [System.Collections.IDictionary]) { @($r['ingredients']) } else { @($r.ingredients) }
        $ingToks = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($ing in $rIngs) {
            if ($null -eq $ing) { continue }
            $iName = if ($ing -is [System.Collections.IDictionary]) { [string]$ing['name'] } else { [string]$ing.name }
            foreach ($tk in (Get-CulinaryTokens $iName)) { [void]$ingToks.Add($tk) }
        }
        $preRecipes.Add([pscustomobject]@{
            Id        = $rid
            Slug      = ConvertTo-RecipeSlug $rTitle
            TitleToks = Get-CulinaryTokens $rTitle
            IdToks    = Get-CulinaryTokens $rid
            IngToks   = $ingToks
        })
    }

    $pairs = [System.Collections.Generic.List[object]]::new()
    foreach ($pc in $preCands) {
        foreach ($pr in $preRecipes) {
            $sc = Measure-CandidateRecipeScore -CandSlug $pc.Slug -CandAllSlug $pc.AllSlug -CandTitleIsNoise $pc.TitleIsNoise -CandTitleToks $pc.TitleToks -CandAllToks $pc.AllToks -RecId $pr.Id -RecSlug $pr.Slug -RecTitleToks $pr.TitleToks -RecIdToks $pr.IdToks -RecIngToks $pr.IngToks
            if ($sc -ge $MinScore) {
                $pairs.Add([pscustomobject]@{ Score = $sc; CandIndex = $pc.Index; RecipeId = $pr.Id; Cand = $pc.Cand })
            }
        }
    }

    $sortedPairs = @($pairs | Sort-Object -Property Score -Descending)
    $assigned = @{}
    $usedCands = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($p in $sortedPairs) {
        if ($assigned.ContainsKey($p.RecipeId) -or $usedCands.Contains($p.CandIndex)) { continue }
        $assigned[$p.RecipeId] = $p.Cand
        [void]$usedCands.Add($p.CandIndex)
    }
    return $assigned
}

function Find-CwebpBinary {
    $cmd = Get-Command -Name 'cwebp' -ErrorAction SilentlyContinue
    if ($null -ne $cmd) { return $cmd.Source }
    if (Test-Path -LiteralPath '/opt/homebrew/bin/cwebp') { return '/opt/homebrew/bin/cwebp' }
    if (Test-Path -LiteralPath '/usr/local/bin/cwebp') { return '/usr/local/bin/cwebp' }
    return $null
}

function Save-OptimizedPhoto {
    param(
        [Parameter(Mandatory)][byte[]]$ImageBytes,
        [Parameter(Mandatory)][string]$PhotosDir,
        [Parameter(Mandatory)][string]$RecipeId,
        [int]$MaxWidth = 640,
        [int]$Quality = 80,
        [switch]$Overwrite
    )
    if (-not (Test-Path -LiteralPath $PhotosDir)) {
        New-Item -ItemType Directory -Path $PhotosDir -Force | Out-Null
    }

    $dims = Get-ImageDimensions -Bytes $ImageBytes
    $cwebp = Find-CwebpBinary
    $isPng = ($ImageBytes.Length -ge 8 -and $ImageBytes[0] -eq 0x89 -and $ImageBytes[1] -eq 0x50 -and $ImageBytes[2] -eq 0x4E -and $ImageBytes[3] -eq 0x47)
    $srcExt = if ($isPng) { '.png' } else { '.jpg' }

    if ($cwebp) {
        $filename = "$RecipeId.webp"
        $dest = Join-Path $PhotosDir $filename
        if ((Test-Path -LiteralPath $dest) -and -not $Overwrite) {
            $existingDims = Get-ImageDimensions -Bytes ([System.IO.File]::ReadAllBytes($dest))
            return [pscustomobject]@{
                File   = $filename
                Width  = $existingDims.Width
                Height = $existingDims.Height
                Kind   = Get-PhotoKind -Width $existingDims.Width -Height $existingDims.Height
            }
        }

        $srcTmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-cwebp-" + [guid]::NewGuid() + $srcExt)
        $outTmp = Join-Path $PhotosDir ".$RecipeId.webp.tmp"
        try {
            [System.IO.File]::WriteAllBytes($srcTmp, $ImageBytes)
            $argsList = [System.Collections.Generic.List[string]]::new()
            $argsList.Add('-quiet')
            $argsList.Add('-q')
            $argsList.Add([string]$Quality)
            if ($dims.Width -gt $MaxWidth) {
                $argsList.Add('-resize')
                $argsList.Add([string]$MaxWidth)
                $argsList.Add('0')
            }
            $argsList.Add($srcTmp)
            $argsList.Add('-o')
            $argsList.Add($outTmp)

            & $cwebp @argsList 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $outTmp) -and ([System.IO.FileInfo]::new($outTmp).Length -gt 0)) {
                [System.IO.File]::Move($outTmp, $dest, $true)
                $outDims = Get-ImageDimensions -Bytes ([System.IO.File]::ReadAllBytes($dest))
                return [pscustomobject]@{
                    File   = $filename
                    Width  = $outDims.Width
                    Height = $outDims.Height
                    Kind   = Get-PhotoKind -Width $outDims.Width -Height $outDims.Height
                }
            }
        } finally {
            if (Test-Path -LiteralPath $srcTmp) { Remove-Item -LiteralPath $srcTmp -Force -ErrorAction SilentlyContinue }
            if (Test-Path -LiteralPath $outTmp) { Remove-Item -LiteralPath $outTmp -Force -ErrorAction SilentlyContinue }
        }
    }

    # Fallback: write original format atomically
    $fallbackName = "$RecipeId$srcExt"
    $fallbackDest = Join-Path $PhotosDir $fallbackName
    if (-not (Test-Path -LiteralPath $fallbackDest) -or $Overwrite) {
        $tmpOut = Join-Path $PhotosDir ".$fallbackName.tmp"
        [System.IO.File]::WriteAllBytes($tmpOut, $ImageBytes)
        [System.IO.File]::Move($tmpOut, $fallbackDest, $true)
    }
    return [pscustomobject]@{
        File   = $fallbackName
        Width  = $dims.Width
        Height = $dims.Height
        Kind   = Get-PhotoKind -Width $dims.Width -Height $dims.Height
    }
}

function Read-PhotoManifest {
    param([Parameter(Mandatory)][string]$PhotosDir)
    $manifestPath = Join-Path $PhotosDir 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) { return @{} }
    $raw = [System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8).Trim()
    if (-not $raw) { return @{} }

    $loaded = $null
    try {
        $loaded = ConvertFrom-Json -InputObject $raw -AsHashtable -Depth 8
    } catch {
        $loaded = $null
    }
    if (-not ($loaded -is [System.Collections.IDictionary])) {
        $ts = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
        $backup = "$manifestPath.corrupt.$ts"
        Copy-Item -LiteralPath $manifestPath -Destination $backup -Force
        throw "Manifeste photos corrompu ($manifestPath) — copie de secours créée : $backup"
    }

    $clean = @{}
    foreach ($k in $loaded.Keys) {
        $v = $loaded[$k]
        if ($v -is [string]) {
            $fp = Join-Path $PhotosDir $v
            if (Test-Path -LiteralPath $fp) {
                $d = Get-ImageDimensions -Bytes ([System.IO.File]::ReadAllBytes($fp))
                $clean[[string]$k] = [ordered]@{ file = $v; kind = (Get-PhotoKind $d.Width $d.Height); w = $d.Width; h = $d.Height }
            }
        } elseif ($v -is [System.Collections.IDictionary] -and $v.Contains('file')) {
            $fname = [string]$v['file']
            $fp = Join-Path $PhotosDir $fname
            if (Test-Path -LiteralPath $fp) {
                $w = if ($v.Contains('w')) { [int]$v['w'] } else { 0 }
                $h = if ($v.Contains('h')) { [int]$v['h'] } else { 0 }
                $kind = if ($v.Contains('kind') -and $v['kind']) { [string]$v['kind'] } else { Get-PhotoKind $w $h }
                $clean[[string]$k] = [ordered]@{ file = $fname; kind = $kind; w = $w; h = $h }
            }
        }
    }
    return $clean
}

function Save-PhotoManifestAtomic {
    param(
        [Parameter(Mandatory)][string]$PhotosDir,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Manifest
    )
    if (-not (Test-Path -LiteralPath $PhotosDir)) {
        New-Item -ItemType Directory -Path $PhotosDir -Force | Out-Null
    }
    $sorted = [ordered]@{}
    foreach ($k in ($Manifest.Keys | Sort-Object)) {
        $sorted[$k] = $Manifest[$k]
    }
    $json = ConvertTo-Json -InputObject $sorted -Depth 8
    Write-Utf8Atomic -Path (Join-Path $PhotosDir 'manifest.json') -Content ($json + "`n")
}

function Invoke-BookPhotoExtraction {
    param(
        [Parameter(Mandatory)][string]$BookPath,
        [Parameter(Mandatory)][string]$SourceName,
        [Parameter(Mandatory)][string]$RecipesPath,
        [Parameter(Mandatory)][string]$PhotosDir,
        [string]$PdfHelperPath = '',
        [double]$MinScore = 0.48,
        [int]$MaxWidth = 640,
        [int]$Quality = 80,
        [switch]$Overwrite
    )
    $allRecipes = Read-RecipeDatabase -RecipesPath $RecipesPath
    $targetSrcSlug = ConvertTo-RecipeSlug $SourceName
    $bookRecipes = @($allRecipes | Where-Object { (ConvertTo-RecipeSlug ([string]$_['source'])) -eq $targetSrcSlug })
    if ($bookRecipes.Count -eq 0) {
        return [pscustomobject]@{ Candidates = 0; Matched = 0; Saved = 0; Skipped = 0 }
    }

    $candidates = [System.Collections.Generic.List[object]]::new()
    $isDir = (Test-Path -LiteralPath $BookPath -PathType Container)
    $ext = [System.IO.Path]::GetExtension($BookPath).ToLowerInvariant()
    $tmpDir = $null

    try {
        if ($isDir -or $ext -eq '.epub') {
            $epubCands = Get-EpubPhotoCandidates -EpubPath $BookPath -SourceName $SourceName
            foreach ($c in $epubCands) { $candidates.Add($c) }
        } elseif ($ext -eq '.pdf' -and $PdfHelperPath -and (Test-Path -LiteralPath $PdfHelperPath)) {
            $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-pdfph-" + [guid]::NewGuid())
            New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
            $stderrPath = Join-Path $tmpDir '.pdf_helper.stderr.log'
            $helperOut = (& $PdfHelperPath extract-photos $BookPath $tmpDir 2>$stderrPath) -join "`n"
            if ($LASTEXITCODE -ne 0) {
                $errDetail = if (Test-Path -LiteralPath $stderrPath) { ([System.IO.File]::ReadAllText($stderrPath)).Trim() } else { '' }
                throw "pdf_helper extract-photos a échoué (code $LASTEXITCODE) : $errDetail $helperOut"
            }
            if ($helperOut) {
                $parsed = ConvertFrom-Json -InputObject $helperOut -AsHashtable -Depth 8
                foreach ($item in @($parsed['candidates'])) {
                    if ($null -eq $item) { continue }
                    $imgPath = Join-Path $tmpDir ([string]$item['file'])
                    if (-not (Test-Path -LiteralPath $imgPath)) { continue }
                    $bytes = [System.IO.File]::ReadAllBytes($imgPath)
                    $candidates.Add([pscustomobject]@{
                        SourceName  = $SourceName
                        MemberName  = [string]$item['file']
                        ImageBytes  = $bytes
                        Width       = [int]$item['w']
                        Height      = [int]$item['h']
                        NearbyTitle = [string]$item['titleHints']
                        NearbyText  = [string]$item['nearbyText']
                    })
                }
            }
        }
    } finally {
        if ($tmpDir -and (Test-Path -LiteralPath $tmpDir)) {
            Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    if ($candidates.Count -eq 0) {
        return [pscustomobject]@{ Candidates = 0; Matched = 0; Saved = 0; Skipped = 0 }
    }

    $matches = Resolve-PhotoRecipeMatches -Candidates @($candidates) -Recipes $bookRecipes -MinScore $MinScore
    $manifest = Read-PhotoManifest -PhotosDir $PhotosDir
    $savedCount = 0
    $skippedCount = 0

    foreach ($rid in $matches.Keys) {
        if ($manifest.ContainsKey($rid) -and -not $Overwrite) {
            $skippedCount++
            continue
        }
        $cand = $matches[$rid]
        $res = Save-OptimizedPhoto -ImageBytes $cand.ImageBytes -PhotosDir $PhotosDir -RecipeId $rid -MaxWidth $MaxWidth -Quality $Quality -Overwrite:$Overwrite
        $manifest[$rid] = [ordered]@{
            file = $res.File
            kind = $res.Kind
            w    = $res.Width
            h    = $res.Height
        }
        $savedCount++
    }

    if ($savedCount -gt 0) {
        Save-PhotoManifestAtomic -PhotosDir $PhotosDir -Manifest $manifest
    }

    return [pscustomobject]@{
        Candidates = $candidates.Count
        Matched    = $matches.Count
        Saved      = $savedCount
        Skipped    = $skippedCount
    }
}

Export-ModuleMember -Function @(
    'Get-PhotoKind',
    'Resolve-PhotoRecipeMatches',
    'Save-OptimizedPhoto',
    'Read-PhotoManifest',
    'Save-PhotoManifestAtomic',
    'Invoke-BookPhotoExtraction'
)
