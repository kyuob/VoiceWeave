import AVFoundation
import Foundation
import LyricSplice

extension Project {
  /// A compressed master is always a review source. Never trim or time-align it against stems.
  static func openMaster(_ url: URL) throws -> Project {
    if url.pathExtension.lowercased() == "wav" {
      return try make(voice: url, backing: nil, review: true)
    }
    guard url.isFileURL, url.pathExtension.lowercased() == "mp3" else { throw AudioError.wave }
    let resource = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    guard resource.isRegularFile == true, (resource.fileSize ?? .max) <= 192_000_000 else {
      throw AudioError.length
    }
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
    let fmt = file.processingFormat
    guard [44100.0, 48000.0].contains(fmt.sampleRate), (1...2).contains(fmt.channelCount),
      let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 32768)
    else { throw AudioError.wave }
    let rate = Int(fmt.sampleRate)
    let n = Int(fmt.channelCount)
    var audio = Data()
    var count = 0
    var peak = 0.0
    // Use one gain over the whole file for decoder overshoots. Keep PCM frames in sync.
    for pass in 0...1 {
      if pass == 1 { file.framePosition = 0 }
      var read = 0
      // AVAudioFile may throw at EOF on MP3 even after returning all frames.
      let length = file.length
      guard length > 0, length <= Int64(rate * 600) else { throw AudioError.length }
      while file.framePosition < length {
        try Task.checkCancellation()
        let remaining = length - file.framePosition
        try file.read(
          into: buffer, frameCount: AVAudioFrameCount(min(remaining, Int64(buffer.frameCapacity))))
        let k = Int(buffer.frameLength)
        guard k > 0 else { throw AudioError.wave }
        read += k
        guard read <= rate * 600, let data = buffer.floatChannelData else {
          throw AudioError.length
        }
        if pass == 0 {
          for c in 0..<n { for i in 0..<k { peak = max(peak, abs(Double(data[c][i]))) } }
        } else {
          let gain = min(1.0, 0.99999 / max(1e-8, peak))
          let channels = (0..<n).map { c in (0..<k).map { Double(data[c][$0]) * gain } }
          audio.append(try PCM24.encode(channels))
        }
      }
      if pass == 0 {
        count = read
        guard count >= rate / 10 else { throw AudioError.length }
        audio = try PCM24.header(rate: rate, channels: n, frames: count)
        audio.reserveCapacity(count * n * 3 + 45)
      } else if read != count {
        throw AudioError.mismatch
      }
    }
    if audio.count % 2 != 0 { audio.append(0) }
    let session = try Session(voice: Wave(data: audio))
    return Project(
      session: session,
      work: Work(
        title: url.deletingPathExtension().lastPathComponent, reviewOnly: true, start: 0,
        end: min(count, rate * 5)))
  }
}
