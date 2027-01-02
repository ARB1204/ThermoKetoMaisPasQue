Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module "$PSScriptRoot/TestHarness.psm1" -Force
Import-Module "$PSScriptRoot/../modules/RecipeStore.psm1" -Force
Import-Module "$PSScriptRoot/../modules/EpubReader.psm1" -Force
Import-Module "$PSScriptRoot/../modules/PhotoExtractor.psm1" -Force

function New-ValidPngBytes {
    param([int]$Width = 700, [int]$Height = 400)
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-img-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    try {
        # Build a valid 24-bit BMP (54-byte header + pixel data) and convert to PNG via macOS sips
        $bmpPath = Join-Path $tmp 'src.bmp'
        $pngPath = Join-Path $tmp 'src.png'
        $rowStride = [int]([math]::Ceiling(($Width * 3) / 4.0) * 4)
        $pixelBytes = $rowStride * $Height
        $fileSize = 54 + $pixelBytes
        $buf = [byte[]]::new($fileSize)
        $buf[0] = 0x42; $buf[1] = 0x4D # 'BM'
        [BitConverter]::GetBytes([int]$fileSize).CopyTo($buf, 2)
        [BitConverter]::GetBytes([int]54).CopyTo($buf, 10)
        [BitConverter]::GetBytes([int]40).CopyTo($buf, 14)
        [BitConverter]::GetBytes([int]$Width).CopyTo($buf, 18)
        [BitConverter]::GetBytes([int]$Height).CopyTo($buf, 22)
        [BitConverter]::GetBytes([uint16]1).CopyTo($buf, 26)
        [BitConverter]::GetBytes([uint16]24).CopyTo($buf, 28)
        [BitConverter]::GetBytes([int]$pixelBytes).CopyTo($buf, 34)
        # Fill with warm terracotta tone
        for ($y = 0; $y -lt $Height; $y++) {
            $base = 54 + ($y * $rowStride)
            for ($x = 0; $x -lt $Width; $x++) {
                $p = $base + ($x * 3)
                $buf[$p] = 70; $buf[$p + 1] = 110; $buf[$p + 2] = 180
            }
        }
        [System.IO.File]::WriteAllBytes($bmpPath, $buf)
        & /usr/bin/sips -s format png $bmpPath --out $pngPath 2>$null | Out-Null
        return ,[System.IO.File]::ReadAllBytes($pngPath)
    } finally {
        if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'PhotoExtractor' {
    It 'classifies full vs thumb photo dimensions accurately' {
        Assert-Equal (Get-PhotoKind -Width 640 -Height 480) 'full'
        Assert-Equal (Get-PhotoKind -Width 320 -Height 220) 'full'
        Assert-Equal (Get-PhotoKind -Width 240 -Height 180) 'thumb'
        Assert-Equal (Get-PhotoKind -Width 400 -Height 180) 'thumb'
    }

    It 'matches bilingual EN candidate to FR recipe 1-to-1 and rejects false positives' {
        $cands = @(
            [pscustomobject]@{ SourceName = 'Keto'; MemberName = 'img1.jpg'; ImageBytes = [byte[]]@(1,2); Width = 640; Height = 480; NearbyTitle = 'Creamy Garlic Salmon'; NearbyText = 'salmon garlic butter cream lemon' },
            [pscustomobject]@{ SourceName = 'Keto'; MemberName = 'img2.jpg'; ImageBytes = [byte[]]@(3,4); Width = 640; Height = 480; NearbyTitle = 'Avocado Spinach Salad'; NearbyText = 'avocado spinach olive oil' }
        )
        $recipes = @(
            @{ id = 'saumon-cremeux-ail'; title = "Saumon crémeux à l'ail"; ingredients = @(@{ name = 'Saumon' }, @{ name = 'Ail' }, @{ name = 'Crème' }) },
            @{ id = 'gateau-chocolat'; title = 'Gâteau au chocolat noir'; ingredients = @(@{ name = 'Chocolat' }, @{ name = 'Oeufs' }) },
            @{ id = 'saumon-vapeur'; title = 'Saumon vapeur simple'; ingredients = @(@{ name = 'Saumon' }, @{ name = 'Eau' }) }
        )

        $matches = Resolve-PhotoRecipeMatches -Candidates $cands -Recipes $recipes -MinScore 0.48
        Assert-True ($matches.ContainsKey('saumon-cremeux-ail')) 'Expected bilingual match for salmon recipe'
        Assert-Equal $matches['saumon-cremeux-ail'].MemberName 'img1.jpg'
        Assert-False ($matches.ContainsKey('gateau-chocolat')) 'Unrelated chocolate cake must not match'
        Assert-False ($matches.ContainsKey('saumon-vapeur')) '1-to-1 constraint: img1 already assigned'
    }

    It 'optimizes PNG to resized WebP via cwebp, round-trips manifest, and never modifies recipes DB' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-photo-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        try {
            $photosDir = Join-Path $tmp 'photos'
            $recipesPath = Join-Path $tmp 'thermoketo_recipes.json'
            $rec = ConvertTo-NormalizedRecipe -RawRecipe @{
                title = 'Saumon crémeux ail'; isKeto = $true; servings = 4; prepTimeMin = 5; cookTimeMin = 15
                ingredients = @(@{ name = 'Saumon'; qty = 500; unit = 'g' })
                steps = @(@{ instruction = 'Cuire'; timeSec = 900; temp = 'Varoma'; speed = '1'; reverse = $false })
            } -Source 'TestBook' -NotebookTag 'Notebook Keto'
            [void](Add-RecipesAtomic -RecipesPath $recipesPath -NewRecipes @($rec))
            $hashBefore = (Get-FileHash -Path $recipesPath -Algorithm SHA256).Hash

            $pngBytes = New-ValidPngBytes -Width 700 -Height 400
            $saved = Save-OptimizedPhoto -ImageBytes $pngBytes -PhotosDir $photosDir -RecipeId 'saumon-cremeux-ail' -MaxWidth 640 -Quality 80
            Assert-Equal $saved.File 'saumon-cremeux-ail.webp'
            Assert-Equal $saved.Width 640
            Assert-Equal $saved.Kind 'full'
            Assert-True (Test-Path -LiteralPath (Join-Path $photosDir $saved.File))

            $manifest = [ordered]@{
                'saumon-cremeux-ail' = [ordered]@{ file = $saved.File; kind = $saved.Kind; w = $saved.Width; h = $saved.Height }
            }
            Save-PhotoManifestAtomic -PhotosDir $photosDir -Manifest $manifest
            $loaded = Read-PhotoManifest -PhotosDir $photosDir
            Assert-Equal $loaded['saumon-cremeux-ail'].file 'saumon-cremeux-ail.webp'
            Assert-Equal $loaded['saumon-cremeux-ail'].kind 'full'
            Assert-Equal $loaded['saumon-cremeux-ail'].w 640

            $hashAfter = (Get-FileHash -Path $recipesPath -Algorithm SHA256).Hash
            Assert-Equal $hashAfter $hashBefore 'Photo extraction must never alter thermoketo_recipes.json'
        } finally {
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'backs up corrupt photos/manifest.json and throws instead of silently wiping it (Important #3)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-phcorrupt-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        try {
            $manPath = Join-Path $tmp 'manifest.json'
            [System.IO.File]::WriteAllText($manPath, '{corrupt manifest')
            Assert-Throws { Read-PhotoManifest -PhotosDir $tmp } 'corrompu|corrupt'
            Assert-True (@(Get-ChildItem -Path $tmp -Filter 'manifest.json.corrupt.*').Count -eq 1)
        } finally {
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'throws on non-zero pdf_helper exit instead of silently reporting 0 photos (Important #6)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-phfail-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        try {
            $recipesPath = Join-Path $tmp 'recipes.json'
            $rec = ConvertTo-NormalizedRecipe -RawRecipe @{
                title = 'Soupe test'; isKeto = $true; servings = 2; prepTimeMin = 5; cookTimeMin = 15
                ingredients = @(@{ name = 'Eau'; qty = 200; unit = 'ml' })
                steps = @(@{ instruction = 'Cuire'; timeSec = 60; temp = '100°C'; speed = '1'; reverse = $false })
            } -Source 'FailBook' -NotebookTag 'Notebook TMX'
            [void](Add-RecipesAtomic -RecipesPath $recipesPath -NewRecipes @($rec))

            $fakePdf = Join-Path $tmp 'FailBook.pdf'
            [System.IO.File]::WriteAllText($fakePdf, '%PDF-1.4')
            $failHelper = Join-Path $tmp 'fake_pdf_helper.sh'
            [System.IO.File]::WriteAllText($failHelper, "#!/bin/sh`necho 'boom' >&2`nexit 2`n")
            & /bin/chmod +x $failHelper

            Assert-Throws {
                Invoke-BookPhotoExtraction -BookPath $fakePdf -SourceName 'FailBook' -RecipesPath $recipesPath -PhotosDir (Join-Path $tmp 'photos') -PdfHelperPath $failHelper
            } 'pdf_helper|boom'
        } finally {
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'handles empty and single-token titles without StrictMode Count errors and matches via NearbyText fallback' {
        $cands = @(
            [pscustomobject]@{
                SourceName = '1200 recettes pour thermomix'
                MemberName = 'p026_img01.jpg'
                ImageBytes = [byte[]]@(1, 2)
                Width = 116; Height = 116
                NearbyTitle = 'http://www.cuisine-du-bonheur.fr'
                NearbyText = "http://www.cuisine-du-bonheur.fr`n1.1 Tapenade`nIngrédients`n200 g d'olives noires`n8 filets d'anchois`n80 g de câpres`ncitron"
            },
            [pscustomobject]@{
                SourceName = '50 recettes de famille'
                MemberName = 'p008_full.jpg'
                ImageBytes = [byte[]]@(3, 4)
                Width = 1240; Height = 1673
                NearbyTitle = ''
                NearbyText = "entrées & soupes i`nTemps total : 30 mn`nMacédoine du jardin`nMayonnaise, petits pois, carottes, haricots verts"
            },
            [pscustomobject]@{
                SourceName = '1200 recettes pour thermomix'
                MemberName = 'p027_img01.jpg'
                ImageBytes = [byte[]]@(5, 6)
                Width = 116; Height = 97
                NearbyTitle = 'Guacamole'
                NearbyText = "1.2 Guacamole`n4 avocats`n1 citron vert`nTabasco"
            }
        )
        $recipes = @(
            @{ id = 'tapenade'; title = 'Tapenade'; ingredients = @(@{ name = 'Olives noires' }, @{ name = 'Anchois' }, @{ name = 'Câpres' }) },
            @{ id = 'macedoine-du-jardin'; title = 'Macédoine du jardin'; ingredients = @(@{ name = 'Carottes' }, @{ name = 'Petits pois' }, @{ name = 'Haricots verts' }) },
            @{ id = 'guacamole'; title = 'Guacamole'; ingredients = @(@{ name = 'Avocats' }, @{ name = 'Citron vert' }, @{ name = 'Tabasco' }) }
        )

        $matches = Resolve-PhotoRecipeMatches -Candidates $cands -Recipes $recipes -MinScore 0.48
        Assert-True ($matches.ContainsKey('tapenade')) 'Expected tapenade to match despite URL titleHint'
        Assert-Equal $matches['tapenade'].MemberName 'p026_img01.jpg'
        Assert-True ($matches.ContainsKey('macedoine-du-jardin')) 'Expected macedoine-du-jardin to match despite empty NearbyTitle'
        Assert-Equal $matches['macedoine-du-jardin'].MemberName 'p008_full.jpg'
        Assert-True ($matches.ContainsKey('guacamole')) 'Expected single-word title Guacamole to match without StrictMode Count error'
        Assert-Equal $matches['guacamole'].MemberName 'p027_img01.jpg'
    }

    It 'rejects false positives when NearbyTitle names a different dish even if NearbyText shares ingredients' {
        $cands = @(
            [pscustomobject]@{
                SourceName = 'Keto Cookbook for Dummies'
                MemberName = 'brownies.png'
                ImageBytes = [byte[]]@(1, 2)
                Width = 580; Height = 414
                NearbyTitle = 'Dark Chocolate Brownies ( Chapter 25 )'
                NearbyText = 'Dark Chocolate Brownies butter cream sauce buffalo chicken wings garlic'
            },
            [pscustomobject]@{
                SourceName = '50 Nuances de gras'
                MemberName = 'sangria.jpg'
                ImageBytes = [byte[]]@(3, 4)
                Width = 600; Height = 825
                NearbyTitle = 'Sangria'
                NearbyText = 'Sangria vin rouge citron cannelle cacao creme beurre'
            }
        )
        $recipes = @(
            @{ id = 'sauce-buffalo'; title = 'Sauce Buffalo'; ingredients = @(@{ name = 'Beurre' }, @{ name = 'Sauce' }, @{ name = 'Ail' }) },
            @{ id = 'mille-feuille-cacao'; title = 'Mille-feuille au cacao'; ingredients = @(@{ name = 'Cacao' }, @{ name = 'Crème' }, @{ name = 'Beurre' }) }
        )

        $matches = Resolve-PhotoRecipeMatches -Candidates $cands -Recipes $recipes -MinScore 0.48
        Assert-False ($matches.ContainsKey('sauce-buffalo')) 'Dark Chocolate Brownies photo must never match Sauce Buffalo'
        Assert-False ($matches.ContainsKey('mille-feuille-cacao')) 'Sangria photo must never match Mille-feuille au cacao'
    }

    It 'ignores CoreGraphics stderr noise from pdf_helper when stdout emits valid JSON' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-phstderr-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        try {
            $recipesPath = Join-Path $tmp 'recipes.json'
            $rec = ConvertTo-NormalizedRecipe -RawRecipe @{
                title = 'Bisque de crevettes'; isKeto = $true; servings = 4; prepTimeMin = 10; cookTimeMin = 20
                ingredients = @(@{ name = 'Crevettes'; qty = 400; unit = 'g' }, @{ name = 'Crème'; qty = 100; unit = 'ml' })
                steps = @(@{ instruction = 'Cuire'; timeSec = 600; temp = '100°C'; speed = '2'; reverse = $false })
            } -Source 'A table avec Thermomix' -NotebookTag 'Notebook TMX'
            [void](Add-RecipesAtomic -RecipesPath $recipesPath -NewRecipes @($rec))

            $fakePdf = Join-Path $tmp 'A table avec Thermomix.pdf'
            [System.IO.File]::WriteAllText($fakePdf, '%PDF-1.4')
            $samplePng = Join-Path $tmp 'src.png'
            [System.IO.File]::WriteAllBytes($samplePng, (New-ValidPngBytes -Width 400 -Height 300))

            $noisyHelper = Join-Path $tmp 'noisy_pdf_helper.sh'
            $scriptBody = @"
#!/bin/sh
echo 'CoreGraphics PDF has logged an error. Set environment variable "CG_PDF_VERBOSE" to learn more.' >&2
cp '$samplePng' "`$3/p014_full.png"
printf '{"mode":"scanned","candidates":[{"file":"p014_full.png","page":14,"w":400,"h":300,"titleHints":"Bisque de crevettes","nearbyText":"Bisque de crevettes 400 g crevettes creme","mode":"full_photo"}],"errors":{}}\n'
exit 0
"@
            [System.IO.File]::WriteAllText($noisyHelper, $scriptBody)
            & /bin/chmod +x $noisyHelper

            $res = Invoke-BookPhotoExtraction -BookPath $fakePdf -SourceName 'A table avec Thermomix' -RecipesPath $recipesPath -PhotosDir (Join-Path $tmp 'photos') -PdfHelperPath $noisyHelper
            Assert-Equal $res.Candidates 1
            Assert-Equal $res.Matched 1
            Assert-Equal $res.Saved 1
        } finally {
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'matches candidate title against recipe id slug when localized title differs' {
        $cands = @(
            [pscustomobject]@{
                SourceName = 'Aux gouts du monde'
                MemberName = 'p023_crop.jpg'
                ImageBytes = [byte[]]@(1, 2)
                Width = 1500; Height = 1700
                NearbyTitle = 'PENNE ALLA PUTTANESCA'
                NearbyText = 'PENNE ALLA PUTTANESCA tomates olives capres anchois ail'
            },
            [pscustomobject]@{
                SourceName = 'Arroces de Levante'
                MemberName = 'p013_full.jpg'
                ImageBytes = [byte[]]@(3, 4)
                Width = 1150; Height = 1600
                NearbyTitle = 'Arroz con bogavante'
                NearbyText = 'Arroz con bogavante 200 g de arroz gambas tomate pimenton'
            }
        )
        $recipes = @(
            @{ id = 'penne-alla-puttanesca'; title = "Penne à l'italienne"; ingredients = @(@{ name = 'Penne' }, @{ name = 'Olives' }, @{ name = 'Tomates' }) },
            @{ id = 'arroz-con-bogavante'; title = 'Riz aux coquillages'; ingredients = @(@{ name = 'Riz' }, @{ name = 'Crevettes' }, @{ name = 'Tomate' }) }
        )

        $matches = Resolve-PhotoRecipeMatches -Candidates $cands -Recipes $recipes -MinScore 0.48
        Assert-True ($matches.ContainsKey('penne-alla-puttanesca')) 'Expected penne-alla-puttanesca to match via recipe id slug'
        Assert-True ($matches.ContainsKey('arroz-con-bogavante')) 'Expected arroz-con-bogavante to match via recipe id slug'
    }
}
