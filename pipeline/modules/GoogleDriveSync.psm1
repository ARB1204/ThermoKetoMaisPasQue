# ThermoKeto — Pure PowerShell Google Drive REST v3 sync + OAuth 2.0 loopback client.
# Copyright (c) 2026 Arnaud B. — Licensed under GNU GPL-3.0.

Set-StrictMode -Version Latest

if (-not (Get-Module -Name 'RecipeStore')) {
    Import-Module (Join-Path $PSScriptRoot 'RecipeStore.psm1') -Global
}

$script:DriveRootFolderName = 'ThermoKeto'
$script:DrivePhotosFolderName = 'photos'
$script:DriveBaseRecipesFile = 'recipes-base.json'
$script:DrivePhotoManifestFile = 'photos-manifest.json'
$script:DriveFileScope = 'https://www.googleapis.com/auth/drive.file'
$script:DriveFilesApi = 'https://www.googleapis.com/drive/v3/files'
$script:DriveUploadApi = 'https://www.googleapis.com/upload/drive/v3/files'
$script:OAuthTokenUrl = 'https://oauth2.googleapis.com/token'
$script:OAuthAuthUrl = 'https://accounts.google.com/o/oauth2/v2/auth'

function Get-FileSha1Hex {
    param([Parameter(Mandatory)][string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $hash = [System.Security.Cryptography.SHA1]::HashData($bytes)
    return ([System.BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())
}

function Get-BytesMd5Hex {
    param([Parameter(Mandatory)][byte[]]$Bytes)
    $hash = [System.Security.Cryptography.MD5]::HashData($Bytes)
    return ([System.BitConverter]::ToString($hash).Replace('-', '').ToLowerInvariant())
}

function Get-EnrichedPhotoManifest {
    param([Parameter(Mandatory)][string]$PhotosDir)
    $manifestPath = Join-Path $PhotosDir 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) { return @{} }
    $raw = [System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8).Trim()
    if (-not $raw) { return @{} }
    $parsed = ConvertFrom-Json -InputObject $raw -AsHashtable -Depth 8
    if (-not ($parsed -is [System.Collections.IDictionary])) { return @{} }

    $enriched = @{}
    foreach ($recipeId in ($parsed.Keys | Sort-Object)) {
        $entry = $parsed[$recipeId]
        if (-not ($entry -is [System.Collections.IDictionary]) -or -not $entry.Contains('file')) { continue }
        $fileName = ([string]$entry['file']).Trim()
        if (-not $fileName) { continue }
        $photoPath = Join-Path $PhotosDir $fileName
        if (-not (Test-Path -LiteralPath $photoPath -PathType Leaf)) { continue }

        $item = [ordered]@{}
        foreach ($ek in ($entry.Keys | Sort-Object)) {
            $item[$ek] = $entry[$ek]
        }
        $item['sha1'] = Get-FileSha1Hex -Path $photoPath
        $enriched[$recipeId] = $item
    }
    return $enriched
}

function Get-PhotoUploadDiff {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$LocalManifest,
        [AllowNull()][System.Collections.IDictionary]$RemoteManifest = @{}
    )
    $toUpload = [System.Collections.Generic.List[string]]::new()
    foreach ($recipeId in ($LocalManifest.Keys | Sort-Object)) {
        $localEntry = $LocalManifest[$recipeId]
        $remoteEntry = if ($null -ne $RemoteManifest -and $RemoteManifest.Contains($recipeId)) { $RemoteManifest[$recipeId] } else { $null }
        $remoteSha1 = if ($remoteEntry -is [System.Collections.IDictionary] -and $remoteEntry.Contains('sha1')) { [string]$remoteEntry['sha1'] } else { '' }
        $localSha1 = if ($localEntry -is [System.Collections.IDictionary] -and $localEntry.Contains('sha1')) { [string]$localEntry['sha1'] } else { '' }
        if ($remoteSha1 -ne $localSha1) {
            $toUpload.Add([string]$recipeId)
        }
    }
    return ,[string[]]$toUpload.ToArray()
}

function Read-OAuthClientConfig {
    param([Parameter(Mandatory)][string]$CredentialsPath)
    if (-not (Test-Path -LiteralPath $CredentialsPath)) {
        throw "Fichier d'identifiants Google Drive introuvable : $CredentialsPath"
    }
    $raw = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($CredentialsPath, [System.Text.Encoding]::UTF8)) -AsHashtable -Depth 6
    $cfg = if ($raw.Contains('installed')) { $raw['installed'] } elseif ($raw.Contains('web')) { $raw['web'] } else { $raw }
    return [pscustomobject]@{
        ClientId     = [string]$cfg['client_id']
        ClientSecret = if ($cfg.Contains('client_secret')) { [string]$cfg['client_secret'] } else { '' }
    }
}

