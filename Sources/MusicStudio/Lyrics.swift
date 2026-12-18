import AVFoundation
import Foundation
import LyricSplice
import Speech

enum HearingError: String, LocalizedError {
  case unsupported = "이 Mac에서 한국어 보조 인식을 사용할 수 없습니다. Astra 분석은 별도로 실행할 수 있습니다."
  case range = "한 줄을 0.4초 이상, 15초 이하로 연결해 주세요."
  case unclear = "뚜렷하게 인식한 말이 없습니다. 구간을 조절해 보세요."
  case timeout = "분석이 길어져 중단했습니다. 더 짧은 줄을 선택해 주세요."
  var errorDescription: String? { rawValue }
}

struct LyricCheck {
  static func tokens(_ raw: String) -> [Character] { Korean.tokens(raw) }
  static func report(expected: String, heard: String) -> [String] {
    guard let changes = Korean.changes(expected: expected, heard: heard) else {
      return ["불명확 · 짧은 줄로 나누어 확인하세요."]
    }
    if changes.isEmpty { return ["띄어쓰기와 문장부호, 일부 숫자 표기를 정리하면 일치합니다."] }
    return changes.map { change in
      var tag = change.negation ? "부정 표현 확인" : change.number ? "숫자·시간 확인" : ""
      let what: String
      switch change.kind {
      case .missing: what = "‘" + change.expected + "’ 누락 후보"
      case .added: what = "‘" + change.heard + "’ 추가 후보"
      case .repeated: what = "‘" + change.heard + "’ 반복 추가 후보"
      default:
        let part: String
        switch change.kind {
        case .onset: part = "초성"
        case .final: part = "받침"
        case .vowel: part = "모음"
        default: part = "표기"
        }
        if tag.isEmpty { tag = part + " 차이" }
        what = "‘" + change.expected + "’ → ‘" + change.heard + "’"
      }
      return tag.isEmpty ? what : tag + " · " + what
    }
  }
}

enum Hearing {
  // No title, lyric, file path or expected phrase is passed to the recognizer.
  static func listen(
    _ source: Session, range: Range<Int>, monitor: Monitor, edits: [Edit] = [],
    alternate: Bool = false
  ) async throws -> String {
    guard range.lowerBound >= 0, range.upperBound <= source.frames,
      range.count >= source.rate * 2 / 5,
      range.count <= source.rate * 15
    else { throw HearingError.range }
    guard #available(macOS 26, *), SpeechTranscriber.isAvailable,
      let ko = await SpeechTranscriber.installedLocales.first(where: {
        $0.language.languageCode?.identifier == "ko"
      })
    else { throw HearingError.unsupported }
    try Task.checkCancellation()
    if alternate {
      let installed = await DictationTranscriber.installedLocales
      guard installed.contains(where: { $0.identifier == ko.identifier }) else {
        throw HearingError.unsupported
      }
    }
    let channels = try source.render(range, edits: edits, monitor: monitor)
    var mono = channels[0]
    if channels.count == 2 {
      for i in mono.indices { mono[i] = (mono[i] + channels[1][i]) / 2 }
    }
    let peak = mono.reduce(0.0) { max($0, abs($1)) }
    guard peak > 0.00001 else { throw HearingError.unclear }
    let gain = min(1, 0.9 / peak)
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: dir) }
    let file = dir.appendingPathComponent("segment.wav")
    var data = try PCM24.header(rate: source.rate, channels: 1, frames: mono.count)
    data.append(try PCM24.encode([mono.map { $0 * gain }]))
    if mono.count % 2 != 0 { data.append(0) }
    try data.write(to: file, options: .withoutOverwriting)
    return try await withThrowingTaskGroup(of: String.self) { group in
      group.addTask {
        if alternate {
          let module = DictationTranscriber(
            locale: ko, contentHints: [], transcriptionOptions: [], reportingOptions: [],
            attributeOptions: [.audioTimeRange, .transcriptionConfidence])
          let analyzer = SpeechAnalyzer(modules: [module])
          return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await analyzer.start(
              inputAudioFile: AVAudioFile(forReading: file), finishAfterFile: true)
            var words = [String]()
            for try await result in module.results where result.isFinal {
              words.append(String(result.text.characters))
            }
            let text = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw HearingError.unclear }
            return text
          } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
          }
        }
        let transcriber = SpeechTranscriber(locale: ko, preset: .transcription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        return try await withTaskCancellationHandler {
          try Task.checkCancellation()
          try await analyzer.start(
            inputAudioFile: AVAudioFile(forReading: file), finishAfterFile: true)
          var words = [String]()
          for try await result in transcriber.results where result.isFinal {
            words.append(String(result.text.characters))
          }
          let text = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
          guard !text.isEmpty else { throw HearingError.unclear }
          return text
        } onCancel: {
          Task { await analyzer.cancelAndFinishNow() }
        }
      }
      group.addTask {
        try await Task.sleep(for: .seconds(40))
        throw HearingError.timeout
      }
      defer { group.cancelAll() }
      guard let result = try await group.next() else { throw HearingError.unclear }
      return result
    }
  }
}
