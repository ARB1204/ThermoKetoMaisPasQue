// ThermoKeto — Unified native macOS PDF helper (PDFKit text + Apple Vision XY-Cut OCR + PDF photo extraction).
// Copyright (c) 2026 Arnaud B. — Licensed under GNU GPL-3.0.

import Foundation
import PDFKit
import Vision
import CoreGraphics
import ImageIO
import CryptoKit

// MARK: - Shared Utilities

func writeStderr(_ message: String) {
    if let data = (message + "\n").data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
}

func emitJSON(_ payload: [String: Any]) -> Never {
    do {
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        if let jsonStr = String(data: jsonData, encoding: .utf8) {
            print(jsonStr)
            exit(0)
        }
    } catch {
        writeStderr("JSON serialization error: \(error.localizedDescription)")
    }
    exit(3)
}

func parsePageSpec(_ spec: String, maxPage: Int? = nil) -> [Int]? {
    let trimmed = spec.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.lowercased() == "all", let total = maxPage {
        return total > 0 ? Array(1...total) : []
    }
    var result: [Int] = []
    var seen = Set<Int>()
    let parts = trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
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

func renderPDFPage(_ page: PDFPage, dpi: CGFloat, maxEdge: CGFloat = 4096.0) -> CGImage? {
    let bounds = page.bounds(for: .mediaBox)
    guard bounds.width > 0, bounds.height > 0 else { return nil }
    let rotation = ((page.rotation % 360) + 360) % 360
    let pageW = (rotation == 90 || rotation == 270) ? bounds.height : bounds.width
    let pageH = (rotation == 90 || rotation == 270) ? bounds.width : bounds.height

    let baseScale = dpi / 72.0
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

func needsOCR(_ text: String, minChars: Int) -> Bool {
    let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if cleaned.isEmpty { return true }
    var alnumCount = 0
    var badCount = 0
    for scalar in cleaned.unicodeScalars {
        if CharacterSet.alphanumerics.contains(scalar) {
            alnumCount += 1
        }
        if (scalar.value < 32 && scalar.value != 9 && scalar.value != 10 && scalar.value != 13) || scalar.value == 0xFFFD {
            badCount += 1
        }
    }
    if alnumCount < minChars { return true }
    if Double(badCount) / Double(max(1, cleaned.unicodeScalars.count)) > 0.15 { return true }
    return false
}

// MARK: - Apple Vision XY-Cut Multi-Column OCR

struct VisionTextBox {
    let text: String
    let minX: CGFloat
    let maxX: CGFloat
    let minY: CGFloat
    let maxY: CGFloat
    var midY: CGFloat { (minY + maxY) * 0.5 }
    // Top-left normalized coordinates for photo layout analysis
    var topY: CGFloat { max(0.0, 1.0 - maxY) }
    var width: CGFloat { maxX - minX }
    var height: CGFloat { maxY - minY }
}

func findHorizontalSplits(_ boxes: [VisionTextBox], minGap: CGFloat) -> [[VisionTextBox]]? {
    guard boxes.count >= 2 else { return nil }
    let sorted = boxes.sorted { $0.maxY > $1.maxY }
    var bands: [[VisionTextBox]] = []
    var current: [VisionTextBox] = [sorted[0]]
    var runningMinY = sorted[0].minY

    for i in 1..<sorted.count {
        let box = sorted[i]
        let gap = runningMinY - box.maxY
        if gap >= minGap {
            bands.append(current)
            current = [box]
            runningMinY = box.minY
        } else {
            current.append(box)
            if box.minY < runningMinY { runningMinY = box.minY }
        }
    }
    bands.append(current)
    return bands.count > 1 ? bands : nil
}

func findVerticalGutter(_ boxes: [VisionTextBox], minGap: CGFloat) -> ([VisionTextBox], [VisionTextBox])? {
    guard boxes.count >= 4 else { return nil }
    let minY = boxes.map { $0.minY }.min() ?? 0
    let maxY = boxes.map { $0.maxY }.max() ?? 0
    guard (maxY - minY) >= 0.045 else { return nil }

    let sorted = boxes.sorted { $0.minX < $1.minX }
    var runningMaxX = sorted[0].maxX
    var bestGap: CGFloat = 0
    var bestSplitIndex: Int? = nil

    for i in 1..<sorted.count {
        let box = sorted[i]
        let gap = box.minX - runningMaxX
        if gap >= minGap && i >= 2 && (sorted.count - i) >= 2 && gap > bestGap {
            bestGap = gap
            bestSplitIndex = i
        }
        if box.maxX > runningMaxX { runningMaxX = box.maxX }
    }

    guard let split = bestSplitIndex else { return nil }
    return (Array(sorted[..<split]), Array(sorted[split...]))
}

func orderRegions(_ boxes: [VisionTextBox], depth: Int = 0) -> [[VisionTextBox]] {
    if boxes.count <= 2 || depth >= 6 {
        return [boxes]
    }
    if let (left, right) = findVerticalGutter(boxes, minGap: 0.022) {
        return orderRegions(left, depth: depth + 1) + orderRegions(right, depth: depth + 1)
    }
    if let bands = findHorizontalSplits(boxes, minGap: 0.022) {
        return bands.flatMap { orderRegions($0, depth: depth + 1) }
    }
    if let bands = findHorizontalSplits(boxes, minGap: 0.012) {
        if bands.contains(where: { findVerticalGutter($0, minGap: 0.018) != nil }) {
            return bands.flatMap { orderRegions($0, depth: depth + 1) }
        }
    }
    return [boxes]
}

func formatRegionLines(_ boxes: [VisionTextBox]) -> String {
    let byY = boxes.sorted { $0.midY > $1.midY }
    var lineGroups: [[VisionTextBox]] = []
    var currentGroup: [VisionTextBox] = []
    var anchorY: CGFloat? = nil

    for box in byY {
        let y = box.midY
        if let prevY = anchorY, abs(prevY - y) <= 0.012 {
            currentGroup.append(box)
        } else {
            if !currentGroup.isEmpty { lineGroups.append(currentGroup) }
            currentGroup = [box]
            anchorY = y
        }
    }
    if !currentGroup.isEmpty { lineGroups.append(currentGroup) }

    var lines: [String] = []
    for group in lineGroups {
        let sortedLine = group.sorted { $0.minX < $1.minX }
        let parts = sortedLine.map { $0.text }.filter { !$0.isEmpty }
        if !parts.isEmpty {
            lines.append(parts.joined(separator: " "))
        }
    }
    return lines.joined(separator: "\n")
}

func recognizeTextWithBoxes(in image: CGImage) throws -> (String, [VisionTextBox]) {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.recognitionLanguages = ["fr-FR", "en-US", "es-ES"]

    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    try handler.perform([request])

    guard let observations = request.results, !observations.isEmpty else {
        return ("", [])
    }

    let boxes: [VisionTextBox] = observations.compactMap { obs in
        guard let str = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
              !str.isEmpty else {
            return nil
        }
        let bb = obs.boundingBox
        return VisionTextBox(text: str, minX: bb.minX, maxX: bb.maxX, minY: bb.minY, maxY: bb.maxY)
    }

    guard !boxes.isEmpty else { return ("", []) }
    let regions = orderRegions(boxes)
    let text = regions.map { formatRegionLines($0) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    return (text, boxes)
}

// MARK: - Embedded PDF XObject Image Extractor (Phase 1)

struct RawEmbeddedImage {
    let page: Int
    let width: Int
    let height: Int
    let data: Data
    let ext: String
    let sigKey: String
}

func sha256Prefix(_ data: Data) -> String {
    let digest = SHA256.hash(data: data)
    return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
}

func encodeJPEG(_ cgImage: CGImage) -> Data? {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
        return nil
    }
    let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
    CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return data as Data
}

func resolveColorSpaceName(from dict: CGPDFDictionaryRef) -> String? {
    var namePtr: UnsafePointer<Int8>?
    if CGPDFDictionaryGetName(dict, "ColorSpace", &namePtr), let ptr = namePtr {
        return String(cString: ptr)
    }
    var arr: CGPDFArrayRef?
    if CGPDFDictionaryGetArray(dict, "ColorSpace", &arr), let csArr = arr {
        var firstPtr: UnsafePointer<Int8>?
        if CGPDFArrayGetName(csArr, 0, &firstPtr), let ptr = firstPtr {
            return String(cString: ptr)
        }
    }
    return nil
}

func renderToSRGB(_ image: CGImage) -> CGImage? {
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
              data: nil,
              width: image.width,
              height: image.height,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: srgb,
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
          )
    else { return nil }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return ctx.makeImage()
}

func decodeCGPDFImageStream(_ stream: CGPDFStreamRef) -> (Data, String, Int, Int)? {
    guard let dict = CGPDFStreamGetDictionary(stream) else { return nil }
    var wVal: CGPDFInteger = 0
    var hVal: CGPDFInteger = 0
    guard CGPDFDictionaryGetInteger(dict, "Width", &wVal),
          CGPDFDictionaryGetInteger(dict, "Height", &hVal) else {
        return nil
    }
    let w = Int(wVal)
    let h = Int(hVal)
    guard w >= 100, h >= 80 else { return nil }
    let ratio = Double(w) / Double(h)
    guard ratio >= 0.32 && ratio <= 3.2 else { return nil }

    var format = CGPDFDataFormat.raw
    guard let cfData = CGPDFStreamCopyData(stream, &format) else { return nil }
    let data = cfData as Data
    guard data.count >= 1500 else { return nil }

    if format == .jpegEncoded {
        return (data, "jpg", w, h)
    }

    if format == .JPEG2000 {
        if let src = CGImageSourceCreateWithData(data as CFData, nil),
           let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil),
           let srgbImg = renderToSRGB(cgImg),
           let jpegData = encodeJPEG(srgbImg) {
            return (jpegData, "jpg", srgbImg.width, srgbImg.height)
        }
        return nil
    }

    // Reconstruct raw 8-bpc pixel stream strictly according to declared PDF /ColorSpace
    var bpcVal: CGPDFInteger = 8
    _ = CGPDFDictionaryGetInteger(dict, "BitsPerComponent", &bpcVal)
    guard bpcVal == 8 else { return nil }

    let csName = resolveColorSpaceName(from: dict) ?? "DeviceRGB"
    let bytesPerPixel: Int
    let colorSpace: CGColorSpace
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)

    switch csName {
    case "DeviceRGB", "CalRGB":
        bytesPerPixel = 3
        guard data.count >= w * h * 3, let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        colorSpace = cs
    case "DeviceGray", "CalGray":
        bytesPerPixel = 1
        guard data.count >= w * h, let cs = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) else { return nil }
        colorSpace = cs
    case "DeviceCMYK":
        bytesPerPixel = 4
        guard data.count >= w * h * 4, let cs = CGColorSpace(name: CGColorSpace.genericCMYK) else { return nil }
        colorSpace = cs
    default:
        // Skip Indexed / ICCBased / Separation raw streams rather than producing corrupted colors
        return nil
    }

    guard let provider = CGDataProvider(data: data as CFData),
          let cgImg = CGImage(
              width: w,
              height: h,
              bitsPerComponent: 8,
              bitsPerPixel: bytesPerPixel * 8,
              bytesPerRow: w * bytesPerPixel,
              space: colorSpace,
              bitmapInfo: bitmapInfo,
              provider: provider,
              decode: nil,
              shouldInterpolate: true,
              intent: .defaultIntent
          ),
          let srgbImg = renderToSRGB(cgImg),
          let jpegData = encodeJPEG(srgbImg)
    else {
        return nil
    }
    return (jpegData, "jpg", w, h)
}

