Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

Import-Module "$PSScriptRoot/TestHarness.psm1" -Force
Import-Module "$PSScriptRoot/../modules/EpubReader.psm1" -Force

function New-FakePngBytes {
    param([int]$Width, [int]$Height, [int]$TotalSize = 2048)
    $bytes = [byte[]]::new([math]::Max(64, $TotalSize))
    # PNG signature
    $sig = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
    [Array]::Copy($sig, 0, $bytes, 0, 8)
    # IHDR length (13) + 'IHDR'
    $bytes[11] = 13
    $bytes[12] = [byte][char]'I'; $bytes[13] = [byte][char]'H'; $bytes[14] = [byte][char]'D'; $bytes[15] = [byte][char]'R'
    # Big-endian width & height
    $bytes[16] = [byte](($Width -shr 24) -band 0xFF)
    $bytes[17] = [byte](($Width -shr 16) -band 0xFF)
    $bytes[18] = [byte](($Width -shr 8) -band 0xFF)
    $bytes[19] = [byte]($Width -band 0xFF)
    $bytes[20] = [byte](($Height -shr 24) -band 0xFF)
    $bytes[21] = [byte](($Height -shr 16) -band 0xFF)
    $bytes[22] = [byte](($Height -shr 8) -band 0xFF)
    $bytes[23] = [byte]($Height -band 0xFF)
    return $bytes
}

function New-SyntheticEpubTree {
    param([Parameter(Mandatory)][string]$DirPath)
    New-Item -ItemType Directory -Path (Join-Path $DirPath 'META-INF') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $DirPath 'OEBPS/images') -Force | Out-Null

    $container = @'
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
'@
    $opf = @'
<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
  </spine>
</package>
'@
    $ncx = @'
<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="n1"><navLabel><text>Velouté de brocoli céto</text></navLabel><content src="ch1.xhtml#rec1"/></navPoint>
  </navMap>
</ncx>
'@
    $ch1 = @'
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Chapitre 1</title><style>body{color:red;}</style><script>var x=1;</script></head>
<body>
  <h1 id="rec1">Velouté de brocoli céto</h1>
  <img src="images/dish1.png" alt="photo"/>
  <p>Ingrédients : 500 g brocoli, 400 ml eau, 30 g beurre.</p>
  <p>Préparation : cuire 15 min à 100°C vitesse 1, puis mixer 30 sec vitesse 8.</p>
  <img src="images/badge.png" alt="badge"/>
  <img src="images/badge.png" alt="badge"/>
</body></html>
'@
    $longPara = ('Etape de cuisson cétogène détaillée au Thermomix TM6 avec beurre et herbes fraîches. ' * 25)
    $ch2 = @"
<html xmlns="http://www.w3.org/1999/xhtml"><body>
  <h2>Saumon vapeur Varoma</h2>
  <img src="images/badge.png" alt="badge"/>
  <p>$longPara</p>
  <p>$longPara</p>
</body></html>
"@

    [System.IO.File]::WriteAllText((Join-Path $DirPath 'META-INF/container.xml'), $container)
    [System.IO.File]::WriteAllText((Join-Path $DirPath 'OEBPS/content.opf'), $opf)
    [System.IO.File]::WriteAllText((Join-Path $DirPath 'OEBPS/toc.ncx'), $ncx)
    [System.IO.File]::WriteAllText((Join-Path $DirPath 'OEBPS/ch1.xhtml'), $ch1)
    [System.IO.File]::WriteAllText((Join-Path $DirPath 'OEBPS/ch2.xhtml'), $ch2)
    [System.IO.File]::WriteAllBytes((Join-Path $DirPath 'OEBPS/images/dish1.png'), (New-FakePngBytes -Width 400 -Height 300 -TotalSize 2400))
    [System.IO.File]::WriteAllBytes((Join-Path $DirPath 'OEBPS/images/badge.png'), (New-FakePngBytes -Width 120 -Height 120 -TotalSize 2000))
}

Describe 'EpubReader' {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-epub-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null

    $unpackedDir = Join-Path $tmp 'BookUnpacked.epub'
    New-SyntheticEpubTree -DirPath $unpackedDir

    $zipEpub = Join-Path $tmp 'BookZipped.epub'
    [System.IO.Compression.ZipFile]::CreateFromDirectory($unpackedDir, $zipEpub)

    $wrapperDir = Join-Path $tmp 'BookWrapper.epub'
    New-Item -ItemType Directory -Path $wrapperDir -Force | Out-Null
    Copy-Item -LiteralPath $zipEpub -Destination (Join-Path $wrapperDir 'InnerBook.epub')

    try {
        It 'parses PNG dimensions accurately' {
            $png = New-FakePngBytes -Width 640 -Height 480
            $dims = Get-ImageDimensions -Bytes $png
            Assert-Equal $dims.Width 640
            Assert-Equal $dims.Height 480
        }

        It 'reads zipped EPUB spine in order, strips style/script, and chunks long chapters' {
            $units = Get-EpubTextUnits -EpubPath $zipEpub -MaxChars 1200 -Overlap 150
            Assert-True ($units.Count -ge 3) "Expected at least 3 units after chunking ch2, got $($units.Count)"
            Assert-True ($units[0].Text -match 'Velouté de brocoli') 'Chapter 1 text missing'
            Assert-False ($units[0].Text -match 'color:red') 'Style content leaked'
            Assert-False ($units[0].Text -match 'var x=1') 'Script content leaked'
            Assert-Equal $units[0].Index 0
            Assert-Equal $units[0].Total $units.Count
        }

        It 'extracts unique dish photo candidate and filters repeated badge image' {
            $cands = Get-EpubPhotoCandidates -EpubPath $zipEpub -SourceName 'BookZipped'
            Assert-Equal $cands.Count 1
            Assert-Equal $cands[0].Width 400
            Assert-Equal $cands[0].Height 300
            Assert-True ($cands[0].NearbyTitle -match 'Velouté de brocoli') "Unexpected title: $($cands[0].NearbyTitle)"
        }

        It 'supports unpacked Apple Books .epub directories and wrapper .epub folders (Review Focus #2)' {
            $u1 = Get-EpubTextUnits -EpubPath $unpackedDir -MaxChars 2400
            $c1 = Get-EpubPhotoCandidates -EpubPath $unpackedDir -SourceName 'Unpacked'
            Assert-True ($u1.Count -ge 2)
            Assert-Equal $c1.Count 1

            $u2 = Get-EpubTextUnits -EpubPath $wrapperDir -MaxChars 2400
            $c2 = Get-EpubPhotoCandidates -EpubPath $wrapperDir -SourceName 'Wrapper'
            Assert-Equal $u2.Count $u1.Count
            Assert-Equal $c2.Count 1
        }

        It 'throws InvalidDataException on corrupt EPUB archive' {
            $bad = Join-Path $tmp 'corrupt.epub'
            [System.IO.File]::WriteAllText($bad, 'not a valid zip archive')
            Assert-Throws { Get-EpubTextUnits -EpubPath $bad }
        }
    } finally {
        if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