function Invoke-OAuthTokenExchange {
    param([hashtable]$FormFields)
    $body = ($FormFields.GetEnumerator() | ForEach-Object {
        "$([System.Uri]::EscapeDataString([string]$_.Key))=$([System.Uri]::EscapeDataString([string]$_.Value))"
    }) -join '&'
    return Invoke-RestMethod -Uri $script:OAuthTokenUrl -Method Post -ContentType 'application/x-www-form-urlencoded' -Body $body -TimeoutSec 30
}

function Invoke-GoogleDriveAuth {
    param(
        [Parameter(Mandatory)][string]$CredentialsPath,
        [Parameter(Mandatory)][string]$TokenPath
    )
    $cfg = Read-OAuthClientConfig -CredentialsPath $CredentialsPath
    $state = [guid]::NewGuid().ToString('N')

    # Find an available ephemeral loopback port
    $tcp = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $tcp.Start()
    $port = ([System.Net.IPEndPoint]$tcp.LocalEndpoint).Port
    $tcp.Stop()

    $redirectUri = "http://127.0.0.1:$port/"
    $listener = [System.Net.HttpListener]::new()
    $listener.Prefixes.Add($redirectUri)
    $listener.Start()

    $queryParams = [ordered]@{
        client_id     = $cfg.ClientId
        redirect_uri  = $redirectUri
        response_type = 'code'
        scope         = $script:DriveFileScope
        access_type   = 'offline'
        prompt        = 'consent'
        state         = $state
    }
    $qs = ($queryParams.GetEnumerator() | ForEach-Object {
        "$([System.Uri]::EscapeDataString($_.Key))=$([System.Uri]::EscapeDataString($_.Value))"
    }) -join '&'
    $authUrl = "$($script:OAuthAuthUrl)?$qs"

    Write-Host "Ouverture du navigateur pour autoriser Google Drive..." -ForegroundColor Cyan
    Write-Host $authUrl
    try {
        & /usr/bin/open $authUrl 2>$null | Out-Null
    } catch {
        # Fallback: user can click the printed URL
    }

    $code = ''
    try {
        $ctx = $listener.GetContext()
        $reqState = $ctx.Request.QueryString['state']
        $reqCode = $ctx.Request.QueryString['code']
        if ($reqState -eq $state -and $reqCode) {
            $code = $reqCode
        }
        $html = '<!doctype html><html lang="fr"><meta charset="utf-8"><body style="font-family:system-ui;padding:2rem;background:#F8F5F1;color:#1D191B"><h1>ThermoKeto connecté à Google Drive !</h1><p>Vous pouvez fermer cet onglet.</p></body></html>'
        $buf = [System.Text.Encoding]::UTF8.GetBytes($html)
        $ctx.Response.StatusCode = 200
        $ctx.Response.ContentType = 'text/html; charset=utf-8'
        $ctx.Response.ContentLength64 = $buf.Length
        $ctx.Response.OutputStream.Write($buf, 0, $buf.Length)
        $ctx.Response.Close()
    } finally {
        $listener.Stop()
        $listener.Close()
    }

    if (-not $code) {
        throw 'Autorisation OAuth Google Drive annulée ou invalide.'
    }

    $resp = Invoke-OAuthTokenExchange -FormFields @{
        code          = $code
        client_id     = $cfg.ClientId
        client_secret = $cfg.ClientSecret
        redirect_uri  = $redirectUri
        grant_type    = 'authorization_code'
    }

    $expiresIn = if ($resp.PSObject.Properties['expires_in']) { [int]$resp.expires_in } else { 3500 }
    $nowUnix = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $tokenData = [ordered]@{
        access_token  = [string]$resp.access_token
        refresh_token = [string]$resp.refresh_token
        token_type    = if ($resp.PSObject.Properties['token_type']) { [string]$resp.token_type } else { 'Bearer' }
        scope         = if ($resp.PSObject.Properties['scope']) { [string]$resp.scope } else { $script:DriveFileScope }
        expires_in    = $expiresIn
        expires_at    = $nowUnix + $expiresIn
    }
    Write-Utf8Atomic -Path $TokenPath -Content ((ConvertTo-Json -InputObject $tokenData -Depth 6) + "`n")
    return $true
}

