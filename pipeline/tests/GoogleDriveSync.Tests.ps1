Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module "$PSScriptRoot/TestHarness.psm1" -Force
Import-Module "$PSScriptRoot/../modules/RecipeStore.psm1" -Force
Import-Module "$PSScriptRoot/../modules/GoogleDriveSync.psm1" -Force

function New-FakeDriveClient {
    $state = [ordered]@{
        Folders        = @{}
        FilesByFolder  = @{}
        FileContent    = @{}
        UploadedNames  = [System.Collections.Generic.List[string]]::new()
        TouchedNames   = [System.Collections.Generic.List[string]]::new()
        NextId         = 1
    }

    $client = [pscustomobject]@{ State = $state }

    $client | Add-Member -MemberType ScriptMethod -Name EnsureFolder -Value {
        param([string]$Name, [string]$ParentId = '')
        $this.State.TouchedNames.Add($Name)
        $key = "$ParentId/$Name"
        if ($this.State.Folders.ContainsKey($key)) { return $this.State.Folders[$key] }
        $id = "fld_$($this.State.NextId)"
        $this.State.NextId++
        $this.State.Folders[$key] = $id
        $this.State.FilesByFolder[$id] = @{}
        return $id
    }

    $client | Add-Member -MemberType ScriptMethod -Name ListFiles -Value {
        param([string]$FolderId)
        if (-not $this.State.FilesByFolder.ContainsKey($FolderId)) { return @{} }
        return $this.State.FilesByFolder[$FolderId]
    }

    $client | Add-Member -MemberType ScriptMethod -Name DownloadBytes -Value {
        param([string]$FileId)
        return ,[byte[]]$this.State.FileContent[$FileId]
    }

    $client | Add-Member -MemberType ScriptMethod -Name UploadFile -Value {
        param([string]$FolderId, [string]$Name, [string]$ContentType, [byte[]]$Content, [string]$ExistingId = '')
        $this.State.UploadedNames.Add($Name)
        $this.State.TouchedNames.Add($Name)
        $id = if ($ExistingId) { $ExistingId } else { $n = $this.State.NextId; $this.State.NextId++; "file_$n" }
        $md5 = ([System.BitConverter]::ToString([System.Security.Cryptography.MD5]::HashData($Content)).Replace('-', '').ToLowerInvariant())
        $this.State.FileContent[$id] = $Content
        if (-not $this.State.FilesByFolder.ContainsKey($FolderId)) { $this.State.FilesByFolder[$FolderId] = @{} }
        $meta = @{ id = $id; name = $Name; md5Checksum = $md5 }
        $this.State.FilesByFolder[$FolderId][$Name] = $meta
        return $meta
    }

    return $client
}

