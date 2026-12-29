// ThermoKeto — Native macOS Scanned PDF Photo Detector & Cropper (PDFKit + Apple Vision).
// Copyright (c) 2026 Arnaud B. — Licensed under GNU GPL-3.0.

import Foundation
import PDFKit
import Vision
import CoreGraphics
import ImageIO

func writeStderr(_ message: String) {
    if let data = (message + "\n").data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
}

func parsePageSpec(_ spec: String) -> [Int]? {
    var result: [Int] = []
    var seen = Set<Int>()
    let parts = spec.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    if parts.isEmpty { return nil }
    for part in parts {
        if part.contains("-") {
            let bounds = part.split(separator: "-", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard bounds.count == 2, let start = Int(bounds[0]), let end = Int(bounds[1]), start <= end else {
                return nil
            }
            for p in start...end where !seen.contains(p) {
                seen.insert(p)
                result.append(p)
            }
        } else {
            guard let p = Int(part) else { return nil }
            if !seen.contains(p) {
                seen.insert(p)
                result.append(p)
            }
        }
    }
    return result
}

func renderPDFPage(_ page: PDFPage, dpi: CGFloat) -> CGImage? {
    let bounds = page.bounds(for: .mediaBox)
    guard bounds.width > 0, bounds.height > 0 else { return nil }
    let rotation = ((page.rotation % 360) + 360) % 360
    let pageW = (rotation == 90 || rotation == 270) ? bounds.height : bounds.width
    let pageH = (rotation == 90 || rotation == 270) ? bounds.width : bounds.height

    let baseScale = dpi / 72.0
    let maxEdge: CGFloat = 2400.0
    let rawW = pageW * baseScale
    let rawH = pageH * baseScale
    let clampRatio = min(1.0, maxEdge / max(rawW, rawH))
    let scale = baseScale * clampRatio
    let width = max(1, Int(ceil(pageW * scale)))
    let height = max(1, Int(ceil(pageH * scale)))

    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
              data: nil,
              width: width,
              height: height,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: colorSpace,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          )
    else {
        return nil
    }

    ctx.setFillColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.scaleBy(x: scale, y: scale)
    if let cgPage = page.pageRef {
        ctx.concatenate(page.transform(for: .mediaBox))
        ctx.drawPDFPage(cgPage)
    } else {
        ctx.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
        page.draw(with: .mediaBox, to: ctx)
    }
    return ctx.makeImage()
}

struct TextBox {
    let text: String
    // Normalized top-left coordinates: x in [0,1], y in [0,1] (0 = top of page)
    let x: CGFloat
    let y: CGFloat
    let w: CGFloat
    let h: CGFloat
}

func recognizeTextBoxes(in image: CGImage) throws -> (String, [TextBox]) {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.recognitionLanguages = ["fr-FR", "en-US", "es-ES"]

    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    try handler.perform([request])

    guard let observations = request.results, !observations.isEmpty else {
        return ("", [])
    }

    let byY = observations.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
    var lineGroups: [[VNRecognizedTextObservation]] = []
    var currentGroup: [VNRecognizedTextObservation] = []
    var anchorY: CGFloat? = nil

    for obs in byY {
        let y = obs.boundingBox.midY
        if let prevY = anchorY, abs(prevY - y) <= 0.012 {
            currentGroup.append(obs)
        } else {
            if !currentGroup.isEmpty {
                lineGroups.append(currentGroup)
            }
            currentGroup = [obs]
            anchorY = y
        }
    }
    if !currentGroup.isEmpty {
        lineGroups.append(currentGroup)
    }

    var lines: [String] = []
    var boxes: [TextBox] = []
    for group in lineGroups {
        let sortedLine = group.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        var parts: [String] = []
        for obs in sortedLine {
            if let s = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                parts.append(s)
                let bb = obs.boundingBox
                // Convert Vision bottom-left origin to top-left origin
                boxes.append(TextBox(
                    text: s,
                    x: bb.minX,
                    y: max(0.0, 1.0 - bb.maxY),
                    w: bb.width,
                    h: bb.height
                ))
            }
        }
        if !parts.isEmpty {
            lines.append(parts.joined(separator: " "))
        }
    }
    return (lines.joined(separator: "\n"), boxes)
}

