Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

Import-Module "$PSScriptRoot/TestHarness.psm1" -Force
Import-Module "$PSScriptRoot/../modules/RecipeStore.psm1" -Force
Import-Module "$PSScriptRoot/../modules/EpubReader.psm1" -Force
Import-Module "$PSScriptRoot/../modules/OllamaExtractor.psm1" -Force
Import-Module "$PSScriptRoot/../modules/PhotoExtractor.psm1" -Force
Import-Module "$PSScriptRoot/../modules/GoogleDriveSync.psm1" -Force
Import-Module "$PSScriptRoot/../modules/DashboardServer.psm1" -Force

. "$PSScriptRoot/../Invoke-ThermoKetoPipeline.ps1"

function New-TestEpub {
    param([string]$TargetPath, [switch]$AsDirectory)
    $work = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-flow-epub-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path (Join-Path $work 'META-INF') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $work 'OEBPS') -Force | Out-Null

    [System.IO.File]::WriteAllText((Join-Path $work 'META-INF/container.xml'), '<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
    [System.IO.File]::WriteAllText((Join-Path $work 'OEBPS/content.opf'), '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="2.0"><manifest><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/><item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>')
    [System.IO.File]::WriteAllText((Join-Path $work 'OEBPS/c1.xhtml'), '<html><body><h1>Velouté de brocoli céto</h1><p>Ingrédients : 500 g brocoli, 400 ml eau, 30 g beurre, sel, poivre.</p><p>Préparation : mettre dans le bol Thermomix, cuire 15 min à 100°C vitesse 1 puis mixer 30 sec vitesse 8.</p></body></html>')
    [System.IO.File]::WriteAllText((Join-Path $work 'OEBPS/c2.xhtml'), '<html><body><h1>Saumon vapeur Varoma</h1><p>Ingrédients : 4 pavés de saumon, 500 ml eau, 1 citron, 20 g beurre.</p><p>Préparation : placer dans le Varoma, cuire 18 min température Varoma vitesse 1.</p></body></html>')

    $parent = Split-Path -Path $TargetPath -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }

    if ($AsDirectory) {
        Copy-Item -LiteralPath $work -Destination $TargetPath -Recurse -Force
    } else {
        [System.IO.Compression.ZipFile]::CreateFromDirectory($work, $TargetPath)
    }
    Remove-Item -LiteralPath $work -Recurse -Force
}

