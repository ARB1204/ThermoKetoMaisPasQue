# ThermoKeto — Local Ollama LLM extraction client, model selector, smart PDF pairing & lenient JSON parser.
# Copyright (c) 2026 Arnaud B. — Licensed under GNU GPL-3.0.

Set-StrictMode -Version Latest

if (-not (Get-Module -Name 'RecipeStore')) {
    Import-Module (Join-Path $PSScriptRoot 'RecipeStore.psm1') -Global
}

$script:DefaultOllamaUrl = 'http://127.0.0.1:11434'
$script:DefaultPreferredModel = 'qwen2.5:7b'

$script:RecipeSignalRegex = [regex]::new(
    '(ingr[eé]dients?|pr[eé]paration|cuisson|thermomix|varoma|vitesse|\b\d+\s*(?:g|kg|ml|cl|dl|l|min|sec|°c|oz|cup|cups|tbsp|tsp|lb)\b|ingredients|directions|instructions|servings|prep time|cook time|ingredientes|preparaci[oó]n|velocidad|temperatura)',
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
)
$script:IngredientsHeaderRegex = [regex]::new(
    '(?:^|\n)\s*(?:ingr[eé]dients?|ingredients|ingredientes)\b',
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
)
$script:IngredientLineRegex = [regex]::new(
    '^\s*(?:[-•*·]\s*)?(?:\d+(?:[.,/]\d+)?|\d+\s*/\s*\d+)\s*(?:g|kg|mg|ml|cl|dl|l|c\.?\s*[àa]\s*(?:soupe|caf[eé]|s|c)|cuill[eè]res?|pinc[eé]es?|tranches?|gousses?|œufs?|oeufs?|oz|cups?|tbsp|tsp|lbs?|bo[iî]tes?|sachets?|paquets?|brins?|feuilles?|morceaux?|de\b|d[''\u2019])',
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
)
$script:PrepHeaderRegex = [regex]::new(
    '(?:^|\n)\s*(?:pr[eé]paration|r[eé]alisation|instructions?|directions?|[eé]tapes?|preparaci[oó]n)\b',
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
)
$script:CookingStepCueRegex = [regex]::new(
    '\b(?:mettre|mettez|ajouter|ajoutez|rajouter|rajoutez|mixer|mixez|cuire|cuisson|enfourner|enfournez|verser|versez|programmer|programmez|vitesse|varoma|pr[eé]chauffer|pr[eé]chauffez|m[eé]langer|m[eé]langez|servir|servez|couper|coupez|[eé]mincer|fouetter|remettre|go[uû]ter|go[uû]tez|laisser|laissez|dorer|add|mix|cook|bake|stir|heat|serve|simmer|a[nñ]adir|programar|velocidad|temperatura|cocinar)\b',
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
)

