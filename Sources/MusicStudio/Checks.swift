import AppKit
import Foundation
import LyricSplice

enum StudioTab: String, CaseIterable {
  case edit = "보정"
  case measure = "음량"
  case lyrics = "가사 대조"
}
struct ListeningLevel: Sendable {
  let range: Range<Int>
  let a: Level
  let b: Level?
  var difference: Double? {
    guard let x = a.integratedLUFS, let y = b?.integratedLUFS else { return nil }
    return y - x
  }
  static func evaluate(_ s: Session, work w: Work, base: [Edit], proposal: [Edit], whole: Bool)
    throws -> Self
  {
    let n = min(s.frames, s.rate * 10)
    let lo = max(0, min((w.start + w.end) / 2 - n / 2, s.frames - n))
    let span = whole ? 0..<s.frames : lo..<(lo + n)
    let a = try s.measure(span, edits: w.edits + (whole ? [] : base), gainDB: w.trim)
    let b =
      (whole || proposal.isEmpty)
      ? nil : try s.measure(span, edits: w.edits + proposal, gainDB: w.trim)
    return Self(range: span, a: a, b: b)
  }
}

extension Studio {
  var selectedLine: Line? { work.lines.first { $0.id == selected } }
  func measure(_ whole: Bool) {
    guard let session else { return }
    do {
      let w = work
      let candidate = (!whole && canEdit) ? ((try? draft()) ?? []) : []
      let base =
        !candidate.isEmpty && focusComparison
        ? try Recipe.consonant(
          .focus, at: anchor, rate: rate, backing: session.backing != nil, backingDB: amount) : []
      perform("같은 위치의 음량을 계산합니다") {
        try ListeningLevel.evaluate(session, work: w, base: base, proposal: candidate, whole: whole)
      } done: {
        self.context = $0
      }
    } catch { failure = error.localizedDescription }
  }

  func chooseMaster() {
    guard let s = session, s.backing != nil, busy.isEmpty else { return }
    let picker = NSOpenPanel()
    picker.allowedContentTypes = [.wav]
    picker.message = "같은 위치에서 시작하는 원곡 WAV를 선택하세요. 이 비교에만 사용합니다."
    guard picker.runModal() == .OK, let path = picker.url else { return }
    let alert = NSAlert()
    alert.messageText = "원곡과 스템의 시작 위치가 같은가요?"
    alert.informativeText = "무보정 스템 합산본과 비교합니다. 시작 위치가 다르면 잔차를 해석할 수 없습니다."
    alert.addButton(withTitle: "같은 시작점으로 비교")
    alert.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    residual = nil
    master = nil
    perform("전체 원곡과 스템 합산본을 비교합니다") {
      let original = try Wave(url: path)
      return (original, try s.compare(to: original))
    } done: { file, result in
      self.master = file
      self.residual = result
    }
  }
  func compareReference(_ b: Bool) {
    guard let master else { return }
    if originalComparison, repeatOn, let loop = player.loop {
      requestedB = b
      loop.request(b)
    } else {
      startPlayback(b: b, reference: master)
    }
  }

  func setTranscript(_ heard: String, source: String, for id: UUID) {
    guard let i = work.lines.firstIndex(where: { $0.id == id }) else { return }
    push()
    let previous = work.lines[i]
    work.lines[i].cause = nil
    work.lines[i].mixText = previous.mixReading
    work.lines[i].vocalText = previous.soloReading
    if heard.isEmpty {
      if source != "보컬" { work.lines[i].mixText = nil }
      if source.isEmpty || source == "보컬" { work.lines[i].vocalText = nil }
    } else if source == "보컬" {
      work.lines[i].vocalText = heard
    } else {
      work.lines[i].mixText = heard
    }
    let remainder = work.lines[i].mixText ?? work.lines[i].vocalText
    work.lines[i].heard = heard.isEmpty ? remainder : heard
    work.lines[i].heardSource =
      heard.isEmpty
      ? (remainder == nil ? nil : (work.lines[i].mixText == nil ? "보컬" : "합산본")) : source
  }
  var pendingRows: [Line] {
    work.lines.filter { line in
      guard line.cause == nil, !LyricCheck.tokens(line.text).isEmpty, let a = line.start,
        let b = line.end,
        session?.backing == nil ? line.heard == nil : line.mixReading == nil
      else { return false }
      return b - a >= rate * 2 / 5 && b - a <= rate * 15
    }
  }
  func reviewLines() {
    let rows = pendingRows
    guard let s = session, !rows.isEmpty, busy.isEmpty else { return }
    let prompt = NSAlert()
    prompt.messageText = "연결한 가사 \(rows.count)줄을 이 Mac에서 받아쓸까요?"
    prompt.informativeText =
      "분석 권한이 있는 자료에만 사용하세요. 0.4~15초인 미확인 줄만 원래 소리로 검사합니다. 인식된 줄은 차례로 저장되며 중간에 취소할 수 있습니다."
    prompt.addButton(withTitle: "기기에서 분석")
    prompt.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
    guard prompt.runModal() == .alertFirstButtonReturn else { return }
    stop()
    busy = "받아쓰기 준비 중"
    operation = Task {
      defer {
        busy = ""
        operation = nil
      }
      var checked = 0
      var unclear = 0
      let source = work.reviewOnly ? "완성곡" : (s.backing == nil ? "보컬" : "합산본")
      for (idx, line) in rows.enumerated() {
        guard !Task.isCancelled, let a = line.start, let b = line.end else { break }
        busy = "가사 대조  \(idx+1) / \(rows.count)"
        do {
          let text = try await Hearing.listen(s, range: a..<b, monitor: .mix)
          try Task.checkCancellation()
          setTranscript(text, source: source, for: line.id)
          checked += 1
        } catch is CancellationError { break } catch HearingError.unclear { unclear += 1 } catch {
          if !Task.isCancelled { failure = error.localizedDescription }
          break
        }
      }
      let ids = Set(rows.map { $0.id })
      let candidates = work.lines.filter { ids.contains($0.id) && $0.different }
      if let line = candidates.first { selectLine(line) }
      notice =
        (Task.isCancelled ? "중단 · " : "")
        + "대조 \(checked)줄 · 차이 \(candidates.count)줄 · 불명확 \(unclear)줄"
    }
  }
  func transcribe(_ mode: Monitor) {
    guard let s = session, let line = selectedLine, let a = line.start, let b = line.end,
      b - a >= rate * 2 / 5, b - a <= rate * 15
    else {
      failure = HearingError.range.localizedDescription
      return
    }
    let d = NSAlert()
    d.messageText = "선택한 줄을 이 Mac에서 받아쓸까요?"
    d.informativeText = "분석 권한이 있는 자료에만 사용하세요. 가사를 제공하지 않고 보정 전 구간만 분석합니다. 기존 받아쓰기는 성공 시 교체됩니다."
    d.addButton(withTitle: "기기에서 분석")
    d.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
    guard d.runModal() == .alertFirstButtonReturn else { return }
    let id = line.id
    perform("한국어를 받아쓰고 있습니다") {
      try await Hearing.listen(s, range: a..<b, monitor: mode)
    } done: { text in
      self.setTranscript(
        text,
        source: mode == .voice || (self.session?.backing == nil && !self.work.reviewOnly)
          ? "보컬" : (self.work.reviewOnly ? "완성곡" : "합산본"), for: id)
    }
  }
}