func collectXObjectImages(from dict: CGPDFDictionaryRef, pageNum: Int, depth: Int, into results: inout [RawEmbeddedImage]) {
    guard depth < 4 else { return }
    var resources: CGPDFDictionaryRef?
    guard CGPDFDictionaryGetDictionary(dict, "Resources", &resources), let resDict = resources else { return }
    var xobjects: CGPDFDictionaryRef?
    guard CGPDFDictionaryGetDictionary(resDict, "XObject", &xobjects), let xobjDict = xobjects else { return }

    var collected: [RawEmbeddedImage] = []
    CGPDFDictionaryApplyBlock(xobjDict, { _, object, _ in
        var stream: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &stream), let st = stream,
              let stDict = CGPDFStreamGetDictionary(st) else {
            return true
        }
        var subtypePtr: UnsafePointer<Int8>?
        guard CGPDFDictionaryGetName(stDict, "Subtype", &subtypePtr), let ptr = subtypePtr else {
            return true
        }
        let subtype = String(cString: ptr)
        if subtype == "Image" {
            if let (data, ext, w, h) = decodeCGPDFImageStream(st) {
                let sig = "\(w)x\(h):\(sha256Prefix(data))"
                collected.append(RawEmbeddedImage(page: pageNum, width: w, height: h, data: data, ext: ext, sigKey: sig))
            }
        } else if subtype == "Form" {
            collectXObjectImages(from: stDict, pageNum: pageNum, depth: depth + 1, into: &collected)
        }
        return true
    }, nil)
    results.append(contentsOf: collected)
}

