import Foundation

/// Pure-Swift ISO/IEC 18004 QR Code encoder (Versions 1..16, ECC Level M, Byte mode)
/// with celadon-ink rounded SVG rendering matching desktop & Android RunNote.
public enum QrCodeGenerator {
    private struct VersionSpec {
        let totalCodewords: Int
        let ecPerBlock: Int
        let g1Blocks: Int
        let g1Data: Int
        let g2Blocks: Int
        let g2Data: Int
    }

    private static let specsM: [Int: VersionSpec] = [
        1: VersionSpec(totalCodewords: 26, ecPerBlock: 10, g1Blocks: 1, g1Data: 16, g2Blocks: 0, g2Data: 0),
        2: VersionSpec(totalCodewords: 44, ecPerBlock: 16, g1Blocks: 1, g1Data: 28, g2Blocks: 0, g2Data: 0),
        3: VersionSpec(totalCodewords: 70, ecPerBlock: 26, g1Blocks: 1, g1Data: 44, g2Blocks: 0, g2Data: 0),
        4: VersionSpec(totalCodewords: 100, ecPerBlock: 18, g1Blocks: 2, g1Data: 32, g2Blocks: 0, g2Data: 0),
        5: VersionSpec(totalCodewords: 134, ecPerBlock: 24, g1Blocks: 2, g1Data: 43, g2Blocks: 0, g2Data: 0),
        6: VersionSpec(totalCodewords: 172, ecPerBlock: 16, g1Blocks: 4, g1Data: 27, g2Blocks: 0, g2Data: 0),
        7: VersionSpec(totalCodewords: 196, ecPerBlock: 18, g1Blocks: 4, g1Data: 31, g2Blocks: 0, g2Data: 0),
        8: VersionSpec(totalCodewords: 242, ecPerBlock: 22, g1Blocks: 2, g1Data: 38, g2Blocks: 2, g2Data: 39),
        9: VersionSpec(totalCodewords: 292, ecPerBlock: 22, g1Blocks: 3, g1Data: 36, g2Blocks: 2, g2Data: 37),
        10: VersionSpec(totalCodewords: 346, ecPerBlock: 26, g1Blocks: 4, g1Data: 43, g2Blocks: 1, g2Data: 44),
        11: VersionSpec(totalCodewords: 404, ecPerBlock: 30, g1Blocks: 1, g1Data: 50, g2Blocks: 4, g2Data: 51),
        12: VersionSpec(totalCodewords: 466, ecPerBlock: 22, g1Blocks: 6, g1Data: 36, g2Blocks: 2, g2Data: 37),
        13: VersionSpec(totalCodewords: 532, ecPerBlock: 22, g1Blocks: 8, g1Data: 37, g2Blocks: 1, g2Data: 38),
        14: VersionSpec(totalCodewords: 581, ecPerBlock: 24, g1Blocks: 4, g1Data: 40, g2Blocks: 5, g2Data: 41),
        15: VersionSpec(totalCodewords: 655, ecPerBlock: 24, g1Blocks: 5, g1Data: 41, g2Blocks: 5, g2Data: 42),
        16: VersionSpec(totalCodewords: 733, ecPerBlock: 28, g1Blocks: 7, g1Data: 45, g2Blocks: 3, g2Data: 46)
    ]

    private static let alignCoords: [Int: [Int]] = [
        1: [],
        2: [6, 18],
        3: [6, 22],
        4: [6, 26],
        5: [6, 30],
        6: [6, 34],
        7: [6, 22, 38],
        8: [6, 24, 42],
        9: [6, 26, 46],
        10: [6, 28, 50],
        11: [6, 30, 54],
        12: [6, 32, 58],
        13: [6, 34, 62],
        14: [6, 26, 46, 66],
        15: [6, 26, 48, 70],
        16: [6, 26, 50, 74]
    ]

    private static let gfTables: (exp: [Int], log: [Int]) = {
        var exp = [Int](repeating: 0, count: 512)
        var log = [Int](repeating: 0, count: 256)
        var x = 1
        for i in 0..<255 {
            exp[i] = x
            log[x] = i
            x <<= 1
            if (x & 0x100) != 0 {
                x ^= 0x11D
            }
        }
        for i in 255..<512 {
            exp[i] = exp[i - 255]
        }
        return (exp, log)
    }()

    private static func gfMul(_ a: Int, _ b: Int) -> Int {
        if a == 0 || b == 0 { return 0 }
        return gfTables.exp[gfTables.log[a] + gfTables.log[b]]
    }

