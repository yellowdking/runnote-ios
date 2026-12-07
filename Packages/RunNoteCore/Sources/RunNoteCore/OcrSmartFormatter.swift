import Foundation

/// Deterministic, pure-Swift post-OCR smart paragraph reflow & context-aware CJK punctuation/lexical proofreader (`v4.7.0`).
public enum OcrSmartFormatter {

    // MARK: - 1. Visual Row Model for Per-Column Geometric + Semantic Reflow

    public struct VisualRow: Sendable, Equatable {
        public var text: String
        public var minX: Double
        public var maxX: Double
        public var minY: Double
        public var maxY: Double
        public var height: Double
        public var hasWideInternalGap: Bool

        public init(
            text: String,
            minX: Double,
            maxX: Double,
            minY: Double,
            maxY: Double,
            height: Double? = nil,
            hasWideInternalGap: Bool = false
        ) {
            self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let x0 = min(minX, maxX)
            let x1 = max(minX, maxX)
            let y0 = min(minY, maxY)
            let y1 = max(minY, maxY)
            self.minX = x0
            self.maxX = x1
            self.minY = y0
            self.maxY = y1
            self.height = max(1e-4, height ?? (y1 - y0))
            self.hasWideInternalGap = hasWideInternalGap
        }

        public static func fromLayoutRow(_ row: [OcrLayoutBox], joinedText: String) -> VisualRow? {
            let trimmed = joinedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !row.isEmpty, !trimmed.isEmpty else { return nil }
            let minX = row.map(\.x).min() ?? 0.0
            let maxX = row.map(\.maxX).max() ?? 1.0
            let minY = row.map(\.y).min() ?? 0.0
            let maxY = row.map(\.maxY).max() ?? 1.0
            let allHeights = row.map(\.height).sorted()
            let bodyHeights = row.filter { !isSmallPunctuationBoxText($0.text) }.map(\.height).sorted()
            let medH = max(
                1e-4,
                bodyHeights.isEmpty ? allHeights[allHeights.count / 2] : bodyHeights[bodyHeights.count / 2]
            )

            var wideGap = trimmed.contains("  ")
            if !wideGap && row.count >= 2 {
                for idx in 1..<row.count {
                    if row[idx].x - row[idx - 1].maxX >= 1.8 * medH {
                        wideGap = true
                        break
                    }
                }
            }
            return VisualRow(
                text: trimmed,
                minX: minX,
                maxX: maxX,
                minY: minY,
                maxY: maxY,
                height: medH,
                hasWideInternalGap: wideGap
            )
        }
    }

    // MARK: - 2. Vision Multi-Candidate Scorer & Detached Small-Punctuation Detector

    private static let detachedPunctuationChars: Set<Character> = Set(
        "。．.，,、；;：:！？!?“”\"‘’'＂″（）()《》〈〉【】「」『』—–-…·•｡､･｢｣"
    )

    private static let katakanaLookalikes: Set<Character> = Set("ーニロハカエタト")

    /// Identifies short detached punctuation boxes (e.g. a small `。` or `“`/`”` box detected separately by Vision)
    /// while excluding digits/letters so superscripts (`x²`) and footnotes are never mis-grouped.
    public static func isSmallPunctuationBoxText(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4 else { return false }
        return trimmed.allSatisfy { detachedPunctuationChars.contains($0) }
    }

    /// Scores an Apple Vision `VNRecognizedText` candidate `(text, confidence)` so multi-candidate selection (`topCandidates(3)`)
    /// prefers candidates with intact `。`, balanced `“...”` / `‘...’`, and clean Hanzi over dropped periods or lookalikes.
    public static func scoreVisionCandidate(text: String, confidence: Double) -> Double {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return -1.0 }

        var score = confidence
        if trimmed.contains("\u{FFFD}") {
            score -= 0.25
        }

        let hasHanzi = containsHanzi(trimmed)
        let hasHiragana = containsHiragana(trimmed)

        if hasHanzi {
            if trimmed.contains("。") {
                score += 0.030
                if trimmed.hasSuffix("。") || trimmed.hasSuffix("。”") || trimmed.hasSuffix("。）") {
                    score += 0.010
                }
            }

            let cjkClausePunct: Set<Character> = Set("，、：；？！……——《》【】（）")
            var punctHits = 0
            for ch in trimmed where cjkClausePunct.contains(ch) {
                punctHits += 1
            }
            if punctHits > 0 {
                score += min(0.026, Double(punctHits) * 0.010)
            }

            // Balanced curly double quotes `“...”`
            let openDq = trimmed.filter { $0 == "“" }.count
            let closeDq = trimmed.filter { $0 == "”" }.count
            let straightDq = trimmed.filter { $0 == "\"" }.count
            if openDq > 0 && openDq == closeDq && straightDq == 0 && areCurlyQuotesProperlyOrdered(trimmed, open: "“", close: "”") {
                score += 0.036
            } else if straightDq > 0 || openDq != closeDq {
                score -= 0.016
            }

            // Balanced curly single quotes `‘...’`
            let openSq = trimmed.filter { $0 == "‘" }.count
            let closeSq = trimmed.filter { $0 == "’" }.count
            if openSq > 0 && openSq == closeSq && areCurlyQuotesProperlyOrdered(trimmed, open: "‘", close: "’") {
                score += 0.024
            }

            // Penalize trailing `[汉字][oO0]` or `[汉字]”0` misread from `。`
            let chars = Array(trimmed)
            if chars.count >= 2 {
                let last = chars[chars.count - 1]
                let prev = chars[chars.count - 2]
                if (last == "o" || last == "O") && isHanzi(prev) {
                    score -= 0.028
                } else if (last == "0" || last == "o" || last == "O" || last == "·" || last == "•") && (prev == "”" || prev == "\"") {
                    score -= 0.030
                } else if (last == "·" || last == "•") && isHanzi(prev) {
                    score -= 0.024
                } else if last == "." && isHanzi(prev) {
                    score -= 0.014
                }
            }

            // Penalize Katakana lookalikes inside non-Japanese Chinese text
            if !hasHiragana {
                var kataPenaltyCount = 0
                for ch in chars where katakanaLookalikes.contains(ch) {
                    kataPenaltyCount += 1
                }
                if kataPenaltyCount > 0 {
                    score -= min(0.08, Double(kataPenaltyCount) * 0.026)
                }
            }
        }