struct GridAnalysis {
    let cols: Int
    let rows: Int
    let colorful: [Bool]
    let nonWhite: [Bool]
    let colorfulRatio: Double
    let nonWhiteRatio: Double
}

func analyzeImageGrid(_ image: CGImage, cols: Int = 48, rows: Int = 64) -> GridAnalysis? {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    var pixels = [UInt8](repeating: 255, count: cols * rows * 4)
    guard let ctx = CGContext(
        data: &pixels,
        width: cols,
        height: rows,
        bitsPerComponent: 8,
        bytesPerRow: cols * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        return nil
    }
    ctx.interpolationQuality = .medium
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: cols, height: rows))

    var colorful = [Bool](repeating: false, count: cols * rows)
    var nonWhite = [Bool](repeating: false, count: cols * rows)
    var cCount = 0
    var nwCount = 0

    for idx in 0..<(cols * rows) {
        let base = idx * 4
        let r = Int(pixels[base])
        let g = Int(pixels[base + 1])
        let b = Int(pixels[base + 2])
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let sat = maxC - minC
        let isColorful = sat >= 20
        let isNonWhite = (r < 238 || g < 238 || b < 238)
        colorful[idx] = isColorful
        nonWhite[idx] = isNonWhite
        if isColorful { cCount += 1 }
        if isNonWhite { nwCount += 1 }
    }

    let total = Double(cols * rows)
    return GridAnalysis(
        cols: cols,
        rows: rows,
        colorful: colorful,
        nonWhite: nonWhite,
        colorfulRatio: Double(cCount) / total,
        nonWhiteRatio: Double(nwCount) / total
    )
}

func regionStats(_ grid: GridAnalysis, x0: Int, y0: Int, x1: Int, y1: Int) -> (Double, Double) {
    let cx0 = max(0, min(grid.cols - 1, x0))
    let cx1 = max(cx0 + 1, min(grid.cols, x1))
    let cy0 = max(0, min(grid.rows - 1, y0))
    let cy1 = max(cy0 + 1, min(grid.rows, y1))
    var c = 0
    var nw = 0
    var tot = 0
    for y in cy0..<cy1 {
        for x in cx0..<cx1 {
            let i = y * grid.cols + x
            if grid.colorful[i] { c += 1 }
            if grid.nonWhite[i] { nw += 1 }
            tot += 1
        }
    }
    if tot == 0 { return (0, 0) }
    return (Double(c) / Double(tot), Double(nw) / Double(tot))
}

func trimmedNormalizedRect(_ grid: GridAnalysis, x0: Int, y0: Int, x1: Int, y1: Int) -> CGRect {
    var top = y0
    var bottom = y1 - 1
    var left = x0
    var right = x1 - 1

    func rowNonWhiteRatio(_ y: Int) -> Double {
        var nw = 0
        for x in left...right {
            if grid.nonWhite[y * grid.cols + x] { nw += 1 }
        }
        return Double(nw) / Double(max(1, right - left + 1))
    }
    func colNonWhiteRatio(_ x: Int) -> Double {
        var nw = 0
        for y in top...bottom {
            if grid.nonWhite[y * grid.cols + x] { nw += 1 }
        }
        return Double(nw) / Double(max(1, bottom - top + 1))
    }

    while top < bottom - 4 && rowNonWhiteRatio(top) < 0.08 { top += 1 }
    while bottom > top + 4 && rowNonWhiteRatio(bottom) < 0.08 { bottom -= 1 }
    while left < right - 4 && colNonWhiteRatio(left) < 0.08 { left += 1 }
    while right > left + 4 && colNonWhiteRatio(right) < 0.08 { right -= 1 }

    return CGRect(
        x: CGFloat(left) / CGFloat(grid.cols),
        y: CGFloat(top) / CGFloat(grid.rows),
        width: CGFloat(right - left + 1) / CGFloat(grid.cols),
        height: CGFloat(bottom - top + 1) / CGFloat(grid.rows)
    )
}

