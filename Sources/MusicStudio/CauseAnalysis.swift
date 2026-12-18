import AppKit
import Foundation
import LyricSplice

/// A self-contained repeat of the readings, separate from typed annotations and legacy ASR.
struct CauseRecord: Codable, Equatable, Sendable {
  let layout: LyricDiagnosis.Layout
  var passes = RecognitionPasses()
  var notes = ListeningNotes()  // Decode 0.4 records only. Never copy these into new runs.
  var astra: AudioEvidence?
  var probe: Range<Int>?
  var ran = false
  enum Issue: String, Codable, Sendable {
    case unsupported, denied, unclear, timeout, failed
    var description: String {
      switch self {
      case .unsupported: return "한국어 모델을 사용할 수 없습니다."
      case .denied: return "분석 권한을 확인하세요."
      case .unclear: return "뚜렷하게 인식한 말이 없습니다."
      case .timeout: return "시간이 초과됐습니다."
      case .failed: return "인식을 완료하지 못했습니다."
      }
    }
  }
  var issues = [String: Issue]()
  var partial: Bool { !issues.isEmpty }
  func diagnosis(_ text: String) -> LyricDiagnosis {
    if let astra {
      return LyricDiagnosis.assessAudio(
        expected: text, layout: layout, passes: passes, evidence: astra,
        probeAvailable: probe != nil)
    }
    return LyricDiagnosis.assess(
      expected: text, layout: layout, passes: passes, probeAvailable: probe != nil)
  }
  func hasDiscrepancy(expected: String) -> Bool {
    if astra != nil { return diagnosis(expected).cause != .match }
    let target = Korean.tokens(expected)
    return [passes.main, passes.alternate, passes.voice, passes.voiceAlternate].compactMap { $0 }
      .contains {
        Korean.tokens($0) != target
      }
  }
  func isValid(layout actual: LyricDiagnosis.Layout, range: Range<Int>, rate: Int) -> Bool {
    guard actual == layout, (rate * 2 / 5...rate * 15).contains(range.count) else { return false }
    if layout != .pair
      && (passes.voice != nil || passes.voiceAlternate != nil || probe != nil
        || notes.voice != .unchecked)
    {
      return false
    }
    if let probe {
      guard range.lowerBound <= probe.lowerBound, probe.upperBound <= range.upperBound,
        probe.count >= 8
      else { return false }
    }
    guard probe != nil || (passes.quieter == nil && passes.control == nil) else { return false }
    if let astra {
      func coherent(_ text: String?, _ quality: AudioEvidence.Quality?) -> Bool {
        guard let text, let quality else { return text == nil && quality == nil }
        return AstraClip(words: text, quality: quality).valid
      }
      return ran && notes == ListeningNotes() && (layout == .pair) == (astra.voice != nil)
        && (probe != nil) == (astra.control != nil)
        && coherent(passes.main, astra.main) && coherent(passes.voice, astra.voice)
        && coherent(passes.control, astra.control) && coherent(passes.quieter, astra.quieter)
        && [passes.alternate, passes.voiceAlternate].compactMap { $0 }.allSatisfy {
          $0.utf8.count <= 4096 && (1...200).contains(Korean.tokens($0).count)
        }
    }
    if !ran { return passes == RecognitionPasses() && probe == nil }
    return passes.main != nil
      && [
        passes.main, passes.alternate, passes.voice, passes.voiceAlternate, passes.control,
        passes.quieter,
      ].compactMap { $0 }.allSatisfy { !Korean.tokens($0).isEmpty && $0.utf8.count <= 4096 }
  }
}

