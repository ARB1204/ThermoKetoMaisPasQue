# ThermoKeto — Pure PowerShell/.NET EPUB text & photo candidate reader (zip + unpacked + wrapper).
# Copyright (c) 2026 Arnaud B. — Licensed under GNU GPL-3.0.

Set-StrictMode -Version Latest

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$script:SkipImgNameRegex = [regex]::new(
    '(?:^|/)(?:cover|titlepg|titlepage|logo|icon|banner|colophon|publisher|author|check|tip|warning|remember|technicalstuff|dollr|ad\d+|backcover|frontcover)\b',
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
)
$script:NoiseLineRegex = [regex]::new(
    '^(?:calories?|lipides?|glucides?|prot[eé]ines?|fibres?|cholest[eé]rol|sodium|sucres?|nutrition|valeurs?\s+nutrit|environ\s+\d+\s*k?cal|macros?\b|rendement|portions?|dur[eé]e|pr[eé]paration|temps\s+de|cuisson|repos|pour\s+\d|chapitre\s+\d|chapter\s+\d|figure\s+\d|http|www\.|tous\s+droits)',
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
)
$script:NonRecipeContextRegex = [regex]::new(
    '(?:pack\s+keto\s+vip|avant\s+de\s+commencer|principes?\s+de\s+la\s+c[eé]tose|table\s+des\s+mati[eè]res|sommaire|t[eé]l[eé]chargez|advertisement\s+page|standard\s+keto\s+diet\s+percentages|in\s+this\s+chapter)',
    [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
)

function Get-ImageDimensions {
    param([AllowNull()][byte[]]$Bytes)
    if ($null -eq $Bytes -or $Bytes.Length -lt 12) {
        return [pscustomobject]@{ Width = 0; Height = 0 }
    }

    # PNG
    if ($Bytes.Length -ge 24 -and $Bytes[0] -eq 0x89 -and $Bytes[1] -eq 0x50 -and $Bytes[2] -eq 0x4E -and $Bytes[3] -eq 0x47 -and
        $Bytes[12] -eq 0x49 -and $Bytes[13] -eq 0x48 -and $Bytes[14] -eq 0x44 -and $Bytes[15] -eq 0x52) {
        $w = ([int]$Bytes[16] -shl 24) -bor ([int]$Bytes[17] -shl 16) -bor ([int]$Bytes[18] -shl 8) -bor [int]$Bytes[19]
        $h = ([int]$Bytes[20] -shl 24) -bor ([int]$Bytes[21] -shl 16) -bor ([int]$Bytes[22] -shl 8) -bor [int]$Bytes[23]
        return [pscustomobject]@{ Width = $w; Height = $h }
    }

    # GIF
    if ($Bytes[0] -eq 0x47 -and $Bytes[1] -eq 0x49 -and $Bytes[2] -eq 0x46 -and $Bytes[3] -eq 0x38) {
        $w = [int]$Bytes[6] -bor ([int]$Bytes[7] -shl 8)
        $h = [int]$Bytes[8] -bor ([int]$Bytes[9] -shl 8)
        return [pscustomobject]@{ Width = $w; Height = $h }
    }

    # WebP
    if ($Bytes[0] -eq 0x52 -and $Bytes[1] -eq 0x49 -and $Bytes[2] -eq 0x46 -and $Bytes[3] -eq 0x46 -and
        $Bytes[8] -eq 0x57 -and $Bytes[9] -eq 0x45 -and $Bytes[10] -eq 0x42 -and $Bytes[11] -eq 0x50 -and $Bytes.Length -ge 25) {
        $chunk = [System.Text.Encoding]::ASCII.GetString($Bytes, 12, 4)
        if ($chunk -eq 'VP8X' -and $Bytes.Length -ge 30) {
            $w = 1 + ([int]$Bytes[24] -bor ([int]$Bytes[25] -shl 8) -bor ([int]$Bytes[26] -shl 16))
            $h = 1 + ([int]$Bytes[27] -bor ([int]$Bytes[28] -shl 8) -bor ([int]$Bytes[29] -shl 16))
            return [pscustomobject]@{ Width = $w; Height = $h }
        }
        if ($chunk -eq 'VP8 ' -and $Bytes.Length -ge 30 -and $Bytes[23] -eq 0x9D -and $Bytes[24] -eq 0x01 -and $Bytes[25] -eq 0x2A) {
            $w = ([int]$Bytes[26] -bor ([int]$Bytes[27] -shl 8)) -band 0x3FFF
            $h = ([int]$Bytes[28] -bor ([int]$Bytes[29] -shl 8)) -band 0x3FFF
            return [pscustomobject]@{ Width = $w; Height = $h }
        }
        if ($chunk -eq 'VP8L' -and $Bytes.Length -ge 25) {
            $bits = [uint32]$Bytes[21] -bor ([uint32]$Bytes[22] -shl 8) -bor ([uint32]$Bytes[23] -shl 16) -bor ([uint32]$Bytes[24] -shl 24)
            $w = [int](($bits -band 0x3FFF) + 1)
            $h = [int]((($bits -shr 14) -band 0x3FFF) + 1)
            return [pscustomobject]@{ Width = $w; Height = $h }
        }
    }

    # JPEG
    if ($Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xD8) {
        $i = 2
        $n = $Bytes.Length
        $sofMarkers = @(0xC0,0xC1,0xC2,0xC3,0xC5,0xC6,0xC7,0xC9,0xCA,0xCB,0xCD,0xCE,0xCF)
        while ($i + 4 -le $n) {
            if ($Bytes[$i] -ne 0xFF) { $i++; continue }
            while ($i -lt $n -and $Bytes[$i] -eq 0xFF) { $i++ }
            if ($i -ge $n) { break }
            $marker = $Bytes[$i]
            $i++
            if ($marker -in @(0xD8, 0xD9, 0x01) -or ($marker -ge 0xD0 -and $marker -le 0xD7)) { continue }
            if ($i + 2 -gt $n) { break }
            $segLen = ([int]$Bytes[$i] -shl 8) -bor [int]$Bytes[$i + 1]
            if ($segLen -lt 2 -or $i + $segLen -gt $n) { break }
            if ($sofMarkers -contains $marker) {
                if ($segLen -ge 7) {
                    $h = ([int]$Bytes[$i + 3] -shl 8) -bor [int]$Bytes[$i + 4]
                    $w = ([int]$Bytes[$i + 5] -shl 8) -bor [int]$Bytes[$i + 6]
                    return [pscustomobject]@{ Width = $w; Height = $h }
                }
                break
            }
            $i += $segLen
        }
    }

    return [pscustomobject]@{ Width = 0; Height = 0 }
}

function Normalize-PosixPath {
    param([string]$BaseDir, [string]$RelHref)
    $raw = if ($BaseDir) { "$BaseDir/$RelHref" } else { $RelHref }
    $raw = $raw.Replace('\', '/')
    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($seg in ($raw -split '/')) {
        if (-not $seg -or $seg -eq '.') { continue }
        if ($seg -eq '..') {
            if ($parts.Count -gt 0) { $parts.RemoveAt($parts.Count - 1) }
        } else {
            $parts.Add($seg)
        }
    }
    return ($parts -join '/')
}

function Get-PosixDirname {
    param([string]$Path)
    $idx = $Path.LastIndexOf('/')
    if ($idx -le 0) { return '' }
    return $Path.Substring(0, $idx)
}

function Get-PosixBasename {
    param([string]$Path)
    $idx = $Path.LastIndexOf('/')
    if ($idx -lt 0) { return $Path }
    return $Path.Substring($idx + 1)
}

function Open-EpubContainer {
    param([Parameter(Mandatory)][string]$EpubPath)
    if (-not (Test-Path -LiteralPath $EpubPath)) {
        throw [System.IO.FileNotFoundException]::new("EPUB not found: $EpubPath")
    }
    $item = Get-Item -LiteralPath $EpubPath
    if ($item.PSIsContainer) {
        $containerXml = Join-Path $EpubPath 'META-INF/container.xml'
        if (-not (Test-Path -LiteralPath $containerXml)) {
            $nested = @(Get-ChildItem -LiteralPath $EpubPath -File -Filter '*.epub' | Sort-Object Name)
            if ($nested.Count -gt 0) {
                return Open-EpubContainer -EpubPath $nested[0].FullName
            }
        }
        $rootFull = $item.FullName.TrimEnd('/\')
        $members = @(Get-ChildItem -LiteralPath $EpubPath -Recurse -File | ForEach-Object {
            $_.FullName.Substring($rootFull.Length + 1).Replace('\', '/')
        } | Sort-Object)
        return [pscustomobject]@{
            IsZip      = $false
            ZipArchive = $null
            RootDir    = $rootFull
            Members    = $members
        }
    }

    $zip = [System.IO.Compression.ZipFile]::OpenRead($EpubPath)
    $members = @($zip.Entries | Where-Object { -not $_.FullName.EndsWith('/') } | ForEach-Object { $_.FullName.Replace('\', '/') })
    return [pscustomobject]@{
        IsZip      = $true
        ZipArchive = $zip
        RootDir    = $null
        Members    = $members
    }
}

function Close-EpubContainer {
    param($Container)
    if ($null -ne $Container -and $Container.IsZip -and $null -ne $Container.ZipArchive) {
        $Container.ZipArchive.Dispose()
    }
}

function Read-EpubMemberBytes {
    param($Container, [string]$MemberPath)
    if (-not $Container.IsZip) {
        $full = Join-Path $Container.RootDir $MemberPath
        if (-not (Test-Path -LiteralPath $full)) { return $null }
        return ,[System.IO.File]::ReadAllBytes($full)
    }
    $entry = $Container.ZipArchive.GetEntry($MemberPath)
    if ($null -eq $entry) {
        $low = $MemberPath.ToLowerInvariant()
        foreach ($e in $Container.ZipArchive.Entries) {
            if ($e.FullName.Replace('\', '/').ToLowerInvariant() -eq $low) { $entry = $e; break }
        }
    }
    if ($null -eq $entry) { return $null }
    $ms = [System.IO.MemoryStream]::new()
    $st = $entry.Open()
    try {
        $st.CopyTo($ms)
        return ,$ms.ToArray()
    } finally {
        $st.Dispose()
        $ms.Dispose()
    }
}

function Parse-OpfSpine {
    param($Container)
    $opfPath = $null
    $containerBytes = Read-EpubMemberBytes -Container $Container -MemberPath 'META-INF/container.xml'
    if ($null -ne $containerBytes) {
        try {
            $xml = [xml]([System.Text.Encoding]::UTF8.GetString($containerBytes))
            $rf = $xml.SelectSingleNode("//*[local-name()='rootfile']")
            if ($null -ne $rf -and $rf.Attributes['full-path']) {
                $opfPath = $rf.Attributes['full-path'].Value
            }
        } catch {
            $opfPath = $null
        }
    }
    if (-not $opfPath) {
        foreach ($m in $Container.Members) {
            if ($m.ToLowerInvariant().EndsWith('.opf')) { $opfPath = $m; break }
        }
    }

    $ordered = [System.Collections.Generic.List[string]]::new()
    if ($opfPath) {
        $opfBytes = Read-EpubMemberBytes -Container $Container -MemberPath $opfPath
        if ($null -ne $opfBytes) {
            try {
                $opfXml = [xml]([System.Text.Encoding]::UTF8.GetString($opfBytes))
                $opfDir = Get-PosixDirname $opfPath
                $manifest = @{}
                foreach ($node in $opfXml.SelectNodes("//*[local-name()='item']")) {
                    $idAttr = $node.Attributes['id']
                    $hrefAttr = $node.Attributes['href']
                    if ($null -eq $idAttr -or $null -eq $hrefAttr) { continue }
                    $rawHref = [System.Uri]::UnescapeDataString(($hrefAttr.Value -split '#')[0])
                    $href = Normalize-PosixPath -BaseDir $opfDir -RelHref $rawHref
                    $mtype = if ($node.Attributes['media-type']) { $node.Attributes['media-type'].Value } else { '' }
                    $manifest[$idAttr.Value] = [pscustomobject]@{ Href = $href; MediaType = $mtype }
                }
                foreach ($ref in $opfXml.SelectNodes("//*[local-name()='itemref']")) {
                    $idrefAttr = $ref.Attributes['idref']
                    if ($null -eq $idrefAttr) { continue }
                    $entry = $manifest[$idrefAttr.Value]
                    if ($null -ne $entry) {
                        $lowHref = $entry.Href.ToLowerInvariant()
                        if ($entry.MediaType.ToLowerInvariant().Contains('html') -or $lowHref.EndsWith('.xhtml') -or $lowHref.EndsWith('.html') -or $lowHref.EndsWith('.htm')) {
                            $ordered.Add($entry.Href)
                        }
                    }
                }
            } catch {
                $ordered.Clear()
            }
        }
    }

    if ($ordered.Count -eq 0) {
        foreach ($m in ($Container.Members | Sort-Object)) {
            $low = $m.ToLowerInvariant()
            $base = Get-PosixBasename $m
            if (-not $base.StartsWith('.') -and ($low.EndsWith('.xhtml') -or $low.EndsWith('.html') -or $low.EndsWith('.htm'))) {
                $ordered.Add($m)
            }
        }
    }
    return ,[string[]]$ordered.ToArray()
}

function Convert-HtmlToPlainText {
    param([string]$Html)
    if ([string]::IsNullOrWhiteSpace($Html)) { return '' }
    $s = $Html
    $s = [regex]::Replace($s, '(?is)<(script|style|head|nav)\b[^>]*>.*?</\1>', ' ')
    $s = [regex]::Replace($s, '(?is)<!--.*?-->', ' ')
    $s = [regex]::Replace($s, '(?i)</?(?:p|div|br|li|tr|h[1-6]|section|article|header|footer|blockquote|dt|dd)\b[^>]*>', "`n")
    $s = [regex]::Replace($s, '(?s)<[^>]+>', ' ')
    $s = [System.Net.WebUtility]::HtmlDecode($s)

    $lines = [System.Collections.Generic.List[string]]::new()
    foreach ($rawLine in ($s -split "`r?`n")) {
        $clean = [regex]::Replace($rawLine, '[ \t\u00A0]+', ' ').Trim()
        if ($clean) {
            $lines.Add($clean)
        } elseif ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -ne '') {
            $lines.Add('')
        }
    }
    return ($lines -join "`n").Trim()
}

function Split-TextChunks {
    param([string]$Text, [int]$MaxChars = 2400, [int]$Overlap = 300)
    if ([string]::IsNullOrWhiteSpace($Text)) { return ,[string[]]@() }
    if ($Text.Length -le $MaxChars) { return ,[string[]]@($Text.Trim()) }

    $paras = @($Text -split "`n`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $chunks = [System.Collections.Generic.List[string]]::new()
    $current = ''

    foreach ($para in $paras) {
        if ($para.Length -gt $MaxChars) {
            if ($current) { $chunks.Add($current.Trim()); $current = '' }
            $start = 0
            while ($start -lt $para.Length) {
                $len = [math]::Min($MaxChars, $para.Length - $start)
                $chunks.Add($para.Substring($start, $len).Trim())
                if ($start + $len -ge $para.Length) { break }
                $start = [math]::Max($start + 1, ($start + $len) - $Overlap)
            }
            continue
        }

        $candidate = if ($current) { "$current`n`n$para" } else { $para }
        if ($candidate.Length -le $MaxChars) {
            $current = $candidate
        } else {
            if ($current) {
                $chunks.Add($current.Trim())
                $tail = if ($Overlap -gt 0 -and $current.Length -gt $Overlap) {
                    $current.Substring($current.Length - $Overlap).Trim()
                } elseif ($Overlap -gt 0) {
                    $current.Trim()
                } else { '' }
                if ($tail -and ($tail.Length + $para.Length + 2) -le ($MaxChars + $Overlap)) {
                    $current = "$tail`n`n$para"
                } else {
                    $current = $para
                }
            } else {
                $current = $para
            }
        }
    }
    if ($current.Trim()) { $chunks.Add($current.Trim()) }
    return ,[string[]]$chunks.ToArray()
}

function Get-EpubTextUnits {
    param(
        [Parameter(Mandatory)][string]$EpubPath,
        [int]$MaxChars = 2400,
        [int]$Overlap = 300
    )
    $container = Open-EpubContainer -EpubPath $EpubPath
    try {
        $spine = Parse-OpfSpine -Container $container
        $chunked = [System.Collections.Generic.List[object]]::new()

        foreach ($sp in $spine) {
            $bytes = Read-EpubMemberBytes -Container $container -MemberPath $sp
            if ($null -eq $bytes) { continue }
            $html = [System.Text.Encoding]::UTF8.GetString($bytes)
            $txt = Convert-HtmlToPlainText -Html $html
            if (-not $txt) { continue }
            $baseLabel = Get-PosixBasename $sp
            $chunks = Split-TextChunks -Text $txt -MaxChars $MaxChars -Overlap $Overlap
            for ($ci = 0; $ci -lt $chunks.Count; $ci++) {
                $lbl = if ($chunks.Count -gt 1) { "${baseLabel}#$($ci + 1)" } else { $baseLabel }
                $chunked.Add([pscustomobject]@{ Label = $lbl; Text = $chunks[$ci] })
            }
        }

        $total = $chunked.Count
        $units = [System.Collections.Generic.List[object]]::new($total)
        for ($i = 0; $i -lt $total; $i++) {
            $units.Add([pscustomobject]@{
                Index   = $i
                Total   = $total
                Label   = $chunked[$i].Label
                Text    = $chunked[$i].Text
                UsedOcr = $false
            })
        }
        return ,[object[]]$units.ToArray()
    } finally {
        Close-EpubContainer -Container $container
    }
}

function Get-TocAnchorTitles {
    param($Container)
    $anchors = @{}
    foreach ($m in $Container.Members) {
        if (-not $m.ToLowerInvariant().EndsWith('.ncx')) { continue }
        $bytes = Read-EpubMemberBytes -Container $Container -MemberPath $m
        if ($null -eq $bytes) { continue }
        try {
            $xml = [xml]([System.Text.Encoding]::UTF8.GetString($bytes))
            foreach ($nav in $xml.SelectNodes("//*[local-name()='navPoint']")) {
                $labelNode = $nav.SelectSingleNode(".//*[local-name()='text']")
                $contentNode = $nav.SelectSingleNode(".//*[local-name()='content']")
                if ($null -eq $labelNode -or $null -eq $contentNode -or -not $contentNode.Attributes['src']) { continue }
                $label = $labelNode.InnerText.Trim()
                $src = [System.Uri]::UnescapeDataString($contentNode.Attributes['src'].Value.Trim())
                if ($label -and $src.Contains('#')) {
                    $parts = $src -split '#', 2
                    $key = "$(Get-PosixBasename $parts[0].ToLowerInvariant())#$($parts[1])"
                    $anchors[$key] = $label
                }
            }
        } catch {
            continue
        }
    }

    $linkRe = [regex]::new('<a\b[^>]*href\s*=\s*["'']([^"''#]+#[^"'']+)["''][^>]*>(.*?)</a>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Singleline)
    foreach ($m in $Container.Members) {
        $low = $m.ToLowerInvariant()
        $base = Get-PosixBasename $low
        if (-not ($low.EndsWith('.xhtml') -or $low.EndsWith('.html') -or $low.EndsWith('.htm'))) { continue }
        if (-not ($base.Contains('toc') -or $base.Contains('nav'))) { continue }
        $bytes = Read-EpubMemberBytes -Container $Container -MemberPath $m
        if ($null -eq $bytes) { continue }
        $raw = [System.Text.Encoding]::UTF8.GetString($bytes)
        foreach ($match in $linkRe.Matches($raw)) {
            $href = [System.Uri]::UnescapeDataString($match.Groups[1].Value)
            $label = [regex]::Replace($match.Groups[2].Value, '<[^>]+>', ' ')
            $label = [regex]::Replace([System.Net.WebUtility]::HtmlDecode($label), '\s+', ' ').Trim()
            if (-not $label -or $label.Length -gt 120) { continue }
            $parts = $href -split '#', 2
            $key = "$(Get-PosixBasename $parts[0].ToLowerInvariant())#$($parts[1])"
            if (-not $anchors.ContainsKey($key)) { $anchors[$key] = $label }
        }
    }
    return $anchors
}

function Resolve-EpubMemberPath {
    param([string]$BaseDoc, [string]$RawSrc, [hashtable]$MemberLookup, [hashtable]$LowerLookup)
    $src = [System.Uri]::UnescapeDataString(($RawSrc -split '[#?]')[0]).Trim()
    if (-not $src -or $src -match '^(?:https?://|data:)') { return $null }
    $joined = Normalize-PosixPath -BaseDir (Get-PosixDirname $BaseDoc) -RelHref $src
    if ($MemberLookup.ContainsKey($joined)) { return $MemberLookup[$joined] }
    $low = $joined.ToLowerInvariant()
    if ($LowerLookup.ContainsKey($low)) { return $LowerLookup[$low] }
    $base = Get-PosixBasename $low
    $matches = @($LowerLookup.Keys | Where-Object { (Get-PosixBasename $_) -eq $base } | ForEach-Object { $LowerLookup[$_] })
    if ($matches.Count -eq 1) { return $matches[0] }
    return $null
}

function Select-NearbyTitle {
    param([string]$BeforeText, [string]$AfterText, [string]$AltText = '')
    $beforeLines = @($BeforeText -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $tailCount = [math]::Min(6, $beforeLines.Count)
    for ($i = $beforeLines.Count - 1; $i -ge ($beforeLines.Count - $tailCount); $i--) {
        $clean = [regex]::Replace($beforeLines[$i], '^\d+[\.\)\-:\s]+', '').Trim()
        if ($clean.Length -ge 3 -and $clean.Length -le 95 -and -not $script:NoiseLineRegex.IsMatch($clean)) {
            if ($clean -match ';\s*(?:lipides|glucides|prot[eé]ines|calories|sodium)') { continue }
            return $clean
        }
    }

    $afterLines = @($AfterText -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    for ($i = 0; $i -lt [math]::Min(4, $afterLines.Count); $i++) {
        $clean = [regex]::Replace($afterLines[$i], '^\d+[\.\)\-:\s]+', '').Trim()
        if ($clean.Length -ge 3 -and $clean.Length -le 95 -and -not $script:NoiseLineRegex.IsMatch($clean)) {
            if ($clean.ToLowerInvariant() -notmatch '^(?:ingrédients|ingredients|tu as besoin)') {
                return $clean
            }
        }
    }

    if ($AltText -and $AltText.Trim().ToLowerInvariant() -notin @('image','photo','illustration','img')) {
        return $AltText.Trim()
    }
    return ''
}

function Get-EpubPhotoCandidates {
    param(
        [Parameter(Mandatory)][string]$EpubPath,
        [Parameter(Mandatory)][string]$SourceName,
        [int]$MinWidth = 100,
        [int]$MinHeight = 80,
        [int]$MinBytes = 1500
    )
    $container = Open-EpubContainer -EpubPath $EpubPath
    try {
        $memberLookup = @{}
        $lowerLookup = @{}
        foreach ($m in $container.Members) {
            $memberLookup[$m] = $m
            $lowerLookup[$m.ToLowerInvariant()] = $m
        }

        $spine = Parse-OpfSpine -Container $container
        $anchorTitles = Get-TocAnchorTitles -Container $container

        $imgTagRe = [regex]::new('<img\b[^>]*>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        $srcAttrRe = [regex]::new('\bsrc\s*=\s*["'']([^"'']+)["'']', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        $altAttrRe = [regex]::new('\balt\s*=\s*["'']([^"'']+)["'']', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        $enclosingRe = [regex]::new('<(?:p|div|figure|section|h[1-6])\b([^>]*)>\s*$', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        $idAttrRe = [regex]::new('\bid\s*=\s*["'']([^"'']+)["'']', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        $classAttrRe = [regex]::new('\bclass\s*=\s*["'']([^"'']+)["'']', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)

        # Pass 1: Read spine docs and count image references across whole book
        $spineDocs = [System.Collections.Generic.List[object]]::new()
        $imgFreq = @{}
        foreach ($sp in $spine) {
            $bytes = Read-EpubMemberBytes -Container $container -MemberPath $sp
            if ($null -eq $bytes) { continue }
            $raw = [System.Text.Encoding]::UTF8.GetString($bytes)
            $spineDocs.Add([pscustomobject]@{ Member = $sp; Raw = $raw })
            foreach ($mImg in $imgTagRe.Matches($raw)) {
                $mSrc = $srcAttrRe.Match($mImg.Value)
                if (-not $mSrc.Success) { continue }
                $resolved = Resolve-EpubMemberPath -BaseDoc $sp -RawSrc $mSrc.Groups[1].Value -MemberLookup $memberLookup -LowerLookup $lowerLookup
                if ($resolved) {
                    $imgFreq[$resolved] = $(if ($imgFreq.ContainsKey($resolved)) { $imgFreq[$resolved] + 1 } else { 1 })
                }
            }
        }

        # Pass 2: Extract unique dish-like image candidates
        $candidates = [System.Collections.Generic.List[object]]::new()
        $seenMembers = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)

        foreach ($doc in $spineDocs) {
            $docBase = (Get-PosixBasename $doc.Member).ToLowerInvariant()
            if ($docBase.Contains('cover') -or $docBase.Contains('toc') -or $docBase.Contains('ad.')) { continue }
            $raw = $doc.Raw

            foreach ($mImg in $imgTagRe.Matches($raw)) {
                $tagStr = $mImg.Value
                $mSrc = $srcAttrRe.Match($tagStr)
                if (-not $mSrc.Success) { continue }
                $resolved = Resolve-EpubMemberPath -BaseDoc $doc.Member -RawSrc $mSrc.Groups[1].Value -MemberLookup $memberLookup -LowerLookup $lowerLookup
                if (-not $resolved -or $seenMembers.Contains($resolved)) { continue }
                if (($imgFreq[$resolved] ?? 0) -gt 2) { continue }
                if ($script:SkipImgNameRegex.IsMatch($resolved)) { continue }

                $prefixStart = [math]::Max(0, $mImg.Index - 160)
                $prefixSlice = $raw.Substring($prefixStart, $mImg.Index - $prefixStart)
                $enclosingAttrs = ''
                $mEnc = $enclosingRe.Match($prefixSlice)
                if ($mEnc.Success) {
                    $enclosingAttrs = $mEnc.Groups[1].Value
                    $mCls = $classAttrRe.Match($enclosingAttrs)
                    if ($mCls.Success) {
                        $classes = $mCls.Groups[1].Value.ToLowerInvariant() -split '\s+'
                        if ($classes | Where-Object { $_ -in @('imaget','imaged','imagedd','imageh','icon','logo') }) { continue }
                    }
                }

                $imgBytes = Read-EpubMemberBytes -Container $container -MemberPath $resolved
                if ($null -eq $imgBytes -or $imgBytes.Length -lt $MinBytes) { continue }
                $dims = Get-ImageDimensions -Bytes $imgBytes
                if ($dims.Width -lt $MinWidth -or $dims.Height -lt $MinHeight) { continue }
                $ratio = [double]$dims.Width / [double]$dims.Height
                if ($ratio -gt 3.2 -or $ratio -lt 0.32) { continue }

                $anchorTitle = ''
                foreach ($attrSrc in @($tagStr, $enclosingAttrs)) {
                    $mId = $idAttrRe.Match($attrSrc)
                    if ($mId.Success) {
                        $akey = "$docBase#$($mId.Groups[1].Value)"
                        if ($anchorTitles.ContainsKey($akey)) { $anchorTitle = $anchorTitles[$akey]; break }
                    }
                }
                if (-not $anchorTitle) {
                    $asStart = [math]::Max(0, $mImg.Index - 4000)
                    $asSlice = $raw.Substring($asStart, $mImg.Index - $asStart)
                    $prevIds = $idAttrRe.Matches($asSlice)
                    for ($pi = $prevIds.Count - 1; $pi -ge 0; $pi--) {
                        $akey = "$docBase#$($prevIds[$pi].Groups[1].Value)"
                        if ($anchorTitles.ContainsKey($akey)) { $anchorTitle = $anchorTitles[$akey]; break }
                    }
                }

                $beforeStart = [math]::Max(0, $mImg.Index - 1200)
                $beforeText = Convert-HtmlToPlainText -Html $raw.Substring($beforeStart, $mImg.Index - $beforeStart)
                $afterStart = $mImg.Index + $mImg.Length
                $afterLen = [math]::Min(1200, $raw.Length - $afterStart)
                $afterText = Convert-HtmlToPlainText -Html $raw.Substring($afterStart, $afterLen)
                $mAlt = $altAttrRe.Match($tagStr)
                $altText = if ($mAlt.Success) { [System.Net.WebUtility]::HtmlDecode($mAlt.Groups[1].Value) } else { '' }

                $nearbyText = "$beforeText`n$afterText".Trim()
                if ($script:NonRecipeContextRegex.IsMatch($nearbyText)) { continue }

                $nearbyTitle = if ($anchorTitle) { $anchorTitle } else { Select-NearbyTitle -BeforeText $beforeText -AfterText $afterText -AltText $altText }
                [void]$seenMembers.Add($resolved)

                $candidates.Add([pscustomobject]@{
                    SourceName  = $SourceName
                    MemberName  = $resolved
                    ImageBytes  = $imgBytes
                    Width       = $dims.Width
                    Height      = $dims.Height
                    NearbyTitle = $nearbyTitle
                    NearbyText  = if ($nearbyText.Length -gt 1200) { $nearbyText.Substring(0, 1200) } else { $nearbyText }
                })
            }
        }

        return ,[object[]]$candidates.ToArray()
    } finally {
        Close-EpubContainer -Container $container
    }
}

Export-ModuleMember -Function @(
    'Get-ImageDimensions',
    'Get-EpubTextUnits',
    'Get-EpubPhotoCandidates'
)
