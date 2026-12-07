import Foundation

/// The 80-byte struct the AppleSMC kernel driver expects (called
/// SMCKeyData_t / SMCParamStruct in C). We lay it out by hand as raw bytes
/// so there's no doubt about padding, the way you'd memcpy into a char[80]
/// in C++.
///
///  offset  size  field
///  0       4     key            (FourCC, native-endian UInt32)
///  4       6     vers           (unused)
///  12      16    pLimitData     (unused)
///  28      4     keyInfo.dataSize
///  32      4     keyInfo.dataType (FourCC)
///  36      1     keyInfo.dataAttributes
///  40      1     result         (SMC status of the call; 0 = OK)
///  41      1     status
///  42      1     data8          (the command: read / write / info / index)
///  44      4     data32         (index for "key at index")
///  48      32    bytes          (the value)
struct SMCParam {
    static let size = 80

    enum Command: UInt8 {
        case readKey = 5
        case writeKey = 6
        case keyAtIndex = 8
        case keyInfo = 9
    }

    var raw = [UInt8](repeating: 0, count: SMCParam.size)

    var key: UInt32 {
        get { u32(0) }
        set { setU32(0, newValue) }
    }
    var dataSize: UInt32 {
        get { u32(28) }
        set { setU32(28, newValue) }
    }
    var dataType: UInt32 {
        get { u32(32) }
        set { setU32(32, newValue) }
    }
    var dataAttributes: UInt8 { raw[36] }
    var result: UInt8 { raw[40] }
    var command: UInt8 {
        get { raw[42] }
        set { raw[42] = newValue }
    }
    var data32: UInt32 {
        get { u32(44) }
        set { setU32(44, newValue) }
    }
    var bytes: [UInt8] {
        get { Array(raw[48..<80]) }
        set { for i in 0..<32 { raw[48 + i] = i < newValue.count ? newValue[i] : 0 } }
    }

    // Native-endian (little-endian on both Intel and Apple Silicon Macs).
    private func u32(_ o: Int) -> UInt32 {
        UInt32(raw[o]) | UInt32(raw[o + 1]) << 8 | UInt32(raw[o + 2]) << 16 | UInt32(raw[o + 3]) << 24
    }
    private mutating func setU32(_ o: Int, _ v: UInt32) {
        raw[o] = UInt8(v & 0xFF); raw[o + 1] = UInt8(v >> 8 & 0xFF)
        raw[o + 2] = UInt8(v >> 16 & 0xFF); raw[o + 3] = UInt8(v >> 24 & 0xFF)
    }
}
