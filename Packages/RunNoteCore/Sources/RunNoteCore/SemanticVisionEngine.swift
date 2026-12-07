import CoreGraphics
import Foundation
import ImageIO
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif
#if canImport(Vision)
import Vision
#endif

/// Multimodal zero-text visual scene/color/layout tagger and semantic related-notes engine (`v4.3.0`).
public enum SemanticVisionEngine {

    // MARK: - 1. On-Device Visual Scene & Object Tagging (`Vision` + 16-Zone HSV/Edge/Grid Classifier)

    public static func extractVisualTags(from imageData: Data) -> String {
        guard !imageData.isEmpty else { return "" }
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(imageData as CFData, srcOpts as CFDictionary),
              CGImageSourceGetCount(src) > 0 else {
            return ""
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return ""
        }
        return extractVisualTagList(from: cgImage).joined(separator: " ")
    }

    public static func extractVisualTagList(from cgImage: CGImage) -> [String] {
        var ordered: [String] = []
        var seen = Set<String>()

        func appendTokens(_ raw: String) {
            for part in raw.split(whereSeparator: { $0.isWhitespace }) {
                let clean = String(part).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !clean.isEmpty && seen.insert(clean).inserted {
                    ordered.append(clean)
                }
            }
        }

        // Tier 1: Apple Vision `VNClassifyImageRequest` taxonomy mapping
        #if canImport(Vision)
        autoreleasepool {
            let req = VNClassifyImageRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            if (try? handler.perform([req])) != nil, let results = req.results {
                let top = results
                    .filter { $0.confidence >= 0.16 }
                    .prefix(12)
                for obs in top {
                    let rawId = obs.identifier.lowercased()
                    appendTokens(mapVisionIdentifierToBilingualTags(rawId))
                }
            }
        }
        #endif

        // Tier 2: Deterministic 16-Zone (4x4) HSV + Luminance + Edge + Grid Scene Analyzer
        for token in analyze16ZoneVisualScene(cgImage) {
            appendTokens(token)
        }

        return ordered
    }

    private static let visionTaxonomyRules: [(keywords: [String], bilingual: String)] = [
        (["sky", "cloud", "horizon", "atmosphere", "daytime"], "蓝天 天空 云朵 风景 blue sky cloud landscape"),
        (["ocean", "sea", "water", "lake", "river", "beach", "coast", "wave"], "海洋 大海 海水 湖泊 海滩 风景 ocean sea water beach landscape"),
        (["plant", "tree", "leaf", "foliage", "grass", "lawn", "forest", "woods", "botany", "shrub"], "绿植 草地 植物 树木 树叶 自然 green plant foliage grass tree nature"),
        (["flower", "blossom", "petal", "flora", "bouquet"], "花卉 鲜花 花朵 绿植 flower blossom plant"),
        (["sunset", "sunrise", "dusk", "dawn", "twilight"], "日落 晚霞 黄昏 风景 sunset sunrise landscape"),
        (["mountain", "hill", "cliff", "valley", "canyon"], "山脉 山峰 户外 风景 mountain landscape outdoor"),
        (["cat", "feline", "kitten"], "猫 猫咪 宠物 动物 cat kitten pet animal"),
        (["dog", "canine", "puppy"], "狗 小狗 宠物 动物 dog puppy pet animal"),
        (["bird", "avian", "wildlife"], "飞鸟 动物 bird animal"),
        (["food", "meal", "dish", "cuisine", "fruit", "vegetable", "dessert", "cake", "bread", "noodle"], "美食 食物 餐饮 food meal dish"),
        (["coffee", "tea", "beverage", "drink", "cup", "mug"], "咖啡 饮品 茶 水杯 coffee tea drink cup"),
        (["computer", "laptop", "monitor", "display", "screen", "television", "electronics", "keyboard"], "屏幕 电脑 显示器 数码 screen computer monitor display"),
        (["document", "paper", "receipt", "invoice", "text", "book", "page", "letter", "printed", "menu"], "文档 纸张 单据 票据 书页 document paper receipt"),
        (["spreadsheet", "table", "chart", "plot", "graph", "diagram"], "表格 图表 单据 table chart diagram"),
        (["whiteboard", "blackboard", "sketch", "drawing", "illustration", "handwriting", "calligraphy"], "白板 草图 手绘 笔记 whiteboard sketch drawing"),
        (["building", "architecture", "skyscraper", "house", "street", "city", "urban", "bridge", "road"], "建筑 城市 街道 building architecture city street"),
        (["car", "vehicle", "automobile", "train", "airplane", "bicycle"], "车辆 交通 出行 car vehicle transport"),
        (["person", "people", "portrait", "face", "adult", "child", "crowd"], "人物 人像 合影 person portrait people"),
        (["night", "darkness", "neon", "street_light"], "夜景 夜晚 深色 night dark"),
    ]