        return score
    }

    private static func areCurlyQuotesProperlyOrdered(_ text: String, open: Character, close: Character) -> Bool {
        var depth = 0
        for ch in text {
            if ch == open {
                depth += 1
            } else if ch == close {
                depth -= 1
                if depth < 0 { return false }
            }
        }
        return depth == 0
    }

    // MARK: - 3. Per-Column Geometric + Semantic Paragraph Reflow

    private static let headingPrefixRegex = try! NSRegularExpression(
        pattern: #"^(?:#{1,6}\s+|第[零〇一二三四五六七八九十百千万0-9]+\s*[章节篇部分条讲回卷](?:\s|$|[：:]))"#
    )

    private static let listItemRegex = try! NSRegularExpression(
        pattern: #"^(?:[-*+]\s+\[[ xX]\]\s*|[•·▪◦●○◆◇\-*+]\s+|\d{1,2}(?:[、)]\s*|\.\s+|\.(?=[\u4E00-\u9FFFA-Za-z]))|[（(][\d一二三四五六七八九十]+[)）]\s*|[①-⑳]\s*|[一二三四五六七八九十]+[、.]\s*)"#
    )

    private static let shortKeyValueRegex = try! NSRegularExpression(
        pattern: #"^[\u4E00-\u9FFFA-Za-z0-9_]{1,10}\s*[：:]\s*\S+"#
    )

    /// Reflows soft-wrapped visual lines within a single XY-cut leaf column into coherent paragraphs
    /// while preserving headings, bullet/numbered lists, tables/wide-gap rows, math formulas, key-value lines,
    /// and first-line-indented or gap-separated paragraphs on distinct lines.
    public static func reflowVisualRows(_ rows: [VisualRow]) -> [String] {
        let valid = rows.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard valid.count > 1 else {
            return valid.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        }

        let minXs = valid.map(\.minX).sorted()
        let maxXs = valid.map(\.maxX).sorted()
        let heights = valid.map(\.height).sorted()

        let colLeft = sortedPercentile(minXs, q: 0.10)
        let colRight = maxXs.last ?? 1.0
        let colWidth = max(1e-4, colRight - colLeft)
        let medH = max(1e-4, sortedPercentile(heights, q: 0.50))

        var positiveGaps: [Double] = []
        positiveGaps.reserveCapacity(valid.count - 1)
        for i in 1..<valid.count {
            let g = valid[i].minY - valid[i - 1].maxY
            if g > 1e-5 && g <= 4.0 * medH {
                positiveGaps.append(g)
            }
        }
        positiveGaps.sort()
        let medGap = positiveGaps.isEmpty ? (0.35 * medH) : sortedPercentile(positiveGaps, q: 0.50)
        let maxMergeGap = max(0.82 * medH, 1.72 * medGap)

        func isHeadingRow(_ row: VisualRow) -> Bool {
            let trimmed = row.text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return false }
            if row.height >= 1.28 * medH {
                return true
            }
            let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            let nonWsCount = trimmed.filter { !$0.isWhitespace }.count
            if nonWsCount <= 36 && !trimmed.hasSuffix("，") && !trimmed.hasSuffix(",") {
                if headingPrefixRegex.firstMatch(in: trimmed, range: nsRange) != nil {
                    return true
                }
            }
            let leftIndent = row.minX - colLeft
            let rightSlack = colRight - row.maxX
            let rowW = row.maxX - row.minX
            if colWidth >= 5.5 * medH
                && leftIndent >= 0.14 * colWidth
                && rightSlack >= 0.14 * colWidth
                && abs(leftIndent - rightSlack) <= 0.20 * colWidth
                && rowW <= 0.74 * colWidth
                && nonWsCount <= 32
                && !trimmed.hasSuffix("，")
                && !trimmed.hasSuffix(",") {
                return true
            }
            return false
        }

        func isListItem(_ text: String) -> Bool {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return false }
            let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            return listItemRegex.firstMatch(in: trimmed, range: nsRange) != nil
        }

        func isStructuredStandaloneRow(_ row: VisualRow) -> Bool {
            let trimmed = row.text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return false }
            if row.hasWideInternalGap || trimmed.contains("  ") {
                return true
            }
            if trimmed.hasPrefix("|") || trimmed.hasSuffix("|") || NoteCodec.parseGfmTableAlignments(trimmed) != nil {
                return true
            }
            if trimmed.hasPrefix(">") || trimmed.hasPrefix("```") || trimmed == "---" || trimmed == "***" || trimmed == "___" {
                return true
            }
            if (trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$"))
                || (OcrLayoutEngine.containsMathIndicators(trimmed) && !containsHanzi(trimmed)) {
                return true
            }
            // Short `Key：Value` metadata line (e.g. `作者：张三`, `日期：2026-12-07`)
            if (row.maxX - colLeft) < 0.78 * colWidth {
                let nonWsCount = trimmed.filter { !$0.isWhitespace }.count
                if nonWsCount <= 28 && !trimmed.contains("，") && !trimmed.contains("。") {
                    let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
                    if shortKeyValueRegex.firstMatch(in: trimmed, range: nsRange) != nil {
                        return true
                    }
                }
            }
            return false
        }

        var paragraphs: [String] = []
        var accText = valid[0].text
        var prevRow = valid[0]

        for idx in 1..<valid.count {
            let currRow = valid[idx]
            let currTrimmed = currRow.text

            var shouldMerge = false
            if colWidth >= 5.5 * medH {
                let vGap = currRow.minY - prevRow.maxY
                let leftIndent = currRow.minX - colLeft
                let comparableHeight = max(prevRow.height, currRow.height) <= 1.32 * max(1e-5, min(prevRow.height, currRow.height))
                let isIndentedNewPara = currTrimmed.hasPrefix("　") || leftIndent >= 1.35 * medH
                let prevEndsColon = accText.hasSuffix("：") || accText.hasSuffix(":")

                if vGap >= -0.35 * medH
                    && vGap <= maxMergeGap
                    && comparableHeight
                    && !isIndentedNewPara
                    && !prevEndsColon
                    && !isHeadingRow(prevRow)
                    && !isHeadingRow(currRow)
                    && !isStructuredStandaloneRow(prevRow)
                    && !isStructuredStandaloneRow(currRow)
                    && !isListItem(currTrimmed) {
                    let prevFill = (prevRow.maxX - colLeft) / colWidth
                    let unclosed = hasUnclosedQuoteOrBracket(accText)
                    let endsTerminal = endsWithTerminalSentencePunctuation(accText)

                    if prevFill >= 0.84 {
                        shouldMerge = true
                    } else if (!endsTerminal || unclosed) && prevFill >= 0.74 {
                        shouldMerge = true
                    } else if unclosed && prevFill >= 0.66 {
                        shouldMerge = true
                    }
                }
            }

            if shouldMerge {
                accText = joinSoftWrappedLines(prev: accText, next: currTrimmed)
                prevRow = currRow
            } else {
                paragraphs.append(accText)
                accText = currTrimmed
                prevRow = currRow
            }
        }
        paragraphs.append(accText)
        return paragraphs
    }

    /// Smoothly joins two soft-wrapped lines within a single paragraph, de-hyphenating split English words
    /// and joining CJK characters without artificial spaces.
    public static func joinSoftWrappedLines(prev: String, next: String) -> String {
        let a = prev.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = next.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }

        // English word-wrap de-hyphenation (`recog-\nnition` -> `recognition`, preserving `UTF-8` & `iOS-Based`)
        if a.count >= 2 && a.hasSuffix("-") && !a.hasSuffix("--") {
            let beforeDash = a[a.index(a.endIndex, offsetBy: -2)]
            if let nextFirst = b.first,
               beforeDash.isASCII && beforeDash.isLetter,
               nextFirst.isASCII && nextFirst.isLetter && nextFirst.isLowercase {
                return String(a.dropLast()) + b
            }
        }

        guard let lastCh = a.last, let firstCh = b.first else {
            return a + b
        }
        if isCjkOrFullwidth(lastCh)
            || isCjkOrFullwidth(firstCh)
            || ".,!?;:)]}%”’）》】」』、，。！？；：".contains(firstCh)
            || "“‘（《【「『([".contains(lastCh) {
            return a + b
        }
        return "\(a) \(b)"
    }

    private static func endsWithTerminalSentencePunctuation(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let closingWrappers: Set<Character> = Set("”’\"'）》】」』)]")
        let chars = Array(trimmed)
        var idx = chars.count - 1
        while idx >= 0 && closingWrappers.contains(chars[idx]) {
            idx -= 1
        }
        guard idx >= 0 else { return false }
        let ch = chars[idx]
        if "。！？!?;；：:".contains(ch) {
            return true
        }
        if ch == "." || ch == "．" || ch == "·" || ch == "•" {
            if idx > 0 && isHanzi(chars[idx - 1]) {
                return true
            }
            // English sentence period (not decimal `3.` if digit-only, though at EOL `word.` is terminal)
            if (ch == "." || ch == "．") && idx > 0 && chars[idx - 1].isASCII && chars[idx - 1].isLetter {
                return true
            }
        }
        return false
    }

    private static func hasUnclosedQuoteOrBracket(_ text: String) -> Bool {
        let pairs: [(Character, Character)] = [
            ("“", "”"),
            ("‘", "’"),
            ("（", "）"),
            ("《", "》"),
            ("【", "】"),
            ("「", "」"),
        ]
        for (openCh, closeCh) in pairs {
            var depth = 0
            for ch in text {
                if ch == openCh { depth += 1 }
                else if ch == closeCh && depth > 0 { depth -= 1 }
            }
            if depth > 0 {
                return true
            }
        }
        if containsHanzi(text) {
            let straightQuotes = text.filter { $0 == "\"" }.count
            if straightQuotes % 2 == 1 {
                return true
            }
        }
        return false
    }

    // MARK: - 4. Context-Aware Punctuation & Lexical Proofreading

    private static let protectedSpanRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"```[\s\S]*?```"#),
        try! NSRegularExpression(pattern: #"\$\$[\s\S]+?\$\$"#),
        try! NSRegularExpression(pattern: #"`[^`\n]+`"#),
        try! NSRegularExpression(pattern: #"\$(?!\s)[^\$\n\u4E00-\u9FFF]+?(?<!\s)\$"#),
        try! NSRegularExpression(pattern: #"!?\[[^\]]*\]\([^\)\n]+\)"#),
        try! NSRegularExpression(pattern: #"\[\[[^\[\]\n]+\]\]"#),
        try! NSRegularExpression(pattern: #"https?://[^\s<>\"“”‘’）)】]+"#),
        try! NSRegularExpression(pattern: #"<[A-Za-z/!][^>\n]*>"#),
    ]

    private static let leadingMarkdownPrefixRegex = try! NSRegularExpression(
        pattern: #"^(\s*(?:#{1,6}\s+|[-*+]\s+\[[ xX]\]\s+|[-*+]\s+|>\s+|\d{1,3}\.\s+))"#
    )

    private static let katakanaOnePrecedingSet: Set<Character> = Set("第统唯单某同逐每合专万千百十周初之如归")
    private static let katakanaOneFollowingSet: Set<Character> = Set(
        "个定致些直般起样百千万亿年月日天次点步项条份种套批层代线面边旁半会儿体律概再并共、.．"
    )
    private static let katakanaCharToHanziMap: [Character: Character] = [
        "ニ": "二",
        "ロ": "口",
        "ハ": "八",
        "カ": "力",
        "エ": "工",
        "タ": "夕",
        "ト": "卜",
    ]
    private static let halfwidthPunctMap: [Character: Character] = [
        "｡": "。",
        "､": "、",
        "･": "·",
        "｢": "「",
        "｣": "」",
    ]

    private static let chineseNumeralSet: Set<Character> = Set("零〇一二三四五六七八九十")
    private static let numericUnitSuffixSet: Set<Character> = Set("%％℃°年月日天时分秒元块万亿千百个项条次页章节号倍")

    /// High-certainty Chinese OCR visual-confusion lexical collocations (`己/已`, `未/末`, `即/既`, `侯/候`, `拔/拨`).
    private static let chineseLexicalReplacements: [(wrong: String, right: String)] = [
        // 4-char idioms first
        ("本未倒置", "本末倒置"),
        ("细枝未节", "细枝末节"),
        ("损人利已", "损人利己"),
        ("各抒已见", "各抒己见"),
        ("身不由已", "身不由己"),
        ("一触既发", "一触即发"),
        ("迫不急待", "迫不及待"),
        // 3-char collocations
        ("不得己", "不得已"),
        ("己就绪", "已就绪"),
        ("己完成", "已完成"),
        ("己保存", "已保存"),
        ("己配对", "已配对"),
        ("己连接", "已连接"),
        ("己连通", "已连通"),
        ("己开启", "已开启"),
        ("己关闭", "已关闭"),
        ("末命名", "未命名"),
        ("全天侯", "全天候"),
        // 2-char collocations: 己 <-> 已
        ("自已", "自己"),
        ("知已", "知己"),
        ("克已", "克己"),
        ("己经", "已经"),
        ("己有", "已有"),
        ("己知", "已知"),
        ("而己", "而已"),
        ("早己", "早已"),
        ("现己", "现已"),
        ("业己", "业已"),
        ("久己", "久已"),
        // 2-char collocations: 未 <-> 末
        ("周未", "周末"),
        ("未尾", "末尾"),
        ("期未", "期末"),
        ("年未", "年末"),
        ("月未", "月末"),
        ("岁未", "岁末"),
        ("始未", "始末"),
        ("未端", "末端"),
        ("未梢", "末梢"),
        ("末来", "未来"),
        ("末能", "未能"),
        ("末必", "未必"),
        ("尚末", "尚未"),
        ("从末", "从未"),
        ("末曾", "未曾"),
        ("末知", "未知"),
        ("末免", "未免"),
        ("末尝", "未尝"),
        // 2-char collocations: 即 <-> 既
        ("既使", "即使"),
        ("立既", "立即"),
        ("既将", "即将"),
        ("既刻", "即刻"),
        ("即然", "既然"),
        ("即往", "既往"),
        // 2-char collocations: 侯 <-> 候
        ("时侯", "时候"),
        ("等侯", "等候"),
        ("气侯", "气候"),
        ("问侯", "问候"),
        ("守侯", "守候"),
        ("侯选", "候选"),
        ("侯车", "候车"),
        ("侯机", "候机"),
        ("症侯", "症候"),
        ("火侯", "火候"),
        // 2-char collocations: 拔 <-> 拨
        ("拔打", "拨打"),
        ("调拔", "调拨"),
        ("点拔", "点拨"),
        ("拔款", "拨款"),
        ("拔冗", "拨冗"),
        ("挑拔", "挑拨"),
        ("海拨", "海拔"),
        ("选拨", "选拔"),
        ("提拨", "提拔"),
    ]

    /// Proofreads OCR text with full protection for code spans, LaTeX math, URLs, Markdown links/tables, and HTML tags.
    public static func proofreadText(_ raw: String) -> String {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return raw
        }
        var working = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Stage 0: Protect code fences, inline code, LaTeX math, Markdown media/links, URLs, and HTML tags
        var placeholders: [String] = []
        for regex in protectedSpanRegexes {
            let matches = regex.matches(
                in: working,
                range: NSRange(working.startIndex..<working.endIndex, in: working)
            )
            if matches.isEmpty { continue }
            for m in matches.reversed() {
                guard let r = Range(m.range(at: 0), in: working) else { continue }
                let snippet = String(working[r])
                if snippet.contains("\u{0000}RNPROT") {
                    continue
                }
                let idx = placeholders.count
                placeholders.append(snippet)
                working.replaceSubrange(r, with: "\u{0000}RNPROT\(idx)\u{0000}")
            }
        }

        let docHasHiragana = containsHiragana(working)
        let lines = working.components(separatedBy: "\n")
        var outLines: [String] = []
        outLines.reserveCapacity(lines.count)

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                outLines.append("")
                continue
            }
            // GFM table delimiter lines (`| --- | ---: |`) remain untouched
            if NoteCodec.parseGfmTableAlignments(trimmed) != nil {
                outLines.append(line)
                continue
            }
            // GFM pipe table content lines: proofread cell contents individually while preserving `|` structure
            if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count >= 3 {
                outLines.append(proofreadGfmTableRowLine(trimmed, docHasHiragana: docHasHiragana))
                continue
            }
            outLines.append(proofreadSingleLine(line, docHasHiragana: docHasHiragana))
        }

        var result = outLines.joined(separator: "\n")

        // Restore protected spans in reverse order (in case an outer span ever wrapped an inner placeholder)
        for idx in placeholders.indices.reversed() {
            result = result.replacingOccurrences(of: "\u{0000}RNPROT\(idx)\u{0000}", with: placeholders[idx])
        }
        return result
    }

    /// Proofreads a single table cell string safely for GFM / HTML table reconstruction.
    public static func proofreadTableCell(_ cell: String) -> String {
        let trimmed = cell.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return proofreadText(trimmed)
    }

    private static func proofreadGfmTableRowLine(_ rowLine: String, docHasHiragana: Bool) -> String {
        let inner = String(rowLine.dropFirst().dropLast())
        let chars = Array(inner)
        var rawCells: [String] = []
        var cur = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "\\" && i + 1 < chars.count && chars[i + 1] == "|" {
                cur.append("\\|")
                i += 2
                continue
            }
            if chars[i] == "|" {
                rawCells.append(cur.trimmingCharacters(in: .whitespaces))
                cur = ""
                i += 1
                continue
            }
            cur.append(chars[i])
            i += 1
        }
        rawCells.append(cur.trimmingCharacters(in: .whitespaces))
        let cleaned = rawCells.map { cell in
            cell.isEmpty ? "" : proofreadSingleLine(cell, docHasHiragana: docHasHiragana)
        }
        return "| " + cleaned.joined(separator: " | ") + " |"
    }

    private static func proofreadSingleLine(_ rawLine: String, docHasHiragana: Bool) -> String {
        // Detach leading Markdown block prefix (`# `, `- [ ] `, `- `, `1. `, `> `) or leading fullwidth/space indentation
        let prefix: String
        var body: String
        let fullNs = NSRange(rawLine.startIndex..<rawLine.endIndex, in: rawLine)
        if let m = leadingMarkdownPrefixRegex.firstMatch(in: rawLine, range: fullNs),
           let r = Range(m.range(at: 1), in: rawLine) {
            prefix = String(rawLine[r])
            body = String(rawLine[r.upperBound...])
        } else {
            let lead = rawLine.prefix { $0 == " " || $0 == "\t" || $0 == "　" }
            prefix = String(lead)
            body = String(rawLine.dropFirst(lead.count))
        }

        guard !body.isEmpty else { return rawLine }

        // 1. Fullwidth ASCII alphanumerics & halfwidth CJK punctuation normalization
        body = normalizeFullwidthAndHalfwidthChars(body)

        // 2. Katakana lookalike repair in Chinese context (only when no Hiragana and no genuine Japanese Katakana words)
        if !docHasHiragana && containsHanzi(body) && !containsGenuineJapaneseKatakana(body) {
            body = repairKatakanaLookalikesInChinese(body)
        }

        // 3. Remove spurious single OCR spaces between CJK characters / fullwidth CJK punctuation (preserving `"  "` 2+ spaces!)
        body = removeSpuriousSingleCjkSpaces(body)

        // 4. Numeric/unit lookalikes (`2O26年`, `1O0%`, `l00%`, `O.35`, `二口二六年`) + high-certainty Chinese lexical collocations
        body = repairNumericAndChineseCollocations(body)

        // 5. Ellipsis (`...` / `。。。` -> `……`), CJK dash (`--` -> `——`), and doubled single-quote normalization
        if containsHanzi(body) {
            body = normalizeMultiCharCjkPunctuation(body)
        }

        // 6. Stack-based paired double quotes `“...”` & single quotes `‘...’` state machine
        if containsHanzi(body) || body.contains("“") || body.contains("”") || body.contains("‘") || body.contains("’") {
            body = balanceCurlyQuotesInLine(body)
        }

        // 7. Precision CJK punctuation restoration (`。`, `，`, `；`, `：`, `？`, `！`, `（）`)
        if containsHanzi(body) {
            body = restoreCjkPunctuationInLine(body)
            body = removeSpuriousSingleCjkSpaces(body)
        }

        return prefix + body
    }

    // MARK: - Stage Helpers

    private static func normalizeFullwidthAndHalfwidthChars(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count)
        let hasCjk = containsHanzi(input)

        for ch in input {
            if let mappedHalf = halfwidthPunctMap[ch], hasCjk {
                out.append(mappedHalf)
                continue
            }
            if ch == "＂" {
                out.append("\"")
                continue
            }
            if ch.unicodeScalars.count == 1, let sc = ch.unicodeScalars.first {
                let v = sc.value
                // Fullwidth `０-９` (FF10..FF19), `Ａ-Ｚ` (FF21..FF3A), `ａ-ｚ` (FF41..FF5A)
                if (0xFF10...0xFF19).contains(v) || (0xFF21...0xFF3A).contains(v) || (0xFF41...0xFF5A).contains(v) {
                    if let asciiSc = UnicodeScalar(v - 0xFEE0) {
                        out.append(Character(asciiSc))
                        continue
                    }
                }
            }
            out.append(ch)
        }
        return out
    }

    private static func containsGenuineJapaneseKatakana(_ text: String) -> Bool {
        for sc in text.unicodeScalars {
            let v = sc.value
            if (0x30A1...0x30FA).contains(v) {
                let ch = Character(sc)
                if !katakanaLookalikes.contains(ch) {
                    return true
                }
            }
        }
        return false
    }

    private static func repairKatakanaLookalikesInChinese(_ input: String) -> String {
        var working = input.replacingOccurrences(of: "ーー", with: "——")
        let chars = Array(working)
        var out: [Character] = []
        out.reserveCapacity(chars.count)

        for i in 0..<chars.count {
            let ch = chars[i]
            let prev: Character? = i > 0 ? chars[i - 1] : nil
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            if ch == "ー" {
                let prevMatch = prev.map { katakanaOnePrecedingSet.contains($0) } ?? false
                let nextMatch = next.map { katakanaOneFollowingSet.contains($0) } ?? false
                if prevMatch || nextMatch {
                    out.append("一")
                } else if (prev?.isNumber == true) && (next?.isNumber == true) {
                    out.append("—")
                } else if (prev.map(isHanzi) == true) || (next.map(isHanzi) == true) {
                    out.append("一")
                } else {
                    out.append(ch)
                }
                continue
            }

            if let hanziReplacement = katakanaCharToHanziMap[ch] {
                let prevCjk = prev.map { isHanzi($0) || isCjkFullwidthPunctuation($0) || katakanaLookalikes.contains($0) || $0 == "〇" } ?? false
                let nextCjk = next.map { isHanzi($0) || isCjkFullwidthPunctuation($0) || katakanaLookalikes.contains($0) || $0 == "〇" } ?? false
                if prevCjk || nextCjk {
                    out.append(hanziReplacement)
                    continue
                }
            }

            out.append(ch)
        }
        working = String(out)
        return working
    }

    private static func removeSpuriousSingleCjkSpaces(_ input: String) -> String {
        let chars = Array(input)
        guard chars.count >= 3 else { return input }
        var out: [Character] = []
        out.reserveCapacity(chars.count)

        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if (ch == " " || ch == "\t") && i > 0 && i + 1 < chars.count {
                let prev = chars[i - 1]
                let next = chars[i + 1]
                // Never touch runs of 2+ spaces (`"  "` wide tabular gaps!)
                let prevIsSpace = (prev == " " || prev == "\t")
                let nextIsSpace = (next == " " || next == "\t")
                if !prevIsSpace && !nextIsSpace {
                    let leftCjk = isHanzi(prev) || isCjkFullwidthPunctuation(prev)
                    let rightCjk = isHanzi(next) || isCjkFullwidthPunctuation(next)
                    if leftCjk && rightCjk {
                        i += 1
                        continue
                    }
                    // Fullwidth CJK clause punctuation already carries fullwidth glyph spacing; drop redundant single ASCII space after it
                    if "，。！？；：、".contains(prev) {
                        i += 1
                        continue
                    }
                    // Also collapse `汉字 .` / `汉字 ,` when followed by EOL or Hanzi/quote
                    if isHanzi(prev) && ".,;:?!".contains(next) {
                        let afterPunct: Character? = (i + 2 < chars.count) ? chars[i + 2] : nil
                        if afterPunct == nil
                            || afterPunct == " "
                            || afterPunct.map({ isHanzi($0) || isCjkFullwidthPunctuation($0) || $0 == "\"" || $0 == "'" }) == true {
                            i += 1
                            continue
                        }
                    }
                }
            }
            out.append(ch)
            i += 1
        }
        return String(out)
    }

    private static func repairNumericAndChineseCollocations(_ input: String) -> String {
        var chars = Array(input)
        // 1. Numeric / unit `O`/`o` -> `0` and `l`/`I` -> `1`
        if chars.count >= 2 {
            for i in 0..<chars.count {
                let ch = chars[i]
                let prev: Character? = i > 0 ? chars[i - 1] : nil
                let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

                if ch == "O" || ch == "o" {
                    let prevDigit = prev.map { $0.isASCII && $0.isNumber } ?? false
                    let nextDigit = next.map { $0.isASCII && $0.isNumber } ?? false
                    let nextUnit = next.map { numericUnitSuffixSet.contains($0) } ?? false
                    if prevDigit && (nextDigit || nextUnit) {
                        chars[i] = "0"
                    } else if next == ".",
                              (i + 2 < chars.count && chars[i + 2].isASCII && chars[i + 2].isNumber),
                              !(prev?.isASCII == true && prev?.isLetter == true) {
                        chars[i] = "0"
                    }
                } else if (ch == "l" || ch == "I"),
                          !(prev?.isASCII == true && (prev?.isLetter == true || prev?.isNumber == true)),
                          next == "0" {
                    // Check entire digit tail ends at unit, whitespace, CJK, punctuation, or EOL (e.g. `l00%`, `I00元`)
                    var k = i + 1
                    while k < chars.count && chars[k].isASCII && chars[k].isNumber {
                        k += 1
                    }
                    let tailOk: Bool
                    if k == chars.count {
                        tailOk = (k - i) >= 3 // e.g. `l00` at EOL
                    } else {
                        let tailCh = chars[k]
                        tailOk = numericUnitSuffixSet.contains(tailCh)
                            || (!(tailCh.isASCII && tailCh.isLetter) && (k - i >= 3 || tailCh == "%"))
                    }
                    if tailOk {
                        chars[i] = "1"
                    }
                }
            }

            // Chinese year `二口二六年` / `二口口八年` -> `二〇二六年` / `二〇〇八年`
            for i in 1..<(chars.count - 1) where chars[i] == "口" {
                if chineseNumeralSet.contains(chars[i - 1]) {
                    var k = i + 1
                    while k < chars.count && (chineseNumeralSet.contains(chars[k]) || chars[k] == "口") {
                        k += 1
                    }
                    if k < chars.count && chars[k] == "年" && k >= i + 1 {
                        chars[i] = "〇"
                    }
                }
            }
        }

        var working = String(chars)

        // 2. High-certainty Chinese visual-confusion lexical collocations
        if containsHanzi(working) {
            for pair in chineseLexicalReplacements where !pair.wrong.isEmpty {
                if working.contains(pair.wrong) {
                    working = working.replacingOccurrences(of: pair.wrong, with: pair.right)
                }
            }
        }
        return working
    }

    private static func normalizeMultiCharCjkPunctuation(_ input: String) -> String {
        var s = input
        if s.contains("。。。") {
            s = s.replacingOccurrences(of: "。。。", with: "……")
        }
        // `...` adjacent to CJK -> `……`
        if s.contains("...") {
            let chars = Array(s)
            var out: [Character] = []
            var i = 0
            while i < chars.count {
                if i + 2 < chars.count && chars[i] == "." && chars[i + 1] == "." && chars[i + 2] == "." {
                    var dotEnd = i + 3
                    while dotEnd < chars.count && chars[dotEnd] == "." {
                        dotEnd += 1
                    }
                    let prev: Character? = i > 0 ? chars[i - 1] : nil
                    let next: Character? = dotEnd < chars.count ? chars[dotEnd] : nil
                    let cjkAdj = (prev.map { isHanzi($0) || isCjkFullwidthPunctuation($0) } ?? false)
                        || (next.map { isHanzi($0) || isCjkFullwidthPunctuation($0) } ?? false)
                    if cjkAdj {
                        out.append("…")
                        out.append("…")
                        i = dotEnd
                        continue
                    }
                }
                out.append(chars[i])
                i += 1
            }
            s = String(out)
        }
        // Single `…` adjacent to CJK -> `……`
        if s.contains("…") {
            let chars = Array(s)
            var out: [Character] = []
            var i = 0
            while i < chars.count {
                if chars[i] == "…" {
                    let prevIsEllip = (i > 0 && chars[i - 1] == "…")
                    let nextIsEllip = (i + 1 < chars.count && chars[i + 1] == "…")
                    if !prevIsEllip && !nextIsEllip {
                        out.append("…")
                        out.append("…")
                    } else {
                        out.append("…")
                    }
                } else {
                    out.append(chars[i])
                }
                i += 1
            }
            s = String(out)
        }
        // Exact 2 hyphens `--` adjacent to Hanzi -> `——` (never touch `---`+)
        if s.contains("--") {
            let chars = Array(s)
            var out: [Character] = []
            var i = 0
            while i < chars.count {
                if i + 1 < chars.count && chars[i] == "-" && chars[i + 1] == "-" {
                    let prevIsDash = (i > 0 && chars[i - 1] == "-")
                    let nextIsDash = (i + 2 < chars.count && chars[i + 2] == "-")
                    let prev: Character? = i > 0 ? chars[i - 1] : nil
                    let next: Character? = (i + 2 < chars.count) ? chars[i + 2] : nil
                    let cjkAdj = (prev.map(isHanzi) ?? false) || (next.map(isHanzi) ?? false)
                    if !prevIsDash && !nextIsDash && cjkAdj {
                        out.append("—")
                        out.append("—")
                        i += 2
                        continue
                    }
                }
                out.append(chars[i])
                i += 1
            }
            s = String(out)
        }
        // Doubled single quotes `''` / `’’` / `‘‘` adjacent to CJK -> `"` (paired into `“...”` by quote state machine)
        for dblSingle in ["''", "’’", "‘‘"] where s.contains(dblSingle) {
            s = s.replacingOccurrences(of: dblSingle, with: "\"")
        }
        return s
    }

    private static func balanceCurlyQuotesInLine(_ input: String) -> String {
        let chars = Array(input)
        guard !chars.isEmpty else { return input }

        let doubleQuoteSet: Set<Character> = Set(["\"", "“", "”", "″"])
        let singleQuoteSet: Set<Character> = Set(["'", "‘", "’"])

        // Pre-classify which positions are eligible CJK double-quote or single-quote delimiters
        var isEligibleDouble = [Bool](repeating: false, count: chars.count)
        var isEligibleSingle = [Bool](repeating: false, count: chars.count)

        var inAsciiAttrQuote = false
        var preScanDoubleOpen = false
        for i in 0..<chars.count {
            let ch = chars[i]
            let prev: Character? = i > 0 ? chars[i - 1] : nil
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            if inAsciiAttrQuote {
                if ch == "\"" {
                    inAsciiAttrQuote = false
                }
                continue
            }
            if ch == "\"" && prev == "=" {
                inAsciiAttrQuote = true
                continue
            }

            if doubleQuoteSet.contains(ch) {
                if !preScanDoubleOpen,
                   (ch == "\"" || ch == "″"),
                   let p = prev, p.isASCII && p.isNumber {
                    // When no quote is open, `24"` followed by EOL, space, or punctuation is an inch/second mark
                    let followedByBoundary = (next == nil)
                        || (next?.isWhitespace == true)
                        || (next.map { "，。、；：！？,.;:!?)）】".contains($0) } ?? false)
                    let hasLaterQuote = ((i + 1)..<chars.count).contains { doubleQuoteSet.contains(chars[$0]) }
                    if followedByBoundary || !hasLaterQuote {
                        continue
                    }
                }
                isEligibleDouble[i] = true
                preScanDoubleOpen.toggle()
                continue
            }

            if singleQuoteSet.contains(ch) {
                // Preserve English contractions & possessives (`don't`, `user's`, `O'Reilly`)
                if let p = prev, let n = next, p.isASCII && p.isLetter && n.isASCII && n.isLetter {
                    continue
                }
                // Preserve plural possessive (`users' notes`)
                if ch == "'" && (prev == "s" || prev == "S") && (next == " " || next == nil) {
                    let hasLaterSingle = ((i + 1)..<chars.count).contains { singleQuoteSet.contains(chars[$0]) }
                    if !hasLaterSingle {
                        continue
                    }
                }
                // Preserve prime/foot mark (`5'10"`)
                if ch == "'", let p = prev, p.isASCII && p.isNumber {
                    let hasLaterSingle = ((i + 1)..<chars.count).contains { singleQuoteSet.contains(chars[$0]) }
                    if !hasLaterSingle {
                        continue
                    }
                }
                isEligibleSingle[i] = true
            }
        }

        let doubleIndices = isEligibleDouble.enumerated().compactMap { $0.element ? $0.offset : nil }
        let totalSingle = isEligibleSingle.filter { $0 }.count

        let closingFollowerPunct: Set<Character> = Set("，。！？；：、）》】」』.,!?;:)]")
        let nestedExcludedConnectors: Set<String> = [
            "和", "与", "及", "或", "以及", "或者", "跟", "同", "至", "到", "对", "向", "、", "，", ",",
        ]

        func isSentenceTerminalBeforeQuote(at quoteCharIdx: Int) -> Bool {
            guard quoteCharIdx > 0 else { return false }
            let p = chars[quoteCharIdx - 1]
            if "。！？.!?".contains(p) {
                return true
            }
            if (p == "o" || p == "O" || p == "·" || p == "•") && quoteCharIdx >= 2 && isHanzi(chars[quoteCharIdx - 2]) {
                return true
            }
            return false
        }

        func shouldOpenNestedSingleQuotePair(dIdx: Int, outerOpenDIdx: Int) -> Bool {
            guard dIdx + 2 < doubleIndices.count else { return false }
            let i = doubleIndices[dIdx]
            let j = doubleIndices[dIdx + 1]
            guard i + 1 < chars.count, j > i + 1 else { return false }

            let afterI = chars[i + 1]
            if afterI.isWhitespace || closingFollowerPunct.contains(afterI) {
                return false
            }
            if isSentenceTerminalBeforeQuote(at: i) {
                return false
            }

            let innerText = String(chars[(i + 1)..<j]).trimmingCharacters(in: .whitespaces)
            guard !innerText.isEmpty,
                  !nestedExcludedConnectors.contains(innerText),
                  !innerText.hasPrefix("、"),
                  !innerText.hasPrefix("，"),
                  !innerText.hasPrefix(","),
                  !innerText.hasSuffix("："),
                  !innerText.hasSuffix(":"),
                  !innerText.contains("。"),
                  !innerText.contains("！"),
                  !innerText.contains("？") else {
                return false
            }

            let outerCharIdx = doubleIndices[outerOpenDIdx]

            // Signal 1: Vision explicitly detected directional `“` ... `“` ... `”` ... `”`
            if chars[outerCharIdx] == "“" && chars[i] == "“" && chars[j] == "”" {
                for m in (dIdx + 2)..<doubleIndices.count where (m - outerOpenDIdx) % 2 == 1 {
                    let closeCh = chars[doubleIndices[m]]
                    if closeCh == "”" || closeCh == "\"" {
                        return true
                    }
                }
            }

            // Signal 2: Colon-introduced full-sentence quotation ending with terminal punctuation inside the outer closing quote
            let precededByColon = outerCharIdx > 0 && (chars[outerCharIdx - 1] == "：" || chars[outerCharIdx - 1] == ":")
            if precededByColon {
                for m in (dIdx + 2)..<doubleIndices.count where (m - outerOpenDIdx) % 2 == 1 {
                    var earlierTerminalClose = false
                    for q in (outerOpenDIdx + 1)..<m where isSentenceTerminalBeforeQuote(at: doubleIndices[q]) {
                        earlierTerminalClose = true
                        break
                    }
                    if !earlierTerminalClose && isSentenceTerminalBeforeQuote(at: doubleIndices[m]) {
                        return true
                    }
                }
            }

            return false
        }

        var resolvedDoubleByIndex: [Int: Character] = [:]
        resolvedDoubleByIndex.reserveCapacity(doubleIndices.count)
        var doubleOpen = false
        var outerOpenDIdx = 0
        var dIdx = 0
        while dIdx < doubleIndices.count {
            let i = doubleIndices[dIdx]
            let remaining = doubleIndices.count - (dIdx + 1)
            if !doubleOpen {
                let prev: Character? = i > 0 ? chars[i - 1] : nil
                let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil
                let atClauseEnd = (next == nil)
                    || ((next == "0" || next == "o" || next == "O" || next == "·" || next == "•") && i + 2 == chars.count)
                    || (next.map { closingFollowerPunct.contains($0) } ?? false)
                let afterContent = prev.map { isHanzi($0) || "。！？.!?)）】》".contains($0) || $0.isNumber || $0.isLetter } ?? false
                if remaining == 0 && doubleIndices.count == 1 && i > 0 && afterContent && atClauseEnd {
                    resolvedDoubleByIndex[i] = "”"
                } else {
                    resolvedDoubleByIndex[i] = "“"
                    doubleOpen = true
                    outerOpenDIdx = dIdx
                }
                dIdx += 1
            } else if shouldOpenNestedSingleQuotePair(dIdx: dIdx, outerOpenDIdx: outerOpenDIdx) {
                resolvedDoubleByIndex[i] = "‘"
                resolvedDoubleByIndex[doubleIndices[dIdx + 1]] = "’"
                dIdx += 2
            } else {
                resolvedDoubleByIndex[i] = "”"
                doubleOpen = false
                dIdx += 1
            }
        }

        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var singleOpen = false
        var seenSingle = 0

        for i in 0..<chars.count {
            if let mappedDouble = resolvedDoubleByIndex[i] {
                out.append(mappedDouble)
                continue
            }

            if isEligibleSingle[i] {
                // Only convert straight ASCII `'` when paired (`totalSingle >= 2`), whereas curly `‘`/`’` always orient cleanly
                if chars[i] == "'" && totalSingle < 2 {
                    out.append("'")
                    continue
                }
                seenSingle += 1
                let remaining = totalSingle - seenSingle
                if !singleOpen {
                    let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil
                    let atClauseEnd = (next == nil) || (next.map { closingFollowerPunct.contains($0) } ?? false)
                    if remaining == 0 && totalSingle == 1 && i > 0 && atClauseEnd {
                        out.append("’")
                    } else {
                        out.append("‘")
                        singleOpen = true
                    }
                } else {
                    out.append("’")
                    singleOpen = false
                }
                continue
            }

            out.append(chars[i])
        }

        return String(out)
    }

    private static func restoreCjkPunctuationInLine(_ input: String) -> String {
        var chars = Array(input)
        guard !chars.isEmpty else { return input }

        let cjkClosingQuoteOrBracket: Set<Character> = Set("”’）》】」』")
        let cjkOpeningQuoteOrBracket: Set<Character> = Set("“‘（《【「『")

        func hasPrecedingCjkContext(at idx: Int) -> Bool {
            guard idx > 0 else { return false }
            let p = chars[idx - 1]
            if isHanzi(p) || cjkClosingQuoteOrBracket.contains(p) {
                return true
            }
            return false
        }

        // Pass A: Parentheses `(...)`, `（...)`, `(...）` around CJK content FIRST so downstream `。`/`，` checks see `）`
        var openStack: [(idx: Int, isFullwidth: Bool)] = []
        for i in 0..<chars.count {
            let ch = chars[i]
            if ch == "(" || ch == "（" {
                openStack.append((i, ch == "（"))
            } else if (ch == ")" || ch == "）"), let top = openStack.popLast() {
                let closeFull = (ch == "）")
                let isLeadingListMarker: Bool = {
                    guard top.idx == 0 && !top.isFullwidth && !closeFull else { return false }
                    let innerSlice = chars[(top.idx + 1)..<i]
                    guard !innerSlice.isEmpty && innerSlice.count <= 3 else { return false }
                    return innerSlice.allSatisfy { ($0.isASCII && $0.isNumber) || chineseNumeralSet.contains($0) }
                }()
                if isLeadingListMarker {
                    continue
                }
                let innerHasHanzi = ((top.idx + 1)..<i).contains { isHanzi(chars[$0]) }
                if top.isFullwidth != closeFull || innerHasHanzi {
                    chars[top.idx] = "（"
                    chars[i] = "）"
                }
            }
        }

        // Pass B: Misread `o` / `O` / `0` from hollow Chinese period `。` at CJK sentence / quote end
        for i in 0..<chars.count {
            let ch = chars[i]
            // Case 1: `[汉字][oO][”’）)]` -> `<汉字>。”`
            if (ch == "o" || ch == "O"),
               i > 0 && isHanzi(chars[i - 1]),
               i + 1 < chars.count && (chars[i + 1] == "”" || chars[i + 1] == "’" || chars[i + 1] == "）") {
                chars[i] = "。"
                continue
            }
            // Case 2: `[汉字][”’）)][oO0]` at EOL or before whitespace/CJK punct (e.g. `“第三点”0` -> `“第三点”。`)
            if (ch == "0" || ch == "o" || ch == "O"),
               i >= 2 && (chars[i - 1] == "”" || chars[i - 1] == "’" || chars[i - 1] == "）") && isHanzi(chars[i - 2]) {
                let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil
                if next == nil || next?.isWhitespace == true || next.map({ isHanzi($0) || isCjkFullwidthPunctuation($0) }) == true {
                    chars[i] = "。"
                    continue
                }
            }
            // Case 3: `[汉字]{2,}[oO]` right at end of line
            if (ch == "o" || ch == "O") && i == chars.count - 1 && i >= 2 && isHanzi(chars[i - 1]) && isHanzi(chars[i - 2]) {
                chars[i] = "。"
                continue
            }
        }

        // Pass C: Period `.`/`．`, Comma `,`, Semicolon `;`, Colon `:`, Question `?`, Exclamation `!`
        for i in 0..<chars.count {
            let ch = chars[i]
            let prev: Character? = i > 0 ? chars[i - 1] : nil
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil
            let next2: Character? = (i + 2 < chars.count) ? chars[i + 2] : nil

            switch ch {
            case ".", "．":
                let prevDot = (prev == "." || prev == "．")
                let nextDot = (next == "." || next == "．")
                if prevDot || nextDot { continue }
                let nextIsAsciiAlnum = next.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false
                if !nextIsAsciiAlnum && hasPrecedingCjkContext(at: i) {
                    chars[i] = "。"
                }
            case ",":
                let prevIsDigit = prev.map { $0.isASCII && $0.isNumber } ?? false
                let nextIsDigit = next.map { $0.isASCII && $0.isNumber } ?? false
                if prevIsDigit && nextIsDigit {
                    // Preserve `1,000` numeric thousands separator
                    continue
                }
                let prevIsAsciiTokenTail = prev.map {
                    ($0.isASCII && ($0.isNumber || $0.isLetter)) || $0 == "%" || $0 == "％"
                } ?? false
                let rightHasCjk = (next == nil)
                    || (next.map { isHanzi($0) || cjkOpeningQuoteOrBracket.contains($0) } ?? false)
                    || ((next == " " || next == "\t") && (next2.map { isHanzi($0) || cjkOpeningQuoteOrBracket.contains($0) } ?? false))
                if hasPrecedingCjkContext(at: i)
                    || (prevIsAsciiTokenTail && next != nil && rightHasCjk)
                    || (prev != nil && next != nil && rightHasCjk) {
                    chars[i] = "，"
                }
            case "·", "•":
                let prevMidDot = (prev == "·" || prev == "•")
                let nextMidDot = (next == "·" || next == "•")
                if prevMidDot || nextMidDot { continue }
                let closingTrailSet: Set<Character> = Set("”’）》】」』\"')]")
                let atSentenceTail = ((i + 1)..<chars.count).allSatisfy { closingTrailSet.contains(chars[$0]) }
                let validPreceding = prev.map {
                    isHanzi($0)
                        || cjkClosingQuoteOrBracket.contains($0)
                        || ($0.isASCII && ($0.isNumber || $0.isLetter))
                        || $0 == "%"
                        || $0 == "％"
                } ?? false
                if i > 0 && validPreceding && atSentenceTail {
                    chars[i] = "。"
                }
            case ";":
                // Skip HTML entities like `&amp;`
                var isEntity = false
                if i >= 3 {
                    var k = i - 1
                    while k >= max(0, i - 8) && (chars[k].isASCII && (chars[k].isLetter || chars[k].isNumber || chars[k] == "#")) {
                        k -= 1
                    }
                    if k >= 0 && chars[k] == "&" && k < i - 1 {
                        isEntity = true
                    }
                }
                if !isEntity && hasPrecedingCjkContext(at: i) {
                    chars[i] = "；"
                }
            case "?":
                if hasPrecedingCjkContext(at: i) {
                    chars[i] = "？"
                }
            case "!":
                if next != "[" && hasPrecedingCjkContext(at: i) {
                    chars[i] = "！"
                }
            case ":":
                let prevIsDigit = prev.map { $0.isASCII && $0.isNumber } ?? false
                let nextIsDigit = next.map { $0.isASCII && $0.isNumber } ?? false
                if prevIsDigit && nextIsDigit {
                    // Preserve `12:30` time notation
                    continue
                }
                if hasPrecedingCjkContext(at: i) {
                    chars[i] = "："
                }
            default:
                break
            }
        }

        return String(chars)
    }

    // MARK: - Unicode Script & Percentile Utilities

    public static func containsHanzi(_ text: String) -> Bool {
        for sc in text.unicodeScalars {
            if isHanziScalar(sc.value) { return true }
        }
        return false
    }

    public static func containsHiragana(_ text: String) -> Bool {
        for sc in text.unicodeScalars {
            if (0x3040...0x309F).contains(sc.value) { return true }
        }
        return false
    }

    private static func isHanzi(_ ch: Character) -> Bool {
        guard let sc = ch.unicodeScalars.first else { return false }
        return isHanziScalar(sc.value)
    }

    private static func isHanziScalar(_ v: UInt32) -> Bool {
        (0x3400...0x4DBF).contains(v)
            || (0x4E00...0x9FFF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0x20000...0x2EBEF).contains(v)
    }

    private static func isCjkFullwidthPunctuation(_ ch: Character) -> Bool {
        "、，。！？；：“”‘’（）《》〈〉【】「」『』—…·".contains(ch)
    }

    private static func isCjkOrFullwidth(_ ch: Character) -> Bool {
        guard let sc = ch.unicodeScalars.first else { return false }
        let v = sc.value
        return isHanziScalar(v)
            || (0x3000...0x30FF).contains(v)
            || (0xAC00...0xD7AF).contains(v)
            || (0xFF00...0xFFEF).contains(v)
            || isCjkFullwidthPunctuation(ch)
    }

    private static func sortedPercentile(_ sorted: [Double], q: Double) -> Double {
        guard !sorted.isEmpty else { return 0.0 }
        let clamped = min(1.0, max(0.0, q))
        let pos = clamped * Double(sorted.count - 1)
        let lo = Int(pos.rounded(.down))
        let hi = min(sorted.count - 1, lo + 1)
        let frac = pos - Double(lo)
        return sorted[lo] * (1.0 - frac) + sorted[hi] * frac
    }
}