function Resolve-DriveAccessToken {
    param([hashtable]$ClientState)
    $nowUnix = [double][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    if ($ClientState.AccessToken -and $nowUnix -lt ($ClientState.ExpiresAt - 60)) {
        return $ClientState.AccessToken
    }

    $cfg = Read-OAuthClientConfig -CredentialsPath $ClientState.CredentialsPath
    if (Test-Path -LiteralPath $ClientState.TokenPath) {
        $saved = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($ClientState.TokenPath, [System.Text.Encoding]::UTF8)) -AsHashtable -Depth 6
        $savedExp = if ($saved.Contains('expires_at')) { [double]$saved['expires_at'] } else { 0.0 }
        if ($saved.Contains('access_token') -and $saved['access_token'] -and $nowUnix -lt ($savedExp - 60)) {
            $ClientState.AccessToken = [string]$saved['access_token']
            $ClientState.ExpiresAt = $savedExp
            return $ClientState.AccessToken
        }
        if ($saved.Contains('refresh_token') -and $saved['refresh_token']) {
            $form = @{
                client_id     = $cfg.ClientId
                client_secret = $cfg.ClientSecret
                refresh_token = [string]$saved['refresh_token']
                grant_type    = 'refresh_token'
            }
            try {
                $refreshed = if ($null -ne $ClientState.TokenExchanger) {
                    & $ClientState.TokenExchanger $form
                } else {
                    Invoke-OAuthTokenExchange -FormFields $form
                }
            } catch {
                throw "Impossible de rafraîchir le token Google Drive (révoqué ou expiré : $($_.Exception.Message)). Lancez le pipeline avec -AuthDrive pour reconnecter Google Drive."
            }
            $expiresIn = if ($refreshed.PSObject.Properties['expires_in']) { [int]$refreshed.expires_in } else { 3500 }
            $saved['access_token'] = [string]$refreshed.access_token
            $saved['expires_at'] = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + $expiresIn
            Write-Utf8Atomic -Path $ClientState.TokenPath -Content ((ConvertTo-Json -InputObject $saved -Depth 6) + "`n")
            $ClientState.AccessToken = [string]$saved['access_token']
            $ClientState.ExpiresAt = [double]$saved['expires_at']
            return $ClientState.AccessToken
        }
    }

    if (-not $ClientState.InteractiveAuth) {
        throw "Token Google Drive absent ou expiré ($($ClientState.TokenPath)). Lancez le pipeline avec -AuthDrive pour reconnecter Google Drive."
    }

    [void](Invoke-GoogleDriveAuth -CredentialsPath $ClientState.CredentialsPath -TokenPath $ClientState.TokenPath)
    $fresh = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($ClientState.TokenPath, [System.Text.Encoding]::UTF8)) -AsHashtable -Depth 6
    $ClientState.AccessToken = [string]$fresh['access_token']
    $ClientState.ExpiresAt = [double]$fresh['expires_at']
    return $ClientState.AccessToken
}