    internal static func mapVisionIdentifierToBilingualTags(_ identifier: String) -> String {
        let norm = identifier
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .lowercased()
        var out: [String] = [norm]
        for rule in visionTaxonomyRules {
            if rule.keywords.contains(where: { kw in
                norm == kw || norm.contains(kw)
            }) {
                out.append(rule.bilingual)
            }
        }
        return out.joined(separator: " ")
    }

    internal static func analyze16ZoneVisualScene(_ cgImage: CGImage) -> [String] {
        let side = 128
        guard cgImage.width >= 4, cgImage.height >= 4 else { return [] }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var rgba = [UInt8](repeating: 255, count: side * side * 4)
        let ok: Bool = rgba.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: side,
                      height: side,
                      bitsPerComponent: 8,
                      bytesPerRow: side * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard ok else { return [] }

        struct ZoneStat {
            var blueRatio: Double = 0
            var greenRatio: Double = 0
            var redRatio: Double = 0
            var warmRatio: Double = 0
            var darkRatio: Double = 0
            var brightWhiteRatio: Double = 0
            var avgSat: Double = 0
            var avgVal: Double = 0
        }

        let totalPixels = Double(side * side)
        var lum = [Double](repeating: 0, count: side * side)
        var zones = Array(repeating: ZoneStat(), count: 16)

        var globalBlue = 0
        var globalCyanBlue = 0
        var globalGreen = 0
        var globalRed = 0
        var globalWarm = 0
        var globalDark = 0
        var globalLight = 0
        var globalVeryWhite = 0
        var globalBrightOnDark = 0

        let zoneSide = side / 4 // 32

        for y in 0..<side {
            let zy = min(3, y / zoneSide)
            for x in 0..<side {
                let zx = min(3, x / zoneSide)
                let zIdx = zy * 4 + zx
                let off = (y * side + x) * 4
                let r = Double(rgba[off]) / 255.0
                let g = Double(rgba[off + 1]) / 255.0
                let b = Double(rgba[off + 2]) / 255.0

                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                let delta = maxC - minC
                let val = maxC
                let sat = maxC > 1e-5 ? (delta / maxC) : 0.0
                let l = 0.299 * r + 0.587 * g + 0.114 * b
                lum[y * side + x] = l

                var hueDeg = 0.0
                if delta > 1e-5 {
                    if maxC == r {
                        hueDeg = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
                    } else if maxC == g {
                        hueDeg = 60.0 * (((b - r) / delta) + 2.0)
                    } else {
                        hueDeg = 60.0 * (((r - g) / delta) + 4.0)
                    }
                    if hueDeg < 0 { hueDeg += 360.0 }
                }

                zones[zIdx].avgSat += sat
                zones[zIdx].avgVal += val

                if val <= 0.23 {
                    globalDark += 1
                    zones[zIdx].darkRatio += 1
                } else if val >= 0.42 {
                    globalBrightOnDark += 1
                }
                if l >= 0.72 {
                    globalLight += 1
                }
                if l >= 0.88 && sat <= 0.14 {
                    globalVeryWhite += 1
                    zones[zIdx].brightWhiteRatio += 1
                }

                if sat >= 0.24 && val >= 0.24 {
                    if hueDeg >= 182.0 && hueDeg <= 255.0 {
                        globalBlue += 1
                        zones[zIdx].blueRatio += 1
                        if hueDeg >= 182.0 && hueDeg <= 228.0 {
                            globalCyanBlue += 1
                        }
                    } else if hueDeg >= 72.0 && hueDeg <= 168.0 {
                        globalGreen += 1
                        zones[zIdx].greenRatio += 1
                    } else if (hueDeg <= 20.0 || hueDeg >= 338.0) && sat >= 0.40 && val >= 0.26 {
                        globalRed += 1
                        zones[zIdx].redRatio += 1
                    } else if hueDeg > 20.0 && hueDeg <= 56.0 && sat >= 0.32 {
                        globalWarm += 1
                        zones[zIdx].warmRatio += 1
                    }
                }
            }
        }

        let pxPerZone = Double(zoneSide * zoneSide)
        for i in 0..<16 {
            zones[i].blueRatio /= pxPerZone
            zones[i].greenRatio /= pxPerZone
            zones[i].redRatio /= pxPerZone
            zones[i].warmRatio /= pxPerZone
            zones[i].darkRatio /= pxPerZone
            zones[i].brightWhiteRatio /= pxPerZone
            zones[i].avgSat /= pxPerZone
            zones[i].avgVal /= pxPerZone
        }

        // Compute Sobel gradient / edge density & active text-row count
        var edgePixels = 0
        var activeEdgeRows = 0
        for y in 1..<(side - 1) {
            var rowEdges = 0
            for x in 1..<(side - 1) {
                let gx = abs(lum[y * side + (x + 1)] - lum[y * side + (x - 1)])
                let gy = abs(lum[(y + 1) * side + x] - lum[(y - 1) * side + x])
                if gx + gy >= 0.22 {
                    edgePixels += 1
                    rowEdges += 1
                }
            }
            if rowEdges >= 4 {
                activeEdgeRows += 1
            }
        }
        let edgeRatio = Double(edgePixels) / totalPixels

        let blueFrac = Double(globalBlue) / totalPixels
        let greenFrac = Double(globalGreen) / totalPixels
        let redFrac = Double(globalRed) / totalPixels
        let warmFrac = Double(globalWarm) / totalPixels
        let darkFrac = Double(globalDark) / totalPixels
        let lightFrac = Double(globalLight) / totalPixels
        let veryWhiteFrac = Double(globalVeryWhite) / totalPixels
        let brightOnDarkFrac = Double(globalBrightOnDark) / totalPixels

        let topHalfBlue = zones[0..<8].reduce(0.0) { $0 + $1.blueRatio } / 8.0
        let bottomHalfBlue = zones[8..<16].reduce(0.0) { $0 + $1.blueRatio } / 8.0
        let bottomHalfGreen = zones[8..<16].reduce(0.0) { $0 + $1.greenRatio } / 8.0
        let maxZoneRed = zones.map(\.redRatio).max() ?? 0.0

        let grid = OcrLayoutEngine.detectRuledGrid(in: cgImage)
        var tags: [String] = []

        // 1. Blue sky / ocean / landscape
        if topHalfBlue >= 0.28 || blueFrac >= 0.30 {
            tags.append("蓝天 天空 风景 blue sky landscape")
            if bottomHalfBlue >= 0.24 || Double(globalCyanBlue) / totalPixels >= 0.20 || blueFrac >= 0.52 {
                tags.append("海洋 大海 海水 水面 ocean sea water")
            }
        }

        // 2. Green foliage / meadow / plants
        if greenFrac >= 0.22 || bottomHalfGreen >= 0.28 {
            tags.append("绿植 草地 植物 树叶 自然 green plant foliage grass tree")
        }

        // 3. Warm sunset / golden scene
        if warmFrac >= 0.26 {
            tags.append("日落 晚霞 暖色 金黄 sunset warm golden orange")
        }

        // 4. Dark code / terminal / dark UI screenshot
        if darkFrac >= 0.60 && brightOnDarkFrac >= 0.006 && brightOnDarkFrac <= 0.38 && edgeRatio >= 0.012 && activeEdgeRows >= 6 {
            tags.append("深色 代码 屏幕 终端 截图 dark code screen terminal")
        }

        // 5. Red stamp / seal on light document or vibrant red subject
        if lightFrac >= 0.45 && ((redFrac >= 0.008 && redFrac <= 0.42) || maxZoneRed >= 0.06) {
            tags.append("红章 印章 公章 盖章 单据 red stamp seal document")
        } else if redFrac > 0.42 {
            tags.append("红色 鲜红 red")
        }

        // 6. Ruled table / receipt / form
        if grid.hasGrid && (lightFrac >= 0.40 || darkFrac >= 0.45) {
            tags.append("表格 单据 票据 账单 清单 table receipt form grid")
        }

        // 7. Whiteboard / freehand sketch / diagram on clean paper
        if veryWhiteFrac >= 0.70 && edgeRatio >= 0.008 && edgeRatio <= 0.22 && !grid.hasGrid && blueFrac < 0.22 && greenFrac < 0.22 {
            tags.append("白板 草图 手绘 示意图 whiteboard sketch diagram")
        }

        return tags
    }