func largestTextFreePhotoRect(_ grid: GridAnalysis, boxes: [TextBox]) -> CGRect? {
    let cols = grid.cols
    let rows = grid.rows

    // Mark text-occupied cells (with slight safety padding)
    var isText = [Bool](repeating: false, count: cols * rows)
    for box in boxes {
        let bx0 = max(0, Int(floor(box.x * CGFloat(cols))) - 1)
        let bx1 = min(cols - 1, Int(ceil((box.x + box.w) * CGFloat(cols))) + 1)
        let by0 = max(0, Int(floor(box.y * CGFloat(rows))) - 1)
        let by1 = min(rows - 1, Int(ceil((box.y + box.h) * CGFloat(rows))) + 1)
        for y in by0...by1 {
            for x in bx0...bx1 {
                isText[y * cols + x] = true
            }
        }
    }

    // Build photo mask: non-white AND not text, plus mild gap fill if surrounded by colorful neighbors
    var photoMask = [Bool](repeating: false, count: cols * rows)
    for y in 0..<rows {
        for x in 0..<cols {
            let idx = y * cols + x
            if isText[idx] { continue }
            if grid.colorful[idx] || grid.nonWhite[idx] {
                photoMask[idx] = true
            } else {
                var neigh = 0
                for dy in -1...1 {
                    for dx in -1...1 {
                        let ny = y + dy
                        let nx = x + dx
                        if ny >= 0 && ny < rows && nx >= 0 && nx < cols {
                            let ni = ny * cols + nx
                            if !isText[ni] && grid.colorful[ni] { neigh += 1 }
                        }
                    }
                }
                if neigh >= 4 { photoMask[idx] = true }
            }
        }
    }

    // Largest rectangle in binary matrix via histogram stack
    var heights = [Int](repeating: 0, count: cols)
    var bestArea = 0
    var bestRect: (Int, Int, Int, Int)? = nil

    for y in 0..<rows {
        for x in 0..<cols {
            heights[x] = photoMask[y * cols + x] ? (heights[x] + 1) : 0
        }
        var stack: [Int] = []
        for x in 0...cols {
            let curH = (x < cols) ? heights[x] : 0
            while let last = stack.last, heights[last] > curH {
                stack.removeLast()
                let h = heights[last]
                let left = stack.isEmpty ? 0 : (stack.last! + 1)
                let w = x - left
                let area = w * h
                if area > bestArea && w >= 12 && h >= 10 {
                    let y0 = y - h + 1
                    let (cRatio, _) = regionStats(grid, x0: left, y0: y0, x1: x, y1: y + 1)
                    if cRatio >= 0.20 {
                        bestArea = area
                        bestRect = (left, y0, x, y + 1)
                    }
                }
            }
            stack.append(x)
        }
    }

    guard let (x0, y0, x1, y1) = bestRect else { return nil }
    let areaFrac = Double(bestArea) / Double(cols * rows)
    guard areaFrac >= 0.14 else { return nil }

    return CGRect(
        x: CGFloat(x0) / CGFloat(cols),
        y: CGFloat(y0) / CGFloat(rows),
        width: CGFloat(x1 - x0) / CGFloat(cols),
        height: CGFloat(y1 - y0) / CGFloat(rows)
    )
}

func saveCroppedJPEG(_ image: CGImage, normRect: CGRect, to url: URL) -> (Int, Int)? {
    let imgW = CGFloat(image.width)
    let imgH = CGFloat(image.height)
    let pxRect = CGRect(
        x: max(0, floor(normRect.origin.x * imgW)),
        y: max(0, floor(normRect.origin.y * imgH)),
        width: min(imgW, ceil(normRect.size.width * imgW)),
        height: min(imgH, ceil(normRect.size.height * imgH))
    ).intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))

    guard pxRect.width >= 200, pxRect.height >= 150,
          let cropped = image.cropping(to: pxRect)
    else {
        return nil
    }

    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else {
        return nil
    }
    let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
    CGImageDestinationAddImage(dest, cropped, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        return nil
    }
    return (cropped.width, cropped.height)
}

