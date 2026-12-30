# ThermoKeto — Real-time pipeline status persistence & embedded HttpListener dashboard server.
# Copyright (c) 2026 Arnaud B. — Licensed under GNU GPL-3.0.

Set-StrictMode -Version Latest

if (-not (Get-Module -Name 'RecipeStore')) {
    Import-Module (Join-Path $PSScriptRoot 'RecipeStore.psm1') -Global
}

function New-PipelineStatusState {
    param(
        [bool]$WatchMode = $false,
        [string]$OllamaModel = ''
    )
    $now = [DateTime]::UtcNow.ToString('o')
    $cats = [ordered]@{}
    foreach ($c in $ValidCategories) { $cats[$c] = 0 }

    return [ordered]@{
        state            = 'idle'
        watchMode        = $WatchMode
        startedAtUtc     = $now
        updatedAtUtc     = $now
        ollamaModel      = $OllamaModel
        drivePendingSync = $false
        currentJob       = $null
        queue            = @()
        totals           = [ordered]@{
            recipesTotal      = 0
            recipesByCategory = $cats
            photosTotal       = 0
            archivedCount     = 0
            errorCount        = 0
        }
        history          = @()
        logs             = @()
    }
}

function Add-PipelineStatusLog {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Status,
        [ValidateSet('info','success','warn','error')][string]$Level = 'info',
        [Parameter(Mandatory)][string]$Message
    )
    $list = [System.Collections.Generic.List[object]]::new()
    foreach ($item in @($Status['logs'])) {
        if ($null -ne $item) { $list.Add($item) }
    }
    $list.Add([ordered]@{
        timestampUtc = [DateTime]::UtcNow.ToString('o')
        level        = $Level
        message      = $Message
    })
    while ($list.Count -gt 60) {
        $list.RemoveAt(0)
    }
    $Status['logs'] = @($list)
}

function Add-PipelineHistoryEntry {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Status,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Entry
    )
    $list = [System.Collections.Generic.List[object]]::new()
    $list.Add($Entry)
    foreach ($item in @($Status['history'])) {
        if ($null -ne $item -and $list.Count -lt 30) {
            $list.Add($item)
        }
    }
    $Status['history'] = @($list)
}

function Save-PipelineStatusAtomic {
    param(
        [Parameter(Mandatory)][string]$StatusPath,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Status
    )
    $Status['updatedAtUtc'] = [DateTime]::UtcNow.ToString('o')
    $json = ConvertTo-Json -InputObject $Status -Depth 10
    Write-Utf8Atomic -Path $StatusPath -Content ($json + "`n")
}

function Start-DashboardServer {
    param(
        [int]$Port = 8780,
        [Parameter(Mandatory)][string]$DashboardHtmlPath,
        [Parameter(Mandatory)][string]$StatusPath
    )
    $prefix = "http://127.0.0.1:$Port/"
    $listener = [System.Net.HttpListener]::new()
    $listener.Prefixes.Add($prefix)
    try {
        $listener.Start()
    } catch {
        Write-Warning "[ThermoKeto Dashboard] Impossible de démarrer le serveur HTTP sur $prefix : $($_.Exception.Message)"
        $listener.Close()
        return $null
    }

    $stopSignal = [hashtable]::Synchronized(@{ Stop = $false })
    $rs = [runspacefactory]::CreateRunspace()
    $rs.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $rs

    [void]$ps.AddScript({
        param($Listener, $HtmlPath, $JsonPath, $Signal)
        $utf8 = [System.Text.UTF8Encoding]::new($false)
        while (-not $Signal.Stop -and $Listener.IsListening) {
            try {
                $ctx = $Listener.GetContext()
            } catch {
                break
            }
            try {
                $path = $ctx.Request.Url.AbsolutePath
                if ($path -eq '/status.json') {
                    $body = if (Test-Path -LiteralPath $JsonPath) {
                        [System.IO.File]::ReadAllText($JsonPath, $utf8)
                    } else {
                        '{"state":"idle","logs":[],"history":[],"queue":[]}'
                    }
                    $bytes = $utf8.GetBytes($body)
                    $ctx.Response.StatusCode = 200
                    $ctx.Response.ContentType = 'application/json; charset=utf-8'
                    $ctx.Response.Headers.Set('Cache-Control', 'no-store, no-cache, must-revalidate')
                    $ctx.Response.ContentLength64 = $bytes.Length
                    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                } elseif ($path -eq '/' -or $path -eq '/index.html') {
                    $body = if (Test-Path -LiteralPath $HtmlPath) {
                        [System.IO.File]::ReadAllText($HtmlPath, $utf8)
                    } else {
                        '<!doctype html><html><body><h1>Dashboard introuvable</h1></body></html>'
                    }
                    $bytes = $utf8.GetBytes($body)
                    $ctx.Response.StatusCode = 200
                    $ctx.Response.ContentType = 'text/html; charset=utf-8'
                    $ctx.Response.Headers.Set('Cache-Control', 'no-store')
                    $ctx.Response.ContentLength64 = $bytes.Length
                    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                } else {
                    $bytes = $utf8.GetBytes('Not Found')
                    $ctx.Response.StatusCode = 404
                    $ctx.Response.ContentType = 'text/plain; charset=utf-8'
                    $ctx.Response.ContentLength64 = $bytes.Length
                    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                }
            } catch {
                # Ignore per-request socket errors
            } finally {
                try { $ctx.Response.OutputStream.Close() } catch {}
                try { $ctx.Response.Close() } catch {}
            }
        }
    }).AddArgument($listener).AddArgument($DashboardHtmlPath).AddArgument($StatusPath).AddArgument($stopSignal)

    $async = $ps.BeginInvoke()

    return [pscustomobject]@{
        Runspace    = $rs
        PowerShell  = $ps
        AsyncResult = $async
        Listener    = $listener
        Url         = $prefix
        StopSignal  = $stopSignal
    }
}

function Stop-DashboardServer {
    param($ServerHandle)
    if ($null -eq $ServerHandle) { return }
    try { $ServerHandle.StopSignal.Stop = $true } catch {}
    try {
        if ($null -ne $ServerHandle.Listener) {
            if ($ServerHandle.Listener.IsListening) { $ServerHandle.Listener.Stop() }
            $ServerHandle.Listener.Close()
        }
    } catch {}
    try {
        if ($null -ne $ServerHandle.PowerShell -and $null -ne $ServerHandle.AsyncResult) {
            [void]$ServerHandle.AsyncResult.AsyncWaitHandle.WaitOne(1500)
            $ServerHandle.PowerShell.Dispose()
        }
    } catch {}
    try {
        if ($null -ne $ServerHandle.Runspace) {
            $ServerHandle.Runspace.Close()
            $ServerHandle.Runspace.Dispose()
        }
    } catch {}
}

Export-ModuleMember -Function @(
    'New-PipelineStatusState',
    'Add-PipelineStatusLog',
    'Add-PipelineHistoryEntry',
    'Save-PipelineStatusAtomic',
    'Start-DashboardServer',
    'Stop-DashboardServer'
)