let titleNoisePrefixes = [
    "calories", "lipides", "glucides", "protéines", "proteines", "portions", "pour ",
    "para ", "(para ", "préparation", "preparation", "ingrédients", "ingredients", "ingredientes",
    "preparación", "preparacion", "cuisson", "temps ", "tiempo ", "tiempo:", "attente", "repos",
    "chapitre", "chapter", "capítulo", "capitulo", "page ", "tous droits",
    "recettes de cuisine", "sommaire", "table des", "voir recette", "vorwerk", "thermomix",
    "conseil", "astuce", "variante", "sugerencia", "nota:", "bon à savoir", "bon a savoir",
    "ustensiles", "matériel", "materiel", "famille gastronomique", "lt.", "lg.", "capitale"
]

let titleSectionOrCountryHeaders: Set<String> = [
    "entrées", "entrees", "entrées & soupes", "entrees & soupes", "entrées et soupes",
    "plats", "plats principaux", "desserts", "desserts & boissons", "desserts et boissons",
    "boissons", "soupes", "soupes & potages", "sauces", "pains", "pains & pâtes",
    "pains et pâtes", "apéritifs", "aperitifs", "accompagnements", "basiques",
    "entrantes", "postres", "bebidas", "sopas", "panes", "masas", "pescados", "carnes",
    "italie", "espagne", "france", "maroc", "grèce", "grece", "inde", "chine", "japon",
    "mexique", "thaïlande", "thailande", "liban", "turquie", "allemagne", "portugal",
    "brésil", "bresil", "états-unis", "etats-unis", "russie", "pologne", "suède", "suede",
    "australie", "tunisie", "vietnam", "corée", "coree", "pérou", "perou", "argentine",
    "belgique", "suisse", "autriche", "angleterre", "royaume-uni", "irlande", "écosse", "ecosse",
    "algérie", "algerie", "égypte", "egypte", "israël", "israel", "syrie", "iran", "indonésie",
    "indonesie", "malaisie", "canada", "québec", "quebec", "antilles", "réunion", "reunion",
    "méditerranée", "mediterranee", "asie", "europe", "afrique", "amérique", "amerique",
    "orient", "moyen-orient", "scandinavie", "maghreb", "caraïbes", "caraibes",
    "italia", "españa", "espana", "francia", "alemania", "polonia", "méxico", "mexico"
]

