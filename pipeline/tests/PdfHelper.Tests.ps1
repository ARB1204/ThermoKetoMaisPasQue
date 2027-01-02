Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module "$PSScriptRoot/TestHarness.psm1" -Force

function New-SyntheticPdf {
    param([Parameter(Mandatory)][string]$Path)
    $s1 = "BT /F1 14 Tf 50 720 Td (Veloute de brocoli Thermomix) Tj 0 -24 Td (Ingredients: 500 g brocoli, 400 ml eau, 20 g beurre, sel, poivre) Tj 0 -24 Td (Preparation: cuire 15 min a 100 C vitesse 1 puis mixer 30 sec vitesse 8.) Tj ET"
    $s2 = "BT /F1 14 Tf 50 720 Td (Saumon vapeur au Varoma) Tj 0 -24 Td (Ingredients: 4 paves de saumon, 500 ml eau, 1 citron, aneth frais) Tj 0 -24 Td (Preparation: cuire 18 min temperature Varoma vitesse 1.) Tj ET"

    $objects = @(
        "1 0 obj`n<< /Type /Catalog /Pages 2 0 R >>`nendobj`n",
        "2 0 obj`n<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>`nendobj`n",
        "3 0 obj`n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R >>`nendobj`n",
        "4 0 obj`n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 7 0 R >>`nendobj`n",
        "5 0 obj`n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>`nendobj`n",
        "6 0 obj`n<< /Length $($s1.Length) >>`nstream`n$s1`nendstream`nendobj`n",
        "7 0 obj`n<< /Length $($s2.Length) >>`nstream`n$s2`nendstream`nendobj`n"
    )

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("%PDF-1.4`n")
    $offsets = [System.Collections.Generic.List[int]]::new()
    foreach ($obj in $objects) {
        $offsets.Add($sb.Length)
        [void]$sb.Append($obj)
    }
    $xrefPos = $sb.Length
    [void]$sb.Append("xref`n0 $($objects.Count + 1)`n0000000000 65535 f `n")
    foreach ($off in $offsets) {
        [void]$sb.Append(("{0:D10} 00000 n `n" -f $off))
    }
    [void]$sb.Append("trailer`n<< /Size $($objects.Count + 1) /Root 1 0 R >>`nstartxref`n$xrefPos`n%%EOF`n")
    [System.IO.File]::WriteAllBytes($Path, [System.Text.Encoding]::ASCII.GetBytes($sb.ToString()))
}