let magazineBadgeWords: Set<String> = ["entree", "entrée", "plat", "dessert", "cocktail", "soupe", "accompagnement", "aperitif", "apéritif", "boisson", "sauce"]

func cleanQuadTitle(_ boxes: [TextBox], qx0: CGFloat, qy0: CGFloat, qx1: CGFloat, qy1: CGFloat) -> (String, CGFloat) {
    let headerMaxY = qy0 + (qy1 - qy0) * 0.28
    let headerBoxes = boxes.filter { box in
        let cx = box.x + box.w * 0.5
        let cy = box.y + box.h * 0.5
        return cx >= qx0 && cx <= qx1 && cy >= qy0 && cy <= headerMaxY
    }.sorted { ($0.y, $0.x) < ($1.y, $1.x) }

    var parts: [String] = []
    var maxTextBottom: CGFloat = qy0
    for b in headerBoxes {
        let low = b.text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if magazineBadgeWords.contains(low) && (b.x - qx0) > (qx1 - qx0) * 0.52 {
            maxTextBottom = max(maxTextBottom, b.y + b.h)
            continue
        }
        parts.append(b.text)
        maxTextBottom = max(maxTextBottom, b.y + b.h)
    }
    return (parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines), maxTextBottom)
}

// MARK: - Main CLI

let args = CommandLine.arguments
if args.count < 4 {
    writeStderr("Usage: scan_pdf_photos <pdf_path> <page_spec> <out_dir> [--dpi 150]")
    exit(1)
}

let pdfPath = args[1]
let pageSpec = args[2]
let outDirPath = args[3]
var dpi: CGFloat = 150.0

var idx = 4
while idx < args.count {
    if args[idx] == "--dpi", idx + 1 < args.count, let parsed = Double(args[idx + 1]) {
        dpi = CGFloat(min(max(parsed, 72.0), 250.0))
        idx += 2
    } else {
        writeStderr("Unknown or invalid argument: \(args[idx])")
        exit(1)
    }
}

guard let pageNumbers = parsePageSpec(pageSpec), !pageNumbers.isEmpty else {
    writeStderr("Invalid page specification: \(pageSpec)")
    exit(1)
}

let pdfURL = URL(fileURLWithPath: pdfPath)
guard FileManager.default.fileExists(atPath: pdfURL.path) else {
    writeStderr("PDF file not found: \(pdfPath)")
    exit(2)
}

guard let document = PDFDocument(url: pdfURL) else {
    writeStderr("Failed to open PDF document: \(pdfPath)")
    exit(2)
}

let outDirURL = URL(fileURLWithPath: outDirPath, isDirectory: true)
try? FileManager.default.createDirectory(at: outDirURL, withIntermediateDirectories: true)

var pagesOut: [String: Any] = [:]
var errorsOut: [String: String] = [:]

