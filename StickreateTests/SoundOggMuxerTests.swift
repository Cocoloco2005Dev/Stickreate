import XCTest
@testable import Stickreate

final class SoundOggMuxerTests: XCTestCase {

    private struct ParsedPage {
        var headerType: UInt8
        var granule: UInt64
        var sequence: UInt32
        var payload: Data
    }

    func testEmptyPacketListProducesEmptyStream() {
        XCTAssertTrue(OggOpusMuxer.mux(packets: []).isEmpty)
    }

    func testLacingValuesCoverExactMultiplesOf255() {
        XCTAssertEqual(OggOpusMuxer.lacingValues(for: 0), [0])
        XCTAssertEqual(OggOpusMuxer.lacingValues(for: 1), [1])
        XCTAssertEqual(OggOpusMuxer.lacingValues(for: 255), [255, 0])
        XCTAssertEqual(OggOpusMuxer.lacingValues(for: 256), [255, 1])
        XCTAssertEqual(OggOpusMuxer.lacingValues(for: 510), [255, 255, 0])
    }

    func testChecksumFieldValidatesThePage() throws {
        let page = OggOpusMuxer.page(
            headerType: 0,
            granulePosition: 1234,
            serial: 7,
            sequence: 9,
            packets: [Data(repeating: 0x41, count: 300)]
        )
        let stored = littleEndianUInt32(page, at: 22)

        var zeroed = page
        zeroed.replaceSubrange(22..<26, with: Data([0, 0, 0, 0]))
        XCTAssertEqual(OggOpusMuxer.crc32(zeroed), stored)
        XCTAssertEqual(OggOpusMuxer.crc32(Data()), 0)
    }

    func testPageHeaderAndSegmentTable() throws {
        let page = OggOpusMuxer.page(
            headerType: 0x04,
            granulePosition: 42,
            serial: 3,
            sequence: 1,
            packets: [Data(repeating: 0x42, count: 255)]
        )
        let bytes = [UInt8](page)
        XCTAssertEqual(String(bytes: bytes[0..<4], encoding: .utf8), "OggS")
        XCTAssertEqual(bytes[4], 0)
        XCTAssertEqual(bytes[5], 0x04)
        XCTAssertEqual(bytes[26], 2)
        XCTAssertEqual(Array(bytes[27..<29]), [255, 0])
        XCTAssertEqual(littleEndianUInt32(page, at: 6), 42)
        XCTAssertEqual(littleEndianUInt32(page, at: 14), 3)
        XCTAssertEqual(littleEndianUInt32(page, at: 18), 1)
    }

    func testMuxWritesHeadersAndMarkers() throws {
        let packets = [
            Data([0x01, 0x02]),
            Data([0x03]),
            Data([0x04, 0x05, 0x06])
        ]
        let data = OggOpusMuxer.mux(packets: packets, channels: 1, inputSampleRate: 48_000)
        let pages = parse(data)

        XCTAssertEqual(pages.count, packets.count + 2)
        XCTAssertEqual(pages[0].headerType & 0x02, 0x02) // BOS
        XCTAssertEqual(pages[0].payload.prefix(8), Data("OpusHead".utf8))
        XCTAssertEqual(pages[1].payload.prefix(8), Data("OpusTags".utf8))
        XCTAssertEqual(pages.last?.headerType, UInt8(0x04)) // EOS
        XCTAssertFalse(pages.dropLast().contains { $0.headerType & 0x04 == 0x04 })
    }

    func testSequenceNumbersAreContiguous() {
        let pages = parse(OggOpusMuxer.mux(packets: [Data([1]), Data([2]), Data([3])]))
        XCTAssertEqual(pages.map(\.sequence), [0, 1, 2, 3, 4])
    }

    func testGranulesAdvanceWithPreSkipAndPacketCount() {
        let pages = parse(OggOpusMuxer.mux(
            packets: [Data([1]), Data([2]), Data([3])],
            preSkip: 100,
            samplesPerPacket: 960
        ))
        let granules = pages.map(\.granule)
        XCTAssertEqual(granules, [0, 0, 1060, 2020, 2980])
    }

    func testAudioPacketsRoundTrip() {
        let packets = [Data([0xAA]), Data(repeating: 0xBB, count: 255), Data(repeating: 0xCC, count: 3)]
        let pages = parse(OggOpusMuxer.mux(packets: packets))
        let audioPayloads = pages.dropFirst(2).map(\.payload)
        XCTAssertEqual(audioPayloads, packets)
    }

    // MARK: - Parser

    private func parse(_ data: Data) -> [ParsedPage] {
        let bytes = [UInt8](data)
        var pages: [ParsedPage] = []
        var index = 0
        while index + 27 <= bytes.count {
            guard String(bytes: bytes[index..<(index + 4)], encoding: .utf8) == "OggS" else {
                break
            }
            let headerType = bytes[index + 5]
            var granule: UInt64 = 0
            for offset in 0..<8 {
                granule |= UInt64(bytes[index + 6 + offset]) << UInt64(8 * offset)
            }
            var sequence: UInt32 = 0
            for offset in 0..<4 {
                sequence |= UInt32(bytes[index + 18 + offset]) << UInt32(8 * offset)
            }
            let segmentCount = Int(bytes[index + 26])
            let tableStart = index + 27
            let tableEnd = tableStart + segmentCount
            guard tableEnd <= bytes.count else { break }
            let bodyLength = bytes[tableStart..<tableEnd].reduce(0) { $0 + Int($1) }
            let bodyStart = tableEnd
            let bodyEnd = bodyStart + bodyLength
            guard bodyEnd <= bytes.count else { break }
            pages.append(ParsedPage(
                headerType: headerType,
                granule: granule,
                sequence: sequence,
                payload: Data(bytes[bodyStart..<bodyEnd])
            ))
            index = bodyEnd
        }
        return pages
    }

    private func littleEndianUInt32(_ data: Data, at offset: Int) -> UInt32 {
        let bytes = [UInt8](data)
        guard bytes.count >= offset + 4 else {
            XCTFail("Page is too short for a 32-bit field at \(offset)")
            return 0
        }
        return UInt32(bytes[offset])
            | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
    }
}