func cleanCandidateTitleLine(_ line: String) -> String? {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let rawLow = trimmed.lowercased()
    if rawLow.contains("http://") || rawLow.contains("https://") || rawLow.contains("www.")
        || rawLow.contains("@") || rawLow.contains("©")
        || rawLow.range(of: #"\b[a-z0-9-]+\.(?:fr|com|es|net|org)\b"#, options: .regularExpression) != nil {
        return nil
    }
    // Skip ingredient quantity lines (e.g. "150 g de acelga", "2 œufs", "1 cucharadita de pimentón", "I plaque à pâtisserie")
    if rawLow.range(of: #"^(?:\d+(?:[.,/\s-]\d+)?|[iIl1]\s|½|¼|¾)\s*(?:g|kg|mg|ml|cl|dl|l|cs|cc|c\.|cucharad|taza|diente|gousse|tranche|pinc|verre|bol|bo[îi]te|sachet|paquet|brin|feuille|branche|morceau|filet|pi[eè]ce|plaque|oz|lb|cup|tbsp|tsp)\b"#, options: .regularExpression) != nil {
        return nil
    }
    // Skip numbered recipe instruction steps (e.g. "1 Ponga en el vaso...", "2. Mettre l'eau...")
    if rawLow.range(of: #"^\d+[\.\)]?\s+(?:ponga|añada|incorpore|agregue|prepare|cubra|pele|vuelque|mettre|ajoutez|ajouter|versez|verser|mixez|mixer|faire|couper|cuire|préchauff|place|add|mix|cook)\b"#, options: .regularExpression) != nil {
        return nil
    }

    let cleaned = trimmed
        .replacingOccurrences(of: #"^[\*\°•\|:\-\s]+"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"^\d+(?:[\.\-]\d+)*[\.\)\-:\|\s]+"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard cleaned.count >= 3 && cleaned.count <= 95 else { return nil }

    let letterCount = cleaned.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
    guard letterCount >= 3 else { return nil }

    let low = cleaned.lowercased()
    if titleNoisePrefixes.contains(where: { low.hasPrefix($0) }) { return nil }

    let bannerNormalized = low
        .replacingOccurrences(of: #"[\s\|/·•]+(?:[iI\|])?$"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if titleSectionOrCountryHeaders.contains(bannerNormalized) { return nil }

    return cleaned
}

func pickNearbyTitleHint(from text: String) -> String {
    let lines = text
        .components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    for line in lines.prefix(28) {
        if let cleaned = cleanCandidateTitleLine(line) {
            return cleaned
        }
    }
    return ""
}

func pickTitleHintFromBoxes(_ boxes: [VisionTextBox], fallbackText: String) -> String {
    if boxes.count >= 4 {
        let sortedHeights = boxes.map { $0.height }.sorted()
        let medianH = sortedHeights[sortedHeights.count / 2]
        let minHeadlineH = max(0.018, medianH * 1.32)

        // Group top-region large boxes into visual lines
        let topLarge = boxes.filter { $0.topY < 0.42 && $0.height >= minHeadlineH }
        if !topLarge.isEmpty {
            let byY = topLarge.sorted { $0.topY < $1.topY }
            var lineGroups: [[VisionTextBox]] = []
            for box in byY {
                if var last = lineGroups.last, let first = last.first, abs(first.topY - box.topY) <= max(0.014, first.height * 0.65) {
                    last.append(box)
                    lineGroups[lineGroups.count - 1] = last
                } else {
                    lineGroups.append([box])
                }
            }

            var validLines: [(text: String, topY: CGFloat, bottomY: CGFloat, height: CGFloat)] = []
            for grp in lineGroups {
                let text = grp.sorted { $0.minX < $1.minX }.map { $0.text }.joined(separator: " ")
                if let cleaned = cleanCandidateTitleLine(text) {
                    let topY = grp.map { $0.topY }.min() ?? 0
                    let bottomY = grp.map { $0.topY + $0.height }.max() ?? 0
                    let avgH = grp.map { $0.height }.reduce(0, +) / CGFloat(grp.count)
                    validLines.append((cleaned, topY, bottomY, avgH))
                }
            }

            if let first = validLines.first {
                var combined = first.text
                var prevBottom = first.bottomY
                for next in validLines.dropFirst().prefix(2) {
                    if (next.topY - prevBottom) <= max(0.025, first.height * 1.6) && (combined.count + 1 + next.text.count) <= 95 {
                        combined += " " + next.text
                        prevBottom = next.bottomY
                    } else {
                        break
                    }
                }
                return combined
            }
        }
    }
    return pickNearbyTitleHint(from: fallbackText)
}

func looksLikeRecipePage(_ text: String) -> Bool {
    guard text.count >= 320 else { return false }
    let low = text.lowercased()
    var cues = 0
    let patterns = [
        #"\b\d+\s*(?:g|kg|ml|cl|dl|l)\b"#,
        #"\b(?:vitesse|velocidad|varoma|thermomix)\b"#,
        #"\b(?:ingr[eé]dients?|ingredientes?|pr[eé]paration|preparaci[oó]n)\b"#,
        #"\b\d+\s*(?:min|mn|minutos?|sec|segundos?)\b"#,
        #"\b(?:pour\s+\d|para\s+\d|cuill[eè]re|cucharad|gousse|diente)\b"#
    ]
    for pat in patterns {
        if low.range(of: pat, options: .regularExpression) != nil {
            cues += 1
            if cues >= 2 { return true }
        }
    }
    return false
}

// MARK: - Scanned PDF Photo Detector (Phase 2 — Apple Vision)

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
        let sat = max(r, max(g, b)) - min(r, min(g, b))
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
    return tot == 0 ? (0, 0) : (Double(c) / Double(tot), Double(nw) / Double(tot))
}

func trimmedNormalizedRect(_ grid: GridAnalysis, x0: Int, y0: Int, x1: Int, y1: Int) -> CGRect {
    var top = y0
    var bottom = y1 - 1
    var left = x0
    var right = x1 - 1

    func rowNonWhiteRatio(_ y: Int) -> Double {
        var nw = 0
        for x in left...right where grid.nonWhite[y * grid.cols + x] { nw += 1 }
        return Double(nw) / Double(max(1, right - left + 1))
    }
    func colNonWhiteRatio(_ x: Int) -> Double {
        var nw = 0
        for y in top...bottom where grid.nonWhite[y * grid.cols + x] { nw += 1 }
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

func largestTextFreePhotoRect(_ grid: GridAnalysis, boxes: [VisionTextBox]) -> CGRect? {
    let cols = grid.cols
    let rows = grid.rows
    var isText = [Bool](repeating: false, count: cols * rows)
    for box in boxes {
        let bx0 = max(0, Int(floor(box.minX * CGFloat(cols))) - 1)
        let bx1 = min(cols - 1, Int(ceil(box.maxX * CGFloat(cols))) + 1)
        let by0 = max(0, Int(floor(box.topY * CGFloat(rows))) - 1)
        let by1 = min(rows - 1, Int(ceil((box.topY + box.height) * CGFloat(rows))) + 1)
        for y in by0...by1 {
            for x in bx0...bx1 { isText[y * cols + x] = true }
        }
    }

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
    guard Double(bestArea) / Double(cols * rows) >= 0.14 else { return nil }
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
          let cropped = image.cropping(to: pxRect),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)
    else {
        return nil
    }
    let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
    CGImageDestinationAddImage(dest, cropped, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return (cropped.width, cropped.height)
}

let magazineBadgeWords: Set<String> = ["entree", "entrée", "plat", "dessert", "cocktail", "soupe", "accompagnement", "aperitif", "apéritif", "boisson", "sauce"]

func cleanQuadTitle(_ boxes: [VisionTextBox], qx0: CGFloat, qy0: CGFloat, qx1: CGFloat, qy1: CGFloat) -> (String, CGFloat) {
    let headerMaxY = qy0 + (qy1 - qy0) * 0.28
    let headerBoxes = boxes.filter { box in
        let cx = box.minX + box.width * 0.5
        let cy = box.topY + box.height * 0.5
        return cx >= qx0 && cx <= qx1 && cy >= qy0 && cy <= headerMaxY
    }.sorted { ($0.topY, $0.minX) < ($1.topY, $1.minX) }

    var parts: [String] = []
    var maxTextBottom: CGFloat = qy0
    for b in headerBoxes {
        let low = b.text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if magazineBadgeWords.contains(low) && (b.minX - qx0) > (qx1 - qx0) * 0.52 {
            maxTextBottom = max(maxTextBottom, b.topY + b.height)
            continue
        }
        parts.append(b.text)
        maxTextBottom = max(maxTextBottom, b.topY + b.height)
    }
    return (parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines), maxTextBottom)
}

func detectVorwerkPointer(in text: String) -> (String, String)? {
    let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
    for line in lines.prefix(6) {
        if line.hasPrefix("> ") && line.count >= 5 {
            return ("next", String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))
        }
        if line.hasPrefix("< ") && line.count >= 5 {
            return ("prev", String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))
        }
        if line.hasSuffix(" >") && line.count >= 5 {
            return ("next", String(line.dropLast(2)).trimmingCharacters(in: .whitespaces))
        }
        if line.hasSuffix(" <") && line.count >= 5 {
            return ("prev", String(line.dropLast(2)).trimmingCharacters(in: .whitespaces))
        }
    }
    return nil
}

