// SPDX-License-Identifier: AGPL-3.0-only
// Annex-B helpers for VideoDecoder.
// Only H.264 type 5 and HEVC IDR_W_RADL/IDR_N_LP (19/20) are clean random-access points; HEVC CRA (21) is not.
import CoreMedia
import CoreVideo
import Foundation

enum VideoAnnexB {
    /// A NAL unit inside an access unit: `range` covers the NAL header + payload (no start code, no trailing zeros).
    struct NAL {
        var range: Range<Int>
        var type: UInt8
    }

    // MARK: Splitting

    /// Splits an Annex-B byte stream on 3- or 4-byte start codes. Trailing zero bytes (the leading zero of a
    /// 4-byte start code or trailing_zero_8bits) are stripped from each NAL.
    static func split(_ bytes: UnsafeRawBufferPointer, hevc: Bool) -> [NAL] {
        var out: [NAL] = []
        let count = bytes.count
        var i = 0
        var start = -1
        func close(_ end: Int) {
            guard start >= 0 else { return }
            var nalEnd = end
            while nalEnd > start && bytes[nalEnd - 1] == 0 { nalEnd -= 1 }
            if nalEnd > start + (hevc ? 1 : 0) {
                out.append(NAL(range: start..<nalEnd, type: nalType(bytes[start], hevc: hevc)))
            }
        }
        while i + 2 < count {
            if bytes[i + 2] > 1 { i += 3; continue }          // fast skip: no start code can end here
            if bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 1 {
                close(i)
                i += 3
                start = i
            } else {
                i += 1
            }
        }
        close(count)
        return out
    }

    // MARK: Classification

    static func nalType(_ header: UInt8, hevc: Bool) -> UInt8 {
        hevc ? (header >> 1) & 0x3F : header & 0x1F
    }

    static func isVCL(_ type: UInt8, hevc: Bool) -> Bool {
        hevc ? type <= 31 : (type >= 1 && type <= 5)
    }

    /// Clean random access only. HEVC CRA/BLA are deliberately excluded (RASL pictures reference lost frames).
    static func isIDR(_ type: UInt8, hevc: Bool) -> Bool {
        hevc ? (type == 19 || type == 20) : type == 5
    }

    /// H.264 SPS(7)/PPS(8); HEVC VPS(32)/SPS(33)/PPS(34).
    static func isParameterSet(_ type: UInt8, hevc: Bool) -> Bool {
        hevc ? (type >= 32 && type <= 34) : (type == 7 || type == 8)
    }

    /// Parameter-set NAL types in the order CMVideoFormatDescription expects them.
    static func parameterSetTypes(hevc: Bool) -> [UInt8] {
        hevc ? [32, 33, 34] : [7, 8]
    }

    /// NALs that never go into the length-prefixed sample: AUD, end of sequence/stream, filler.
    static func isDiscardable(_ type: UInt8, hevc: Bool) -> Bool {
        hevc ? (type >= 35 && type <= 38) : (type >= 9 && type <= 12)
    }

    // MARK: Format description

