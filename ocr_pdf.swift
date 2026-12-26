// ThermoKeto — Native macOS PDF OCR helper using PDFKit + Apple Vision.
// Copyright (c) 2026 Arnaud B. — Licensed under GNU GPL-3.0.

import Foundation
import PDFKit
import Vision
import CoreGraphics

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
    let maxEdge: CGFloat = 4096.0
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

func recognizeText(in image: CGImage) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.recognitionLanguages = ["fr-FR", "en-US", "es-ES"]

    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    try handler.perform([request])

    guard let observations = request.results, !observations.isEmpty else {
        return ""
    }

    // Vision coordinates: origin at bottom-left (higher midY = closer to top of page).
    // Sort strictly by midY descending first (strict weak ordering), then group lines and sort each line by minX.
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
    for group in lineGroups {
        let sortedLine = group.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        let parts = sortedLine.compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !parts.isEmpty {
            lines.append(parts.joined(separator: " "))
        }
    }
    return lines.joined(separator: "\n")
}

// MARK: - Main CLI

let args = CommandLine.arguments
if args.count < 3 {
    writeStderr("Usage: ocr_pdf <pdf_path> <page_spec> [--dpi 200]")
    exit(1)
}

let pdfPath = args[1]
let pageSpec = args[2]
var dpi: CGFloat = 200.0

var idx = 3
while idx < args.count {
    if args[idx] == "--dpi", idx + 1 < args.count, let parsed = Double(args[idx + 1]) {
        dpi = CGFloat(min(max(parsed, 72.0), 300.0))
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

var pagesOut: [String: String] = [:]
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
        guard let cgImage = renderPDFPage(page, dpi: dpi) else {
            errorsOut[key] = "Failed to rasterize PDF page"
            return
        }
        do {
            pagesOut[key] = try recognizeText(in: cgImage)
        } catch {
            errorsOut[key] = "Vision OCR error: \(error.localizedDescription)"
        }
    }
}

let payload: [String: Any] = [
    "pages": pagesOut,
    "errors": errorsOut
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