function Invoke-DriveHttpRaw {
    param(
        [hashtable]$ClientState,
        [string]$Method,
        [string]$Url,
        [AllowNull()][byte[]]$BodyBytes = $null,
        [string]$ContentType = ''
    )
    $token = Resolve-DriveAccessToken -ClientState $ClientState
    $http = [System.Net.Http.HttpClient]::new()
    $http.Timeout = [TimeSpan]::FromSeconds(60)
    try {
        $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new($Method), $Url)
        $req.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $token)
        if ($null -ne $BodyBytes) {
            $content = [System.Net.Http.ByteArrayContent]::new($BodyBytes)
            if ($ContentType) {
                $content.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse($ContentType)
            }
            $req.Content = $content
        }
        $resp = $http.Send($req)
        $respBytes = $resp.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
        if (-not $resp.IsSuccessStatusCode) {
            $errText = [System.Text.Encoding]::UTF8.GetString($respBytes)
            throw [System.Net.Http.HttpRequestException]::new("Google Drive HTTP $([int]$resp.StatusCode) ($Method $Url): $errText")
        }
        return ,$respBytes
    } finally {
        $http.Dispose()
    }
}

function New-GoogleDriveClient {
    param(
        [Parameter(Mandatory)][string]$CredentialsPath,
        [Parameter(Mandatory)][string]$TokenPath,
        [switch]$InteractiveAuth,
        [scriptblock]$TokenExchanger = $null
    )
    $state = @{
        CredentialsPath = $CredentialsPath
        TokenPath       = $TokenPath
        InteractiveAuth = [bool]$InteractiveAuth
        TokenExchanger  = $TokenExchanger
        AccessToken     = ''
        ExpiresAt       = 0.0
    }
    $client = [pscustomobject]@{ _State = $state }

    $client | Add-Member -MemberType ScriptMethod -Name EnsureFolder -Value {
        param([string]$Name, [string]$ParentId = '')
        $escaped = $Name.Replace("'", "\'")
        $parentClause = if ($ParentId) { "'$ParentId' in parents" } else { "'root' in parents" }
        $q = "mimeType='application/vnd.google-apps.folder' and name='$escaped' and $parentClause and trashed=false"
        $url = "$($script:DriveFilesApi)?q=$([System.Uri]::EscapeDataString($q))&fields=files(id,name)&pageSize=5"
        $bytes = Invoke-DriveHttpRaw -ClientState $this._State -Method 'GET' -Url $url
        $data = ConvertFrom-Json -InputObject ([System.Text.Encoding]::UTF8.GetString($bytes)) -AsHashtable -Depth 6
        $files = @($data['files'])
        if ($files.Count -gt 0 -and $null -ne $files[0]) { return [string]$files[0]['id'] }

        $meta = [ordered]@{ name = $Name; mimeType = 'application/vnd.google-apps.folder' }
        if ($ParentId) { $meta['parents'] = @($ParentId) }
        $metaBytes = [System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $meta -Depth 4 -Compress))
        $createdBytes = Invoke-DriveHttpRaw -ClientState $this._State -Method 'POST' -Url "$($script:DriveFilesApi)?fields=id,name" -BodyBytes $metaBytes -ContentType 'application/json; charset=utf-8'
        $created = ConvertFrom-Json -InputObject ([System.Text.Encoding]::UTF8.GetString($createdBytes)) -AsHashtable -Depth 6
        return [string]$created['id']
    }

    $client | Add-Member -MemberType ScriptMethod -Name ListFiles -Value {
        param([string]$FolderId)
        $result = @{}
        $pageToken = ''
        while ($true) {
            $q = "'$FolderId' in parents and trashed=false"
            $url = "$($script:DriveFilesApi)?q=$([System.Uri]::EscapeDataString($q))&fields=nextPageToken,files(id,name,md5Checksum,modifiedTime)&pageSize=1000"
            if ($pageToken) { $url += "&pageToken=$([System.Uri]::EscapeDataString($pageToken))" }
            $bytes = Invoke-DriveHttpRaw -ClientState $this._State -Method 'GET' -Url $url
            $data = ConvertFrom-Json -InputObject ([System.Text.Encoding]::UTF8.GetString($bytes)) -AsHashtable -Depth 8
            foreach ($item in @($data['files'])) {
                if ($null -eq $item) { continue }
                $result[[string]$item['name']] = $item
            }
            $pageToken = if ($data.Contains('nextPageToken') -and $data['nextPageToken']) { [string]$data['nextPageToken'] } else { '' }
            if (-not $pageToken) { break }
        }
        return $result
    }

    $client | Add-Member -MemberType ScriptMethod -Name DownloadBytes -Value {
        param([string]$FileId)
        $url = "$($script:DriveFilesApi)/$([System.Uri]::EscapeDataString($FileId))?alt=media"
        return ,(Invoke-DriveHttpRaw -ClientState $this._State -Method 'GET' -Url $url)
    }

    $client | Add-Member -MemberType ScriptMethod -Name UploadFile -Value {
        param([string]$FolderId, [string]$Name, [string]$ContentType, [byte[]]$Content, [string]$ExistingId = '')
        if ($ExistingId) {
            $url = "$($script:DriveUploadApi)/$([System.Uri]::EscapeDataString($ExistingId))?uploadType=media&fields=id,name,md5Checksum"
            $respBytes = Invoke-DriveHttpRaw -ClientState $this._State -Method 'PATCH' -Url $url -BodyBytes $Content -ContentType $ContentType
            return ConvertFrom-Json -InputObject ([System.Text.Encoding]::UTF8.GetString($respBytes)) -AsHashtable -Depth 6
        }

        $boundary = "thermoketo_$([guid]::NewGuid().ToString('N').Substring(0,16))"
        $metaJson = ConvertTo-Json -InputObject ([ordered]@{ name = $Name; parents = @($FolderId) }) -Depth 4 -Compress
        $part1 = [System.Text.Encoding]::UTF8.GetBytes("--$boundary`r`nContent-Type: application/json; charset=UTF-8`r`n`r`n$metaJson`r`n--$boundary`r`nContent-Type: $ContentType`r`n`r`n")
        $part3 = [System.Text.Encoding]::UTF8.GetBytes("`r`n--$boundary--`r`n")

        $ms = [System.IO.MemoryStream]::new($part1.Length + $Content.Length + $part3.Length)
        try {
            $ms.Write($part1, 0, $part1.Length)
            $ms.Write($Content, 0, $Content.Length)
            $ms.Write($part3, 0, $part3.Length)
            $body = $ms.ToArray()
        } finally {
            $ms.Dispose()
        }

        $url = "$($script:DriveUploadApi)?uploadType=multipart&fields=id,name,md5Checksum"
        $respBytes = Invoke-DriveHttpRaw -ClientState $this._State -Method 'POST' -Url $url -BodyBytes $body -ContentType "multipart/related; boundary=$boundary"
        return ConvertFrom-Json -InputObject ([System.Text.Encoding]::UTF8.GetString($respBytes)) -AsHashtable -Depth 6
    }

    return $client
}

