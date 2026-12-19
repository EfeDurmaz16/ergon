import Compression
import Foundation
import zlib

/// A minimal ZIP writer: deflate or stored entries, Unix modes, fixed timestamps.
///
/// The same input always gives the same bytes, so a bundle can be compared and reproduced.
/// An .mcpb is a plain ZIP, and this avoids depending on which `zip` the machine has.
public struct ZipArchive {
    public struct File {
        public var path: String
        public var data: Data
        public var mode: UInt16

        public init(path: String, data: Data, mode: UInt16 = 0o644) {
            self.path = path
            self.data = data
            self.mode = mode
        }
    }

    public var files: [File]
    public init(files: [File]) { self.files = files }

    /// 1980-01-01 00:00, the earliest date the format can hold.
    private static let dosDate: UInt16 = 0x0021
    private static let dosTime: UInt16 = 0
    /// Names are UTF-8.
    private static let flags: UInt16 = 0x0800

    public func data() throws -> Data {
        var out = Data()
        var central = Data()
        for file in files {
            guard file.data.count < Int(UInt32.max), out.count < Int(UInt32.max) else {
                throw ConnectError("\(file.path) is too large for a bundle (4 GB limit).")
            }
            let name = Data(file.path.utf8)
            let crc = file.data.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count))) }
            let deflated = Self.deflate(file.data)
            let body = deflated ?? file.data
            let method: UInt16 = deflated == nil ? 0 : 8
            let offset = UInt32(out.count)

            out.append(le32: 0x0403_4b50)
            out.append(le16: 20)
            out.append(le16: Self.flags)
            out.append(le16: method)
            out.append(le16: Self.dosTime)
            out.append(le16: Self.dosDate)
            out.append(le32: crc)
            out.append(le32: UInt32(body.count))
            out.append(le32: UInt32(file.data.count))
            out.append(le16: UInt16(name.count))
            out.append(le16: 0)
            out.append(name)
            out.append(body)

            central.append(le32: 0x0201_4b50)
            central.append(le16: 3 << 8 | 20)  // made on Unix, so the mode below is read
            central.append(le16: 20)
            central.append(le16: Self.flags)
            central.append(le16: method)
            central.append(le16: Self.dosTime)
            central.append(le16: Self.dosDate)
            central.append(le32: crc)
            central.append(le32: UInt32(body.count))
            central.append(le32: UInt32(file.data.count))
            central.append(le16: UInt16(name.count))
            central.append(le16: 0)
            central.append(le16: 0)
            central.append(le16: 0)
            central.append(le16: 0)
            central.append(le32: UInt32(0o100000 | file.mode) << 16)
            central.append(le32: offset)
            central.append(name)
        }
        let start = UInt32(out.count)
        out.append(central)
        out.append(le32: 0x0605_4b50)
        out.append(le16: 0)
        out.append(le16: 0)
        out.append(le16: UInt16(files.count))
        out.append(le16: UInt16(files.count))
        out.append(le32: UInt32(central.count))
        out.append(le32: start)
        out.append(le16: 0)
        return out
    }

    /// Raw deflate, or nil when it does not make the data smaller.
    private static func deflate(_ data: Data) -> Data? {
        guard data.count > 64 else { return nil }
        var buffer = [UInt8](repeating: 0, count: data.count)
        let written = data.withUnsafeBytes { source in
            compression_encode_buffer(&buffer, buffer.count, source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
        }
        return written > 0 && written < data.count ? Data(buffer[..<written]) : nil
    }
}

private extension Data {
    mutating func append(le16 value: UInt16) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
    mutating func append(le32 value: UInt32) { Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) } }
}