    private static func rsGeneratorPoly(degree: Int) -> [Int] {
        var poly = [1]
        for i in 0..<degree {
            let root = gfTables.exp[i]
            var next = [Int](repeating: 0, count: poly.count + 1)
            for (j, coef) in poly.enumerated() {
                next[j] ^= coef
                next[j + 1] ^= gfMul(coef, root)
            }
            poly = next
        }
        return poly
    }

    private static func rsRemainder(data: [Int], degree: Int) -> [Int] {
        let gen = rsGeneratorPoly(degree: degree)
        var rem = [Int](repeating: 0, count: degree)
        for b in data {
            let factor = b ^ rem[0]
            rem.removeFirst()
            rem.append(0)
            if factor != 0 {
                for i in 0..<degree {
                    rem[i] ^= gfMul(gen[i + 1], factor)
                }
            }
        }
        return rem
    }

    private static func qrFormatBits(mask: Int) -> Int {
        // ECC Level M = 0b00
        let data = (0b00 << 3) | (mask & 0x07)
        var rem = data << 10
        for i in stride(from: 4, through: 0, by: -1) {
            if (rem & (1 << (i + 10))) != 0 {
                rem ^= (0x537 << i)
            }
        }
        return ((data << 10) | rem) ^ 0x5412
    }

    private static func qrVersionBits(version: Int) -> Int {
        var rem = version << 12
        for i in stride(from: 5, through: 0, by: -1) {
            if (rem & (1 << (i + 12))) != 0 {
                rem ^= (0x1F25 << i)
            }
        }
        return (version << 12) | rem
    }