function Select-OllamaModel {
    param(
        [string]$BaseUrl = $script:DefaultOllamaUrl,
        [string]$PreferredModel = '',
        [scriptblock]$HttpGet = $null
    )
    $url = "$($BaseUrl.TrimEnd('/'))/api/tags"
    $payload = $null
    try {
        if ($null -ne $HttpGet) {
            $payload = & $HttpGet $url
        } else {
            $payload = Invoke-RestMethod -Uri $url -Method Get -TimeoutSec 10
        }
    } catch {
        throw [System.Net.Http.HttpRequestException]::new(
            "Impossible de joindre Ollama sur $BaseUrl ($($_.Exception.Message)). Lancez 'ollama serve'."
        )
    }

    $rawModels = if ($payload -is [System.Collections.IDictionary]) { $payload['models'] } else { $payload.models }
    $models = [System.Collections.Generic.List[string]]::new()
    foreach ($m in @($rawModels)) {
        if ($null -eq $m) { continue }
        $name = if ($m -is [System.Collections.IDictionary]) { [string]$m['name'] } else { [string]$m.name }
        if (-not [string]::IsNullOrWhiteSpace($name)) { $models.Add($name.Trim()) }
    }
    if ($models.Count -eq 0) {
        throw "Aucun modèle Ollama installé sur $BaseUrl. Installez-en un avec : ollama pull qwen2.5:7b"
    }

    if (-not [string]::IsNullOrWhiteSpace($PreferredModel)) {
        if ($models -contains $PreferredModel) { return $PreferredModel }
        foreach ($m in $models) {
            if ($m.StartsWith($PreferredModel, [System.StringComparison]::OrdinalIgnoreCase)) { return $m }
        }
        return $PreferredModel
    }

    $general = @($models | Where-Object { $_.ToLowerInvariant() -notmatch 'embed|coder' })
    $pool = @(if ($general.Count -gt 0) { $general } else { @($models | Where-Object { $_.ToLowerInvariant() -notmatch 'embed' }) })
    if ($pool.Count -eq 0) { $pool = @($models) }

    foreach ($target in @($script:DefaultPreferredModel, 'qwen2.5:14b', 'qwen2.5:', 'qwen3', 'llama3.1', 'llama3', 'mistral', 'gemma')) {
        foreach ($m in $pool) {
            if ($m -eq $target -or $m.StartsWith($target, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $m
            }
        }
    }
    return $pool[0]
}

function Test-LikelyRecipeText {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    $stripped = $Text.Trim()
    if ($stripped.Length -lt 120) { return $false }
    $lines = @($stripped -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($lines.Count -eq 0) { return $false }

    $dotted = 0
    foreach ($ln in $lines) {
        if ($ln -match '\.{3,}\s*\d+\s*$') { $dotted++ }
    }
    if ($lines.Count -ge 3 -and ([double]$dotted / $lines.Count) -ge 0.4) { return $false }

    $headSlug = ConvertTo-RecipeSlug (($lines | Select-Object -First 3) -join ' ')
    foreach ($kw in @('table-des-matieres', 'sommaire', 'index-des-recettes')) {
        if ($headSlug.Contains($kw) -and $stripped.Length -lt 1200) { return $false }
    }

    return ($script:RecipeSignalRegex.Matches($stripped).Count -ge 2)
}

function Test-HasIngredientsBlock {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    if ($script:IngredientsHeaderRegex.IsMatch($Text)) { return $true }
    $lines = @($Text -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $ingCount = 0
    foreach ($ln in $lines) {
        if ($ln.Length -le 95 -and $script:IngredientLineRegex.IsMatch($ln)) { $ingCount++ }
    }
    return ($ingCount -ge 3)
}

function Test-HasPreparationBlock {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    $cues = $script:CookingStepCueRegex.Matches($Text).Count
    if ($script:PrepHeaderRegex.IsMatch($Text) -and $cues -ge 1) { return $true }
    return ($cues -ge 2)
}

function Test-ShouldPairPdfPages {
    param(
        [AllowNull()][string]$CurrentText,
        [AllowNull()][string]$NextText,
        [int]$MaxCombinedChars = 3200
    )
    $cur = if ($null -eq $CurrentText) { '' } else { $CurrentText.Trim() }
    $nxt = if ($null -eq $NextText) { '' } else { $NextText.Trim() }
    if ($cur.Length -lt 30 -or $nxt.Length -lt 25) { return $false }
    if (($cur.Length + $nxt.Length) -gt $MaxCombinedChars) { return $false }
    if (-not ((Test-LikelyRecipeText $cur) -or (Test-HasIngredientsBlock $cur))) { return $false }
    if (Test-HasIngredientsBlock $nxt) { return $false }
    return (Test-HasPreparationBlock $nxt)
}

function Build-ExtractionPrompt {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$SourceName,
        [Parameter(Mandatory)][string]$NotebookTag
    )
    $cats = $ValidCategories -join ' | '
    $illus = $ValidIllustrations -join ' | '
    $excerpt = if ($Text.Length -gt 4800) { $Text.Substring(0, 4800) } else { $Text }

    return @"
Tu es un assistant culinaire expert Thermomix et alimentation cétogène.
Analyse l'extrait de livre ci-dessous et extrais TOUTES les recettes complètes qu'il contient.
Règles strictes :
1. Réponds UNIQUEMENT en JSON valide de la forme : {"recipes": [...]}.
2. Si l'extrait ne contient aucune recette complète (ex: introduction, sommaire, théorie, index), réponds {"recipes": []}.
3. Traduis et rédige 100 % en français idiomatique et naturel (titre, noms d'ingrédients, unités et étapes) même si le livre source est en anglais ou espagnol. INTERDIT de laisser des mots anglais (pas de cup, tbsp, tsp, oz, lb, spinach, zucchini, waffles, bites, baked eggs, chicken, garlic, etc.) ; convertis les unités US en métrique français (g, ml, c. à soupe, c. à café) et °F en °C.
4. Si la recette vient d'un livre Keto non-Thermomix, adapte les étapes au **Thermomix TM6** (bol 37°C à 120°C ou Varoma, sens inverse reverse=true à vitesse cuillère/1 pour les morceaux de viande ou légumes, fouet <= vitesse 4, mode Épi pour les pâtes), ajoute "Adapté TM6" dans tags, et laisse temp="", speed="", reverse=false pour les étapes au four, à la poêle ou au repos.
5. Chaque recette dans "recipes" DOIT respecter exactement ce schéma JSON :
{
  "id": "slug-en-minuscules-sans-accents",
  "title": "Titre en français",
  "category": "$cats",
  "tags": ["$NotebookTag"],
  "source": "$SourceName",
  "isKeto": true,
  "isVaroma": false,
  "illustration": "$illus",
  "servings": 4,
  "prepTimeMin": 10,
  "cookTimeMin": 20,
  "restTimeMin": 0,
  "difficulty": "Facile | Moyen | Difficile",
  "nutrition": {"calories": 0, "netCarbsG": 0, "fatG": 0, "proteinG": 0},
  "ingredients": [{"section": "Principal", "name": "Nom", "qty": 100, "unit": "g"}],
  "steps": [{"instruction": "Action détaillée", "timeSec": 60, "temp": "100°C", "speed": "2", "reverse": false}]
}
6. N'invente pas de recette absente du texte. Utilise des nombres (pas de chaînes) pour qty, servings, prepTimeMin, cookTimeMin, restTimeMin, timeSec et nutrition.
7. Mets isKeto=false si la recette contient du sucre, miel, farine de blé, pommes de terre, pâtes, riz, lentilles ou pain classique. Choisis une category et une illustration fidèles au plat réel (ex: soupe/velouté -> category="Soupes & Potages", illustration="soupe").

Livre source : $SourceName ($NotebookTag)
--- DÉBUT EXTRAIT ---
$excerpt
--- FIN EXTRAIT ---
"@
}

function Salvage-TruncatedRecipesJson {
    param([string]$Text)
    $m = [regex]::Match($Text, '"recipes"\s*:\s*\[')
    if (-not $m.Success) { return ,[object[]]@() }

    $pos = $m.Index + $m.Length
    $n = $Text.Length
    $salvaged = [System.Collections.Generic.List[object]]::new()

    while ($pos -lt $n) {
        while ($pos -lt $n -and $Text[$pos] -in @(' ', "`t", "`r", "`n", ',')) { $pos++ }
        if ($pos -ge $n -or $Text[$pos] -ne '{') { break }

        $start = $pos
        $depth = 0
        $inString = $false
        $escape = $false
        $foundEnd = -1

        for ($i = $start; $i -lt $n; $i++) {
            $ch = $Text[$i]
            if ($inString) {
                if ($escape) {
                    $escape = $false
                } elseif ($ch -eq '\') {
                    $escape = $true
                } elseif ($ch -eq '"') {
                    $inString = $false
                }
            } else {
                if ($ch -eq '"') {
                    $inString = $true
                } elseif ($ch -eq '{') {
                    $depth++
                } elseif ($ch -eq '}') {
                    $depth--
                    if ($depth -eq 0) { $foundEnd = $i; break }
                }
            }
        }

        if ($foundEnd -lt 0) { break }
        $slice = $Text.Substring($start, ($foundEnd - $start) + 1)
        try {
            $obj = ConvertFrom-Json -InputObject $slice -AsHashtable -Depth 20
            if ($obj -is [System.Collections.IDictionary]) {
                $salvaged.Add($obj)
            }
        } catch {
            break
        }
        $pos = $foundEnd + 1
    }

    return ,[object[]]$salvaged.ToArray()
}

function ConvertFrom-LenientOllamaJson {
    param([Parameter(Mandatory)][string]$RawText)
    $s = $RawText.Trim()
    if ($s.StartsWith('```')) {
        $s = [regex]::Replace($s, '^```(?:json)?\s*', '')
        $s = [regex]::Replace($s, '\s*```$', '').Trim()
    }

    try {
        return ConvertFrom-Json -InputObject $s -AsHashtable -Depth 20
    } catch {
        $firstErr = $_
    }

    $start = $s.IndexOf('{')
    $end = $s.LastIndexOf('}')
    if ($start -ge 0 -and $end -gt $start) {
        try {
            return ConvertFrom-Json -InputObject $s.Substring($start, ($end - $start) + 1) -AsHashtable -Depth 20
        } catch {
            # Fall through to truncation salvage
        }
    }

    $salvaged = Salvage-TruncatedRecipesJson -Text $s
    if ($salvaged.Count -gt 0) {
        return @{ recipes = $salvaged }
    }

    throw [System.FormatException]::new("JSON Ollama invalide : $($firstErr.Exception.Message)")
}

function Invoke-OllamaExtract {
    param(
        [Parameter(Mandatory)][string]$Text,
        [Parameter(Mandatory)][string]$SourceName,
        [Parameter(Mandatory)][string]$NotebookTag,
        [Parameter(Mandatory)][string]$Model,
        [string]$BaseUrl = $script:DefaultOllamaUrl,
        [int]$TimeoutSec = 240,
        [int]$Retries = 2,
        [scriptblock]$HttpPost = $null
    )
    $url = "$($BaseUrl.TrimEnd('/'))/api/generate"
    $payloadObj = [ordered]@{
        model   = $Model
        prompt  = Build-ExtractionPrompt -Text $Text -SourceName $SourceName -NotebookTag $NotebookTag
        stream  = $false
        format  = 'json'
        options = [ordered]@{
            temperature = 0.1
            num_ctx     = 4096
            num_predict = 2048
        }
    }
    $bodyJson = ConvertTo-Json -InputObject $payloadObj -Depth 6 -Compress

    $parsed = $null
    $lastErr = $null

    for ($attempt = 0; $attempt -le $Retries; $attempt++) {
        try {
            $outer = if ($null -ne $HttpPost) {
                & $HttpPost $url $bodyJson $TimeoutSec
            } else {
                Invoke-RestMethod -Uri $url -Method Post -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($bodyJson)) -TimeoutSec $TimeoutSec
            }
            $respText = if ($outer -is [System.Collections.IDictionary]) { [string]$outer['response'] } else { [string]$outer.response }
            $respText = $respText.Trim()
            if (-not $respText) { return ,[object[]]@() }
            $parsed = ConvertFrom-LenientOllamaJson -RawText $respText
            $lastErr = $null
            break
        } catch [System.FormatException] {
            $lastErr = $_.Exception
            if ($attempt -lt $Retries) {
                Start-Sleep -Milliseconds 300
            } else {
                throw [System.FormatException]::new("JSON Ollama invalide après $($Retries + 1) tentatives : $($lastErr.Message)")
            }
        } catch {
            $lastErr = $_.Exception
            if ($attempt -lt $Retries) {
                $delayMs = if ($null -ne $HttpPost) { 50 } else { [math]::Min(2000 * ($attempt + 1), 5000) }
                Start-Sleep -Milliseconds $delayMs
            } else {
                throw [System.Net.Http.HttpRequestException]::new("Échec appel Ollama après $($Retries + 1) tentatives : $($lastErr.Message)")
            }
        }
    }

    $rawList = [System.Collections.Generic.List[object]]::new()
    if ($parsed -is [System.Collections.IDictionary]) {
        if ($parsed.Contains('recipes') -and $null -ne $parsed['recipes']) {
            foreach ($item in @($parsed['recipes'])) { $rawList.Add($item) }
        } elseif ($parsed.Contains('title') -and $parsed.Contains('ingredients')) {
            $rawList.Add($parsed)
        }
    } elseif ($parsed -is [System.Collections.IEnumerable]) {
        foreach ($item in $parsed) { $rawList.Add($item) }
    }

    $valid = [System.Collections.Generic.List[object]]::new()
    foreach ($rawRec in $rawList) {
        $norm = ConvertTo-NormalizedRecipe -RawRecipe $rawRec -Source $SourceName -NotebookTag $NotebookTag
        if ($null -ne $norm) { $valid.Add($norm) }
    }
    return ,[object[]]$valid.ToArray()
}

Export-ModuleMember -Function @(
    'Select-OllamaModel',
    'Test-LikelyRecipeText',
    'Test-HasIngredientsBlock',
    'Test-ShouldPairPdfPages',
    'Build-ExtractionPrompt',
    'ConvertFrom-LenientOllamaJson',
    'Invoke-OllamaExtract'
)