Describe 'GoogleDriveSync' {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-drive-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    try {
        $photosDir = Join-Path $tmp 'photos'
        New-Item -ItemType Directory -Path $photosDir -Force | Out-Null
        $p1 = Join-Path $photosDir 'rec-1.webp'
        $p2 = Join-Path $photosDir 'rec-2.webp'
        [System.IO.File]::WriteAllBytes($p1, [byte[]]@(1,2,3,4,5,6))
        [System.IO.File]::WriteAllBytes($p2, [byte[]]@(7,8,9,10))

        @{
            'rec-1'   = @{ file = 'rec-1.webp'; kind = 'full'; w = 640; h = 480 }
            'rec-2'   = @{ file = 'rec-2.webp'; kind = 'thumb'; w = 240; h = 180 }
            'missing' = @{ file = 'ghost.webp'; kind = 'full'; w = 400; h = 300 }
        } | ConvertTo-Json -Depth 6 | Set-Content -Path (Join-Path $photosDir 'manifest.json') -Encoding UTF8

        $recipesPath = Join-Path $tmp 'thermoketo_recipes.json'
        $rec = ConvertTo-NormalizedRecipe -RawRecipe @{
            title = 'Velouté brocoli'; isKeto = $true; servings = 2; prepTimeMin = 5; cookTimeMin = 15
            ingredients = @(@{ name = 'Brocoli'; qty = 300; unit = 'g' })
            steps = @(@{ instruction = 'Mixer'; timeSec = 30; temp = ''; speed = '8'; reverse = $false })
        } -Source 'TestBook' -NotebookTag 'Notebook Keto'
        [void](Add-RecipesAtomic -RecipesPath $recipesPath -NewRecipes @($rec))

        It 'builds enriched manifest with SHA-1 and ignores missing files' {
            $enriched = Get-EnrichedPhotoManifest -PhotosDir $photosDir
            Assert-Equal $enriched.Count 2
            Assert-True ($enriched.ContainsKey('rec-1'))
            Assert-False ($enriched.ContainsKey('missing'))
            Assert-Equal $enriched['rec-1'].sha1 (Get-FileSha1Hex -Path $p1)
        }

        It 'computes minimal photo upload diff based on SHA-1' {
            $local = Get-EnrichedPhotoManifest -PhotosDir $photosDir
            $remote = @{
                'rec-1' = @{ file = 'rec-1.webp'; sha1 = $local['rec-1'].sha1 }
                'rec-2' = @{ file = 'rec-2.webp'; sha1 = 'outdated-sha1' }
            }
            $diff = Get-PhotoUploadDiff -LocalManifest $local -RemoteManifest $remote
            Assert-Equal $diff.Count 1
            Assert-Equal $diff[0] 'rec-2'
        }

        It 'syncs incrementally, skips unchanged files on second run, honors DryRun, and never touches PWA-owned files' {
            $client = New-FakeDriveClient

            # Dry-run first: zero uploads
            $dry = Sync-ThermoKetoToDrive -RecipesPath $recipesPath -PhotosDir $photosDir -DriveClient $client -DryRun
            Assert-True $dry.DryRun
            Assert-True $dry.RecipesUploaded
            Assert-Equal $dry.PhotosUploaded 2
            Assert-Equal $client.State.UploadedNames.Count 0

            # Real sync #1
            $s1 = Sync-ThermoKetoToDrive -RecipesPath $recipesPath -PhotosDir $photosDir -DriveClient $client
            Assert-Equal $s1.RecipesCount 1
            Assert-True $s1.RecipesUploaded
            Assert-Equal $s1.PhotosUploaded 2
            Assert-True $s1.ManifestUploaded

            # Real sync #2: nothing changed
            $client.State.UploadedNames.Clear()
            $s2 = Sync-ThermoKetoToDrive -RecipesPath $recipesPath -PhotosDir $photosDir -DriveClient $client
            Assert-False $s2.RecipesUploaded "s2.RecipesUploaded was true"
            Assert-Equal $s2.PhotosUploaded 0 "s2.PhotosUploaded=$($s2.PhotosUploaded)"
            Assert-False $s2.ManifestUploaded "s2.ManifestUploaded was true"
            Assert-Equal $client.State.UploadedNames.Count 0 "UploadedNames=$($client.State.UploadedNames -join ',')"

            # Never touches recipes-changes.json or user-photos
            Assert-False ($client.State.TouchedNames.Contains('recipes-changes.json'))
            Assert-False ($client.State.TouchedNames.Contains('user-photos'))
        }

        It 'fails fast without blocking browser OAuth when non-interactive and token is missing (Review Focus #4)' {
            $credsPath = Join-Path $tmp 'creds.json'
            @{ installed = @{ client_id = 'test-id'; client_secret = 'test-secret' } } | ConvertTo-Json -Depth 4 | Set-Content -Path $credsPath -Encoding UTF8
            $missingToken = Join-Path $tmp 'missing_token.json'

            $client = New-GoogleDriveClient -CredentialsPath $credsPath -TokenPath $missingToken -InteractiveAuth:$false
            Assert-Throws { $client.EnsureFolder('ThermoKeto', '') } '-AuthDrive'
        }

        It 'mentions -AuthDrive when refresh_token exchange fails with revoked/invalid_grant (Important #8)' {
            $credsPath = Join-Path $tmp 'creds_revoked.json'
            @{ installed = @{ client_id = 'test-id'; client_secret = 'test-secret' } } | ConvertTo-Json -Depth 4 | Set-Content -Path $credsPath -Encoding UTF8
            $expiredToken = Join-Path $tmp 'expired_token.json'
            @{ access_token = 'old'; refresh_token = 'revoked-rt'; expires_at = 1 } | ConvertTo-Json -Depth 4 | Set-Content -Path $expiredToken -Encoding UTF8

            $failingExchange = { param($FormFields) throw '400 Bad Request: invalid_grant' }
            $client = New-GoogleDriveClient -CredentialsPath $credsPath -TokenPath $expiredToken -InteractiveAuth:$false -TokenExchanger $failingExchange
            Assert-Throws { $client.EnsureFolder('ThermoKeto', '') } '-AuthDrive'
        }
    } finally {
        if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