// MARK: - Subcommand Implementations

func runInfo(pdfPath: String) -> Never {
    let url = URL(fileURLWithPath: pdfPath)
    guard FileManager.default.fileExists(atPath: url.path), let doc = PDFDocument(url: url) else {
        writeStderr("Failed to open PDF: \(pdfPath)")
        exit(2)
    }
    emitJSON(["pageCount": doc.pageCount])
}

func runExtractText(args: [String]) -> Never {
    guard args.count >= 2 else {
        writeStderr("Usage: pdf_helper extract-text <pdf> <page_spec> [--dpi 200] [--ocr-min-chars 40]")
        exit(1)
    }
    let pdfPath = args[0]
    let pageSpec = args[1]
    var dpi: CGFloat = 200.0
    var ocrMinChars = 40

    var idx = 2
    while idx < args.count {
        if args[idx] == "--dpi", idx + 1 < args.count, let v = Double(args[idx + 1]) {
            dpi = CGFloat(min(max(v, 72.0), 300.0))
            idx += 2
        } else if args[idx] == "--ocr-min-chars", idx + 1 < args.count, let v = Int(args[idx + 1]) {
            ocrMinChars = max(0, v)
            idx += 2
        } else {
            writeStderr("Unknown argument: \(args[idx])")
            exit(1)
        }
    }

    let url = URL(fileURLWithPath: pdfPath)
    guard FileManager.default.fileExists(atPath: url.path), let doc = PDFDocument(url: url) else {
        writeStderr("Failed to open PDF: \(pdfPath)")
        exit(2)
    }
    guard let pageNumbers = parsePageSpec(pageSpec, maxPage: doc.pageCount) else {
        writeStderr("Invalid page spec: \(pageSpec)")
        exit(1)
    }

    var pagesOut: [String: String] = [:]
    var ocrPages: [Int] = []
    var errorsOut: [String: String] = [:]

    for pageNum in pageNumbers {
        let key = String(pageNum)
        guard pageNum >= 1 && pageNum <= doc.pageCount, let page = doc.page(at: pageNum - 1) else {
            errorsOut[key] = "Page out of range (1..\(doc.pageCount))"
            continue
        }
        autoreleasepool {
            let nativeText = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !needsOCR(nativeText, minChars: ocrMinChars) {
                pagesOut[key] = nativeText
                return
            }
            guard let cgImage = renderPDFPage(page, dpi: dpi) else {
                pagesOut[key] = nativeText
                errorsOut[key] = "Failed to rasterize PDF page"
                return
            }
            do {
                let (ocrText, _) = try recognizeTextWithBoxes(in: cgImage)
                if ocrText.count >= nativeText.count && ocrText.count >= 15 {
                    pagesOut[key] = ocrText
                    ocrPages.append(pageNum)
                } else {
                    pagesOut[key] = nativeText
                }
            } catch {
                pagesOut[key] = nativeText
                errorsOut[key] = "Vision OCR error: \(error.localizedDescription)"
            }
        }
    }

    emitJSON([
        "pages": pagesOut,
        "ocrPages": ocrPages,
        "errors": errorsOut
    ])
}

