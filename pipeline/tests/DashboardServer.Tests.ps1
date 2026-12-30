Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module "$PSScriptRoot/TestHarness.psm1" -Force
Import-Module "$PSScriptRoot/../modules/RecipeStore.psm1" -Force
Import-Module "$PSScriptRoot/../modules/DashboardServer.psm1" -Force

Describe 'DashboardServer' {
    $repoRoot = (Resolve-Path "$PSScriptRoot/../..").Path
    $htmlPath = Join-Path $repoRoot 'pipeline/dashboard/index.html'
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-dash-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null

    try {
        It 'bounds logs to 60 entries, history to 30 entries, and writes valid pipeline_status.json atomically' {
            $st = New-PipelineStatusState -WatchMode $true -OllamaModel 'qwen2.5:7b'
            for ($i = 1; $i -le 75; $i++) {
                Add-PipelineStatusLog -Status $st -Level 'info' -Message "Log #$i"
            }
            for ($j = 1; $j -le 40; $j++) {
                Add-PipelineHistoryEntry -Status $st -Entry ([ordered]@{
                    file = "book_$j.epub"; completedAtUtc = [DateTime]::UtcNow.ToString('o')
                    recipesExtracted = $j; photosMatched = 1; status = 'archived'
                })
            }

            $statusPath = Join-Path $tmp 'pipeline_status.json'
            Save-PipelineStatusAtomic -StatusPath $statusPath -Status $st

            $parsed = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($statusPath, [System.Text.Encoding]::UTF8)) -AsHashtable -Depth 10
            Assert-Equal $parsed.state 'idle'
            Assert-Equal $parsed.watchMode $true
            Assert-Equal $parsed.ollamaModel 'qwen2.5:7b'
            Assert-Equal @($parsed.logs).Count 60
            Assert-Equal @($parsed.history).Count 30
            Assert-Equal $parsed.logs[59].message 'Log #75'
            Assert-Equal $parsed.history[0].file 'book_40.epub'
        }

        It 'ships standalone ES2019 dashboard HTML with Verriere Botanique palette and minimal footer' {
            Assert-True (Test-Path -LiteralPath $htmlPath) "Missing $htmlPath"
            $html = [System.IO.File]::ReadAllText($htmlPath, [System.Text.Encoding]::UTF8)
            Assert-False ($html -match '<(?:script|link)\b[^>]*(?:src|href)\s*=\s*["'']https?://') 'Dashboard must not load external CDNs'
            Assert-True ($html.Contains('ThermoKetoMaisPasQue — Pipeline local')) 'Expected minimal footer'
            Assert-False ($html -match 'Arnaud B\.|GPL-3\.0') 'Must not mention author or license in dashboard UI'
            Assert-True ($html.Contains('#822F50') -or $html.Contains('#F8F5F1')) 'Expected Verriere Botanique palette'

            $m = [regex]::Match($html, '(?is)<script[^>]*>(.*?)</script>')
            Assert-True $m.Success 'Expected inline script tag'
            $js = $m.Groups[1].Value
            Assert-False ($js -match '\?\.' ) 'ES2019: optional chaining ?. is forbidden'
            Assert-False ($js -match '\?\?' ) 'ES2019: nullish coalescing ?? is forbidden'

            $jsc = '/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc'
            if (Test-Path -LiteralPath $jsc) {
                $jsFile = Join-Path $tmp 'dashboard_inline.js'
                [System.IO.File]::WriteAllText($jsFile, $js, [System.Text.UTF8Encoding]::new($false))
                $jscOut = & $jsc -e "checkSyntax('$jsFile'); print('ES2019_OK');" 2>&1
                Assert-Equal $LASTEXITCODE 0 "jsc syntax check failed: $($jscOut -join ' ')"
            }
        }

        It 'serves GET / and GET /status.json with Cache-Control: no-store and stops cleanly' {
            $statusPath = Join-Path $tmp 'live_status.json'
            $st = New-PipelineStatusState -WatchMode $false -OllamaModel 'qwen2.5:7b'
            $st.state = 'processing'
            Save-PipelineStatusAtomic -StatusPath $statusPath -Status $st

            # Pick an ephemeral free port
            $tcp = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
            $tcp.Start()
            $port = ([System.Net.IPEndPoint]$tcp.LocalEndpoint).Port
            $tcp.Stop()

            $srv = Start-DashboardServer -Port $port -DashboardHtmlPath $htmlPath -StatusPath $statusPath
            Assert-True ($null -ne $srv) 'Expected server handle'
            try {
                Start-Sleep -Milliseconds 250
                $http = [System.Net.Http.HttpClient]::new()
                try {
                    $r1 = $http.GetAsync("http://127.0.0.1:$port/").GetAwaiter().GetResult()
                    Assert-Equal ([int]$r1.StatusCode) 200
                    Assert-True ($r1.Content.Headers.ContentType.MediaType -eq 'text/html')

                    $r2 = $http.GetAsync("http://127.0.0.1:$port/status.json").GetAwaiter().GetResult()
                    Assert-Equal ([int]$r2.StatusCode) 200
                    Assert-True ($r2.Content.Headers.ContentType.MediaType -eq 'application/json')
                    Assert-True ($r2.Headers.CacheControl.NoStore) 'Expected Cache-Control: no-store'
                    $body = $r2.Content.ReadAsStringAsync().GetAwaiter().GetResult()
                    $parsed = ConvertFrom-Json -InputObject $body -AsHashtable
                    Assert-Equal $parsed.state 'processing'
                } finally {
                    $http.Dispose()
                }
            } finally {
                Stop-DashboardServer -ServerHandle $srv
            }
        }
    } finally {
        if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
