import AVFoundation
import Foundation
import LyricSplice

// All mutable playback state is behind one lock. Only the audio callback advances a loop.
final class Loop: @unchecked Sendable {
  let preview: Preview
  private let lock = NSLock()
  private var position = 0
  private var now, next: Bool
  private var stopped = false
  private var renderedMask = 0
  var completedArms: Int { lock.withLock { renderedMask } }
  private let repeats: Bool
  init(_ p: Preview, b: Bool, repeats: Bool) {
    preview = p
    now = b
    next = b
    self.repeats = repeats
  }
  func request(_ b: Bool) { lock.withLock { next = b } }
  var status: (Int, Bool, Bool, Bool) { lock.withLock { (position, now, next, stopped) } }

  func fill(_ count: Int, _ sink: (Int, Int, Int, Bool) -> Void) -> Bool {
    guard lock.try() else { return false }
    defer { lock.unlock() }
    var out = 0
    while !stopped && out < count {
      let frames = min(count - out, preview.a[0].count - position)
      sink(out, position, frames, now)
      out += frames
      position += frames
      if position == preview.a[0].count {
        renderedMask |= now ? 2 : 1
        if !repeats {
          stopped = true
          break
        }
        position = 0
        now = next
      }
    }
    return out > 0
  }
}

@MainActor final class Player {
  private var engine: AVAudioEngine?
  private(set) var loop: Loop?
  func stop() {
    engine?.stop()
    engine = nil
    loop = nil
  }
  var running: Bool { engine?.isRunning == true }
  static func graph(_ unit: Loop, offline: Bool = false) throws -> AVAudioEngine {
    let p = unit.preview
    guard (1...2).contains(p.a.count), !p.a[0].isEmpty, p.b.count == p.a.count,
      (p.a + p.b).allSatisfy({ $0.count == p.a[0].count }),
      let format = AVAudioFormat(
        standardFormatWithSampleRate: Double(p.rate), channels: AVAudioChannelCount(p.a.count))
    else { throw AudioError.selection }
    let source = AVAudioSourceNode(format: format) { @Sendable _, _, count, list in
      let buffers = UnsafeMutableAudioBufferListPointer(list)
      for entry in buffers {
        if let data = entry.mData { memset(data, 0, Int(entry.mDataByteSize)) }
      }
      _ = unit.fill(Int(count)) { out, from, n, useB in
        for ch in 0..<min(buffers.count, p.a.count) {
          guard let dest = buffers[ch].mData?.assumingMemoryBound(to: Float.self) else { continue }
          let data = useB ? p.b[ch] : p.a[ch]
          data.withUnsafeBufferPointer {
            if let ptr = $0.baseAddress {
              dest.advanced(by: out).update(from: ptr.advanced(by: from), count: n)
            }
          }
        }
      }
      return noErr
    }
    let engine = AVAudioEngine()
    if offline {
      try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
    }
    engine.attach(source)
    engine.connect(source, to: engine.mainMixerNode, format: format)
    engine.prepare()
    return engine
  }
  func play(_ p: Preview, b: Bool, repeats: Bool) throws {
    stop()
    let unit = Loop(p, b: b, repeats: repeats)
    let engine = try Self.graph(unit)
    try engine.start()
    self.engine = engine
    self.loop = unit
  }
}