Describe 'PdfHelper' {
    $repoRoot = (Resolve-Path "$PSScriptRoot/../..").Path
    $swiftSource = Join-Path $repoRoot 'pipeline/pdf_helper.swift'
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tk-pdf-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $binPath = Join-Path $tmp 'pdf_helper'
    $samplePdf = Join-Path $tmp 'sample.pdf'
    New-SyntheticPdf -Path $samplePdf

    try {
        It 'compiles pipeline/pdf_helper.swift cleanly with swiftc -O' {
            Assert-True (Test-Path -LiteralPath $swiftSource) "Expected $swiftSource to exist"
            $out = & swiftc -O -module-cache-path /tmp/swift-module-cache $swiftSource -o $binPath 2>&1
            Assert-Equal $LASTEXITCODE 0 "swiftc failed: $($out -join ' ')"
            Assert-True (Test-Path -LiteralPath $binPath) 'Compiled pdf_helper binary missing'
        }

        It 'returns exact pageCount via info subcommand' {
            $json = (& $binPath info $samplePdf) -join "`n"
            Assert-Equal $LASTEXITCODE 0
            $parsed = ConvertFrom-Json -InputObject $json -AsHashtable
            Assert-Equal $parsed.pageCount 2
        }

        It 'extracts native text for requested pages via extract-text' {
            $json = (& $binPath extract-text $samplePdf '1-2') -join "`n"
            Assert-Equal $LASTEXITCODE 0
            $parsed = ConvertFrom-Json -InputObject $json -AsHashtable
            Assert-True ($parsed.pages['1'] -match 'Veloute de brocoli') 'Page 1 text missing'
            Assert-True ($parsed.pages['2'] -match 'Saumon vapeur') 'Page 2 text missing'
            Assert-Equal @($parsed.ocrPages).Count 0
            Assert-Equal $parsed.errors.Count 0
        }

        It 'exits non-zero for missing or unreadable PDF' {
            $missing = Join-Path $tmp 'does-not-exist.pdf'
            & $binPath info $missing 2>$null | Out-Null
            Assert-True ($LASTEXITCODE -ne 0) 'Expected non-zero exit for missing file'
        }

        It 'returns valid candidates JSON array via extract-photos on text PDF' {
            $photosOut = Join-Path $tmp 'photos_out'
            $json = (& $binPath extract-photos $samplePdf $photosOut) -join "`n"
            Assert-Equal $LASTEXITCODE 0
            $parsed = ConvertFrom-Json -InputObject $json -AsHashtable
            Assert-True ($parsed.Contains('candidates')) 'Expected candidates key'
            Assert-True ($parsed.Contains('errors')) 'Expected errors key'
            Assert-Equal @($parsed.candidates).Count 0
        }

        It 'extracts embedded DeviceGray PDF image respecting /ColorSpace (Important #5)' {
            $grayPdf = Join-Path $tmp 'gray_photo.pdf'
            $w = 120; $h = 100
            $rawPixels = [byte[]]::new($w * $h)
            for ($i = 0; $i -lt $rawPixels.Length; $i++) { $rawPixels[$i] = [byte](($i % 200) + 20) }
            $pageText = "BT /F1 14 Tf 50 720 Td (Veloute de champignons Thermomix) Tj 0 -24 Td (Ingredients: 500 g champignons, 400 ml eau, 30 g beurre) Tj ET`nq 200 0 0 160 50 400 cm /Im1 Do Q"

            $ms = [System.IO.MemoryStream]::new()
            $writeAscii = { param([string]$s) $b = [System.Text.Encoding]::ASCII.GetBytes($s); $ms.Write($b, 0, $b.Length) }
            & $writeAscii "%PDF-1.4`n"
            $offs = [System.Collections.Generic.List[int]]::new()
            $addObj = { param([string]$body) $offs.Add([int]$ms.Position); & $writeAscii $body }
            & $addObj "1 0 obj`n<< /Type /Catalog /Pages 2 0 R >>`nendobj`n"
            & $addObj "2 0 obj`n<< /Type /Pages /Kids [3 0 R] /Count 1 >>`nendobj`n"
            & $addObj "3 0 obj`n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> /XObject << /Im1 6 0 R >> >> /Contents 5 0 R >>`nendobj`n"
            & $addObj "4 0 obj`n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>`nendobj`n"
            & $addObj "5 0 obj`n<< /Length $($pageText.Length) >>`nstream`n$pageText`nendstream`nendobj`n"
            $offs.Add([int]$ms.Position)
            & $writeAscii "6 0 obj`n<< /Type /XObject /Subtype /Image /Width $w /Height $h /ColorSpace /DeviceGray /BitsPerComponent 8 /Length $($rawPixels.Length) >>`nstream`n"
            $ms.Write($rawPixels, 0, $rawPixels.Length)
            & $writeAscii "`nendstream`nendobj`n"
            $xrefPos = [int]$ms.Position
            & $writeAscii "xref`n0 $($offs.Count + 1)`n0000000000 65535 f `n"
            foreach ($o in $offs) { & $writeAscii ("{0:D10} 00000 n `n" -f $o) }
            & $writeAscii "trailer`n<< /Size $($offs.Count + 1) /Root 1 0 R >>`nstartxref`n$xrefPos`n%%EOF`n"
            [System.IO.File]::WriteAllBytes($grayPdf, $ms.ToArray())
            $ms.Dispose()

            $photosOut2 = Join-Path $tmp 'photos_gray_out'
            $json2 = (& $binPath extract-photos $grayPdf $photosOut2) -join "`n"
            Assert-Equal $LASTEXITCODE 0
            $parsed2 = ConvertFrom-Json -InputObject $json2 -AsHashtable
            Assert-Equal @($parsed2.candidates).Count 1
            Assert-Equal $parsed2.candidates[0].w 120
            Assert-Equal $parsed2.candidates[0].h 100
        }

        It 'skips URL and section headers in pickNearbyTitleHint and strips multi-level section numbers' {
            $urlPdf = Join-Path $tmp 'url_header_photo.pdf'
            $w = 120; $h = 100
            $rawPixels = [byte[]]::new($w * $h)
            for ($i = 0; $i -lt $rawPixels.Length; $i++) { $rawPixels[$i] = [byte](($i % 200) + 20) }
            $pageText = "BT /F1 12 Tf 50 760 Td (http://www.cuisine-du-bonheur.fr) Tj 0 -20 Td (1.2 Guacamole) Tj 0 -20 Td (Ingredients) Tj 0 -20 Td (4 avocats, 1 citron vert, Tabasco, sel) Tj ET`nq 120 0 0 100 50 500 cm /Im1 Do Q"

            $ms = [System.IO.MemoryStream]::new()
            $writeAscii = { param([string]$s) $b = [System.Text.Encoding]::ASCII.GetBytes($s); $ms.Write($b, 0, $b.Length) }
            & $writeAscii "%PDF-1.4`n"
            $offs = [System.Collections.Generic.List[int]]::new()
            $addObj = { param([string]$body) $offs.Add([int]$ms.Position); & $writeAscii $body }
            & $addObj "1 0 obj`n<< /Type /Catalog /Pages 2 0 R >>`nendobj`n"
            & $addObj "2 0 obj`n<< /Type /Pages /Kids [3 0 R] /Count 1 >>`nendobj`n"
            & $addObj "3 0 obj`n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> /XObject << /Im1 6 0 R >> >> /Contents 5 0 R >>`nendobj`n"
            & $addObj "4 0 obj`n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>`nendobj`n"
            & $addObj "5 0 obj`n<< /Length $($pageText.Length) >>`nstream`n$pageText`nendstream`nendobj`n"
            $offs.Add([int]$ms.Position)
            & $writeAscii "6 0 obj`n<< /Type /XObject /Subtype /Image /Width $w /Height $h /ColorSpace /DeviceGray /BitsPerComponent 8 /Length $($rawPixels.Length) >>`nstream`n"
            $ms.Write($rawPixels, 0, $rawPixels.Length)
            & $writeAscii "`nendstream`nendobj`n"
            $xrefPos = [int]$ms.Position
            & $writeAscii "xref`n0 $($offs.Count + 1)`n0000000000 65535 f `n"
            foreach ($o in $offs) { & $writeAscii ("{0:D10} 00000 n `n" -f $o) }
            & $writeAscii "trailer`n<< /Size $($offs.Count + 1) /Root 1 0 R >>`nstartxref`n$xrefPos`n%%EOF`n"
            [System.IO.File]::WriteAllBytes($urlPdf, $ms.ToArray())
            $ms.Dispose()

            $photosOut3 = Join-Path $tmp 'photos_url_out'
            $json3 = (& $binPath extract-photos $urlPdf $photosOut3) -join "`n"
            Assert-Equal $LASTEXITCODE 0
            $parsed3 = ConvertFrom-Json -InputObject $json3 -AsHashtable
            Assert-Equal @($parsed3.candidates).Count 1
            Assert-Equal $parsed3.candidates[0].titleHints 'Guacamole'
        }

        It 'skips country headers, Spanish timing lines, and ingredient lines to find the recipe title' {
            $esPdf = Join-Path $tmp 'es_header_photo.pdf'
            $w = 120; $h = 100
            $rawPixels = [byte[]]::new($w * $h)
            for ($i = 0; $i -lt $rawPixels.Length; $i++) { $rawPixels[$i] = [byte](($i % 180) + 30) }
            $pageText = "BT /F1 12 Tf 50 760 Td (22 ITALIE) Tj 0 -18 Td (TIEMPO CON THERMOMIX: 40 M) Tj 0 -18 Td ((para 4 personas)) Tj 0 -18 Td (150 g de acelga) Tj 0 -18 Td (Arroz con acelgas) Tj 0 -18 Td (1 Ponga en el vaso las acelgas y trocee) Tj ET`nq 120 0 0 100 50 400 cm /Im1 Do Q"

            $ms = [System.IO.MemoryStream]::new()
            $writeAscii = { param([string]$s) $b = [System.Text.Encoding]::ASCII.GetBytes($s); $ms.Write($b, 0, $b.Length) }
            & $writeAscii "%PDF-1.4`n"
            $offs = [System.Collections.Generic.List[int]]::new()
            $addObj = { param([string]$body) $offs.Add([int]$ms.Position); & $writeAscii $body }
            & $addObj "1 0 obj`n<< /Type /Catalog /Pages 2 0 R >>`nendobj`n"
            & $addObj "2 0 obj`n<< /Type /Pages /Kids [3 0 R] /Count 1 >>`nendobj`n"
            & $addObj "3 0 obj`n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> /XObject << /Im1 6 0 R >> >> /Contents 5 0 R >>`nendobj`n"
            & $addObj "4 0 obj`n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>`nendobj`n"
            & $addObj "5 0 obj`n<< /Length $($pageText.Length) >>`nstream`n$pageText`nendstream`nendobj`n"
            $offs.Add([int]$ms.Position)
            & $writeAscii "6 0 obj`n<< /Type /XObject /Subtype /Image /Width $w /Height $h /ColorSpace /DeviceGray /BitsPerComponent 8 /Length $($rawPixels.Length) >>`nstream`n"
            $ms.Write($rawPixels, 0, $rawPixels.Length)
            & $writeAscii "`nendstream`nendobj`n"
            $xrefPos = [int]$ms.Position
            & $writeAscii "xref`n0 $($offs.Count + 1)`n0000000000 65535 f `n"
            foreach ($o in $offs) { & $writeAscii ("{0:D10} 00000 n `n" -f $o) }
            & $writeAscii "trailer`n<< /Size $($offs.Count + 1) /Root 1 0 R >>`nstartxref`n$xrefPos`n%%EOF`n"
            [System.IO.File]::WriteAllBytes($esPdf, $ms.ToArray())
            $ms.Dispose()

            $photosOut4 = Join-Path $tmp 'photos_es_out'
            $json4 = (& $binPath extract-photos $esPdf $photosOut4) -join "`n"
            Assert-Equal $LASTEXITCODE 0
            $parsed4 = ConvertFrom-Json -InputObject $json4 -AsHashtable
            Assert-Equal @($parsed4.candidates).Count 1
            Assert-Equal $parsed4.candidates[0].titleHints 'Arroz con acelgas'
        }
    } finally {
        if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