Describe 'PipelineFlow' {
    It 'resumes after mid-book Ollama failure without duplicating recipes, then archives and updates status' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-flow1-" + [guid]::NewGuid())
        $importDir = Join-Path $tmp 'import'
        $archiveDir = Join-Path $tmp 'archive'
        $recipesPath = Join-Path $tmp 'thermoketo_recipes.json'
        $photosDir = Join-Path $tmp 'photos'
        $cpPath = Join-Path $tmp 'pipeline_checkpoint.json'
        $statusPath = Join-Path $tmp 'pipeline_status.json'
        New-Item -ItemType Directory -Path (Join-Path $importDir 'keto'), $archiveDir, $photosDir -Force | Out-Null

        try {
            $bookPath = Join-Path $importDir 'keto/Livre.epub'
            New-TestEpub -TargetPath $bookPath

            $script:calledUnits = [System.Collections.Generic.List[string]]::new()
            $script:failSecond = $true
            $script:driveCalled = 0
            $script:photosCalled = 0

            $ctx = @{
                ImportDir       = $importDir
                ArchiveDir      = $archiveDir
                RecipesPath     = $recipesPath
                PhotosDir       = $photosDir
                CheckpointPath  = $cpPath
                StatusPath      = $statusPath
                PdfHelperPath   = ''
                Model           = 'qwen2.5:7b'
                OllamaUrl       = 'http://127.0.0.1:11434'
                TimeoutSec      = 30
                WatchMode       = $false
                NoDrive         = $false
                NoPhotos        = $false
                ForceReprocess  = $false
                DryRun          = $false
                StabilityWaitMs = 50
                Status          = New-PipelineStatusState -WatchMode $false -OllamaModel 'qwen2.5:7b'
                Checkpoint      = Read-PipelineCheckpoint -CheckpointPath $cpPath
                ExtractInvoker  = {
                    param($Text, $SourceName, $NotebookTag, $Model)
                    if ($Text -match 'Velouté') {
                        $script:calledUnits.Add('unit0')
                        return ,[object[]]@((ConvertTo-NormalizedRecipe -RawRecipe @{
                            title = 'Velouté de brocoli céto'; isKeto = $true; servings = 4; prepTimeMin = 5; cookTimeMin = 15
                            ingredients = @(@{ name = 'Brocoli'; qty = 500; unit = 'g' })
                            steps = @(@{ instruction = 'Cuire et mixer'; timeSec = 900; temp = '100°C'; speed = '1'; reverse = $false })
                        } -Source $SourceName -NotebookTag $NotebookTag))
                    }
                    $script:calledUnits.Add('unit1')
                    if ($script:failSecond) {
                        throw [System.Net.Http.HttpRequestException]::new('Ollama connection interrupted')
                    }
                    return ,[object[]]@((ConvertTo-NormalizedRecipe -RawRecipe @{
                        title = 'Saumon vapeur Varoma'; isKeto = $true; isVaroma = $true; servings = 4; prepTimeMin = 5; cookTimeMin = 18
                        ingredients = @(@{ name = 'Saumon'; qty = 600; unit = 'g' })
                        steps = @(@{ instruction = 'Cuire au Varoma'; timeSec = 1080; temp = 'Varoma'; speed = '1'; reverse = $false })
                    } -Source $SourceName -NotebookTag $NotebookTag))
                }
                PhotosInvoker   = { param($BPath, $SName) $script:photosCalled++; return [pscustomobject]@{ Candidates = 1; Matched = 1; Saved = 1; Skipped = 0 } }
                DriveInvoker    = { $script:driveCalled++; return [pscustomobject]@{ RecipesCount = 2; RecipesUploaded = $true; PhotosTotal = 1; PhotosUploaded = 1; ManifestUploaded = $true; DryRun = $false } }
            }

            $q1 = Get-ImportQueue -ImportDir $importDir
            Assert-Equal $q1.Count 1
            Assert-Equal $q1[0].NotebookTag 'Notebook Keto'

            # Pass 1: fails on unit 1 -> stays in import/, checkpoint at lastUnitIndex=0, 1 recipe saved
            $r1 = Invoke-PipelineSingleFile -Item $q1[0] -Context $ctx
            Assert-Equal $r1.Outcome 'ollama_error'
            Assert-True (Test-Path -LiteralPath $bookPath) 'File must stay in import/ on Ollama error'
            $cpAfter1 = Read-PipelineCheckpoint -CheckpointPath $cpPath
            Assert-Equal $cpAfter1.files['keto/Livre.epub'].stage 'extracting'
            Assert-Equal $cpAfter1.files['keto/Livre.epub'].lastUnitIndex 0
            Assert-Equal (Read-RecipeDatabase -RecipesPath $recipesPath).Count 1

            # Pass 2: resume from unit 1 without re-calling Ollama on unit 0
            $script:failSecond = $false
            $script:calledUnits.Clear()
            $ctx.Checkpoint = $cpAfter1
            $r2 = Invoke-PipelineSingleFile -Item $q1[0] -Context $ctx
            Assert-Equal $r2.Outcome 'archived'
            Assert-Equal $script:calledUnits.Count 1
            Assert-Equal $script:calledUnits[0] 'unit1'
            Assert-Equal (Read-RecipeDatabase -RecipesPath $recipesPath).Count 2
            Assert-Equal $script:photosCalled 1
            Assert-Equal $script:driveCalled 1
            Assert-False (Test-Path -LiteralPath $bookPath) 'Archived file must leave import/'
            Assert-True (Test-Path -LiteralPath (Join-Path $archiveDir 'keto/Livre.epub')) 'File must exist in archive/keto/'

            $statusJson = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($statusPath, [System.Text.Encoding]::UTF8)) -AsHashtable -Depth 10
            Assert-Equal @($statusJson.history).Count 1
            Assert-Equal $statusJson.history[0].recipesExtracted 2

            # Pass 3: Re-drop identical book -> skipped Ollama, archived with timestamp suffix (Review Focus #5)
            Copy-Item -LiteralPath (Join-Path $archiveDir 'keto/Livre.epub') -Destination $bookPath
            $script:calledUnits.Clear()
            $ctx.Checkpoint = Read-PipelineCheckpoint -CheckpointPath $cpPath
            $r3 = Invoke-PipelineSingleFile -Item (Get-ImportQueue -ImportDir $importDir)[0] -Context $ctx
            Assert-Equal $r3.Outcome 'already_processed'
            Assert-Equal $script:calledUnits.Count 0
            Assert-Equal @(Get-ChildItem -Path (Join-Path $archiveDir 'keto') -Filter 'Livre*.epub').Count 2

            # Pass 4: Re-drop with -ForceReprocess -> calls Ollama again
            Copy-Item -LiteralPath (Join-Path $archiveDir 'keto/Livre.epub') -Destination $bookPath
            $ctx.ForceReprocess = $true
            $ctx.Checkpoint = Read-PipelineCheckpoint -CheckpointPath $cpPath
            $r4 = Invoke-PipelineSingleFile -Item (Get-ImportQueue -ImportDir $importDir)[0] -Context $ctx
            Assert-Equal $r4.Outcome 'archived'
            Assert-Equal $script:calledUnits.Count 2
        } finally {
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'moves corrupt file to archive/errors with .error.txt, archives anyway when Drive fails, and supports unpacked .epub folders (Review Focus #2 & #4)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-flow2-" + [guid]::NewGuid())
        $importDir = Join-Path $tmp 'import'
        $archiveDir = Join-Path $tmp 'archive'
        $recipesPath = Join-Path $tmp 'thermoketo_recipes.json'
        $photosDir = Join-Path $tmp 'photos'
        $cpPath = Join-Path $tmp 'pipeline_checkpoint.json'
        $statusPath = Join-Path $tmp 'pipeline_status.json'
        New-Item -ItemType Directory -Path (Join-Path $importDir 'tmx'), (Join-Path $importDir 'keto'), $archiveDir, $photosDir -Force | Out-Null

        try {
            $corruptPath = Join-Path $importDir 'tmx/broken.epub'
            [System.IO.File]::WriteAllText($corruptPath, 'totally invalid zip')
            $unpackedDir = Join-Path $importDir 'keto/Unpacked.epub'
            New-TestEpub -TargetPath $unpackedDir -AsDirectory

            $ctx = @{
                ImportDir       = $importDir
                ArchiveDir      = $archiveDir
                RecipesPath     = $recipesPath
                PhotosDir       = $photosDir
                CheckpointPath  = $cpPath
                StatusPath      = $statusPath
                PdfHelperPath   = ''
                Model           = 'qwen2.5:7b'
                OllamaUrl       = 'http://127.0.0.1:11434'
                TimeoutSec      = 30
                WatchMode       = $true
                NoDrive         = $false
                NoPhotos        = $true
                ForceReprocess  = $false
                DryRun          = $false
                StabilityWaitMs = 50
                Status          = New-PipelineStatusState -WatchMode $true -OllamaModel 'qwen2.5:7b'
                Checkpoint      = Read-PipelineCheckpoint -CheckpointPath $cpPath
                ExtractInvoker  = {
                    param($Text, $SourceName, $NotebookTag, $Model)
                    return ,[object[]]@((ConvertTo-NormalizedRecipe -RawRecipe @{
                        title = 'Recette Décompressée ' + ($Text.Substring(0, 12)); isKeto = $true; servings = 2; prepTimeMin = 5; cookTimeMin = 10
                        ingredients = @(@{ name = 'Beurre'; qty = 20; unit = 'g' })
                        steps = @(@{ instruction = 'Fondre'; timeSec = 60; temp = '70°C'; speed = '1'; reverse = $false })
                    } -Source $SourceName -NotebookTag $NotebookTag))
                }
                PhotosInvoker   = $null
                DriveInvoker    = { throw 'Token Google Drive absent. Lancez avec -AuthDrive.' }
            }

            $queue = Get-ImportQueue -ImportDir $importDir
            Assert-Equal $queue.Count 2

            foreach ($item in $queue) {
                [void](Invoke-PipelineSingleFile -Item $item -Context $ctx)
            }

            # Corrupt file moved to archive/errors/ with .error.txt
            Assert-True (Test-Path -LiteralPath (Join-Path $archiveDir 'errors/broken.epub'))
            Assert-True (Test-Path -LiteralPath (Join-Path $archiveDir 'errors/broken.epub.error.txt'))

            # Unpacked .epub directory processed and archived intact even though Drive failed!
            Assert-True (Test-Path -LiteralPath (Join-Path $archiveDir 'keto/Unpacked.epub') -PathType Container)
            $cpEnd = Read-PipelineCheckpoint -CheckpointPath $cpPath
            Assert-True $cpEnd.drivePendingSync 'drivePendingSync must be persisted when Drive fails'

            # Pending Drive sync retries via Invoke-PendingDriveSyncIfDue even when import/ is non-empty (Important #7)
            $script:retryDriveHits = 0
            $ctx.Checkpoint = $cpEnd
            $ctx.DriveInvoker = { $script:retryDriveHits++; return [pscustomobject]@{ RecipesCount = 2; RecipesUploaded = $true; PhotosTotal = 0; PhotosUploaded = 0; ManifestUploaded = $true; DryRun = $false } }
            $retried = Invoke-PendingDriveSyncIfDue -Context $ctx -NextRetryUtc ([DateTime]::UtcNow.AddSeconds(-1))
            Assert-True $retried.Attempted 'Expected pending Drive sync to be attempted'
            Assert-Equal $script:retryDriveHits 1
            Assert-False (Read-PipelineCheckpoint -CheckpointPath $cpPath).drivePendingSync 'drivePendingSync should clear on success'
        } finally {
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'resumes migrated legacy <size>:<mtime> checkpoint and pairs PDF pages across 8-page batch boundary (Critical #2 & Important #10)' {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-flow3-" + [guid]::NewGuid())
        $importDir = Join-Path $tmp 'import'
        $archiveDir = Join-Path $tmp 'archive'
        $recipesPath = Join-Path $tmp 'thermoketo_recipes.json'
        $photosDir = Join-Path $tmp 'photos'
        $cpPath = Join-Path $tmp 'pipeline_checkpoint.json'
        $statusPath = Join-Path $tmp 'pipeline_status.json'
        New-Item -ItemType Directory -Path (Join-Path $importDir 'tmx'), $archiveDir, $photosDir -Force | Out-Null

        try {
            $bookPath = Join-Path $importDir 'tmx/LegacyBook.epub'
            New-TestEpub -TargetPath $bookPath
            $fi = Get-Item -LiteralPath $bookPath
            $mtimeUnix = [int64][DateTimeOffset]::new($fi.LastWriteTimeUtc).ToUnixTimeSeconds()
            $legacyFp = "$($fi.Length):$mtimeUnix"

            # Simulate migrated legacy checkpoint at lastUnitIndex=0 (so unit 0 must be skipped!)
            $legacyPath = Join-Path $tmp 'extraction_checkpoint.json'
            @{
                'tmx/LegacyBook.epub' = @{ status = 'in_progress'; fingerprint = $legacyFp; total_units = 2; last_unit_index = 0; ocr_pages = @(); recipes_extracted = 1 }
            } | ConvertTo-Json -Depth 5 | Set-Content -Path $legacyPath -Encoding UTF8
            $migratedCp = Import-LegacyCheckpoint -LegacyPath $legacyPath -TargetCheckpointPath $cpPath

            $script:legacyExtractedTexts = [System.Collections.Generic.List[string]]::new()
            $ctx = @{
                ImportDir       = $importDir
                ArchiveDir      = $archiveDir
                RecipesPath     = $recipesPath
                PhotosDir       = $photosDir
                CheckpointPath  = $cpPath
                StatusPath      = $statusPath
                PdfHelperPath   = ''
                Model           = 'qwen2.5:7b'
                OllamaUrl       = 'http://127.0.0.1:11434'
                TimeoutSec      = 30
                WatchMode       = $false
                NoDrive         = $true
                NoPhotos        = $true
                ForceReprocess  = $false
                DryRun          = $false
                StabilityWaitMs = 50
                Status          = New-PipelineStatusState -WatchMode $false -OllamaModel 'qwen2.5:7b'
                Checkpoint      = $migratedCp
                ExtractInvoker  = {
                    param($Text, $SourceName, $NotebookTag, $Model)
                    $script:legacyExtractedTexts.Add($Text)
                    return ,[object[]]@((ConvertTo-NormalizedRecipe -RawRecipe @{
                        title = 'Saumon vapeur reprise'; isKeto = $true; servings = 4; prepTimeMin = 5; cookTimeMin = 18
                        ingredients = @(@{ name = 'Saumon'; qty = 600; unit = 'g' })
                        steps = @(@{ instruction = 'Cuire'; timeSec = 1080; temp = 'Varoma'; speed = '1'; reverse = $false })
                    } -Source $SourceName -NotebookTag $NotebookTag))
                }
            }

            $q = Get-ImportQueue -ImportDir $importDir
            $res = Invoke-PipelineSingleFile -Item $q[0] -Context $ctx
            Assert-Equal $res.Outcome 'archived'
            Assert-Equal $script:legacyExtractedTexts.Count 1 'Legacy checkpoint should resume at unit 1, skipping unit 0'
            Assert-True ($script:legacyExtractedTexts[0] -match 'Saumon')

            # Verify PDF cross-batch pairing (pages 8 & 9 across an 8-page batch boundary)
            $fakePdf = Join-Path $importDir 'tmx/TenPages.pdf'
            [System.IO.File]::WriteAllText($fakePdf, '%PDF-1.4')
            $script:pairedTexts = [System.Collections.Generic.List[string]]::new()
            $ctxPdf = @{
                ImportDir       = $importDir
                ArchiveDir      = $archiveDir
                RecipesPath     = $recipesPath
                PhotosDir       = $photosDir
                CheckpointPath  = $cpPath
                StatusPath      = $statusPath
                PdfHelperPath   = ''
                Model           = 'qwen2.5:7b'
                OllamaUrl       = 'http://127.0.0.1:11434'
                TimeoutSec      = 30
                WatchMode       = $false
                NoDrive         = $true
                NoPhotos        = $true
                ForceReprocess  = $false
                DryRun          = $false
                StabilityWaitMs = 50
                Status          = New-PipelineStatusState -WatchMode $false -OllamaModel 'qwen2.5:7b'
                Checkpoint      = Read-PipelineCheckpoint -CheckpointPath $cpPath
                PdfInfoInvoker  = { param($p) return 9 }
                PdfBatchInvoker = {
                    param($p, $sIdx, $eIdx, $tot)
                    $out = [System.Collections.Generic.List[object]]::new()
                    for ($i = $sIdx; $i -le $eIdx; $i++) {
                        $txt = if ($i -eq 7) {
                            "Gratin céto courgettes`nIngrédients :`n500 g courgettes`n200 ml crème`n100 g fromage`nPréparation : couper les courgettes en rondelles et placer dans le bol."
                        } elseif ($i -eq 8) {
                            "Ajouter la crème et le fromage râpé, puis cuire 20 min à 100°C vitesse 1 et servir bien chaud."
                        } else {
                            "Page blanche $i"
                        }
                        $out.Add([pscustomobject]@{ Index = $i; Total = $tot; Label = "page $($i + 1)"; Text = $txt; UsedOcr = $false })
                    }
                    return ,[object[]]$out.ToArray()
                }
                ExtractInvoker  = {
                    param($Text, $SourceName, $NotebookTag, $Model)
                    $script:pairedTexts.Add($Text)
                    return ,[object[]]@()
                }
            }
            $pdfItem = (Get-ImportQueue -ImportDir $importDir)[0]
            $rPdf = Invoke-PipelineSingleFile -Item $pdfItem -Context $ctxPdf
            Assert-Equal $rPdf.Outcome 'archived'
            Assert-Equal $script:pairedTexts.Count 1 'Page 8 and page 9 across batch boundary must pair into 1 combined Ollama call'
            Assert-True ($script:pairedTexts[0] -match 'courgettes' -and $script:pairedTexts[0] -match 'fromage râpé')
        } finally {
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }
}
