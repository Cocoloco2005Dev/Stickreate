import Foundation

/// Minimal Ogg page muxer for Opus audio (RFC 3533 pages, RFC 7845 mapping).
///
/// Apple's encoders produce Opus packets but no Ogg container, so the pages are
/// assembled here. Pure Swift and Foundation-only: no AVFoundation, no
/// dependency, and every byte is covered by the unit tests.
///
/// Layout: page 0 is the `OpusHead` identification header (BOS), page 1 is
/// `OpusTags`, then one page per audio packet. The last page carries EOS.
enum OggOpusMuxer {
    /// Samples per Opus packet a 20 ms frame produces at 48 kHz. The encoder is
    /// asked for 20 ms frames; this constant only feeds the granule positions.
    static let samplesPerPacket: UInt64 = 960

    /// Encoder look-ahead in 48 kHz samples. CoreAudio does not expose its exact
    /// value, so this is the libopus default assumption; verify on device.
    static let defaultPreSkip: UInt16 = 312

    /// Fixed bitstream serial so the output is deterministic in tests.
    static let defaultSerial: UInt32 = 0x5354_4B53 // "STKS"

    enum HeaderType {
        static let continued: UInt8 = 0x01
        static let beginningOfStream: UInt8 = 0x02
        static let endOfStream: UInt8 = 0x04
    }

    // MARK: - Container

    /// Muxes Opus packets into a complete Ogg Opus stream.
    ///
    /// - Parameters:
    ///   - packets: raw Opus packets in decode order.
    ///   - channels: 1 for mono, 2 for stereo.
    ///   - inputSampleRate: original sample rate, informational only.
    ///   - preSkip: encoder look-ahead, in 48 kHz samples.
    ///   - samplesPerPacket: granule increment per packet at 48 kHz.
    ///   - serial: bitstream serial number.
    static func mux(
        packets: [Data],
        channels: UInt8 = 1,
        inputSampleRate: UInt32 = 48_000,
        preSkip: UInt16 = defaultPreSkip,
        samplesPerPacket: UInt64 = samplesPerPacket,
        serial: UInt32 = defaultSerial
    ) -> Data {
        guard !packets.isEmpty else { return Data() }

        var output = Data()
        output.append(
            page(
                headerType: HeaderType.beginningOfStream,
                granulePosition: 0,
                serial: serial,
                sequence: 0,
                packets: [opusHead(
                    channels: channels,
                    inputSampleRate: inputSampleRate,
                    preSkip: preSkip
                )]
            )
        )
        output.append(
            page(
                headerType: 0,
                granulePosition: 0,
                serial: serial,
                sequence: 1,
                packets: [opusTags()]
            )
        )

        var granule = UInt64(preSkip)
        for (index, packet) in packets.enumerated() {
            granule += samplesPerPacket
            let isLast = index == packets.count - 1
            output.append(
                page(
                    headerType: isLast ? HeaderType.endOfStream : 0,
                    granulePosition: granule,
                    serial: serial,
                    sequence: UInt32(index) + 2,
                    packets: [packet]
                )
            )
        }
        return output
    }

    // MARK: - Headers

    /// The 19-byte `OpusHead` identification header.
    static func opusHead(
        channels: UInt8,
        inputSampleRate: UInt32,
        preSkip: UInt16,
        outputGain: Int16 = 0
    ) -> Data {
        var data = Data("OpusHead".utf8)
        data.append(1)                                  // mapping version
        data.append(channels)
        append(preSkip, to: &data)
        append(inputSampleRate, to: &data)
        append(UInt16(bitPattern: outputGain), to: &data)
        data.append(0)                                  // channel mapping family
        return data
    }

    /// The `OpusTags` comment header with a vendor string and no comments.
    static func opusTags(vendor: String = "Stickreate") -> Data {
        var data = Data("OpusTags".utf8)
        let vendorBytes = Data(vendor.utf8)
        append(UInt32(vendorBytes.count), to: &data)
        data.append(vendorBytes)
        append(UInt32(0), to: &data)
        return data
    }

    // MARK: - Pages

    /// Builds one Ogg page. `packets` must fit in 255 lacing values; the muxer
    /// uses one audio packet per page, well inside that limit.
    static func page(
        headerType: UInt8,
        granulePosition: UInt64,
        serial: UInt32,
        sequence: UInt32,
        packets: [Data]
    ) -> Data {
        var lacing: [UInt8] = []
        var body = Data()
        for packet in packets {
            lacing.append(contentsOf: lacingValues(for: packet.count))
            body.append(packet)
        }
        precondition(lacing.count <= 255, "An Ogg page can describe at most 255 segments")

        var page = Data()
        page.reserveCapacity(27 + lacing.count + body.count)
        page.append(contentsOf: Array("OggS".utf8))
        page.append(0)                                  // stream structure version
        page.append(headerType)
        append(granulePosition, to: &page)
        append(serial, to: &page)
        append(sequence, to: &page)
        append(UInt32(0), to: &page)                    // checksum placeholder
        page.append(UInt8(lacing.count))
        page.append(contentsOf: lacing)
        page.append(body)

        let checksum = crc32(page)
        page.replaceSubrange(22..<26, with: littleEndianBytes(checksum))
        return page
    }

    /// Ogg lacing values: one byte per 255-byte chunk, plus a terminator byte.
    /// A packet whose length is a multiple of 255 ends with a zero.
    static func lacingValues(for byteCount: Int) -> [UInt8] {
        guard byteCount > 0 else { return [0] }
        var remaining = byteCount
        var values: [UInt8] = []
        while remaining >= 255 {
            values.append(255)
            remaining -= 255
        }
        values.append(UInt8(remaining))
        return values
    }

    // MARK: - CRC

    /// Ogg's CRC-32: polynomial 0x04C11DB7, initial value 0, MSB-first, no final
    /// XOR, computed over the whole page with the checksum field zeroed.
    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0
        for byte in data {
            let index = Int(((crc >> 24) ^ UInt32(byte)) & 0xFF)
            crc = (crc << 8) ^ crcTable[index]
        }
        return crc
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        var value = UInt32(index) << 24
        for _ in 0..<8 {
            if value & 0x8000_0000 != 0 {
                value = (value << 1) ^ 0x04C1_1DB7
            } else {
                value <<= 1
            }
        }
        return value
    }

    // MARK: - Bytes

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    private static func littleEndianBytes(_ value: UInt32) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }
}