function Sync-ThermoKetoToDrive {
    param(
        [Parameter(Mandatory)][string]$RecipesPath,
        [Parameter(Mandatory)][string]$PhotosDir,
        [Parameter(Mandatory)]$DriveClient,
        [switch]$DryRun
    )
    [byte[]]$recipesBytes = Invoke-WithRecipesLock -RecipesPath $RecipesPath -Action {
        return [System.IO.File]::ReadAllBytes($RecipesPath)
    }
    $recipesParsed = ConvertFrom-Json -InputObject ([System.Text.Encoding]::UTF8.GetString($recipesBytes)) -AsHashtable -Depth 20
    $recipesCount = if ($recipesParsed -is [System.Collections.IDictionary]) { 1 } else { @($recipesParsed).Count }
    $localRecipesMd5 = Get-BytesMd5Hex -Bytes $recipesBytes

    $rootFolderId = $DriveClient.EnsureFolder($script:DriveRootFolderName, '')
    $rootFiles = $DriveClient.ListFiles($rootFolderId)

    $remoteBase = if ($rootFiles.ContainsKey($script:DriveBaseRecipesFile)) { $rootFiles[$script:DriveBaseRecipesFile] } else { $null }
    $remoteBaseMd5 = if ($null -ne $remoteBase -and $remoteBase.Contains('md5Checksum')) { [string]$remoteBase['md5Checksum'] } else { '' }
    $recipesChanged = ($null -eq $remoteBase) -or ($remoteBaseMd5 -ne $localRecipesMd5)
    if ($recipesChanged -and -not $DryRun) {
        $existingId = if ($null -ne $remoteBase) { [string]$remoteBase['id'] } else { '' }
        [void]$DriveClient.UploadFile($rootFolderId, $script:DriveBaseRecipesFile, 'application/json', $recipesBytes, $existingId)
    }

    $localManifest = Get-EnrichedPhotoManifest -PhotosDir $PhotosDir
    $remoteManifestInfo = if ($rootFiles.ContainsKey($script:DrivePhotoManifestFile)) { $rootFiles[$script:DrivePhotoManifestFile] } else { $null }
    $remoteManifest = @{}
    if ($null -ne $remoteManifestInfo) {
        try {
            $rmBytes = $DriveClient.DownloadBytes([string]$remoteManifestInfo['id'])
            $parsedRm = ConvertFrom-Json -InputObject ([System.Text.Encoding]::UTF8.GetString($rmBytes)) -AsHashtable -Depth 8
            if ($parsedRm -is [System.Collections.IDictionary]) { $remoteManifest = $parsedRm }
        } catch {
            $remoteManifest = @{}
        }
    }

    $diffIds = Get-PhotoUploadDiff -LocalManifest $localManifest -RemoteManifest $remoteManifest
    if ($diffIds.Count -gt 0 -and -not $DryRun) {
        $photosFolderId = $DriveClient.EnsureFolder($script:DrivePhotosFolderName, $rootFolderId)
        $existingPhotos = $DriveClient.ListFiles($photosFolderId)
        foreach ($rid in $diffIds) {
            $fileName = [string]$localManifest[$rid]['file']
            $photoBytes = [System.IO.File]::ReadAllBytes((Join-Path $PhotosDir $fileName))
            $existing = if ($existingPhotos.ContainsKey($fileName)) { $existingPhotos[$fileName] } else { $null }
            $existingPhotoId = if ($null -ne $existing) { [string]$existing['id'] } else { '' }
            $mime = if ($fileName.EndsWith('.png')) { 'image/png' } elseif ($fileName.EndsWith('.jpg')) { 'image/jpeg' } else { 'image/webp' }
            [void]$DriveClient.UploadFile($photosFolderId, $fileName, $mime, $photoBytes, $existingPhotoId)
        }
    }

    $sortedLocalManifest = [ordered]@{}
    foreach ($k in ($localManifest.Keys | Sort-Object)) { $sortedLocalManifest[$k] = $localManifest[$k] }
    $manifestJson = (ConvertTo-Json -InputObject $sortedLocalManifest -Depth 8) + "`n"
    $manifestBytes = [System.Text.Encoding]::UTF8.GetBytes($manifestJson)
    $manifestMd5 = Get-BytesMd5Hex -Bytes $manifestBytes
    $remoteManifestMd5 = if ($null -ne $remoteManifestInfo -and $remoteManifestInfo.Contains('md5Checksum')) { [string]$remoteManifestInfo['md5Checksum'] } else { '' }
    $manifestChanged = ($null -eq $remoteManifestInfo) -or ($remoteManifestMd5 -ne $manifestMd5)
    if ($manifestChanged -and -not $DryRun) {
        $existingManId = if ($null -ne $remoteManifestInfo) { [string]$remoteManifestInfo['id'] } else { '' }
        [void]$DriveClient.UploadFile($rootFolderId, $script:DrivePhotoManifestFile, 'application/json', $manifestBytes, $existingManId)
    }

    return [pscustomobject]@{
        RecipesCount     = $recipesCount
        RecipesUploaded  = $recipesChanged
        PhotosTotal      = $localManifest.Count
        PhotosUploaded   = $diffIds.Count
        ManifestUploaded = $manifestChanged
        DryRun           = [bool]$DryRun
    }
}

Export-ModuleMember -Function @(
    'Get-FileSha1Hex',
    'Get-EnrichedPhotoManifest',
    'Get-PhotoUploadDiff',
    'Invoke-GoogleDriveAuth',
    'New-GoogleDriveClient',
    'Sync-ThermoKetoToDrive'
)