enum CauseAnalysis {
  typealias Read = @Sendable (Session, Range<Int>, Monitor, [Edit], Bool) async throws -> String
  static func scan(
    _ s: Session, row: Line, layout: LyricDiagnosis.Layout,
    read: Read = { try await Hearing.listen($0, range: $1, monitor: $2, edits: $3, alternate: $4) }
  ) async throws -> CauseRecord {
    guard let a = row.start, let b = row.end, a >= 0, b <= s.frames, a < b, b - a >= s.rate * 2 / 5,
      b - a <= s.rate * 15,
      (1...200).contains(Korean.tokens(row.text).count),
      (layout == .pair) == (s.backing != nil)
    else { throw HearingError.range }
    let range = a..<b
    var save = CauseRecord(layout: layout)
    func recognize(_ monitor: Monitor, alternative: Bool = false, edits: [Edit] = []) async throws
      -> String
    {
      try Task.checkCancellation()
      let text = try await read(s, range, monitor, edits, alternative)
      try Task.checkCancellation()
      guard !Korean.tokens(text).isEmpty, text.utf8.count <= 4096 else {
        throw HearingError.unclear
      }
      return text
    }
    func supplement(
      _ name: String, _ monitor: Monitor, alternative: Bool = false, edits: [Edit] = []
    ) async throws -> String? {
      do {
        return try await recognize(monitor, alternative: alternative, edits: edits)
      } catch is CancellationError { throw CancellationError() } catch {
        try Task.checkCancellation()
        switch error {
        case HearingError.unsupported: save.issues[name] = .unsupported
        case HearingError.unclear: save.issues[name] = .unclear
        case HearingError.timeout: save.issues[name] = .timeout
        case CocoaError.fileReadNoPermission, CocoaError.fileWriteNoPermission:
          save.issues[name] = .denied
        default:
          let failure = error as NSError
          save.issues[name] =
            (failure.domain == NSPOSIXErrorDomain
              && [Int(EACCES), Int(EPERM)].contains(failure.code)) ? .denied : .failed
        }
        return nil
      }
    }
    let primary = try await recognize(.mix)
    var p = RecognitionPasses(main: primary)
    p.alternate = try await supplement("alternate", .mix, alternative: true)
    if layout == .pair {
      p.voice = try await supplement("voice", .voice)
      p.voiceAlternate = try await supplement("voiceAlternate", .voice, alternative: true)
      let advice = try s.suggest(
        expected: row.text, mix: primary, voiceReading: p.voice, line: range)
      // Probe only the exact interval we can later preview. Never add it to applied effects.
      if let edit = advice.edit,
        let changes = Korean.changes(expected: row.text, heard: primary), changes.count == 1,
        let diff = changes.first, diff.expected.count == 1, diff.heard.count <= 1
      {
        save.probe = advice.range
        p.control = try await supplement("control", .mix)
        p.quieter = try await supplement("quieter", .mix, edits: [edit])
      }
    }
    try Task.checkCancellation()
    save.ran = true
    save.passes = p
    guard save.isValid(layout: layout, range: range, rate: s.rate) else { throw AudioError.changed }
    return save
  }
}

extension Studio {
  var causeLayout: LyricDiagnosis.Layout {
    session?.backing != nil ? .pair : (work.reviewOnly ? .master : .solo)
  }
  func setCheck(_ value: CauseRecord?, for row: Line) {
    guard let index = work.lines.firstIndex(where: { $0.id == row.id }), work.lines[index] == row,
      value != row.cause
    else { return }
    if let value {
      guard let a = row.start, let b = row.end, a >= 0, b <= frames, b > a,
        value.isValid(layout: causeLayout, range: a..<b, rate: rate)
      else {
        notice = "음원과 구간을 다시 확인하세요."
        return
      }
    }
    push()
    work.lines[index].cause = value
  }
  func diagnose(_ row: Line) {
    guard let s = session, busy.isEmpty else {
      notice = "진행 중인 작업을 먼저 마쳐 주세요."
      return
    }
    let alert = NSAlert()
    alert.messageText = "이 구간의 차이가 어디서 생겼는지 확인할까요?"
    alert.informativeText =
      "기기 내 대조만 진행합니다. Astra 분석 기록이 있으면 교체됩니다. 분석할 권한이 있는 음원에만 사용하세요. 이 Mac에 설치된 한국어 인식기로 보정 전 소리를 다시 확인합니다. 보컬과 반주가 있으면 따로 확인하고 필요할 때 반주를 낮춘 소리도 검사합니다. 새 분석이 성공하면 이전 원인 분석만 교체합니다."
    alert.addButton(withTitle: "기기에서 분석")
    alert.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let layout = causeLayout
    let project = recoveryID
    perform("같은 구간을 다시 듣고 있습니다") {
      try await CauseAnalysis.scan(s, row: row, layout: layout)
    } done: { record in
      guard self.recoveryID == project, self.selectedLine == row, self.causeLayout == layout else {
        self.notice = "선택한 가사나 구간이 바뀌어 분석 결과를 저장하지 않았습니다."
        return
      }
      self.setCheck(record, for: row)
      self.notice = "이 Mac에서 받아쓰기 대조를 마쳤습니다."
    }
  }
  func auditionSource(_ row: Line, mode track: Monitor) {
    guard session != nil, let a = row.start, let b = row.end else { return }
    selectLine(row)
    choose(a, b)
    mode = track
    startPlayback(b: false, unedited: true)
  }
}
