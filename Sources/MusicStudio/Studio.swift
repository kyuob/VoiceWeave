import AVFoundation
import AppKit
import LyricSplice
import SwiftUI
import UniformTypeIdentifiers

extension LyricSplice.Method {
  var display: String {
    switch self {
    case .backing: "반주 음량"
    case .vocal: "보컬 음량"
    case .band: "반주 중고음"
    case .focus: "자음 강조"
    case .borrow: "다른 구절에서 이식"
    case .release: "파열음 재구성"
    }
  }
}

func clockText(_ frames: Int, _ rate: Int) -> String {
  let seconds = Double(max(0, frames)) / Double(rate)
  return String(
    format: "%02d:%06.3f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60))
}

@MainActor @Observable final class Studio {
  var setup: SetupPage?
  var analysisConnection = AnalysisConnection.codex
  var session: Session?
  var work = Work(title: "새 프로젝트", start: 0, end: 1) {
    didSet { if oldValue != work { changed() } }
  }
  @ObservationIgnored var loading = false
  @ObservationIgnored var writer: Task<Void, Never>?
  @ObservationIgnored var retiring: Task<Void, Never>?
  @ObservationIgnored var recovery: RecoveryStore?
  @ObservationIgnored var recoveryID = UUID()
  var recoveryMessage = ""
  var backups = [Backup]()
  var history = [Work]()
  var clean: Work?
  var method: LyricSplice.Method = .backing
  var amount = -2.0
  var mode: Monitor = .mix
  var soloName: String?
  var useFocus: Bool {
    get {
      work.compareFocus
        ?? (work.donor != nil && work.applied.isEmpty && !work.reviewOnly
          && work.end - work.start == Int((Double(rate) * 0.189).rounded()))
    }
    set { work.compareFocus = newValue }
  }
  var focusComparison: Bool { useFocus && (method == .borrow || method == .release) }
  var currentB = false
  var requestedB = false
  var repeatOn = true
  var playhead: Int?
  var busy = ""
  var notice = ""
  var failure: String?
  var pending: ImportSelection?
  var tab: StudioTab = .edit
  var context: ListeningLevel?
  var master: Wave?
  var residual: ReferenceCheck?
  var originalComparison = false
  @ObservationIgnored var operation: Task<Void, Never>?
  var matches = [Match]()
  var peaks = [[Float]]()
  var display = 0..<1
  var levelDelta: Double?
  var savedURL: URL?
  var lyricInput = ""
  var selected: UUID?
  @ObservationIgnored var player = Player()
  @ObservationIgnored var analysis: Task<Void, Never>?
  @ObservationIgnored var refresh: Task<Void, Never>?
  @ObservationIgnored var ticking: Task<Void, Never>?
  @ObservationIgnored var generation = UUID()
  var rate: Int { session?.rate ?? 48000 }
  var frames: Int { session?.frames ?? 1 }
  var dirty: Bool { session != nil && (clean != work) }
  var time: String { clockText(work.start, rate) }
  var anchor: Int { min(frames - 1, work.start + Int((0.06 * Double(rate)).rounded())) }
  var canEdit: Bool { session != nil && !work.reviewOnly }
  static func speakStatus(_ message: String) {
    guard !message.isEmpty, NSWorkspace.shared.isVoiceOverEnabled, let window = NSApp?.keyWindow
    else { return }
    NSAccessibility.post(
      element: window, notification: .announcementRequested,
      userInfo: [
        .announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
      ])
  }
  func stop() {
    generation = UUID()
    analysis?.cancel()
    ticking?.cancel()
    player.stop()
    playhead = nil
    soloName = nil
    originalComparison = false
  }
  func invalidate() {
    stop()
    currentB = false
    requestedB = false
    levelDelta = nil
    context = nil
    notice = ""
  }
  func load(_ p: Project, saved: URL? = nil, recovered: UUID? = nil) {
    loading = true
    retireBackup()
    if let recovered { recoveryID = recovered }
    defer {
      loading = false
      if dirty { changed() }
      listBackups()
    }
    invalidate()
    master = nil
    residual = nil
    tab = .lyrics
    session = p.session
    work = p.work
    clean = saved == nil ? nil : p.work
    savedURL = saved
    selected = work.lines.first?.id
    matches = []
    history = []
    mode = .mix
    method =
      useFocus && p.work.donor != nil && p.work.applied.isEmpty
      ? .borrow : (p.session.backing == nil ? .vocal : .backing)
    amount = method == .vocal ? 1 : -2
    if useFocus { fitSelection() } else { show(0..<frames) }
  }
  func push() {
    if history.count >= 64 { history.removeFirst() }
    history.append(work)
  }
  func undo() {
    guard let old = history.popLast() else { return }
    invalidate()
    work = old
    matches = []
    selected = nil
    fitSelection()
  }
  func show(_ range: Range<Int>) {
    guard let s = session else { return }
    refresh?.cancel()
    display = range
    peaks = []
    refresh = Task {
      let job = Task.detached(priority: .userInitiated) { () throws -> [[Float]] in
        var peaks = [try s.voice.peaks(range, columns: min(1500, range.count))]
        if let bed = s.backing {
          peaks.append(try bed.peaks(range, columns: min(1500, range.count)))
        }
        return peaks
      }
      do {
        let values = try await withTaskCancellationHandler(
          operation: { try await job.value }, onCancel: { job.cancel() })
        if !Task.isCancelled { self.peaks = values }
      } catch { if !Task.isCancelled { self.failure = error.localizedDescription } }
    }
  }
  func fitSelection() {
    let span = min(frames, max(work.end - work.start + rate * 2, rate * 3))
    let left = max(0, min(frames - span, work.start - (span - (work.end - work.start)) / 2))
    show(left..<left + span)
  }
  func choose(_ start: Int, _ end: Int) {
    invalidate()
    let a = max(0, min(start, frames - 8))
    work.start = a
    work.end = max(a + 8, min(end, frames))
    matches = []
  }
  func target(_ frame: Int) {
    let before = Int((Double(rate) * 0.06).rounded())
    let after = Int((Double(rate) * 0.129).rounded())
    choose(frame - before, frame + after)
  }
  func setMethod(_ m: LyricSplice.Method) {
    invalidate()
    method = m
    if useFocus { useFocus = false }
    if m.consonant && (work.end - work.start != Int((0.189 * Double(rate)).rounded())) {
      target((work.start + work.end) / 2)
    }
    amount = m == .vocal ? 1 : -2
  }
  func draft() throws -> [Edit] {
    guard let s = session, canEdit else { throw AudioError.selection }
    let group: [Edit]
    if method.consonant {
      group = try Recipe.consonant(
        method, at: anchor, rate: rate, source: work.donor,
        backing: s.backing != nil, backingDB: amount)
    } else {
      group = [Edit(method, work.start, work.end, db: amount)]
    }
    try s.validate(work.edits + group)
    return group
  }
  func apply(focus: Bool = false) {
    guard let session, canEdit else { return }
    do {
      let effects =
        focus
        ? try Recipe.consonant(
          .focus, at: anchor, rate: rate, backing: session.backing != nil, backingDB: amount)
        : try draft()
      try session.validate(work.edits + effects)
      for e in effects where e.method.consonant {
        _ = try session.render(e.start..<e.end, edits: effects)
      }
      let name = focus ? LyricSplice.Method.focus.display : method.display
      let group = Group(label: name + " · " + time, effects: effects)
      push()
      useFocus = false
      invalidate()
      work.applied.append(group)
      notice = "적용했습니다. A에서 변경 결과를 들어 보세요."
    } catch { failure = error.localizedDescription }
  }
  func toggle(_ index: Int) {
    guard let session else { return }
    var next = work
    for i in next.applied[index].effects.indices { next.applied[index].effects[i].enabled.toggle() }
    do {
      try next.validate(session)
      push()
      invalidate()
      work = next
    } catch { failure = error.localizedDescription }
  }
  func selectLine(_ line: Line) {
    selected = line.id
    if let a = line.start, let b = line.end {
      if method.consonant && b - a != Int((0.189 * Double(rate)).rounded()) {
        setMethod(session?.backing == nil ? .vocal : .backing)
      }
      choose(a, b)
      fitSelection()
    }
  }
  func textFile() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.plainText]
    guard panel.runModal() == .OK, let file = panel.url else { return }
    do {
      guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 256000,
        let value = String(data: try Data(contentsOf: file), encoding: .utf8)
      else {
        failure = "256 KB 이하의 UTF-8 텍스트 파일을 선택하세요."
        return
      }
      lyricInput += (lyricInput.isEmpty ? "" : "\n") + value
    } catch { failure = error.localizedDescription }
  }
  func addLyrics() {
    let lines = lyricInput.split(whereSeparator: \.isNewline).map { Line(text: String($0)) }
    guard !lines.isEmpty else { return }
    push()
    work.lines.append(contentsOf: lines)
    selected = lines[0].id
    lyricInput = ""
  }
  func mark() {
    push()
    if !work.lines.contains(where: { $0.id == selected }) {
      let row = Line(text: "구간 " + time)
      work.lines.append(row)
      selected = row.id
    }
    if let i = work.lines.firstIndex(where: { $0.id == selected }) {
      if work.lines[i].start != work.start || work.lines[i].end != work.end {
        work.lines[i].heard = nil
        work.lines[i].heardSource = nil
        work.lines[i].mixText = nil
        work.lines[i].vocalText = nil
      }
      work.lines[i].start = work.start
      work.lines[i].end = work.end
    }
  }
  func prompt() {
    let line = work.lines.first(where: { $0.id == selected })
    let text =
      "\(time) ~ \(clockText(work.end,rate))에서 ‘\(line?.text ?? "선택한 구절")’을 한 음절씩 분명히 불러 줘. 앞뒤 호흡, 선율과 반주를 유지해 줘. \(line?.note ?? "")"
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    notice = "재녹음 요청문을 복사했습니다."
  }
  func findSource() {
    guard let s = session else { return }
    invalidate()
    let e = Edit(.focus, work.start, work.end)
    perform("비슷한 구절을 찾고 있습니다") {
      try s.matches(for: e)
    } done: { rows in
      self.matches = rows
      self.notice =
        rows.isEmpty
        ? "후보가 없습니다. 원본 위치를 직접 지정하세요." : "가까운 구절 \(rows.count)개를 찾았습니다. 위치를 들어 보고 선택하세요."
    }
  }
  var loopRange: Range<Int> {
    let a = max(0, work.start - rate)
    return a..<min(frames, min(work.end + rate, a + rate * 30))
  }
  func startPlayback(b: Bool, source: Bool = false, reference: Wave? = nil, unedited: Bool = false)
  {
    guard let s = session else { return }
    let range: Range<Int>
    if source, let d = work.donor {
      range = max(0, d - rate)..<min(frames, d + rate)
    } else {
      range = loopRange
    }
    do {
      let draft =
        (source || reference != nil || unedited)
        ? [] : ((b || focusComparison) ? try self.draft() : (try? self.draft()) ?? [])
      let audioMode: Monitor = source ? .voice : mode
      var snapshot = work
      if unedited {
        snapshot.applied = []
        snapshot.trim = 0
      }
      if source {
        snapshot.applied = []
        snapshot.start = range.lowerBound
        snapshot.end = range.upperBound
      }
      let saved = snapshot
      let baseline =
        !source && focusComparison && !draft.isEmpty
        ? try Recipe.consonant(
          .focus, at: anchor, rate: rate, backing: s.backing != nil, backingDB: amount) : []
      let token = UUID()
      stop()
      generation = token
      requestedB = b
      currentB = b
      let repeats = repeatOn
      analysis = Task { [self] in
        do {
          let v = try await Task.detached(priority: .userInitiated) {
            if let reference {
              return try Preview.original(s, master: reference, range: range)
            }
            return try Preview.make(
              s, range: range, work: saved, candidate: source ? [] : draft, mode: audioMode,
              comparison: baseline)
          }.value
          guard token == generation else { return }
          try player.play(v, b: b, repeats: repeats)
          originalComparison = reference != nil
          soloName = source ? "이식할 구절" : (unedited ? "보정 전" : nil)
          levelDelta = source || reference != nil ? nil : v.delta
          playhead = range.lowerBound
          self.ticking = Task { [weak model = self] in
            while !Task.isCancelled {
              try? await Task.sleep(for: .milliseconds(35))
              guard let self = model, !Task.isCancelled, let loop = self.player.loop else { break }
              let state = loop.status
              if state.3 || !self.player.running {
                if !state.3 { self.notice = "출력 장치가 변경됐습니다. 장치를 확인하고 다시 재생하세요." }
                self.stop()
                break
              }
              self.currentB = state.1
              self.playhead = range.lowerBound + state.0
            }
          }
        } catch {
          if token == generation {
            failure = error.localizedDescription
            stop()
          }
        }
      }
    } catch { failure = error.localizedDescription }
  }
  func compare(_ b: Bool) {
    if originalComparison {
      compareReference(b)
      return
    }
    if b {
      do { _ = try draft() } catch {
        failure = error.localizedDescription
        return
      }
    }
    if let loop = player.loop, repeatOn, soloName == nil {
      requestedB = b
      loop.request(b)
    } else {
      startPlayback(b: b)
    }
  }

  func perform<T: Sendable>(
    _ message: String, job: @escaping @Sendable () async throws -> T, done: @escaping (T) -> Void
  ) {
    guard busy.isEmpty else { return }
    stop()
    busy = message
    operation = Task {
      let task = Task.detached(priority: .userInitiated, operation: job)
      defer {
        operation = nil
        busy = ""
      }
      do {
        let result = try await withTaskCancellationHandler(
          operation: { try await task.value }, onCancel: { task.cancel() })
        try Task.checkCancellation()
        done(result)
      } catch is CancellationError { notice = "작업을 취소했습니다." } catch {
        failure = error.localizedDescription
      }
    }
  }
  func discardOK() -> Bool {
    guard dirty else { return true }
    let d = NSAlert()
    d.messageText = "저장하지 않은 변경 사항이 있습니다."
    d.informativeText = "계속하면 현재 창의 변경 사항을 잃게 됩니다."
    d.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
    d.addButton(withTitle: "저장하지 않고 계속").hasDestructiveAction = true
    return d.runModal() == .alertSecondButtonReturn
  }
  func openProject(_ url: URL? = nil) {
    guard busy.isEmpty, discardOK() else { return }
    let path: URL
    if let url {
      path = url
    } else {
      let p = NSOpenPanel()
      p.canChooseDirectories = true
      p.canChooseFiles = true
      p.prompt = "프로젝트 열기"
      guard p.runModal() == .OK, let selected = p.url else { return }
      path = selected
    }
    perform("프로젝트와 원본을 확인하고 있습니다") {
      try Project.open(path)
    } done: {
      self.load($0, saved: path)
    }
  }
  func importTracks(_ pair: Bool, review: Bool = false) {
    guard busy.isEmpty, discardOK() else { return }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = review ? [.wav, .mp3] : [.wav]
    panel.message = review ? "완성곡 MP3 또는 WAV를 선택하세요." : "보컬 WAV를 선택하세요."
    guard panel.runModal() == .OK, let v = panel.url else { return }
    var other: URL?
    if pair {
      let second = NSOpenPanel()
      second.allowedContentTypes = [.wav]
      second.message = "같은 시작점에서 내보낸 반주 WAV를 선택하세요."
      second.directoryURL = v.deletingLastPathComponent()
      guard second.runModal() == .OK, let b = second.url else { return }
      other = b
    }
    if let other {
      stop()
      pending = ImportSelection(voice: v, music: other)
      return
    }
    confirmImport(ImportSelection(voice: v, review: review))
  }
  func dropped(_ files: [URL]) -> Bool {
    guard busy.isEmpty, pending == nil, !files.isEmpty, files.allSatisfy({ $0.isFileURL }) else {
      return false
    }
    if files.count == 1, files[0].pathExtension.lowercased() == "lyricstudio" {
      openProject(files[0])
      return true
    }
    if files.count == 1, files[0].pathExtension.lowercased() == "mp3" {
      guard discardOK() else { return false }
      confirmImport(ImportSelection(voice: files[0], review: true))
      return true
    }
    guard let proposal = ImportSelection.suggest(files) else {
      failure = "완성곡 MP3 하나, WAV 한두 개 또는 프로젝트 하나를 놓아 주세요."
      return false
    }
    guard discardOK() else { return false }
    stop()
    pending = proposal
    return true
  }
  func confirmImport(_ input: ImportSelection) {
    pending = nil
    perform("음원을 불러오고 있습니다") {
      if input.review { return try Project.openMaster(input.voice) }
      return try Project.make(voice: input.voice, backing: input.music)
    } done: {
      self.load($0)
      self.notice = input.music != nil ? "가사 한 줄을 연결해 Astra로 분석할 수 있습니다." : ""
    }
  }
  func save() {
    guard let s = session else { return }
    let dialog = NSSavePanel()
    dialog.title = "프로젝트 사본 저장"
    dialog.nameFieldStringValue = work.title + ".lyricstudio"
    let p = Project(session: s, work: work)
    let estimate = ByteCountFormatter.string(fromByteCount: p.estimate, countStyle: .file)
    dialog.message = "음원과 가사, 적용한 보정을 저장합니다. 약 " + estimate + "가 필요합니다."
    guard dialog.runModal() == .OK, let file = dialog.url else { return }
    let target =
      file.pathExtension == "lyricstudio" ? file : file.appendingPathExtension("lyricstudio")
    perform("프로젝트를 저장하고 있습니다") {
      try p.save(to: target)
    } done: {
      self.clean = p.work
      if !self.dirty { self.retireBackup() }
      self.savedURL = target
      self.notice = "프로젝트 사본을 저장했습니다."
    }
  }
  func export(clip: Bool) {
    guard let s = session, canEdit else { return }
    let dialog = NSSavePanel()
    dialog.allowedContentTypes = [.wav]
    dialog.message = "적용된 보정만 담습니다. 미리듣기 B의 변경 사항은 먼저 적용하세요."
    dialog.nameFieldStringValue = work.title + (clip ? " 구간.wav" : " 편집본.wav")
    guard dialog.runModal() == .OK, let file = dialog.url else { return }
    let range = clip ? loopRange : 0..<frames
    let w = work
    perform("출력 음량을 확인하고 있습니다") { () throws -> (Level, Bool) in
      try DiskSpace.check(file, needed: Int64(range.count * s.channels * 3 + 45))
      let meter = try s.measure(range, edits: w.edits, gainDB: w.trim)
      if meter.peakDB > -1 { return (meter, false) }
      _ = try s.export(range, edits: w.edits, to: file, gainDB: w.trim)
      return (meter, true)
    } done: { meter, ok in
      if ok {
        self.notice = String(format: "새 WAV 저장 완료 · 예상 피크 %.1f dBTP", meter.peakDB)
        return
      }
      let d = NSAlert()
      d.messageText = "출력에 여유가 부족합니다."
      let amount = w.trim + meter.suggestedTrim
      d.informativeText = String(
        format: "전체 음량을 %.1f dB로 조정할까요? 곡 전체가 바뀝니다. 조정 후 다시 듣고 내보내세요.", amount)
      d.addButton(withTitle: "조정하고 다시 듣기")
      d.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
      if d.runModal() == .alertFirstButtonReturn {
        self.push()
        self.work.trim = max(-60, amount)
        self.invalidate()
        self.startPlayback(b: false)
      }
    }
  }
}
