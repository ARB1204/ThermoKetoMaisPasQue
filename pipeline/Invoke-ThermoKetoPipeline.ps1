#!/usr/bin/env pwsh
# ThermoKeto — Unified PowerShell 7.6 extraction, photo matching, Google Drive sync & dashboard pipeline.
# Copyright (c) 2026 Arnaud B. — Licensed under GNU GPL-3.0.

[CmdletBinding()]
param(
    [switch]$Once,
    [switch]$Watch,
    [int]$Port = 8780,
    [switch]$NoDashboard,
    [switch]$NoDrive,
    [switch]$NoPhotos,
    [switch]$ForceReprocess,
    [switch]$AuthDrive,
    [switch]$DryRun,
    [string]$Model = '',
    [string]$OllamaUrl = 'http://127.0.0.1:11434',
    [int]$TimeoutSec = 360,
    [string]$ImportDir = '',
    [string]$ArchiveDir = '',
    [string]$RecipesPath = '',
    [string]$PhotosDir = '',
    [string]$CheckpointPath = '',
    [string]$StatusPath = '',
    [string]$PdfHelperPath = '',
    [string]$CredentialsPath = '',
    [string]$TokenPath = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:PipelineDir = $PSScriptRoot
$script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

foreach ($mod in @('RecipeStore', 'EpubReader', 'OllamaExtractor', 'PhotoExtractor', 'GoogleDriveSync', 'DashboardServer')) {
    if (-not (Get-Module -Name $mod)) {
        Import-Module (Join-Path $script:PipelineDir "modules/$mod.psm1") -Global
    }
}

function Initialize-PipelineDirectories {
    param([string]$ImportRoot, [string]$ArchiveRoot)
    foreach ($dir in @(
        $ImportRoot,
        (Join-Path $ImportRoot 'keto'),
        (Join-Path $ImportRoot 'tmx'),
        $ArchiveRoot,
        (Join-Path $ArchiveRoot 'keto'),
        (Join-Path $ArchiveRoot 'tmx'),
        (Join-Path $ArchiveRoot 'errors')
    )) {
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }
}

function Test-IgnoredImportName {
    param([string]$Name)
    if (-not $Name) { return $true }
    if ($Name.StartsWith('.')) { return $true }
    $low = $Name.ToLowerInvariant()
    if ($low -eq '.ds_store' -or $low.EndsWith('.tmp') -or $low.EndsWith('.part') -or $low.EndsWith('.crdownload') -or $low.EndsWith('.download')) {
        return $true
    }
    return $false
}

function Get-ImportQueue {
    param([Parameter(Mandatory)][string]$ImportDir)
    if (-not (Test-Path -LiteralPath $ImportDir)) { return ,[object[]]@() }
    $rootFull = (Resolve-Path -LiteralPath $ImportDir).Path.TrimEnd('/\')
    $items = [System.Collections.Generic.List[object]]::new()

    function Visit-ImportFolder {
        param([string]$DirPath)
        $children = @(Get-ChildItem -LiteralPath $DirPath -ErrorAction SilentlyContinue | Sort-Object Name)
        foreach ($child in $children) {
            if (Test-IgnoredImportName $child.Name) { continue }
            $low = $child.Name.ToLowerInvariant()
            if ($child.PSIsContainer) {
                if ($low.EndsWith('.epub')) {
                    $rel = $child.FullName.Substring($rootFull.Length + 1).Replace('\', '/')
                    $bucket = if ($rel.ToLowerInvariant().StartsWith('keto/')) { 'keto' } elseif ($rel.ToLowerInvariant().StartsWith('tmx/')) { 'tmx' } else { '' }
                    $tag = if ($bucket -eq 'keto') { 'Notebook Keto' } else { 'Notebook TMX' }
                    $items.Add([pscustomobject]@{
                        FullPath    = $child.FullName
                        RelPath     = $rel
                        SubBucket   = $bucket
                        NotebookTag = $tag
                        SourceName  = [System.IO.Path]::GetFileNameWithoutExtension($child.Name)
                        Kind        = 'epub_dir'
                    })
                } else {
                    Visit-ImportFolder -DirPath $child.FullName
                }
            } else {
                if ($low.EndsWith('.pdf') -or $low.EndsWith('.epub')) {
                    $rel = $child.FullName.Substring($rootFull.Length + 1).Replace('\', '/')
                    $bucket = if ($rel.ToLowerInvariant().StartsWith('keto/')) { 'keto' } elseif ($rel.ToLowerInvariant().StartsWith('tmx/')) { 'tmx' } else { '' }
                    $tag = if ($bucket -eq 'keto') { 'Notebook Keto' } else { 'Notebook TMX' }
                    $items.Add([pscustomobject]@{
                        FullPath    = $child.FullName
                        RelPath     = $rel
                        SubBucket   = $bucket
                        NotebookTag = $tag
                        SourceName  = [System.IO.Path]::GetFileNameWithoutExtension($child.Name)
                        Kind        = if ($low.EndsWith('.pdf')) { 'pdf' } else { 'epub_file' }
                    })
                }
            }
        }
    }

    Visit-ImportFolder -DirPath $rootFull
    $sorted = @($items | Sort-Object -Property @(
        @{ Expression = { if ($_.SubBucket -eq 'keto') { 0 } else { 1 } } },
        @{ Expression = { $_.RelPath.ToLowerInvariant() } }
    ))
    return ,[object[]]$sorted
}

function Get-PathStabilitySnapshot {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $item = Get-Item -LiteralPath $Path
    if ($item.PSIsContainer) {
        $files = @(Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue)
        $bytes = 0L
        $maxTicks = $item.LastWriteTimeUtc.Ticks
        foreach ($f in $files) {
            $bytes += $f.Length
            if ($f.LastWriteTimeUtc.Ticks -gt $maxTicks) { $maxTicks = $f.LastWriteTimeUtc.Ticks }
        }
        return "$($files.Count):${bytes}:${maxTicks}"
    }
    return "$($item.Length):$($item.LastWriteTimeUtc.Ticks)"
}

function Test-PathStable {
    param(
        [Parameter(Mandatory)][string]$Path,
        [int]$WaitMs = 1500
    )
    $s1 = Get-PathStabilitySnapshot -Path $Path
    if ($null -eq $s1) { return $false }
    if ($WaitMs -gt 0) { Start-Sleep -Milliseconds $WaitMs }
    $s2 = Get-PathStabilitySnapshot -Path $Path
    if ($null -eq $s2) { return $false }
    return ($s1 -eq $s2)
}

function Move-ToArchive {
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$ImportDir,
        [Parameter(Mandatory)][string]$ArchiveDir,
        [switch]$IsError,
        [string]$ErrorMessage = ''
    )
    $importRoot = (Resolve-Path -LiteralPath $ImportDir).Path.TrimEnd('/\')
    $sourceFull = (Resolve-Path -LiteralPath $SourcePath).Path
    $leaf = Split-Path -Path $sourceFull -Leaf

    if ($IsError) {
        $destDir = Join-Path $ArchiveDir 'errors'
    } else {
        $rel = if ($sourceFull.StartsWith($importRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
            $sourceFull.Substring($importRoot.Length + 1)
        } else {
            $leaf
        }
        $relParent = Split-Path -Path $rel -Parent
        $destDir = if ($relParent) { Join-Path $ArchiveDir $relParent } else { $ArchiveDir }
    }

    if (-not (Test-Path -LiteralPath $destDir)) {
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    }

    $destPath = Join-Path $destDir $leaf
    if (Test-Path -LiteralPath $destPath) {
        $ts = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ')
        $base = [System.IO.Path]::GetFileNameWithoutExtension($leaf)
        $ext = [System.IO.Path]::GetExtension($leaf)
        $candidate = Join-Path $destDir "${base}_${ts}${ext}"
        $suffix = 1
        while (Test-Path -LiteralPath $candidate) {
            $candidate = Join-Path $destDir "${base}_${ts}_${suffix}${ext}"
            $suffix++
        }
        $destPath = $candidate
    }

    Move-Item -LiteralPath $sourceFull -Destination $destPath -Force

    if ($IsError -and $ErrorMessage) {
        $errTxtPath = "$destPath.error.txt"
        $content = "TimestampUtc: $([DateTime]::UtcNow.ToString('o'))`nSource: $leaf`nError: $ErrorMessage`n"
        Write-Utf8Atomic -Path $errTxtPath -Content $content
    }

    return $destPath
}

function Update-PipelineTotals {
    param([hashtable]$Context)
    $status = $Context.Status
    $recipes = Read-RecipeDatabase -RecipesPath $Context.RecipesPath
    $byCat = [ordered]@{}
    foreach ($c in $ValidCategories) { $byCat[$c] = 0 }
    foreach ($r in $recipes) {
        $cat = [string]$r['category']
        if ($byCat.Contains($cat)) { $byCat[$cat] = $byCat[$cat] + 1 }
    }
    $photoTotal = 0
    try {
        $photoTotal = (Read-PhotoManifest -PhotosDir $Context.PhotosDir).Count
    } catch {
        $photoTotal = 0
    }
    $archivedCount = 0
    $errorCount = 0
    if (Test-Path -LiteralPath $Context.ArchiveDir) {
        $errDir = Join-Path $Context.ArchiveDir 'errors'
        if (Test-Path -LiteralPath $errDir) {
            $errorCount = @(Get-ChildItem -LiteralPath $errDir -ErrorAction SilentlyContinue | Where-Object { -not $_.Name.EndsWith('.error.txt') -and -not (Test-IgnoredImportName $_.Name) }).Count
        }
        $allArchived = @(Get-ChildItem -LiteralPath $Context.ArchiveDir -Recurse -ErrorAction SilentlyContinue | Where-Object {
            -not (Test-IgnoredImportName $_.Name) -and
            ($_.FullName -notlike "$errDir*") -and
            ((-not $_.PSIsContainer -and ($_.Extension -in @('.pdf','.epub'))) -or ($_.PSIsContainer -and $_.Name.ToLowerInvariant().EndsWith('.epub')))
        })
        $archivedCount = $allArchived.Count
    }

    $queueItems = Get-ImportQueue -ImportDir $Context.ImportDir
    $status['queue'] = @($queueItems | ForEach-Object { $_.RelPath })
    $status['drivePendingSync'] = [bool]$Context.Checkpoint['drivePendingSync']
    $status['totals'] = [ordered]@{
        recipesTotal      = $recipes.Count
        recipesByCategory = $byCat
        photosTotal       = $photoTotal
        archivedCount     = $archivedCount
        errorCount        = $errorCount
    }
    Save-PipelineStatusAtomic -StatusPath $Context.StatusPath -Status $status
}

function Get-PdfBatchUnits {
    param(
        [string]$PdfHelperPath,
        [string]$PdfPath,
        [int]$StartIndex,
        [int]$EndIndex,
        [int]$TotalPages
    )
    $startPage = $StartIndex + 1
    $endPage = $EndIndex + 1
    $spec = if ($startPage -eq $endPage) { "$startPage" } else { "$startPage-$endPage" }
    $json = (& $PdfHelperPath extract-text $PdfPath $spec 2>$null) -join "`n"
    if ($LASTEXITCODE -ne 0 -or -not $json) {
        throw "pdf_helper extract-text a échoué sur $PdfPath ($spec)"
    }
    $parsed = ConvertFrom-Json -InputObject $json -AsHashtable -Depth 8
    $pagesMap = $parsed['pages']
    $ocrSet = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($op in @($parsed['ocrPages'])) { [void]$ocrSet.Add([int]$op) }

    $units = [System.Collections.Generic.List[object]]::new()
    for ($i = $StartIndex; $i -le $EndIndex; $i++) {
        $pnum = $i + 1
        $key = [string]$pnum
        $txt = if ($pagesMap.Contains($key)) { [string]$pagesMap[$key] } else { '' }
        $units.Add([pscustomobject]@{
            Index   = $i
            Total   = $TotalPages
            Label   = "page $pnum"
            Text    = $txt
            UsedOcr = $ocrSet.Contains($pnum)
        })
    }
    return ,[object[]]$units.ToArray()
}

function Test-CheckpointFingerprintMatch {
    param($Entry, [string]$ShaFingerprint, [string]$LegacyFingerprint)
    if (-not ($Entry -is [System.Collections.IDictionary])) { return $false }
    $storedFp = if ($Entry.Contains('fingerprint')) { [string]$Entry['fingerprint'] } else { '' }
    $storedLegacy = if ($Entry.Contains('legacyFingerprint')) { [string]$Entry['legacyFingerprint'] } else { '' }
    if ($storedFp -and $storedFp -eq $ShaFingerprint) { return $true }
    if ($LegacyFingerprint) {
        if ($storedFp -eq $LegacyFingerprint -or $storedLegacy -eq $LegacyFingerprint) { return $true }
    }
    return $false
}

function Invoke-PendingDriveSyncIfDue {
    param(
        [Parameter(Mandatory)][hashtable]$Context,
        [DateTime]$NextRetryUtc = [DateTime]::MinValue
    )
    $cp = $Context.Checkpoint
    if (-not $cp['drivePendingSync'] -or $Context.NoDrive -or $Context.DryRun) {
        return [pscustomobject]@{ Attempted = $false; Succeeded = $false; NextRetryUtc = $NextRetryUtc }
    }
    if ([DateTime]::UtcNow -lt $NextRetryUtc) {
        return [pscustomobject]@{ Attempted = $false; Succeeded = $false; NextRetryUtc = $NextRetryUtc }
    }
    $hasInvoker = ($Context.ContainsKey('DriveInvoker') -and $null -ne $Context.DriveInvoker)
    $hasCreds = ($Context.ContainsKey('CredentialsPath') -and $Context.CredentialsPath -and (Test-Path -LiteralPath $Context.CredentialsPath))
    if (-not $hasInvoker -and -not $hasCreds) {
        return [pscustomobject]@{ Attempted = $false; Succeeded = $false; NextRetryUtc = $NextRetryUtc }
    }

    $nextUtc = [DateTime]::UtcNow.AddSeconds(60)
    $status = $Context.Status
    try {
        $dRes = if ($hasInvoker) {
            & $Context.DriveInvoker
        } else {
            $client = New-GoogleDriveClient -CredentialsPath $Context.CredentialsPath -TokenPath $Context.TokenPath -InteractiveAuth:$false
            Sync-ThermoKetoToDrive -RecipesPath $Context.RecipesPath -PhotosDir $Context.PhotosDir -DriveClient $client
        }
        $cp['drivePendingSync'] = $false
        Save-PipelineCheckpointAtomic -CheckpointPath $Context.CheckpointPath -Checkpoint $cp
        Add-PipelineStatusLog -Status $status -Level 'success' -Message "Rattrapage Google Drive réussi ($($dRes.RecipesCount) recettes, +$($dRes.PhotosUploaded) photo(s))."
        Update-PipelineTotals -Context $Context
        return [pscustomobject]@{ Attempted = $true; Succeeded = $true; NextRetryUtc = $nextUtc }
    } catch {
        Add-PipelineStatusLog -Status $status -Level 'warn' -Message "Rattrapage Google Drive différé : $($_.Exception.Message)"
        Save-PipelineStatusAtomic -StatusPath $Context.StatusPath -Status $status
        return [pscustomobject]@{ Attempted = $true; Succeeded = $false; NextRetryUtc = $nextUtc }
    }
}

function Invoke-PipelineSingleFile {
    param(
        [Parameter(Mandatory)]$Item,
        [Parameter(Mandatory)][hashtable]$Context
    )
    $waitMs = if ($Context.ContainsKey('StabilityWaitMs')) { [int]$Context.StabilityWaitMs } else { 1500 }
    if (-not (Test-PathStable -Path $Item.FullPath -WaitMs $waitMs)) {
        return [pscustomobject]@{ Outcome = 'not_ready'; File = $Item.RelPath; RecipesExtracted = 0; PhotosMatched = 0 }
    }

    $cp = $Context.Checkpoint
    $status = $Context.Status
    $fingerprint = Get-FileFingerprint -Path $Item.FullPath
    $legacyFp = Get-LegacyFileFingerprint -Path $Item.FullPath

    # Idempotent re-drop check (Review Focus #5 & Critical #2)
    if (-not $Context.ForceReprocess) {
        $alreadyCompleted = $false
        foreach ($ckKey in $cp.files.Keys) {
            $entry = $cp.files[$ckKey]
            if ($entry -is [System.Collections.IDictionary] -and $entry['stage'] -eq 'completed' -and (Test-CheckpointFingerprintMatch -Entry $entry -ShaFingerprint $fingerprint -LegacyFingerprint $legacyFp)) {
                $entry['fingerprint'] = $fingerprint
                $alreadyCompleted = $true
                break
            }
        }
        if ($alreadyCompleted) {
            Add-PipelineStatusLog -Status $status -Level 'info' -Message "Déjà traité (empreinte identique) : $($Item.RelPath) → archivé directement."
            if (-not $Context.DryRun) {
                Save-PipelineCheckpointAtomic -CheckpointPath $Context.CheckpointPath -Checkpoint $cp
                [void](Move-ToArchive -SourcePath $Item.FullPath -ImportDir $Context.ImportDir -ArchiveDir $Context.ArchiveDir)
                Add-PipelineHistoryEntry -Status $status -Entry ([ordered]@{
                    file             = $Item.RelPath
                    completedAtUtc   = [DateTime]::UtcNow.ToString('o')
                    recipesExtracted = 0
                    photosMatched    = 0
                    status           = 'déjà traité'
                })
                Update-PipelineTotals -Context $Context
            }
            return [pscustomobject]@{ Outcome = 'already_processed'; File = $Item.RelPath; RecipesExtracted = 0; PhotosMatched = 0 }
        }
    }

    $existingEntry = if ($cp.files.Contains($Item.RelPath)) { $cp.files[$Item.RelPath] } else { $null }
    $entry = if (-not $Context.ForceReprocess -and $null -ne $existingEntry -and (Test-CheckpointFingerprintMatch -Entry $existingEntry -ShaFingerprint $fingerprint -LegacyFingerprint $legacyFp)) {
        $existingEntry['fingerprint'] = $fingerprint
        $existingEntry
    } else {
        [ordered]@{
            stage            = 'extracting'
            fingerprint      = $fingerprint
            totalUnits       = 0
            lastUnitIndex    = -1
            ocrPages         = @()
            recipesExtracted = 0
            updatedAtUtc     = [DateTime]::UtcNow.ToString('o')
        }
    }
    $cp.files[$Item.RelPath] = $entry

    $jobStart = [DateTime]::UtcNow
    $status['state'] = 'processing'
    Add-PipelineStatusLog -Status $status -Level 'info' -Message "Début du traitement : $($Item.RelPath) ($($Item.NotebookTag))"

    $shouldStop = {
        if ($Context.ContainsKey('StopFlag') -and $null -ne $Context.StopFlag) {
            return [bool]$Context.StopFlag.Stop
        }
        return $false
    }

    # --- STAGE 1: EXTRACTING (OCR + Ollama) ---
    if ($entry['stage'] -eq 'extracting') {
        $ocrSet = [System.Collections.Generic.HashSet[int]]::new()
        foreach ($op in @($entry['ocrPages'])) { [void]$ocrSet.Add([int]$op) }

        $totalUnits = 0
        $epubUnits = $null
        if ($Item.Kind -eq 'pdf') {
            $hasPdfInfoInvoker = ($Context.ContainsKey('PdfInfoInvoker') -and $null -ne $Context.PdfInfoInvoker)
            if (-not $hasPdfInfoInvoker -and (-not $Context.PdfHelperPath -or -not (Test-Path -LiteralPath $Context.PdfHelperPath))) {
                throw "Binaire pdf_helper introuvable : $($Context.PdfHelperPath)"
            }
            try {
                if ($hasPdfInfoInvoker) {
                    $totalUnits = [int](& $Context.PdfInfoInvoker $Item.FullPath)
                } else {
                    $infoJson = (& $Context.PdfHelperPath info $Item.FullPath 2>$null) -join "`n"
                    if ($LASTEXITCODE -ne 0 -or -not $infoJson) { throw 'Impossible de lire les métadonnées PDF.' }
                    $infoObj = ConvertFrom-Json -InputObject $infoJson -AsHashtable
                    $totalUnits = [int]$infoObj['pageCount']
                }
                if ($totalUnits -le 0) { throw 'PDF vide (0 page).' }
            } catch {
                $errMsg = $_.Exception.Message
                Add-PipelineStatusLog -Status $status -Level 'error' -Message "PDF illisible ($($Item.RelPath)) : $errMsg → archive/errors/"
                if (-not $Context.DryRun) {
                    [void](Move-ToArchive -SourcePath $Item.FullPath -ImportDir $Context.ImportDir -ArchiveDir $Context.ArchiveDir -IsError -ErrorMessage $errMsg)
                    Add-PipelineHistoryEntry -Status $status -Entry ([ordered]@{ file = $Item.RelPath; completedAtUtc = [DateTime]::UtcNow.ToString('o'); recipesExtracted = 0; photosMatched = 0; status = 'erreur' })
                    $status['currentJob'] = $null
                    Update-PipelineTotals -Context $Context
                }
                return [pscustomobject]@{ Outcome = 'corrupt'; File = $Item.RelPath; RecipesExtracted = 0; PhotosMatched = 0 }
            }
        } else {
            try {
                $epubUnits = Get-EpubTextUnits -EpubPath $Item.FullPath -MaxChars 2400
                $totalUnits = $epubUnits.Count
                if ($totalUnits -le 0) { throw 'EPUB vide (aucun chapitre lisible).' }
            } catch {
                $errMsg = $_.Exception.Message
                Add-PipelineStatusLog -Status $status -Level 'error' -Message "EPUB illisible ($($Item.RelPath)) : $errMsg → archive/errors/"
                if (-not $Context.DryRun) {
                    [void](Move-ToArchive -SourcePath $Item.FullPath -ImportDir $Context.ImportDir -ArchiveDir $Context.ArchiveDir -IsError -ErrorMessage $errMsg)
                    Add-PipelineHistoryEntry -Status $status -Entry ([ordered]@{ file = $Item.RelPath; completedAtUtc = [DateTime]::UtcNow.ToString('o'); recipesExtracted = 0; photosMatched = 0; status = 'erreur' })
                    $status['currentJob'] = $null
                    Update-PipelineTotals -Context $Context
                }
                return [pscustomobject]@{ Outcome = 'corrupt'; File = $Item.RelPath; RecipesExtracted = 0; PhotosMatched = 0 }
            }
        }

        $entry['totalUnits'] = $totalUnits
        $startIdx = [int]$entry['lastUnitIndex'] + 1
        $unitsDoneSession = 0
        $pdfChunkSize = 8
        $idx = $startIdx
        $lastTotalsUtc = [DateTime]::UtcNow

        while ($idx -lt $totalUnits) {
            if (& $shouldStop) {
                $status['state'] = 'stopped'
                Save-PipelineStatusAtomic -StatusPath $Context.StatusPath -Status $status
                return [pscustomobject]@{ Outcome = 'interrupted'; File = $Item.RelPath; RecipesExtracted = [int]$entry['recipesExtracted']; PhotosMatched = 0 }
            }

            $endBatch = [math]::Min($totalUnits - 1, $idx + $pdfChunkSize - 1)
            $batchUnits = if ($Item.Kind -eq 'pdf') {
                $status['currentJob'] = [ordered]@{
                    file             = $Item.RelPath
                    stage            = 'ocr'
                    unitIndex        = $idx + 1
                    totalUnits       = $totalUnits
                    percent          = [math]::Round((($idx) / [math]::Max(1, $totalUnits)) * 100, 1)
                    recipesExtracted = [int]$entry['recipesExtracted']
                    ocrPagesCount    = $ocrSet.Count
                    startedAtUtc     = $jobStart.ToString('o')
                    unitsPerHour     = 0
                }
                Save-PipelineStatusAtomic -StatusPath $Context.StatusPath -Status $status
                if ($Context.ContainsKey('PdfBatchInvoker') -and $null -ne $Context.PdfBatchInvoker) {
                    & $Context.PdfBatchInvoker $Item.FullPath $idx $endBatch $totalUnits
                } else {
                    Get-PdfBatchUnits -PdfHelperPath $Context.PdfHelperPath -PdfPath $Item.FullPath -StartIndex $idx -EndIndex $endBatch -TotalPages $totalUnits
                }
            } else {
                $slice = [System.Collections.Generic.List[object]]::new()
                for ($k = $idx; $k -le $endBatch; $k++) { $slice.Add($epubUnits[$k]) }
                ,[object[]]$slice.ToArray()
            }

            $bi = 0
            while ($bi -lt $batchUnits.Count) {
                if (& $shouldStop) {
                    $status['state'] = 'stopped'
                    Save-PipelineStatusAtomic -StatusPath $Context.StatusPath -Status $status
                    return [pscustomobject]@{ Outcome = 'interrupted'; File = $Item.RelPath; RecipesExtracted = [int]$entry['recipesExtracted']; PhotosMatched = 0 }
                }

                # Cross-batch lookahead: leave the final page of a non-final PDF batch to start the next batch so smart pairing works across 8-page boundaries (Important #10)
                if ($Item.Kind -eq 'pdf' -and $bi -gt 0 -and $bi -eq ($batchUnits.Count - 1) -and $endBatch -lt ($totalUnits - 1)) {
                    break
                }

                $unit = $batchUnits[$bi]
                if ($unit.UsedOcr) { [void]$ocrSet.Add($unit.Index + 1) }

                $textToExtract = $unit.Text
                $consumedEndIndex = $unit.Index

                # Smart PDF page pairing: only merge next page if genuine recipe continuation
                if ($Item.Kind -eq 'pdf' -and ($bi + 1) -lt $batchUnits.Count) {
                    $nextUnit = $batchUnits[$bi + 1]
                    if (Test-ShouldPairPdfPages -CurrentText $unit.Text -NextText $nextUnit.Text) {
                        $textToExtract = "$($unit.Text)`n`n$($nextUnit.Text)"
                        $consumedEndIndex = $nextUnit.Index
                        if ($nextUnit.UsedOcr) { [void]$ocrSet.Add($nextUnit.Index + 1) }
                        $bi++
                    }
                }

                $addedThisUnit = 0
                if (-not $Context.DryRun -and (Test-LikelyRecipeText $textToExtract)) {
                    try {
                        $extracted = if ($Context.ContainsKey('ExtractInvoker') -and $null -ne $Context.ExtractInvoker) {
                            & $Context.ExtractInvoker $textToExtract $Item.SourceName $Item.NotebookTag $Context.Model
                        } else {
                            Invoke-OllamaExtract -Text $textToExtract -SourceName $Item.SourceName -NotebookTag $Item.NotebookTag -Model $Context.Model -BaseUrl $Context.OllamaUrl -TimeoutSec $Context.TimeoutSec
                        }
                        if ($null -ne $extracted -and @($extracted).Count -gt 0) {
                            $addRes = Add-RecipesAtomic -RecipesPath $Context.RecipesPath -NewRecipes @($extracted)
                            $addedThisUnit = $addRes.Added
                            $entry['recipesExtracted'] = [int]$entry['recipesExtracted'] + $addRes.Added
                        }
                    } catch [System.FormatException] {
                        Add-PipelineStatusLog -Status $status -Level 'warn' -Message "JSON malformé ignoré ($($Item.RelPath) $($unit.Label)) : $($_.Exception.Message)"
                    } catch {
                        # Preserve checkpoint without advancing on Ollama connection/timeout error!
                        $errMsg = $_.Exception.Message
                        $status['state'] = 'error'
                        Add-PipelineStatusLog -Status $status -Level 'error' -Message "Erreur Ollama sur $($Item.RelPath) ($($unit.Label)) — checkpoint préservé : $errMsg"
                        Save-PipelineCheckpointAtomic -CheckpointPath $Context.CheckpointPath -Checkpoint $cp
                        Save-PipelineStatusAtomic -StatusPath $Context.StatusPath -Status $status
                        return [pscustomobject]@{ Outcome = 'ollama_error'; File = $Item.RelPath; RecipesExtracted = [int]$entry['recipesExtracted']; PhotosMatched = 0; Error = $errMsg }
                    }
                }

                $entry['lastUnitIndex'] = $consumedEndIndex
                $entry['ocrPages'] = @($ocrSet | Sort-Object)
                $entry['updatedAtUtc'] = [DateTime]::UtcNow.ToString('o')
                if (-not $Context.DryRun) {
                    Save-PipelineCheckpointAtomic -CheckpointPath $Context.CheckpointPath -Checkpoint $cp
                }

                $unitsDoneSession++
                $elapsedHours = ([DateTime]::UtcNow - $jobStart).TotalHours
                $rate = if ($elapsedHours -gt 0.0005) { [math]::Round($unitsDoneSession / $elapsedHours, 1) } else { 0 }
                $status['currentJob'] = [ordered]@{
                    file             = $Item.RelPath
                    stage            = 'extracting'
                    unitIndex        = $consumedEndIndex + 1
                    totalUnits       = $totalUnits
                    percent          = [math]::Round((($consumedEndIndex + 1) / [math]::Max(1, $totalUnits)) * 100, 1)
                    recipesExtracted = [int]$entry['recipesExtracted']
                    ocrPagesCount    = $ocrSet.Count
                    startedAtUtc     = $jobStart.ToString('o')
                    unitsPerHour     = $rate
                }
                if ($addedThisUnit -gt 0 -or ([DateTime]::UtcNow - $lastTotalsUtc).TotalSeconds -ge 15) {
                    $lastTotalsUtc = [DateTime]::UtcNow
                    Update-PipelineTotals -Context $Context
                } else {
                    Save-PipelineStatusAtomic -StatusPath $Context.StatusPath -Status $status
                }

                $bi++
            }
            $idx = [int]$entry['lastUnitIndex'] + 1
        }

        $entry['stage'] = 'photos'
        $entry['updatedAtUtc'] = [DateTime]::UtcNow.ToString('o')
        if (-not $Context.DryRun) { Save-PipelineCheckpointAtomic -CheckpointPath $Context.CheckpointPath -Checkpoint $cp }
    }

    # --- STAGE 2: PHOTOS (non-blocking) ---
    $photosMatched = 0
    if ($entry['stage'] -eq 'photos') {
        if (-not $Context.NoPhotos -and -not $Context.DryRun -and (([int]$entry['recipesExtracted'] -gt 0) -or $Context.ForceReprocess)) {
            $status['currentJob'] = [ordered]@{
                file = $Item.RelPath; stage = 'photos'; unitIndex = [int]$entry['totalUnits']; totalUnits = [int]$entry['totalUnits']
                percent = 100; recipesExtracted = [int]$entry['recipesExtracted']; ocrPagesCount = @($entry['ocrPages']).Count
                startedAtUtc = $jobStart.ToString('o'); unitsPerHour = 0
            }
            Save-PipelineStatusAtomic -StatusPath $Context.StatusPath -Status $status
            try {
                $pRes = if ($Context.ContainsKey('PhotosInvoker') -and $null -ne $Context.PhotosInvoker) {
                    & $Context.PhotosInvoker $Item.FullPath $Item.SourceName
                } else {
                    Invoke-BookPhotoExtraction -BookPath $Item.FullPath -SourceName $Item.SourceName -RecipesPath $Context.RecipesPath -PhotosDir $Context.PhotosDir -PdfHelperPath $Context.PdfHelperPath -Overwrite:$Context.ForceReprocess
                }
                $photosMatched = [int]$pRes.Saved
                Add-PipelineStatusLog -Status $status -Level 'info' -Message "Photos ($($Item.RelPath)) : $($pRes.Saved) enregistrée(s) / $($pRes.Matched) associée(s)."
            } catch {
                Add-PipelineStatusLog -Status $status -Level 'warn' -Message "Avertissement photos ($($Item.RelPath)) — étape non bloquante : $($_.Exception.Message)"
            }
        }
        $entry['stage'] = 'syncing'
        $entry['updatedAtUtc'] = [DateTime]::UtcNow.ToString('o')
        if (-not $Context.DryRun) { Save-PipelineCheckpointAtomic -CheckpointPath $Context.CheckpointPath -Checkpoint $cp }
    }

    # --- STAGE 3: GOOGLE DRIVE SYNC (non-blocking on archival) ---
    if ($entry['stage'] -eq 'syncing') {
        $hasDriveInvoker = ($Context.ContainsKey('DriveInvoker') -and $null -ne $Context.DriveInvoker)
        $hasCreds = ($Context.ContainsKey('CredentialsPath') -and $Context.CredentialsPath -and (Test-Path -LiteralPath $Context.CredentialsPath))
        if (-not $Context.NoDrive -and -not $Context.DryRun -and ($hasDriveInvoker -or $hasCreds)) {
            $status['currentJob'] = [ordered]@{
                file = $Item.RelPath; stage = 'syncing'; unitIndex = [int]$entry['totalUnits']; totalUnits = [int]$entry['totalUnits']
                percent = 100; recipesExtracted = [int]$entry['recipesExtracted']; ocrPagesCount = @($entry['ocrPages']).Count
                startedAtUtc = $jobStart.ToString('o'); unitsPerHour = 0
            }
            Save-PipelineStatusAtomic -StatusPath $Context.StatusPath -Status $status
            try {
                $dRes = if ($hasDriveInvoker) {
                    & $Context.DriveInvoker
                } else {
                    $client = New-GoogleDriveClient -CredentialsPath $Context.CredentialsPath -TokenPath $Context.TokenPath -InteractiveAuth:(-not $Context.WatchMode)
                    Sync-ThermoKetoToDrive -RecipesPath $Context.RecipesPath -PhotosDir $Context.PhotosDir -DriveClient $client
                }
                $cp['drivePendingSync'] = $false
                Add-PipelineStatusLog -Status $status -Level 'success' -Message "Google Drive synchronisé ($($dRes.RecipesCount) recettes, +$($dRes.PhotosUploaded) photo(s))."
            } catch {
                $cp['drivePendingSync'] = $true
                Add-PipelineStatusLog -Status $status -Level 'warn' -Message "Sync Google Drive différée (livre archivé) : $($_.Exception.Message)"
            }
        }
        $entry['stage'] = 'completed'
        $entry['updatedAtUtc'] = [DateTime]::UtcNow.ToString('o')
        if (-not $Context.DryRun) { Save-PipelineCheckpointAtomic -CheckpointPath $Context.CheckpointPath -Checkpoint $cp }
    }

    # --- STAGE 4: ARCHIVE ---
    if (-not $Context.DryRun) {
        $archivedDest = Move-ToArchive -SourcePath $Item.FullPath -ImportDir $Context.ImportDir -ArchiveDir $Context.ArchiveDir
        Add-PipelineHistoryEntry -Status $status -Entry ([ordered]@{
            file             = $Item.RelPath
            completedAtUtc   = [DateTime]::UtcNow.ToString('o')
            recipesExtracted = [int]$entry['recipesExtracted']
            photosMatched    = $photosMatched
            status           = 'archivé'
        })
        Add-PipelineStatusLog -Status $status -Level 'success' -Message "Archivé : $($Item.RelPath) → $(Split-Path -Leaf $archivedDest) (+$($entry['recipesExtracted']) recette(s), +$photosMatched photo(s))"
        $status['currentJob'] = $null
        $status['state'] = 'idle'
        Update-PipelineTotals -Context $Context
    }

    return [pscustomobject]@{
        Outcome          = 'archived'
        File             = $Item.RelPath
        RecipesExtracted = [int]$entry['recipesExtracted']
        PhotosMatched    = $photosMatched
    }
}

function Invoke-PipelineMain {
    $resolvedImport = if ($ImportDir) { $ImportDir } else { Join-Path $script:RepoRoot 'import' }
    $resolvedArchive = if ($ArchiveDir) { $ArchiveDir } else { Join-Path $script:RepoRoot 'archive' }
    $resolvedRecipes = if ($RecipesPath) { $RecipesPath } else { Join-Path $script:RepoRoot 'thermoketo_recipes.json' }
    $resolvedPhotos = if ($PhotosDir) { $PhotosDir } else { Join-Path $script:RepoRoot 'photos' }
    $resolvedCp = if ($CheckpointPath) { $CheckpointPath } else { Join-Path $script:RepoRoot 'pipeline_checkpoint.json' }
    $resolvedStatus = if ($StatusPath) { $StatusPath } else { Join-Path $script:RepoRoot 'pipeline_status.json' }
    $resolvedPdfHelper = if ($PdfHelperPath) { $PdfHelperPath } else { Join-Path $script:RepoRoot 'pdf_helper' }
    $resolvedCreds = if ($CredentialsPath) { $CredentialsPath } else { Join-Path $script:RepoRoot 'gdrive_credentials.json' }
    $resolvedToken = if ($TokenPath) { $TokenPath } else { Join-Path $script:RepoRoot '.gdrive_token.json' }
    $dashboardHtml = Join-Path $script:PipelineDir 'dashboard/index.html'

    if ($AuthDrive) {
        [void](Invoke-GoogleDriveAuth -CredentialsPath $resolvedCreds -TokenPath $resolvedToken)
        Write-Host '[ThermoKeto] Authentification Google Drive enregistrée.' -ForegroundColor Green
        exit 0
    }

    Initialize-PipelineDirectories -ImportRoot $resolvedImport -ArchiveRoot $resolvedArchive

    $isWatch = [bool]$Watch
    $cp = Read-PipelineCheckpoint -CheckpointPath $resolvedCp
    $activeModel = $Model
    if (-not $DryRun) {
        try {
            $activeModel = Select-OllamaModel -BaseUrl $OllamaUrl -PreferredModel $Model
        } catch {
            if (-not $isWatch) {
                Write-Error "[ThermoKeto] $($_.Exception.Message)"
                exit 1
            }
            Write-Warning "[ThermoKeto] Ollama indisponible au démarrage (reprise auto en mode -Watch) : $($_.Exception.Message)"
        }
    }

    $status = New-PipelineStatusState -WatchMode $isWatch -OllamaModel $activeModel
    $stopFlag = [hashtable]::Synchronized(@{ Stop = $false })

    $ctx = @{
        ImportDir       = $resolvedImport
        ArchiveDir      = $resolvedArchive
        RecipesPath     = $resolvedRecipes
        PhotosDir       = $resolvedPhotos
        CheckpointPath  = $resolvedCp
        StatusPath      = $resolvedStatus
        PdfHelperPath   = $resolvedPdfHelper
        CredentialsPath = $resolvedCreds
        TokenPath       = $resolvedToken
        Model           = $activeModel
        OllamaUrl       = $OllamaUrl
        TimeoutSec      = $TimeoutSec
        WatchMode       = $isWatch
        NoDrive         = [bool]$NoDrive
        NoPhotos        = [bool]$NoPhotos
        ForceReprocess  = [bool]$ForceReprocess
        DryRun          = [bool]$DryRun
        Status          = $status
        Checkpoint      = $cp
        StopFlag        = $stopFlag
    }

    Update-PipelineTotals -Context $ctx

    $dashHandle = $null
    if (-not $NoDashboard -and -not $DryRun) {
        $dashHandle = Start-DashboardServer -Port $Port -DashboardHtmlPath $dashboardHtml -StatusPath $resolvedStatus
        if ($null -ne $dashHandle) {
            Add-PipelineStatusLog -Status $status -Level 'info' -Message "Dashboard disponible sur $($dashHandle.Url)"
            Write-Host "[ThermoKeto] Dashboard temps réel : $($dashHandle.Url)" -ForegroundColor Cyan
            Save-PipelineStatusAtomic -StatusPath $resolvedStatus -Status $status
        }
    }

    $cancelHandler = [System.ConsoleCancelEventHandler]{
        param($sender, $e)
        $e.Cancel = $true
        $stopFlag.Stop = $true
        Write-Host "`n[ThermoKeto] Arrêt propre demandé..." -ForegroundColor Yellow
    }
    [Console]::add_CancelKeyPress($cancelHandler)

    $watcher = $null
    $fsEventSubs = @()
    try {
        if (-not $isWatch) {
            $queue = Get-ImportQueue -ImportDir $resolvedImport
            Write-Host "[ThermoKeto] $($queue.Count) fichier(s) dans $resolvedImport (modèle: $($ctx.Model))."
            if ($DryRun) {
                foreach ($item in $queue) {
                    Write-Host "  - [$($item.Kind)] $($item.RelPath) ($($item.NotebookTag))"
                }
                exit 0
            }
            $hadOllamaError = $false
            foreach ($item in $queue) {
                if ($stopFlag.Stop) { break }
                $res = Invoke-PipelineSingleFile -Item $item -Context $ctx
                if ($res.Outcome -eq 'ollama_error') { $hadOllamaError = $true; break }
            }
            $status['state'] = if ($hadOllamaError) { 'error' } else { 'stopped' }
            $status['currentJob'] = $null
            Save-PipelineStatusAtomic -StatusPath $resolvedStatus -Status $status
            if ($hadOllamaError) { exit 2 }
            exit 0
        }

        # --- WATCH MODE ---
        $eventSignal = [hashtable]::Synchronized(@{ Dirty = $true })
        $watcher = [System.IO.FileSystemWatcher]::new($resolvedImport)
        $watcher.IncludeSubdirectories = $true
        $watcher.NotifyFilter = [System.IO.NotifyFilters]::FileName -bor [System.IO.NotifyFilters]::DirectoryName -bor [System.IO.NotifyFilters]::LastWrite
        $watcher.EnableRaisingEvents = $true

        $fsEventSubs += Register-ObjectEvent -InputObject $watcher -EventName Created -MessageData $eventSignal -Action { $Event.MessageData.Dirty = $true }
        $fsEventSubs += Register-ObjectEvent -InputObject $watcher -EventName Renamed -MessageData $eventSignal -Action { $Event.MessageData.Dirty = $true }

        Add-PipelineStatusLog -Status $status -Level 'info' -Message "Mode surveillance (-Watch) actif sur $resolvedImport"
        Save-PipelineStatusAtomic -StatusPath $resolvedStatus -Status $status
        Write-Host "[ThermoKeto] Surveillance active sur $resolvedImport (Ctrl+C pour arrêter)..." -ForegroundColor Green

        $ollamaBackoffSec = 15
        $nextDriveRetryUtc = [DateTime]::UtcNow

        while (-not $stopFlag.Stop) {
            # Retry pending Google Drive sync every 60s regardless of queue length (Important #7)
            $driveRetryRes = Invoke-PendingDriveSyncIfDue -Context $ctx -NextRetryUtc $nextDriveRetryUtc
            $nextDriveRetryUtc = $driveRetryRes.NextRetryUtc

            $queue = Get-ImportQueue -ImportDir $resolvedImport
            if ($queue.Count -gt 0) {
                if (-not $ctx.Model) {
                    try {
                        $ctx.Model = Select-OllamaModel -BaseUrl $OllamaUrl -PreferredModel $Model
                        $status['ollamaModel'] = $ctx.Model
                    } catch {
                        $status['state'] = 'error'
                        Add-PipelineStatusLog -Status $status -Level 'error' -Message "Ollama indisponible — nouvelle tentative dans ${ollamaBackoffSec}s : $($_.Exception.Message)"
                        Save-PipelineStatusAtomic -StatusPath $resolvedStatus -Status $status
                        for ($s = 0; $s -lt $ollamaBackoffSec -and -not $stopFlag.Stop; $s++) { Start-Sleep -Seconds 1 }
                        $ollamaBackoffSec = [math]::Min(60, $ollamaBackoffSec * 2)
                        continue
                    }
                }

                $hadOllamaError = $false
                foreach ($item in $queue) {
                    if ($stopFlag.Stop) { break }
                    $res = Invoke-PipelineSingleFile -Item $item -Context $ctx
                    if ($res.Outcome -eq 'ollama_error') {
                        $hadOllamaError = $true
                        break
                    }
                }

                if ($hadOllamaError) {
                    Add-PipelineStatusLog -Status $status -Level 'warn' -Message "Nouvelle tentative Ollama dans ${ollamaBackoffSec}s..."
                    Save-PipelineStatusAtomic -StatusPath $resolvedStatus -Status $status
                    for ($s = 0; $s -lt $ollamaBackoffSec -and -not $stopFlag.Stop; $s++) { Start-Sleep -Seconds 1 }
                    $ollamaBackoffSec = [math]::Min(60, $ollamaBackoffSec * 2)
                } else {
                    $ollamaBackoffSec = 15
                }
            } else {
                $status['state'] = 'idle'
                $status['currentJob'] = $null
                Update-PipelineTotals -Context $ctx

                $eventSignal.Dirty = $false
                for ($tick = 0; $tick -lt 10 -and -not $stopFlag.Stop -and -not $eventSignal.Dirty; $tick++) {
                    Start-Sleep -Milliseconds 500
                }
            }
        }
    } finally {
        [Console]::remove_CancelKeyPress($cancelHandler)
        foreach ($sub in $fsEventSubs) {
            Unregister-Event -SourceIdentifier $sub.Name -ErrorAction SilentlyContinue
        }
        if ($null -ne $watcher) {
            $watcher.EnableRaisingEvents = $false
            $watcher.Dispose()
        }
        $status['state'] = 'stopped'
        $status['currentJob'] = $null
        Save-PipelineStatusAtomic -StatusPath $resolvedStatus -Status $status
        Stop-DashboardServer -ServerHandle $dashHandle
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-PipelineMain
}
