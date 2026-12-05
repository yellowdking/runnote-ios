import Foundation
import XCTest
@testable import RunNoteCore

final class OfficeLegacyDocTests: XCTestCase {
    private func buildSyntheticOle2MsDoc(asciiPart: String, unicodePart: String) -> Data {
        let cp0 = 0
        let cp1 = asciiPart.count
        let cp2 = cp1 + unicodePart.utf16.count

        var wordStream = [UInt8](repeating: 0, count: 4608)
        func putU16(_ buf: inout [UInt8], _ off: Int, _ val: Int) {
            buf[off] = UInt8(val & 0xFF)
            buf[off + 1] = UInt8((val >> 8) & 0xFF)
        }
        func putI32(_ buf: inout [UInt8], _ off: Int, _ val: Int32) {
            let u = UInt32(bitPattern: val)
            buf[off] = UInt8(u & 0xFF)
            buf[off + 1] = UInt8((u >> 8) & 0xFF)
            buf[off + 2] = UInt8((u >> 16) & 0xFF)
            buf[off + 3] = UInt8((u >> 24) & 0xFF)
        }

        putU16(&wordStream, 0x00, 0xA5EC)
        putU16(&wordStream, 0x02, 0x00C1)
        putU16(&wordStream, 0x0A, 0x0200)
        putU16(&wordStream, 0x20, 14)
        putU16(&wordStream, 0x3E, 22)
        putI32(&wordStream, 0x4C, Int32(cp2))
        putU16(&wordStream, 0x98, 93)

        let bAscii = [UInt8](asciiPart.data(using: .windowsCP1252) ?? Data())
        wordStream.replaceSubrange(2048..<(2048 + bAscii.count), with: bAscii)
        let bUni = [UInt8](unicodePart.data(using: .utf16LittleEndian) ?? Data())
        wordStream.replaceSubrange(2560..<(2560 + bUni.count), with: bUni)

        var plc = [UInt8](repeating: 0, count: 28)
        putI32(&plc, 0, Int32(cp0))
        putI32(&plc, 4, Int32(cp1))
        putI32(&plc, 8, Int32(cp2))
        putI32(&plc, 14, Int32(bitPattern: UInt32(2048 * 2) | 0x4000_0000))
        putI32(&plc, 22, 2560)

        var clx = [UInt8](repeating: 0, count: 5 + plc.count)
        clx[0] = 0x02
        putI32(&clx, 1, Int32(plc.count))
        clx.replaceSubrange(5..<(5 + plc.count), with: plc)

        let tblStream = [UInt8](repeating: 0, count: 64) + clx
        putI32(&wordStream, 0x1A2, 64)
        putI32(&wordStream, 0x1A6, Int32(clx.count))

        let secSize = 512
        var miniStream = tblStream
        if miniStream.count < secSize {
            miniStream.append(contentsOf: [UInt8](repeating: 0, count: secSize - miniStream.count))
        }
        let nMini = (tblStream.count + 63) / 64
        var miniFat = [UInt8](repeating: 0xFF, count: secSize)
        for m in 0..<nMini {
            putI32(&miniFat, m * 4, (m + 1 < nMini) ? Int32(m + 1) : -2)
        }

        var fat = [UInt8](repeating: 0xFF, count: secSize)
        putI32(&fat, 0 * 4, -3)
        putI32(&fat, 1 * 4, -2)
        putI32(&fat, 2 * 4, -2)
        putI32(&fat, 3 * 4, -2)
        for s in 4...12 {
            putI32(&fat, s * 4, (s < 12) ? Int32(s + 1) : -2)
        }

        func dirEntry(_ name: String, _ objType: UInt8, _ startSec: Int32, _ size: Int32) -> [UInt8] {
            var ent = [UInt8](repeating: 0, count: 128)
            let nulStr = String(Unicode.Scalar(0 as UInt8))
            let nb = [UInt8]((name + nulStr).data(using: .utf16LittleEndian) ?? Data())
            ent.replaceSubrange(0..<nb.count, with: nb)
            putU16(&ent, 0x40, nb.count)
            ent[0x42] = objType
            ent[0x43] = 1
            putI32(&ent, 0x44, -1)
            putI32(&ent, 0x48, -1)
            putI32(&ent, 0x4C, (objType == 5) ? 1 : -1)
            putI32(&ent, 0x74, startSec)
            putI32(&ent, 0x78, size)
            return ent
        }

        let dirSec = dirEntry("Root Entry", 5, 3, Int32(miniStream.count))
            + dirEntry("WordDocument", 2, 4, Int32(wordStream.count))
            + dirEntry("1Table", 2, 0, Int32(tblStream.count))
            + [UInt8](repeating: 0, count: 128)

        var hdr = [UInt8](repeating: 0, count: secSize)
        hdr.replaceSubrange(0..<8, with: [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        putU16(&hdr, 0x18, 0x003E)
        putU16(&hdr, 0x1A, 0x0003)
        putU16(&hdr, 0x1C, 0xFFFE)
        putU16(&hdr, 0x1E, 9)
        putU16(&hdr, 0x20, 6)
        putI32(&hdr, 0x2C, 1)
        putI32(&hdr, 0x30, 1)
        putI32(&hdr, 0x38, 4096)
        putI32(&hdr, 0x3C, 2)
        putI32(&hdr, 0x40, 1)
        putI32(&hdr, 0x44, -2)
        putI32(&hdr, 0x48, 0)
        for k in 0..<109 {
            putI32(&hdr, 0x4C + k * 4, (k == 0) ? 0 : -1)
        }
        return Data(hdr + fat + dirSec + miniFat + miniStream + wordStream)
    }

    func testLegacyDocOle2RtfAndUpgradeRoundTrip() throws {
        let c07 = String(Unicode.Scalar(7 as UInt8))
        let c13 = String(Unicode.Scalar(0x13 as UInt8))
        let c14 = String(Unicode.Scalar(0x14 as UInt8))
        let c15 = String(Unicode.Scalar(0x15 as UInt8))
        let oleDoc = buildSyntheticOle2MsDoc(
            asciiPart: "Quarterly Overview\r",
            unicodePart: "核心摘要：\(c13) HYPERLINK \"https://example.com\" \(c14)在线地址\(c15)\r模块\(c07)进度\(c07)\(c07)iOS端\(c07)已完成\(c07)\(c07)结语说明\r"
        )
        let parsed = try OfficeCodec.parseBytes(oleDoc, fileName: "历史文档.doc", mime: OfficeCodec.docLegacyMime)
        XCTAssertTrue(parsed.editable)
        XCTAssertFalse(parsed.externalOnly)
        XCTAssertEqual(parsed.docKind, "doc")
        XCTAssertTrue(parsed.editableText.contains("Quarterly Overview"))
        XCTAssertTrue(parsed.editableText.contains("核心摘要：在线地址"))
        XCTAssertFalse(parsed.editableText.contains("HYPERLINK"))
        XCTAssertTrue(parsed.editableText.contains("结语说明"))
        let tbl = try XCTUnwrap(parsed.blocks.first(where: { $0.type == "table" }))
        XCTAssertEqual(tbl.rows, [["模块", "进度"], ["iOS端", "已完成"]])

        let upgraded = try OfficeCodec.buildEditedBytes(
            docKind: "doc",
            fileName: "历史文档.doc",
            mime: OfficeCodec.docLegacyMime,
            editableText: parsed.editableText + "\n\n新增备注"
        )
        XCTAssertEqual(upgraded.mime, OfficeCodec.docxMime)
        XCTAssertEqual(upgraded.fileName, "历史文档.docx")
        let reparsed = try OfficeCodec.parseBytes(upgraded.data, fileName: upgraded.fileName, mime: upgraded.mime)
        XCTAssertTrue(reparsed.editableText.contains("新增备注"))

        let rtfStr = "{\\rtf1\\ansi\\ansicpg936{\\fonttbl{\\f0 SimSun;}}\\pard \\'d6\\'d0\\'ce\\'c4\\u27979?\\u35797?\\par Line two\\par}"
        let rtfData = rtfStr.data(using: .isoLatin1) ?? Data()
        let parsedRtf = try OfficeCodec.parseBytes(rtfData, fileName: "通知.doc", mime: OfficeCodec.docLegacyMime)
        XCTAssertTrue(parsedRtf.editable)
        XCTAssertTrue(parsedRtf.editableText.contains("中文测试"))
        XCTAssertFalse(parsedRtf.editableText.contains("SimSun"))
    }
}
