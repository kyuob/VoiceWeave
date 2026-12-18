import Foundation

public enum AudioError: String, Error, LocalizedError, Sendable {
  case wave = "44.1 또는 48 kHz, 모노 또는 스테레오, 16·24비트 정수 PCM WAV 파일을 선택하세요."
  case length = "파일이 비어 있거나 10분을 초과합니다."
  case mismatch = "샘플레이트와 프레임 수가 같은 파일을 사용하세요. 비교용 원곡은 합산본과 채널 수도 같아야 합니다."
  case role = "보컬과 반주에 서로 다른 파일을 지정하세요."
  case selection = "보정 구간과 원본 범위를 확인하세요."
  case overlap = "기존 보정과 겹칩니다. 기존 보정을 끄거나 범위를 바꾸세요."
  case donor = "원본과 겹치지 않는 다른 소절에서 자음의 시작점을 선택하세요."
  case silence = "선택한 소리의 크기가 너무 작습니다. 범위를 확인하세요."
  case peak = "출력에 여유가 부족합니다. 전체 음량을 낮춰 주세요."
  case exists = "기존 파일은 보존합니다. 새 이름을 지정하세요."
  case changed = "프로젝트가 손상됐거나 저장된 음원이 바뀌었습니다."
  public var errorDescription: String? { rawValue }
}

public struct Wave: Sendable {
  public let rate, channels, frames, bits: Int
  private let bytes: Data
  private let start: Int
  public var sourceData: Data { bytes }

  public init(url: URL) throws {
    guard url.isFileURL, let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
      size >= 44, size <= 192_000_000
    else { throw AudioError.wave }
    try self.init(data: Data(contentsOf: url))
  }

  public init(data: Data) throws {
    let d = Data(data)
    func word(_ p: Int) -> Int { Int(d[p]) | (Int(d[p + 1]) << 8) }
    func long(_ p: Int) -> Int { word(p) | (word(p + 2) << 16) }
    func tag(_ p: Int) -> String { String(decoding: d[p..<p + 4], as: UTF8.self) }
    guard d.count >= 44, tag(0) == "RIFF", tag(8) == "WAVE",
      long(4) + 8 <= d.count
    else { throw AudioError.wave }
    let limit = long(4) + 8
    var pos = 12
    var fmt = 0
    var offset = 0
    var size = 0
    while pos + 8 <= limit {
      let len = long(pos + 4)
      let p = pos + 8
      guard p + len <= limit else { throw AudioError.wave }
      switch tag(pos) {
      case "fmt ":
        guard fmt == 0, len >= 16 else { throw AudioError.wave }
        if word(p) == 65534 {
          let pcm: [UInt8] = [1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113]
          guard len >= 40, word(p + 16) >= 22, word(p + 18) == word(p + 14),
            Array(d[p + 24..<p + 40]) == pcm
          else { throw AudioError.wave }
        } else if word(p) != 1 {
          throw AudioError.wave
        }
        fmt = p
      case "data":
        guard offset == 0 else { throw AudioError.wave }
        offset = p
        size = len
      default: break
      }
      pos = p + len + (len % 2)
    }
    guard fmt > 0, offset > 0 else { throw AudioError.wave }
    let rate = long(fmt + 4)
    let ch = word(fmt + 2)
    let bits = word(fmt + 14)
    let stride = ch * bits / 8
    guard [44100, 48000].contains(rate), [1, 2].contains(ch), [16, 24].contains(bits),
      word(fmt + 12) == stride, long(fmt + 8) == rate * stride, size % stride == 0
    else { throw AudioError.wave }
    guard (1...600 * rate).contains(size / stride) else { throw AudioError.length }
    self.bytes = d
    self.start = offset
    self.rate = rate
    self.channels = ch
    self.bits = bits
    self.frames = size / stride
  }

  public func read(_ range: Range<Int>) throws -> [[Double]] {
    guard range.lowerBound >= 0, range.upperBound <= frames else { throw AudioError.selection }
    return bytes.withUnsafeBytes { raw -> [[Double]] in
      let p = raw.bindMemory(to: UInt8.self)
      var result = [[Double]]()
      for channel in 0..<channels {
        var current = [Double]()
        current.reserveCapacity(range.count)
        let width = bits / 8
        var i = start + (range.lowerBound * channels + channel) * width
        for _ in range {
          var value = Int32(p[i]) | Int32(p[i + 1]) << 8
          if width == 3 { value |= Int32(p[i + 2]) << 16 }
          current.append(Double(value << (width == 3 ? 8 : 16)) / 2_147_483_648)
          i += width * channels
        }
        result.append(current)
      }
      return result
    }
  }

  public func peaks(_ range: Range<Int>, columns: Int) throws -> [Float] {
    guard columns > 0, columns <= 100000, range.lowerBound >= 0, range.upperBound <= frames else {
      throw AudioError.selection
    }
    var peaks = [Float](repeating: 0, count: columns)
    for start in stride(from: range.lowerBound, to: range.upperBound, by: 65536) {
      try Task.checkCancellation()
      for channel in try read(start..<min(start + 65536, range.upperBound)) {
        for (j, sample) in channel.enumerated() {
          let i = (start + j - range.lowerBound) * columns / range.count
          peaks[i] = max(peaks[i], Float(abs(sample)))
        }
      }
    }
    return peaks
  }
}

public enum PCM24 {
  public static func header(rate: Int, channels: Int, frames: Int) throws -> Data {
    guard [44100, 48000].contains(rate), (1...2).contains(channels),
      (1...600 * rate).contains(frames)
    else { throw AudioError.wave }
    var d = Data()
    func add(_ v: Int, _ n: Int = 4) {
      for i in 0..<n { d.append(UInt8(truncatingIfNeeded: v >> (8 * i))) }
    }
    let length = frames * channels * 3
    d.append(contentsOf: "RIFF".utf8)
    add(36 + length + length % 2)
    d.append(contentsOf: "WAVEfmt ".utf8)
    add(16)
    add(1, 2)
    add(channels, 2)
    add(rate)
    add(rate * channels * 3)
    add(channels * 3, 2)
    add(24, 2)
    d.append(contentsOf: "data".utf8)
    add(length)
    return d
  }
  public static func encode(_ channels: [[Double]]) throws -> Data {
    guard (1...2).contains(channels.count), let n = channels.first?.count,
      channels.allSatisfy({ $0.count == n })
    else { throw AudioError.wave }
    var d = Data(count: n * channels.count * 3)
    try d.withUnsafeMutableBytes { raw in
      let bytes = raw.bindMemory(to: UInt8.self)
      var j = 0
      for i in 0..<n {
        for channel in channels {
          let sample = (channel[i] * 8_388_608).rounded()
          guard sample >= -8_388_608 && sample < 8_388_608 else { throw AudioError.peak }
          let v = Int(sample)
          bytes[j] = UInt8(truncatingIfNeeded: v)
          bytes[j + 1] = UInt8(truncatingIfNeeded: v >> 8)
          bytes[j + 2] = UInt8(truncatingIfNeeded: v >> 16)
          j += 3
        }
      }
    }
    return d
  }
}
