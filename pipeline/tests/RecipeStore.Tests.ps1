Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module "$PSScriptRoot/TestHarness.psm1" -Force
Import-Module "$PSScriptRoot/../modules/RecipeStore.psm1" -Force

Describe 'RecipeStore' {
    It 'slugifies French accents and ligatures (oe/ae)' {
        Assert-Equal (ConvertTo-RecipeSlug "Bœuf bourguignon à l'ancienne — Été!") 'boeuf-bourguignon-a-l-ancienne-ete'
        Assert-Equal (ConvertTo-RecipeSlug 'Cæsar & Épinards') 'caesar-epinards'
    }

    It 'computes canonical title key ignoring articles and plurals' {
        $k1 = Get-CanonicalRecipeTitleKey 'Les Crèmes au Chocolat Facile'
        $k2 = Get-CanonicalRecipeTitleKey 'Crème de chocolat'
        Assert-Equal $k1 $k2
        Assert-Equal (Get-CanonicalRecipeTitleKey 'Coquilles St Jacques') (Get-CanonicalRecipeTitleKey 'Coquille Saint-Jacques')
    }

    It 'normalizes strict 16-key recipe and converts imperial units to French metric' {
        $raw = @{
            title       = 'Saumon vapeur citron'
            category    = 'Inconnue'
            isKeto      = 'oui'
            isVaroma    = $true
            servings    = '4 personnes'
            prepTimeMin = '10 min'
            cookTimeMin = 20
            difficulty  = 'intermédiaire'
            nutrition   = @{ calories = '420 kcal'; netCarbsG = '2,5'; fatG = 28; proteinG = 35 }
            ingredients = @(
                @{ name = 'Pavés de saumon'; qty = '1 lb'; unit = 'lb' },
                @{ name = 'Huile d''olive'; qty = '2'; unit = 'tbsp' }
            )
            steps       = @(
                @{ instruction = 'Cuire au Varoma'; timeSec = 1200; temp = 'Varoma'; speed = '1'; reverse = $false }
            )
        }
        $rec = ConvertTo-NormalizedRecipe -RawRecipe $raw -Source 'Mon Livre' -NotebookTag 'Notebook Keto'
        Assert-Equal (Test-RecipeSchema $rec).Count 0
        Assert-Equal $rec.category 'Poissons & Varoma'
        Assert-Equal $rec.illustration 'poisson'
        Assert-Equal $rec.difficulty 'Moyen'
        Assert-Equal $rec.ingredients[0].unit 'g'
        Assert-Equal $rec.ingredients[0].qty 455
        Assert-Equal $rec.ingredients[1].unit 'c. à soupe'
    }

    It 'preserves valid JSON array and nested objects even with 1 single recipe (Review Focus #1)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-store-" + [guid]::NewGuid())
        $dbPath = Join-Path $tmp 'recipes.json'
        try {
            $rec = ConvertTo-NormalizedRecipe -RawRecipe @{
                title = 'Velouté de brocoli'; isKeto = $true; servings = 2; prepTimeMin = 5; cookTimeMin = 15
                ingredients = @(@{ name = 'Brocoli'; qty = 300; unit = 'g' })
                steps = @(@{ instruction = 'Mixer'; timeSec = 30; temp = ''; speed = '8'; reverse = $false })
            } -Source 'TestBook' -NotebookTag 'Notebook Keto'

            $res1 = Add-RecipesAtomic -RecipesPath $dbPath -NewRecipes @($rec)
            Assert-Equal $res1.Added 1
            $rawJson = Get-Content -Path $dbPath -Raw
            Assert-True ($rawJson.TrimStart().StartsWith('[')) '1-element DB must remain a JSON array'
            Assert-False ($rawJson -match '^\s*\[\s*\[') 'Must NOT write double-nested [[ ... ]] JSON array (Critical #1)'
            Assert-False ($rawJson -match 'System\.Collections') 'Nested objects must not truncate at Depth 2'
            $noEnum = ConvertFrom-Json -InputObject $rawJson -AsHashtable -NoEnumerate
            Assert-Equal $noEnum.Count 1
            Assert-True ($noEnum[0] -is [System.Collections.IDictionary]) 'Element 0 must be a recipe object, not a nested array'
            Assert-Equal $noEnum[0]['id'] $rec['id']

            # Dedup by canonical title in same source
            $dup = ConvertTo-NormalizedRecipe -RawRecipe @{
                title = 'Le Velouté de Brocolis'; isKeto = $true; servings = 2; prepTimeMin = 5; cookTimeMin = 15
                ingredients = @(@{ name = 'Brocoli'; qty = 300; unit = 'g' })
                steps = @(@{ instruction = 'Mixer'; timeSec = 30; temp = ''; speed = '8'; reverse = $false })
            } -Source 'TestBook' -NotebookTag 'Notebook Keto'
            $res2 = Add-RecipesAtomic -RecipesPath $dbPath -NewRecipes @($dup)
            Assert-Equal $res2.Added 0
            Assert-Equal $res2.Skipped 1

            # 2nd distinct recipe also stays flat JSON array
            $rec2 = ConvertTo-NormalizedRecipe -RawRecipe @{
                title = 'Saumon vapeur'; isKeto = $true; servings = 2; prepTimeMin = 5; cookTimeMin = 15
                ingredients = @(@{ name = 'Saumon'; qty = 400; unit = 'g' })
                steps = @(@{ instruction = 'Cuire'; timeSec = 900; temp = 'Varoma'; speed = '1'; reverse = $false })
            } -Source 'TestBook' -NotebookTag 'Notebook Keto'
            $res3 = Add-RecipesAtomic -RecipesPath $dbPath -NewRecipes @($rec2)
            Assert-Equal $res3.Added 1
            $rawJson2 = Get-Content -Path $dbPath -Raw
            Assert-False ($rawJson2 -match '^\s*\[\s*\[') '2-element DB must NOT be double-nested'
            $noEnum2 = ConvertFrom-Json -InputObject $rawJson2 -AsHashtable -NoEnumerate
            Assert-Equal $noEnum2.Count 2
            Assert-True ($noEnum2[1] -is [System.Collections.IDictionary])
        } finally {
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
        }
    }

    It 'backs up corrupt checkpoint and migrates legacy extraction_checkpoint.json with wrapper key & legacyFingerprint (Critical #2 & Review Focus #3)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-cp-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        try {
            $cpPath = Join-Path $tmp 'pipeline_checkpoint.json'
            Set-Content -Path $cpPath -Value '{corrupt json' -Encoding UTF8
            $loaded = Read-PipelineCheckpoint -CheckpointPath $cpPath
            Assert-Equal $loaded.version 2
            Assert-Equal $loaded.files.Count 0
            Assert-True (@(Get-ChildItem $tmp -Filter 'pipeline_checkpoint.json.corrupt.*').Count -eq 1)

            $legacyPath = Join-Path $tmp 'extraction_checkpoint.json'
            @{
                'keto/Done.epub' = @{ status = 'completed'; fingerprint = '100:200'; total_units = 10; last_unit_index = 9; ocr_pages = @(); recipes_extracted = 12 }
                'tmx/InProg.pdf' = @{ status = 'in_progress'; fingerprint = '500:600'; total_units = 50; last_unit_index = 24; ocr_pages = @(1,2); recipes_extracted = 20 }
                'keto/Wrap.epub/Inner.epub' = @{ status = 'completed'; fingerprint = '777:888'; total_units = 5; last_unit_index = 4; ocr_pages = @(); recipes_extracted = 8 }
            } | ConvertTo-Json -Depth 5 | Set-Content -Path $legacyPath -Encoding UTF8

            $migrated = Import-LegacyCheckpoint -LegacyPath $legacyPath -TargetCheckpointPath $cpPath
            Assert-Equal $migrated.files['keto/Done.epub'].stage 'completed'
            Assert-Equal $migrated.files['tmx/InProg.pdf'].stage 'extracting'
            Assert-Equal $migrated.files['tmx/InProg.pdf'].lastUnitIndex 24
            Assert-Equal $migrated.files['tmx/InProg.pdf'].recipesExtracted 20
            Assert-Equal $migrated.files['tmx/InProg.pdf'].legacyFingerprint '500:600'
            Assert-True ($migrated.files.Contains('keto/Wrap.epub')) 'Nested wrapper .epub/Inner.epub key should normalize to keto/Wrap.epub'
            Assert-Equal $migrated.files['keto/Wrap.epub'].legacyFingerprint '777:888'
        } finally {
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
        }
    }

    It 'computes content-sensitive directory fingerprint for unpacked .epub folders (Important #4)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-fp-" + [guid]::NewGuid())
        $d1 = Join-Path $tmp 'A.epub'
        $d2 = Join-Path $tmp 'B.epub'
        New-Item -ItemType Directory -Path $d1, $d2 -Force | Out-Null
        try {
            # Same file count (1) and exact same byte length (10 bytes), different content
            [System.IO.File]::WriteAllText((Join-Path $d1 'ch1.xhtml'), '0123456789')
            [System.IO.File]::WriteAllText((Join-Path $d2 'ch1.xhtml'), '9876543210')
            $fp1 = Get-FileFingerprint -Path $d1
            $fp2 = Get-FileFingerprint -Path $d2
            Assert-True ($fp1 -ne $fp2) "Directory fingerprints must differ when contents differ ($fp1 vs $fp2)"
        } finally {
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
        }
    }
}
