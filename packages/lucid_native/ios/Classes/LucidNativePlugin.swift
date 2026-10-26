import AVFoundation
import Flutter
import UIKit

/// iOS twin of the Android plugin. Same channel and answers (`ok`/`error`).
/// Recordings live in `Documents/Lucid` (see IosAudioStorage in Dart).
public class LucidNativePlugin: NSObject, FlutterPlugin {
  private static let channelName = "lucid/transcription"
  private static let targetRate = 16000.0

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(LucidNativePlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "decodeToWav":
      let fileName = args["fileName"] as? String
      let uri = args["uri"] as? String
      let outPath = args["outPath"] as? String
      DispatchQueue.global(qos: .utility).async {
        let out = LucidNativePlugin.decodeToWav(fileName: fileName, uri: uri, outPath: outPath)
        DispatchQueue.main.async { result(out) }
      }
    case "unpackTarBz2":
      guard let archive = args["archive"] as? String, let outDir = args["outDir"] as? String else {
        result(["ok": false, "error": "unpack_bad_args"])
        return
      }
      let suffixes = args["suffixes"] as? [String] ?? []
      DispatchQueue.global(qos: .utility).async {
        let out = LucidUnpack.unpackTarBz2(archive: archive, outDir: outDir, suffixes: suffixes)
        DispatchQueue.main.async { result(out) }
      }
    case "unpackProgress":
      result(LucidUnpack.progress())
    case "powerStatus":
      DispatchQueue.main.async {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let state = UIDevice.current.batteryState
        let level = UIDevice.current.batteryLevel
        var out: [String: Any] = [
          "ok": true,
          "charging": state == .charging || state == .full,
        ]
        if level >= 0 { out["level"] = Int((level * 100).rounded()) }
        result(out)
      }
    case "showProgress", "cancelProgress":
      // No progress notification on iOS: the quality run is not scheduled here.
      result(["ok": true])
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func fail(_ msg: String) -> [String: Any] { ["ok": false, "error": msg] }

  private static func sourceURL(fileName: String?, uri: String?) -> URL? {
    if let uri = uri, let u = URL(string: uri), u.isFileURL { return u }
    guard let fileName = fileName, !fileName.contains("/") else { return nil }
    guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    else { return nil }
    return docs.appendingPathComponent("Lucid").appendingPathComponent(fileName)
  }

  /// Streams the recording through AVAudioConverter into a 16 kHz mono 16-bit WAV,
  /// in 1-second chunks (never the whole file in memory).
  private static func decodeToWav(fileName: String?, uri: String?, outPath: String?) -> [String: Any] {
    guard let outPath = outPath else { return fail("decode_bad_args") }
    guard let src = sourceURL(fileName: fileName, uri: uri),
      FileManager.default.fileExists(atPath: src.path)
    else { return fail("file_missing") }
    do {
      let file = try AVAudioFile(forReading: src)
      let inFormat = file.processingFormat
      guard
        let outFormat = AVAudioFormat(
          commonFormat: .pcmFormatInt16, sampleRate: targetRate, channels: 1, interleaved: true),
        let converter = AVAudioConverter(from: inFormat, to: outFormat)
      else { return fail("decode_format") }

      FileManager.default.createFile(atPath: outPath, contents: nil)
      guard let handle = FileHandle(forWritingAtPath: outPath) else { return fail("decode_output") }
      defer { try? handle.close() }
      handle.write(Data(count: 44))  // header, patched at the end

      let inCapacity = AVAudioFrameCount(inFormat.sampleRate)  // 1 s
      let outCapacity = AVAudioFrameCount(targetRate) + 1024
      guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: inCapacity),
        let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: outCapacity)
      else { return fail("decode_buffer") }

      var dataBytes: UInt32 = 0
      var finished = false
      while !finished {
        try file.read(into: inBuf, frameCount: inCapacity)
        let isEnd = inBuf.frameLength == 0
        var supplied = false
        var convError: NSError?
        let status = converter.convert(to: outBuf, error: &convError) { _, outStatus in
          if isEnd || supplied {
            outStatus.pointee = isEnd ? .endOfStream : .noDataNow
            return nil
          }
          supplied = true
          outStatus.pointee = .haveData
          return inBuf
        }
        if status == .error {
          return fail("decode_convert: \(convError?.localizedDescription ?? "unknown")")
        }
        if let ch = outBuf.int16ChannelData, outBuf.frameLength > 0 {
          let n = Int(outBuf.frameLength) * 2
          handle.write(Data(bytes: ch[0], count: n))
          dataBytes += UInt32(n)
        }
        if isEnd { finished = true }
      }
      if dataBytes == 0 { return fail("decode_empty") }

      var header = Data()
      func u32(_ v: UInt32) { var x = v.littleEndian; header.append(Data(bytes: &x, count: 4)) }
      func u16(_ v: UInt16) { var x = v.littleEndian; header.append(Data(bytes: &x, count: 2)) }
      header.append("RIFF".data(using: .ascii)!); u32(36 + dataBytes)
      header.append("WAVEfmt ".data(using: .ascii)!); u32(16)
      u16(1); u16(1); u32(UInt32(targetRate)); u32(UInt32(targetRate) * 2); u16(2); u16(16)
      header.append("data".data(using: .ascii)!); u32(dataBytes)
      handle.seek(toFileOffset: 0)
      handle.write(header)
      return ["ok": true]
    } catch {
      return fail("decode_failed: \(error.localizedDescription)")
    }
  }
}