    // MARK: - 2. Semantic Related Notes Engine (TF-IDF + Visual Tags + NaturalLanguage Cosine Similarity)

    public struct SemanticCorpusItem: Sendable {
        public var noteId: String
        public var title: String
        public var tags: [String]
        public var bodyText: String
        public var visualText: String
        public var updatedAt: String

        public init(
            noteId: String,
            title: String,
            tags: [String] = [],
            bodyText: String = "",
            visualText: String = "",
            updatedAt: String = ""
        ) {
            self.noteId = noteId
            self.title = title
            self.tags = tags
            self.bodyText = bodyText
            self.visualText = visualText
            self.updatedAt = updatedAt
        }
    }

    private static let stopTokens: Set<String> = [
        "的", "了", "和", "与", "是", "在", "我", "有", "及", "等", "这", "那", "个", "中", "上", "下",
        "为", "对", "将", "已", "未", "无", "可", "能", "到", "就", "都", "也", "要", "会", "去", "被",
        "未命名", "笔记", "图文", "未命", "命名", "名图", "文笔",
        "the", "and", "for", "with", "that", "this", "from", "are", "was", "were", "have", "has",
        "not", "but", "you", "all", "can", "into", "out", "http", "https", "asset", "image",
    ]

    public static func rankRelatedNoteIds(
        targetId: String,
        corpus: [SemanticCorpusItem],
        excludedIds: Set<String>,
        limit: Int = 4
    ) -> [String] {
        guard limit > 0,
              let targetDoc = corpus.first(where: { $0.noteId == targetId }) else {
            return []
        }

        let candidates = corpus.filter { $0.noteId != targetId && !excludedIds.contains($0.noteId) }
        guard !candidates.isEmpty else { return [] }

        let allDocs = [targetDoc] + candidates
        var termWeightsByNote: [String: [String: Double]] = [:]
        var docFreq: [String: Int] = [:]

        for item in allDocs {
            let tf = buildWeightedTermFrequencies(for: item)
            termWeightsByNote[item.noteId] = tf
            for term in tf.keys {
                docFreq[term, default: 0] += 1
            }
        }

        guard let targetTf = termWeightsByNote[targetId], !targetTf.isEmpty else {
            return []
        }

        let nDocs = Double(allDocs.count)
        func toTfIdfUnit(_ tf: [String: Double]) -> [String: Double] {
            var vec: [String: Double] = [:]
            var normSq = 0.0
            for (term, weight) in tf {
                let df = Double(docFreq[term] ?? 1)
                let idf = log(1.0 + (nDocs + 1.0) / (df + 0.5))
                let v = weight * idf
                vec[term] = v
                normSq += v * v
            }
            guard normSq > 1e-12 else { return [:] }
            let invNorm = 1.0 / sqrt(normSq)
            for k in vec.keys {
                vec[k]! *= invNorm
            }
            return vec
        }

        let targetVec = toTfIdfUnit(targetTf)
        guard !targetVec.isEmpty else { return [] }

        // Optional Apple NaturalLanguage dense sentence embedding boost
        let targetDense = computeDenseEmbedding(for: targetDoc)

        var scored: [(noteId: String, score: Double, updatedAt: String)] = []
        for cand in candidates {
            guard let candTf = termWeightsByNote[cand.noteId], !candTf.isEmpty else { continue }
            let candVec = toTfIdfUnit(candTf)
            guard !candVec.isEmpty else { continue }

            var lexicalCos = 0.0
            if targetVec.count <= candVec.count {
                for (t, v) in targetVec {
                    if let cv = candVec[t] { lexicalCos += v * cv }
                }
            } else {
                for (t, cv) in candVec {
                    if let v = targetVec[t] { lexicalCos += v * cv }
                }
            }

            var finalScore = lexicalCos
            if let tDense = targetDense, let cDense = computeDenseEmbedding(for: cand) {
                let denseCos = max(0.0, cosineDense(tDense, cDense))
                if lexicalCos > 0.02 {
                    finalScore = 0.75 * lexicalCos + 0.25 * denseCos
                } else if denseCos >= 0.72 {
                    finalScore = denseCos * 0.35
                }
            }

            if finalScore >= 0.055 {
                scored.append((cand.noteId, finalScore, cand.updatedAt))
            }
        }

        scored.sort { a, b in
            if abs(a.score - b.score) > 1e-6 {
                return a.score > b.score
            }
            return a.updatedAt > b.updatedAt
        }
        return Array(scored.prefix(limit).map(\.noteId))
    }