func runExtractPhotos(args: [String]) -> Never {
    guard args.count >= 2 else {
        writeStderr("Usage: pdf_helper extract-photos <pdf> <out_dir> [--dpi 150] [--pages <spec>]")
        exit(1)
    }
    let pdfPath = args[0]
    let outDirPath = args[1]
    var dpi: CGFloat = 150.0
    var pageSpec = "all"

    var idx = 2
    while idx < args.count {
        if args[idx] == "--dpi", idx + 1 < args.count, let v = Double(args[idx + 1]) {
            dpi = CGFloat(min(max(v, 72.0), 250.0))
            idx += 2
        } else if args[idx] == "--pages", idx + 1 < args.count {
            pageSpec = args[idx + 1]
            idx += 2
        } else {
            writeStderr("Unknown argument: \(args[idx])")
            exit(1)
        }
    }

    let url = URL(fileURLWithPath: pdfPath)
    guard FileManager.default.fileExists(atPath: url.path), let doc = PDFDocument(url: url) else {
        writeStderr("Failed to open PDF: \(pdfPath)")
        exit(2)
    }
    guard let pageNumbers = parsePageSpec(pageSpec, maxPage: doc.pageCount) else {
        writeStderr("Invalid page spec: \(pageSpec)")
        exit(1)
    }

    let outDirURL = URL(fileURLWithPath: outDirPath, isDirectory: true)
    try? FileManager.default.createDirectory(at: outDirURL, withIntermediateDirectories: true)

    var nativeTexts: [Int: String] = [:]
    var pageRatios: [Int: Double] = [:]
    var rawEmbedded: [RawEmbeddedImage] = []
    var errorsOut: [String: String] = [:]
    var scannedPageCount = 0

    for pageNum in pageNumbers {
        guard pageNum >= 1 && pageNum <= doc.pageCount, let page = doc.page(at: pageNum - 1) else {
            errorsOut[String(pageNum)] = "Page out of range"
            continue
        }
        let bounds = page.bounds(for: .mediaBox)
        let rot = ((page.rotation % 360) + 360) % 360
        let pw = Double((rot == 90 || rot == 270) ? bounds.height : bounds.width)
        let ph = Double((rot == 90 || rot == 270) ? bounds.width : bounds.height)
        pageRatios[pageNum] = ph > 0 ? (pw / ph) : 0.72

        let txt = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        nativeTexts[pageNum] = txt
        if needsOCR(txt, minChars: 40) { scannedPageCount += 1 }
        if let cgPage = page.pageRef, let pageDict = cgPage.dictionary {
            collectXObjectImages(from: pageDict, pageNum: pageNum, depth: 0, into: &rawEmbedded)
        }
    }

    // Filter out repeated logos/headers (frequency > 2 across pages)
    var freq: [String: Int] = [:]
    for img in rawEmbedded { freq[img.sigKey, default: 0] += 1 }
    let uniqueEmbedded = rawEmbedded.filter { (freq[$0.sigKey] ?? 0) <= 2 }

    // Detect searchable scanned PDFs (every page is a full-page scan image with an embedded OCR layer)
    var fullPageScanPages = Set<Int>()
    for img in uniqueEmbedded {
        let isLarge = (img.width >= 650 && img.height >= 850) || (img.width >= 850 && img.height >= 650)
        if isLarge {
            let imgRatio = Double(img.width) / Double(max(1, img.height))
            let pRatio = pageRatios[img.page] ?? 0.72
            if abs(imgRatio - pRatio) / max(0.1, pRatio) <= 0.25 {
                fullPageScanPages.insert(img.page)
            }
        }
    }
    let isSearchableScanned = pageNumbers.count >= 4 && Double(fullPageScanPages.count) / Double(pageNumbers.count) >= 0.65
    let isMostlyScanned = pageNumbers.count > 0 && (Double(scannedPageCount) / Double(pageNumbers.count) >= 0.65 || isSearchableScanned)

    // Phase 1: Native embedded XObject photos (when book has native text & embedded photos)
    if !uniqueEmbedded.isEmpty && !isMostlyScanned {
        var candidates: [[String: Any]] = []
        var perPageCounter: [Int: Int] = [:]
        var emittedSigs = Set<String>()

        for img in uniqueEmbedded {
            if emittedSigs.contains(img.sigKey) { continue }
            emittedSigs.insert(img.sigKey)
            perPageCounter[img.page, default: 0] += 1
            let n = perPageCounter[img.page] ?? 1
            let fname = String(format: "p%03d_img%02d.%@", img.page, n, img.ext)
            let dest = outDirURL.appendingPathComponent(fname)
            do {
                try img.data.write(to: dest)
            } catch {
                errorsOut[String(img.page)] = "Write error: \(error.localizedDescription)"
                continue
            }

            var nearbyText = nativeTexts[img.page] ?? ""
            if nearbyText.count < 80 {
                for neighbor in [img.page - 1, img.page + 1] {
                    if let nt = nativeTexts[neighbor], nt.count >= 80 {
                        nearbyText = nt
                        break
                    }
                }
            }
            let titleHint = pickNearbyTitleHint(from: nearbyText)
            candidates.append([
                "file": fname,
                "page": img.page,
                "w": img.width,
                "h": img.height,
                "titleHints": titleHint,
                "nearbyText": String(nearbyText.prefix(1200)),
                "mode": "embedded"
            ])
        }

        emitJSON([
            "mode": "embedded",
            "candidates": candidates,
            "errors": errorsOut
        ])
    }

    // Phase 2: Scanned PDF Apple Vision photo detection (full_photo, quad_cards, mixed_photo)
    struct ScannedPageResult {
        let page: Int
        let kind: String
        let text: String
        let boxes: [VisionTextBox]
        let crops: [(file: String, w: Int, h: Int, title: String, mode: String)]
    }

    var scannedResults: [Int: ScannedPageResult] = [:]
    var pointers: [Int: (String, String)] = [:]

    if isMostlyScanned {
        for pageNum in pageNumbers {
            guard pageNum >= 1 && pageNum <= doc.pageCount, let page = doc.page(at: pageNum - 1) else { continue }
            autoreleasepool {
                guard let cgImage = renderPDFPage(page, dpi: dpi, maxEdge: 2400.0),
                      let grid = analyzeImageGrid(cgImage)
                else {
                    errorsOut[String(pageNum)] = "Failed to rasterize page"
                    return
                }
                let text: String
                let boxes: [VisionTextBox]
                do {
                    (text, boxes) = try recognizeTextWithBoxes(in: cgImage)
                } catch {
                    errorsOut[String(pageNum)] = "Vision error: \(error.localizedDescription)"
                    return
                }

                if let ptr = detectVorwerkPointer(in: text) {
                    pointers[pageNum] = ptr
                }

                let textChars = text.filter { !$0.isWhitespace }.count
                var pageKind = "text_only"
                var crops: [(file: String, w: Int, h: Int, title: String, mode: String)] = []

                if textChars < 55 && grid.colorfulRatio >= 0.18 && grid.nonWhiteRatio >= 0.45 {
                    let normRect = trimmedNormalizedRect(grid, x0: 0, y0: 0, x1: grid.cols, y1: grid.rows)
                    let fname = "p\(pageNum)_full.jpg"
                    if let (w, h) = saveCroppedJPEG(cgImage, normRect: normRect, to: outDirURL.appendingPathComponent(fname)) {
                        pageKind = "full_photo"
                        crops.append((fname, w, h, "", "full_photo"))
                    }
                } else if textChars < 340 {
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
                    var quadMeta: [(String, CGRect)] = []
                    for (gx0, gy0, gx1, gy1, qx0, qy0, qx1, qy1) in quadDefs {
                        let (cRatio, nwRatio) = regionStats(grid, x0: gx0, y0: gy0, x1: gx1, y1: gy1)
                        if cRatio >= 0.22 && nwRatio >= 0.40 { colorfulQuads += 1 }
                        let (qTitle, textBottom) = cleanQuadTitle(boxes, qx0: qx0, qy0: qy0, qx1: qx1, qy1: qy1)
                        if qTitle.count >= 3 { titledQuads += 1 }
                        let topCropY = min(qy0 + (qy1 - qy0) * 0.25, max(qy0 + 0.03, textBottom + 0.008))
                        let rect = CGRect(
                            x: qx0 + 0.012,
                            y: topCropY,
                            width: (qx1 - qx0) - 0.024,
                            height: max(0.20, (qy1 - topCropY) - 0.015)
                        )
                        quadMeta.append((qTitle, rect))
                    }
                    if colorfulQuads == 4 && titledQuads >= 3 {
                        for (qi, meta) in quadMeta.enumerated() where !meta.0.isEmpty {
                            let fname = "p\(pageNum)_q\(qi + 1).jpg"
                            if let (w, h) = saveCroppedJPEG(cgImage, normRect: meta.1, to: outDirURL.appendingPathComponent(fname)) {
                                crops.append((fname, w, h, meta.0, "quad_card"))
                            }
                        }
                        if !crops.isEmpty { pageKind = "quad_cards" }
                    }
                }

                if pageKind == "text_only" && textChars >= 80 && grid.colorfulRatio >= 0.14 {
                    if let cropRect = largestTextFreePhotoRect(grid, boxes: boxes) {
                        let ratio = cropRect.width / max(0.001, cropRect.height)
                        if ratio >= 0.35 && ratio <= 2.9 {
                            let fname = "p\(pageNum)_crop.jpg"
                            if let (w, h) = saveCroppedJPEG(cgImage, normRect: cropRect, to: outDirURL.appendingPathComponent(fname)) {
                                pageKind = "mixed_photo"
                                crops.append((fname, w, h, "", "mixed_photo"))
                            }
                        }
                    }
                }

                scannedResults[pageNum] = ScannedPageResult(page: pageNum, kind: pageKind, text: text, boxes: boxes, crops: crops)
            }
        }
    }

    var candidates: [[String: Any]] = []
    for pageNum in pageNumbers {
        guard let res = scannedResults[pageNum] else { continue }
        for crop in res.crops {
            var titleHint = crop.title
            var nearbyText = res.text
            let needsNeighborRecipe = (crop.mode == "full_photo") || (crop.mode == "mixed_photo" && !looksLikeRecipePage(res.text))

            if needsNeighborRecipe {
                if let ptr = pointers[pageNum - 1], ptr.0 == "next" {
                    titleHint = ptr.1
                    nearbyText = scannedResults[pageNum - 1]?.text ?? ""
                } else if let ptr = pointers[pageNum + 1], ptr.0 == "prev" {
                    titleHint = ptr.1
                    nearbyText = scannedResults[pageNum + 1]?.text ?? ""
                } else {
                    var matchedNeighbor: ScannedPageResult? = nil
                    // First pass: prefer facing page that genuinely contains a recipe
                    for neighbor in [pageNum - 1, pageNum + 1] {
                        if let nr = scannedResults[neighbor], looksLikeRecipePage(nr.text) {
                            matchedNeighbor = nr
                            break
                        }
                    }
                    // Second pass for pure full_photo: fall back to any substantial neighbor text
                    if matchedNeighbor == nil && crop.mode == "full_photo" {
                        for neighbor in [pageNum - 1, pageNum + 1] {
                            if let nr = scannedResults[neighbor], nr.text.count >= 80 {
                                matchedNeighbor = nr
                                break
                            }
                        }
                    }
                    if let nr = matchedNeighbor {
                        titleHint = pickTitleHintFromBoxes(nr.boxes, fallbackText: nr.text)
                        nearbyText = nr.text
                    } else if crop.mode == "mixed_photo" && titleHint.isEmpty {
                        titleHint = pickTitleHintFromBoxes(res.boxes, fallbackText: res.text)
                    }
                }
            } else if crop.mode == "mixed_photo" && titleHint.isEmpty {
                titleHint = pickTitleHintFromBoxes(res.boxes, fallbackText: res.text)
            } else if crop.mode == "quad_card" {
                nearbyText = titleHint
            }

            candidates.append([
                "file": crop.file,
                "page": pageNum,
                "w": crop.w,
                "h": crop.h,
                "titleHints": titleHint,
                "nearbyText": String(nearbyText.prefix(1200)),
                "mode": crop.mode
            ])
        }
    }

    emitJSON([
        "mode": isMostlyScanned ? "scanned" : "embedded",
        "candidates": candidates,
        "errors": errorsOut
    ])
}

// MARK: - Main Entry Point

let allArgs = CommandLine.arguments
guard allArgs.count >= 3 else {
    writeStderr("Usage: pdf_helper <info|extract-text|extract-photos> <pdf> [options]")
    exit(1)
}

let subcmd = allArgs[1]
let subArgs = Array(allArgs.dropFirst(2))

switch subcmd {
case "info":
    runInfo(pdfPath: subArgs[0])
case "extract-text":
    runExtractText(args: subArgs)
case "extract-photos":
    runExtractPhotos(args: subArgs)
default:
    writeStderr("Unknown subcommand: \(subcmd)")
    exit(1)
}
