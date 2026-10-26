import Foundation

/// Streams a .tar.bz2: writes only the files whose base name ends with one of
/// the suffixes, flat into outDir. Same contract as the Android plugin.
enum LucidUnpack {
  private static let lock = NSLock()
  private static var readBytes: Int64 = 0
  private static var totalBytes: Int64 = 0

  static func progress() -> [String: Any] {
    lock.lock()
    defer { lock.unlock() }
    return ["ok": true, "read": readBytes, "total": totalBytes]
  }

  private static func setProgress(read r: Int64, total t: Int64? = nil) {
    lock.lock()
    readBytes = r
    if let t = t { totalBytes = t }
    lock.unlock()
  }

  private struct Failure: Error { let message: String }

  /// Reads exactly `count` bytes; fewer only at the end of the stream.
  private static func readFull(
    _ reader: LucidBz2Reader, _ buf: UnsafeMutableRawPointer, _ count: Int
  ) throws -> Int {
    var got = 0
    while got < count {
      let n = reader.read(into: buf + got, length: count - got)
      if n < 0 { throw Failure(message: "unpack_bz2_error") }
      if n == 0 { break }
      got += n
    }
    return got
  }

  private static func octal(_ bytes: ArraySlice<UInt8>) -> Int64 {
    if let first = bytes.first, first & 0x80 != 0 {  // base-256 (GNU, large files)
      var v = Int64(first & 0x7f)
      for b in bytes.dropFirst() { v = (v << 8) | Int64(b) }
      return v
    }
    var v: Int64 = 0
    for b in bytes {
      if b < 0x30 || b > 0x37 {
        if v > 0 || b == 0 { break }
        continue  // leading spaces
      }
      v = v * 8 + Int64(b - 0x30)
    }
    return v
  }

  private static func cString(_ bytes: ArraySlice<UInt8>) -> String {
    let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
    return String(decoding: bytes[bytes.startIndex..<end], as: UTF8.self)
  }

  static func unpackTarBz2(archive: String, outDir: String, suffixes: [String]) -> [String: Any] {
    let attrs = try? FileManager.default.attributesOfItem(atPath: archive)
    let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    setProgress(read: 0, total: size)
    guard let reader = LucidBz2Reader(path: archive) else {
      return ["ok": false, "error": "unpack_open_failed"]
    }
    defer { reader.close() }
    do {
      try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
      var written: [String] = []
      let header = UnsafeMutableRawPointer.allocate(byteCount: 512, alignment: 8)
      let chunkSize = 256 * 1024
      let chunk = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 8)
      defer {
        header.deallocate()
        chunk.deallocate()
      }
      var longName: String?

      while true {
        let got = try readFull(reader, header, 512)
        if got < 512 { break }
        let h = Array(UnsafeBufferPointer(start: header.assumingMemoryBound(to: UInt8.self), count: 512))
        if h.allSatisfy({ $0 == 0 }) { break }  // end-of-archive block
        let type = h[156]
        let entrySize = octal(h[124..<136])
        var name = cString(h[0..<100])
        if cString(h[257..<262]) == "ustar" {
          let prefix = cString(h[345..<500])
          if !prefix.isEmpty { name = prefix + "/" + name }
        }
        let padded = (entrySize + 511) / 512 * 512

        if type == 0x4C {  // 'L': GNU long name for the next entry
          var data = Data()
          var left = padded
          while left > 0 {
            let want = Int(min(Int64(chunkSize), left))
            let n = try readFull(reader, chunk, want)
            if n < want { throw Failure(message: "unpack_truncated") }
            data.append(Data(bytes: chunk, count: n))
            left -= Int64(n)
          }
          let bytes = [UInt8](data.prefix(Int(entrySize)))
          longName = cString(bytes[0..<bytes.count])
          setProgress(read: reader.compressedPosition)
          continue
        }
        let isFile = type == 0x30 || type == 0
        if let l = longName, isFile { name = l }
        longName = nil

        let base = (name as NSString).lastPathComponent
        let wanted = isFile && suffixes.contains { base.hasSuffix($0) }
        var handle: FileHandle?
        if wanted {
          let path = (outDir as NSString).appendingPathComponent(base)
          FileManager.default.createFile(atPath: path, contents: nil)
          handle = FileHandle(forWritingAtPath: path)
          if handle == nil { throw Failure(message: "unpack_write_failed") }
        }
        var left = padded
        var remaining = entrySize
        while left > 0 {
          let want = Int(min(Int64(chunkSize), left))
          let n = try readFull(reader, chunk, want)
          if n < want { throw Failure(message: "unpack_truncated") }
          if let handle = handle, remaining > 0 {
            let keep = Int(min(Int64(n), remaining))
            handle.write(Data(bytesNoCopy: chunk, count: keep, deallocator: .none))
            remaining -= Int64(keep)
          }
          left -= Int64(n)
          setProgress(read: reader.compressedPosition)
        }
        try handle?.close()
        if wanted { written.append(base) }
      }
      setProgress(read: size)
      return ["ok": true, "files": written]
    } catch let f as Failure {
      return ["ok": false, "error": f.message]
    } catch {
      return ["ok": false, "error": "unpack_failed: \(error.localizedDescription)"]
    }
  }
}