    private static func buildWeightedTermFrequencies(for item: SemanticCorpusItem) -> [String: Double] {
        var counts: [String: Double] = [:]

        func addTokens(from text: String, weight: Double, includeUnigrams: Bool) {
            guard !text.isEmpty else { return }
            let tokenized = FtsSearchEngine.tokenizeForFts(text)
            for tok in tokenized.split(separator: " ") {
                let s = String(tok)
                guard !s.isEmpty, !stopTokens.contains(s) else { continue }
                let scalarCount = s.unicodeScalars.count
                if scalarCount == 1 {
                    if let sc = s.unicodeScalars.first, FtsSearchEngine.isCjkScalar(sc), includeUnigrams {
                        counts[s, default: 0.0] += weight * 0.35
                    }
                    continue
                }
                counts[s, default: 0.0] += weight
            }
        }

        addTokens(from: item.title, weight: 3.0, includeUnigrams: true)
        for tag in item.tags {
            let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !clean.isEmpty {
                counts["tag:\(clean)", default: 0.0] += 4.0
                addTokens(from: clean, weight: 2.8, includeUnigrams: true)
            }
        }
        addTokens(from: String(item.bodyText.prefix(6_000)), weight: 1.0, includeUnigrams: false)
        addTokens(from: item.visualText, weight: 1.8, includeUnigrams: true)

        // Sublinear TF scaling `1 + log(tf)` so long notes don't dominate purely by length
        for (k, v) in counts {
            counts[k] = v > 1.0 ? (1.0 + log(v)) : v
        }
        return counts
    }

    private static func computeDenseEmbedding(for item: SemanticCorpusItem) -> [Double]? {
        #if canImport(NaturalLanguage)
        let snippet = "\(item.title) \(item.tags.joined(separator: " ")) \(String(item.bodyText.prefix(280))) \(item.visualText)"
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard snippet.count >= 3 else { return nil }
        let langCode = OfflineAiEngine.shared.detectSourceLanguage(snippet)
        let nlLang: NLLanguage = {
            switch langCode {
            case "en": return .english
            case "ja": return .japanese
            case "ko": return .korean
            default: return .simplifiedChinese
            }
        }()
        if let sentEmb = NLEmbedding.sentenceEmbedding(for: nlLang),
           let vec = sentEmb.vector(for: snippet),
           !vec.isEmpty {
            return vec
        }
        return nil
        #else
        return nil
        #endif
    }

    private static func cosineDense(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0.0 }
        var dot = 0.0
        var na = 0.0
        var nb = 0.0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        let denom = sqrt(na * nb)
        return denom > 1e-12 ? (dot / denom) : 0.0
    }
}