    public static func encodeMatrix(_ text: String) throws -> [[Bool]] {
        guard !text.isEmpty else {
            throw VaultError.invalidArgument("二维码内容不能为空")
        }
        let payload = Array(text.utf8)
        var selectedVersion: Int?
        for v in 1...16 {
            guard let spec = specsM[v] else { continue }
            let capBytes = spec.g1Blocks * spec.g1Data + spec.g2Blocks * spec.g2Data
            let ccBits = (v <= 9) ? 8 : 16
            let neededBits = 4 + ccBits + payload.count * 8
            if neededBits <= capBytes * 8 {
                selectedVersion = v
                break
            }
        }
        guard let version = selectedVersion, let spec = specsM[version] else {
            throw VaultError.invalidArgument("二维码内容过长")
        }

        let dataCapBytes = spec.g1Blocks * spec.g1Data + spec.g2Blocks * spec.g2Data
        var bits: [Int] = []
        bits.reserveCapacity(dataCapBytes * 8)

        func pushBits(_ val: Int, _ length: Int) {
            for shift in stride(from: length - 1, through: 0, by: -1) {
                bits.append((val >> shift) & 1)
            }
        }

        pushBits(0b0100, 4)
        pushBits(payload.count, version <= 9 ? 8 : 16)
        for b in payload {
            pushBits(Int(b), 8)
        }

        let capBits = dataCapBytes * 8
        let term = min(4, capBits - bits.count)
        if term > 0 { pushBits(0, term) }
        while bits.count % 8 != 0 {
            bits.append(0)
        }

        var dataBytes: [Int] = []
        dataBytes.reserveCapacity(dataCapBytes)
        var idx = 0
        while idx < bits.count {
            var byteVal = 0
            for k in 0..<8 {
                byteVal |= (bits[idx + k] << (7 - k))
            }
            dataBytes.append(byteVal)
            idx += 8
        }
        var padToggle = 0
        while dataBytes.count < dataCapBytes {
            dataBytes.append(padToggle == 0 ? 0xEC : 0x11)
            padToggle ^= 1
        }

        var dataBlocks: [[Int]] = []
        var ecBlocks: [[Int]] = []
        var offset = 0
        for (count, size) in [(spec.g1Blocks, spec.g1Data), (spec.g2Blocks, spec.g2Data)] where count > 0 {
            for _ in 0..<count {
                let blk = Array(dataBytes[offset..<(offset + size)])
                offset += size
                dataBlocks.append(blk)
                ecBlocks.append(rsRemainder(data: blk, degree: spec.ecPerBlock))
            }
        }

        var codewords: [Int] = []
        codewords.reserveCapacity(spec.totalCodewords)
        let maxDataLen = dataBlocks.map(\.count).max() ?? 0
        for i in 0..<maxDataLen {
            for blk in dataBlocks where i < blk.count {
                codewords.append(blk[i])
            }
        }
        for i in 0..<spec.ecPerBlock {
            for blk in ecBlocks {
                codewords.append(blk[i])
            }
        }

        let n = 17 + 4 * version
        var modules = [[Bool]](repeating: [Bool](repeating: false, count: n), count: n)
        var isFunc = [[Bool]](repeating: [Bool](repeating: false, count: n), count: n)

        func setFunc(_ r: Int, _ c: Int, _ val: Bool) {
            guard (0..<n).contains(r) && (0..<n).contains(c) else { return }
            modules[r][c] = val
            isFunc[r][c] = true
        }

        // Timing patterns
        for i in 0..<n {
            setFunc(6, i, i % 2 == 0)
            setFunc(i, 6, i % 2 == 0)
        }

        // 3 Finder patterns + separators
        for (fr, fc) in [(0, 0), (0, n - 7), (n - 7, 0)] {
            for dr in -1...7 {
                for dc in -1...7 {
                    let r = fr + dr, c = fc + dc
                    if (0..<n).contains(r) && (0..<n).contains(c) {
                        let inOuter = (0...6).contains(dr) && (0...6).contains(dc)
                        let dark = inOuter && (dr == 0 || dr == 6 || dc == 0 || dc == 6 || ((2...4).contains(dr) && (2...4).contains(dc)))
                        setFunc(r, c, dark)
                    }
                }
            }
        }

        // Alignment patterns (skip ONLY centers overlapping the 3 finder+separator corners, NEVER timing lines!)
        let coords = alignCoords[version] ?? []
        for r0 in coords {
            for c0 in coords {
                if (r0 <= 8 && c0 <= 8) || (r0 <= 8 && c0 >= n - 9) || (r0 >= n - 9 && c0 <= 8) {
                    continue
                }
                for dr in -2...2 {
                    for dc in -2...2 {
                        let dark = max(abs(dr), abs(dc)) != 1
                        setFunc(r0 + dr, c0 + dc, dark)
                    }
                }
            }
        }

        // Reserve format info & dark module
        for i in 0..<9 where i != 6 {
            setFunc(8, i, false)
            setFunc(i, 8, false)
        }
        for i in 0..<8 {
            setFunc(8, n - 1 - i, false)
        }
        for i in 0..<7 {
            setFunc(n - 1 - i, 8, false)
        }
        setFunc(4 * version + 9, 8, true)

        // Version info (v >= 7)
        if version >= 7 {
            let vbits = qrVersionBits(version: version)
            for i in 0..<18 {
                let bit = ((vbits >> i) & 1) != 0
                let a = n - 11 + (i % 3)
                let b = i / 3
                setFunc(a, b, bit)
                setFunc(b, a, bit)
            }
        }

        // Place data bits in upward/downward 2-column zigzag
        var cwBits: [Bool] = []
        cwBits.reserveCapacity(codewords.count * 8)
        for cw in codewords {
            for s in stride(from: 7, through: 0, by: -1) {
                cwBits.append(((cw >> s) & 1) != 0)
            }
        }

        var bitIdx = 0
        var upward = true
        var col = n - 1
        while col >= 1 {
            if col == 6 { col -= 1 }
            for step in 0..<n {
                let row = upward ? (n - 1 - step) : step
                for dc in [0, -1] {
                    let c = col + dc
                    if !isFunc[row][c] {
                        modules[row][c] = bitIdx < cwBits.count ? cwBits[bitIdx] : false
                        bitIdx += 1
                    }
                }
            }
            upward.toggle()
            col -= 2
        }

        func maskCond(_ m: Int, _ r: Int, _ c: Int) -> Bool {
            switch m {
            case 0: return (r + c) % 2 == 0
            case 1: return r % 2 == 0
            case 2: return c % 3 == 0
            case 3: return (r + c) % 3 == 0
            case 4: return (r / 2 + c / 3) % 2 == 0
            case 5: return (r * c) % 2 + (r * c) % 3 == 0
            case 6: return ((r * c) % 2 + (r * c) % 3) % 2 == 0
            default: return ((r + c) % 2 + (r * c) % 3) % 2 == 0
            }
        }

        func applyFormat(_ grid: inout [[Bool]], _ m: Int) {
            let fb = qrFormatBits(mask: m)
            for i in 0..<6 {
                grid[8][i] = ((fb >> (14 - i)) & 1) != 0
            }
            grid[8][7] = ((fb >> 8) & 1) != 0
            grid[8][8] = ((fb >> 7) & 1) != 0
            grid[7][8] = ((fb >> 6) & 1) != 0
            for i in 0..<6 {
                grid[5 - i][8] = ((fb >> (5 - i)) & 1) != 0
            }
            for i in 0..<8 {
                grid[8][n - 1 - i] = ((fb >> i) & 1) != 0
            }
            for i in 0..<7 {
                grid[n - 7 + i][8] = ((fb >> (14 - i)) & 1) != 0
            }
        }

        func penalty(_ grid: [[Bool]]) -> Int {
            var score = 0
            for r in 0..<n {
                var run = 1
                for c in 1..<n {
                    if grid[r][c] == grid[r][c - 1] {
                        run += 1
                        if run == 5 { score += 3 } else if run > 5 { score += 1 }
                    } else {
                        run = 1
                    }
                }
            }
            for c in 0..<n {
                var run = 1
                for r in 1..<n {
                    if grid[r][c] == grid[r - 1][c] {
                        run += 1
                        if run == 5 { score += 3 } else if run > 5 { score += 1 }
                    } else {
                        run = 1
                    }
                }
            }
            for r in 0..<(n - 1) {
                for c in 0..<(n - 1) {
                    let v = grid[r][c]
                    if v == grid[r][c + 1] && v == grid[r + 1][c] && v == grid[r + 1][c + 1] {
                        score += 3
                    }
                }
            }
            var dark = 0
            for row in grid {
                for cell in row where cell { dark += 1 }
            }
            let k = abs(dark * 20 - n * n * 10) / (n * n)
            score += k * 10
            return score
        }

        var bestGrid = modules
        var bestScore = Int.max
        for m in 0..<8 {
            var cand = modules
            for r in 0..<n {
                for c in 0..<n where !isFunc[r][c] && maskCond(m, r, c) {
                    cand[r][c].toggle()
                }
            }
            applyFormat(&cand, m)
            let sc = penalty(cand)
            if sc < bestScore {
                bestScore = sc
                bestGrid = cand
            }
        }
        return bestGrid
    }