for pageNum in pageNumbers {
    let key = String(pageNum)
    if pageNum < 1 || pageNum > document.pageCount {
        errorsOut[key] = "Page out of range (1..\(document.pageCount))"
        continue
    }
    guard let page = document.page(at: pageNum - 1) else {
        errorsOut[key] = "Unable to load PDF page"
        continue
    }

    autoreleasepool {
        guard let cgImage = renderPDFPage(page, dpi: dpi),
              let grid = analyzeImageGrid(cgImage)
        else {
            errorsOut[key] = "Failed to rasterize PDF page"
            return
        }

        let text: String
        let boxes: [TextBox]
        do {
            (text, boxes) = try recognizeTextBoxes(in: cgImage)
        } catch {
            errorsOut[key] = "Vision error: \(error.localizedDescription)"
            return
        }

        let textChars = text.filter { !$0.isWhitespace }.count
        var pageKind = "text_only"
        var cropsOut: [[String: Any]] = []

        // 1. Full-page dish photo (Vorwerk full-bleed photo spread)
        if textChars < 55 && grid.colorfulRatio >= 0.18 && grid.nonWhiteRatio >= 0.45 {
            let normRect = trimmedNormalizedRect(grid, x0: 0, y0: 0, x1: grid.cols, y1: grid.rows)
            let fname = "p\(pageNum)_full.jpg"
            let dest = outDirURL.appendingPathComponent(fname)
            if let (w, h) = saveCroppedJPEG(cgImage, normRect: normRect, to: dest) {
                pageKind = "full_photo"
                cropsOut.append(["file": fname, "w": w, "h": h, "title": ""])
            }
        }
        // 2. Thermomix magazine 2x2 photo card grid (4 colorful quadrants with short top titles)
        else if textChars < 340 {
            let halfC = grid.cols / 2
            let halfR = grid.rows / 2
            let quadDefs: [(Int, Int, Int, Int, CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (0, 0, halfC, halfR, 0.0, 0.0, 0.5, 0.5),
                (halfC, 0, grid.cols, halfR, 0.5, 0.0, 1.0, 0.5),
                (0, halfR, halfC, grid.rows, 0.0, 0.5, 0.5, 1.0),
                (halfC, halfR, grid.cols, grid.rows, 0.5, 0.5, 1.0, 1.0),
            ]
            var colorfulQuads = 0
            var titledQuads = 0
            var quadMeta: [(String, CGFloat, CGRect)] = []
            for (gx0, gy0, gx1, gy1, qx0, qy0, qx1, qy1) in quadDefs {
                let (cRatio, nwRatio) = regionStats(grid, x0: gx0, y0: gy0, x1: gx1, y1: gy1)
                if cRatio >= 0.22 && nwRatio >= 0.40 { colorfulQuads += 1 }
                let (qTitle, textBottom) = cleanQuadTitle(boxes, qx0: qx0, qy0: qy0, qx1: qx1, qy1: qy1)
                if qTitle.count >= 3 { titledQuads += 1 }
                let topCropY = min(qy0 + (qy1 - qy0) * 0.25, max(qy0 + 0.03, textBottom + 0.008))
                let padX: CGFloat = 0.012
                let rect = CGRect(
                    x: qx0 + padX,
                    y: topCropY,
                    width: (qx1 - qx0) - 2 * padX,
                    height: max(0.20, (qy1 - topCropY) - 0.015)
                )
                quadMeta.append((qTitle, topCropY, rect))
            }

            if colorfulQuads == 4 && titledQuads >= 3 {
                for (qi, meta) in quadMeta.enumerated() {
                    if meta.0.isEmpty { continue }
                    let fname = "p\(pageNum)_q\(qi + 1).jpg"
                    let dest = outDirURL.appendingPathComponent(fname)
                    if let (w, h) = saveCroppedJPEG(cgImage, normRect: meta.2, to: dest) {
                        cropsOut.append(["file": fname, "w": w, "h": h, "title": meta.0])
                    }
                }
                if !cropsOut.isEmpty {
                    pageKind = "quad_cards"
                }
            }
        }

        // 3. Mixed recipe page (text + embedded dish photo region)
        if pageKind == "text_only" && textChars >= 80 && grid.colorfulRatio >= 0.14 {
            if let cropRect = largestTextFreePhotoRect(grid, boxes: boxes) {
                let ratio = cropRect.width / max(0.001, cropRect.height)
                if ratio >= 0.35 && ratio <= 2.9 {
                    let fname = "p\(pageNum)_crop.jpg"
                    let dest = outDirURL.appendingPathComponent(fname)
                    if let (w, h) = saveCroppedJPEG(cgImage, normRect: cropRect, to: dest) {
                        pageKind = "mixed_photo"
                        cropsOut.append(["file": fname, "w": w, "h": h, "title": ""])
                    }
                }
            }
        }

        pagesOut[key] = [
            "kind": pageKind,
            "text": text,
            "crops": cropsOut,
        ]
    }
}

let payload: [String: Any] = [
    "pages": pagesOut,
    "errors": errorsOut,
]

do {
    let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    if let jsonStr = String(data: jsonData, encoding: .utf8) {
        print(jsonStr)
    }
} catch {
    writeStderr("JSON serialization error: \(error.localizedDescription)")
    exit(3)
}