    /// Builds a CMVideoFormatDescription from raw parameter-set NALs (no start codes), 4-byte NAL length headers.
    static func makeFormatDescription(parameterSets: [[UInt8]], hevc: Bool) -> CMVideoFormatDescription? {
        guard !parameterSets.isEmpty, parameterSets.allSatisfy({ !$0.isEmpty }) else { return nil }
        let buffers = parameterSets.map { parameterSet -> UnsafeMutablePointer<UInt8> in
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: parameterSet.count)
            buffer.initialize(from: parameterSet, count: parameterSet.count)
            return buffer
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0) }
        let sizes = parameterSets.map { $0.count }
        var description: CMVideoFormatDescription?
        let status: OSStatus
        if hevc {
            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: pointers.count, parameterSetPointers: pointers,
                parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &description)
        } else {
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault, parameterSetCount: pointers.count, parameterSetPointers: pointers,
                parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &description)
        }
        return status == noErr ? description : nil
    }

    // MARK: SPS bit depth

    /// Luma bit depth from an SPS NAL (header included), or nil when it cannot be parsed.
    static func lumaBitDepth(sps: [UInt8], hevc: Bool) -> Int? {
        var reader = RBSPReader(nal: sps, headerBytes: hevc ? 2 : 1)
        if hevc {
            guard let maxSubLayersMinus1 = reader.bits(8).map({ ($0 >> 1) & 7 }) else { return nil } // vps id(4) max_sub_layers(3) nesting(1)
            // profile_tier_level(1, maxSubLayersMinus1): general part is 88 bits + level 8 bits.
            guard reader.skip(96) else { return nil }
            var subProfile: [Bool] = [], subLevel: [Bool] = []
            for _ in 0..<maxSubLayersMinus1 {
                guard let profilePresent = reader.bits(1), let levelPresent = reader.bits(1) else { return nil }
                subProfile.append(profilePresent == 1); subLevel.append(levelPresent == 1)
            }
            if maxSubLayersMinus1 > 0 { guard reader.skip(2 * (8 - Int(maxSubLayersMinus1))) else { return nil } }
            for i in 0..<Int(maxSubLayersMinus1) {
                if subProfile[i] { guard reader.skip(88) else { return nil } }
                if subLevel[i] { guard reader.skip(8) else { return nil } }
            }
            guard reader.ue() != nil, let chroma = reader.ue() else { return nil }      // sps id, chroma_format_idc
            if chroma == 3 { guard reader.skip(1) else { return nil } }
            guard reader.ue() != nil, reader.ue() != nil, let window = reader.bits(1) else { return nil } // width, height
            if window == 1 { for _ in 0..<4 { guard reader.ue() != nil else { return nil } } }
            return reader.ue().map { Int($0) + 8 }
        } else {
            guard let profile = reader.bits(8), reader.skip(16), reader.ue() != nil else { return nil }
            let highProfiles: Set<UInt32> = [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135]
            guard highProfiles.contains(profile) else { return 8 }
            guard let chroma = reader.ue() else { return nil }
            if chroma == 3 { guard reader.skip(1) else { return nil } }
            return reader.ue().map { Int($0) + 8 }
        }
    }

    /// Exp-Golomb bit reader over an RBSP (emulation-prevention bytes removed).
    private struct RBSPReader {
        private var rbsp: [UInt8] = []
        private var bitOffset = 0

        init(nal: [UInt8], headerBytes: Int) {
            var zeros = 0
            rbsp.reserveCapacity(min(nal.count, 64))
            for (i, byte) in nal.enumerated() where i >= headerBytes {
                if zeros >= 2 && byte == 3 { zeros = 0; continue }
                zeros = byte == 0 ? zeros + 1 : 0
                rbsp.append(byte)
                if rbsp.count >= 128 { break }   // bit depth lives in the first few dozen bytes
            }
        }

        mutating func bits(_ n: Int) -> UInt32? {
            guard bitOffset + n <= rbsp.count * 8 else { return nil }
            var value: UInt32 = 0
            for _ in 0..<n {
                value = (value << 1) | UInt32((rbsp[bitOffset >> 3] >> (7 - UInt8(bitOffset & 7))) & 1)
                bitOffset += 1
            }
            return value
        }

        mutating func skip(_ n: Int) -> Bool {
            guard bitOffset + n <= rbsp.count * 8 else { return false }
            bitOffset += n
            return true
        }

        mutating func ue() -> UInt32? {
            var zeros = 0
            while true {
                guard let bit = bits(1) else { return nil }
                if bit == 1 { break }
                zeros += 1
                if zeros > 31 { return nil }
            }
            guard let rest = bits(zeros) else { return nil }
            return (UInt32(1) << UInt32(zeros)) - 1 + rest
        }
    }
}