    public static func encodeSVG(_ text: String, moduleSize: Int = 6, margin: Int = 3) throws -> String {
        let grid = try encodeMatrix(text)
        let n = grid.count
        let quiet = max(1, margin)
        let modPx = max(1, moduleSize)
        let total = n + quiet * 2
        let pxSize = total * modPx
        let darkColor = "#22302C"
        let lightColor = "#FCFBF8"

        func inFinder(_ r: Int, _ c: Int) -> Bool {
            (r < 7 && c < 7) || (r < 7 && c >= n - 7) || (r >= n - 7 && c < 7)
        }

        var parts: [String] = []
        parts.reserveCapacity(n * n / 2 + 12)
        parts.append(
            "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(total) \(total)\" width=\"\(pxSize)\" height=\"\(pxSize)\" shape-rendering=\"geometricPrecision\" role=\"img\" aria-label=\"QR\">"
        )
        parts.append("<rect x=\"0\" y=\"0\" width=\"\(total)\" height=\"\(total)\" rx=\"2.4\" fill=\"\(lightColor)\"/>")

        for (fr, fc) in [(0, 0), (0, n - 7), (n - 7, 0)] {
            let ox = Double(fc + quiet)
            let oy = Double(fr + quiet)
            parts.append(
                "<rect x=\"\(ox + 0.5)\" y=\"\(oy + 0.5)\" width=\"6\" height=\"6\" rx=\"1.4\" fill=\"none\" stroke=\"\(darkColor)\" stroke-width=\"1\"/>"
            )
            parts.append(
                "<rect x=\"\(ox + 2.0)\" y=\"\(oy + 2.0)\" width=\"3\" height=\"3\" rx=\"0.85\" fill=\"\(darkColor)\"/>"
            )
        }

        for r in 0..<n {
            let y = String(format: "%.2f", Double(r + quiet) + 0.02)
            for c in 0..<n where grid[r][c] && !inFinder(r, c) {
                let x = String(format: "%.2f", Double(c + quiet) + 0.02)
                parts.append("<rect x=\"\(x)\" y=\"\(y)\" width=\"0.96\" height=\"0.96\" rx=\"0.18\" fill=\"\(darkColor)\"/>")
            }
        }
        parts.append("</svg>")
        return parts.joined()
    }
}
