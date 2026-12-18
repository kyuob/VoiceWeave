import AppKit
import LyricSplice
import SwiftUI

struct AdviceRequest: Equatable, Sendable {
  let project: UUID
  let row: Line
  let marked: Range<Int>?
  let edits: [Edit]
  func compute(in session: Session) throws -> AuditionAdvice? {
    guard let lo = row.start, let hi = row.end, hi > lo else { throw AudioError.selection }
    guard let text = row.mixReading ?? (session.backing == nil ? row.soloReading : nil) else {
      return nil
    }
    return try session.suggest(
      expected: row.text, mix: text, voiceReading: row.soloReading, line: lo..<hi, marked: marked,
      existing: edits)
  }
}
extension Studio {
  func cue(_ candidate: AuditionAdvice) {
    let region = candidate.range
    if let edit = candidate.edit, canEdit {
      setMethod(edit.method)
      amount = edit.db
      choose(region.lowerBound, region.upperBound)
      mode = .mix
      fitSelection()
      tab = .edit
      notice = "반주 −2 dB 후보입니다. A와 B를 듣고 적용 여부를 정하세요."
      startPlayback(b: true)
    } else {
      if method.consonant { setMethod(.vocal) }
      choose(region.lowerBound, region.upperBound)
      fitSelection()
      mode = session?.backing == nil ? .mix : .voice
      startPlayback(b: false)
    }
  }
}

struct AdvicePanel: View {
  @Bindable var vm: Studio
  let row: Line
  @State private var marked = false
  @State private var response: (AdviceRequest, AuditionAdvice?, String?)?
  func description(_ advice: AuditionAdvice) -> String {
    switch advice.action {
    case .keep: return "입력한 가사와 대조 문구가 일치합니다."
    case .listen:
      switch advice.reason {
      case .insufficient: return "대조할 문구가 짧거나 너무 깁니다. 한 줄씩 확인하세요."
      case .noStems: return "이 구간을 먼저 들어 보세요. 반주를 조절하려면 보컬과 반주가 필요합니다."
      case .complex: return "여러 음절이 다르거나 반복됩니다. 가창과 표기를 확인하세요."
      case .overlap: return "적용한 보정과 겹칩니다. 기존 보정을 먼저 확인하세요."
      case .quiet: return "한 트랙의 소리가 너무 작습니다. 선택 범위를 확인하세요."
      case .vocalClear: return "보컬 레벨이 반주 이상입니다. 발음과 타이밍을 확인하세요."
      case nil: return "소리의 차이는 Astra로 분석할 수 있습니다."
      }
    case .verifyVocal: return "보컬만 따로 받아써서 가려진 소리인지 확인하세요."
    case .reviewTake: return "보컬에도 차이가 있습니다. 원인 분석을 진행할 수 있습니다."
    case .preview: return "보컬은 가사와 일치하고 반주가 더 큽니다. 가림 여부는 Astra 분석에서 대조합니다."
    }
  }
  var body: some View {
    if let session = vm.session, let lo = row.start, let hi = row.end, hi - lo <= vm.rate * 15,
      !LyricCheck.tokens(row.text).isEmpty
    {
      let mayMark = vm.work.start >= lo && vm.work.end <= hi && vm.work.end - vm.work.start >= 8
      let manual = marked && mayMark
      let key = AdviceRequest(
        project: vm.recoveryID, row: row, marked: manual ? vm.work.start..<vm.work.end : nil,
        edits: vm.work.edits)
      VStack(alignment: .leading, spacing: 8) {
        Text("기기 내 대조 결과").font(.headline)
        if let (request, result, message) = response, request == key {
          if let result {
            Text(description(result)).foregroundStyle(muted).fixedSize(
              horizontal: false, vertical: true)
            if result.action != .keep {
              if mayMark { Toggle("현재 선택 범위 사용", isOn: $marked) }
              Text(
                (manual ? "직접 선택  " : "추정 위치  ") + clockText(result.range.lowerBound, vm.rate)
                  + " – " + clockText(result.range.upperBound, vm.rate)
              ).font(.caption.monospacedDigit())
              if let difference = result.levelDifference {
                Text(String(format: "보컬 − 반주   %+.1f dB RMS", difference)).font(.caption)
              }
              Button(
                result.edit != nil
                  ? "반주 −2 dB 미리듣기" : (session.backing == nil ? "해당 구간 듣기" : "보컬 구간 듣기")
              ) {
                vm.cue(result)
              }.buttonStyle(ActionStyle(primary: true))
            }
          } else {
            Text(message ?? "합산본을 먼저 대조해 주세요.").foregroundStyle(.orange)
          }
        } else {
          Text("소리 확인 중…").foregroundStyle(muted)
        }
      }.task(id: key) {
        do {
          let candidate = try await Task.detached(priority: .userInitiated) {
            try key.compute(in: session)
          }.value
          if !Task.isCancelled { response = (key, candidate, nil) }
        } catch {
          if !Task.isCancelled {
            response = (key, nil, "구간을 확인할 수 없습니다. " + error.localizedDescription)
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(
        mint.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
    }
  }
}

enum CollectionBuilder {
  static func prepare(_ files: [URL], to target: URL) throws {
    let fm = FileManager.default
    guard (1...24).contains(files.count), Set(files).count == files.count,
      !fm.fileExists(atPath: target.path)
    else { throw AudioError.selection }
    let temp = target.deletingLastPathComponent().appendingPathComponent(
      ".collection-" + UUID().uuidString)
    try fm.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { if fm.fileExists(atPath: temp.path) { try? fm.removeItem(at: temp) } }
    for (i, url) in files.enumerated() {
      try Task.checkCancellation()
      var p = try Project.openMaster(url)
      let count = min(3, 24 / files.count + (i < 24 % files.count ? 1 : 0))
      let step = p.session.frames / count
      guard step >= p.session.rate else { throw AudioError.length }
      let width = min(p.session.rate * 5, step)
      for j in 0..<count {
        let a = step * j + (step - width) / 2
        p.work.lines.append(Line(text: "", start: a, end: a + width, note: "후보 구간 · 듣고 범위를 조정하세요."))
      }
      p.work.start = (step - width) / 2
      p.work.end = p.work.start + width
      let short = String(p.work.title.prefix(48)).replacingOccurrences(of: "/", with: "-")
      let destination = temp.appendingPathComponent(
        String(format: "%02d ", i + 1) + short + ".lyricstudio")
      try p.save(to: destination)
    }
    try Task.checkCancellation()
    try fm.moveItem(at: temp, to: target)
  }
}
extension Studio {
  func prepareCollection() {
    let picker = NSOpenPanel()
    picker.allowsMultipleSelection = true
    picker.allowedContentTypes = [.mp3, .wav]
    picker.message = "최대 24곡을 선택하세요. 곡당 최대 세 곳을 시간 기준으로 나눕니다."
    guard picker.runModal() == .OK else { return }
    let files = picker.urls
    let save = NSSavePanel()
    save.nameFieldStringValue = "kyuob 분석 준비"
    save.message = "새 폴더에 재생용 WAV가 포함된 개인 프로젝트를 만듭니다. 음성 인식은 실행하지 않습니다."
    guard save.runModal() == .OK, let target = save.url else { return }
    perform("곡별 프로젝트를 준비하고 있습니다") {
      try CollectionBuilder.prepare(files, to: target)
    } done: { _ in
      let d = NSAlert()
      d.messageText = "\(files.count)곡 준비 완료"
      d.informativeText = "프로젝트 열기에서 새 폴더를 선택해 각 곡의 구간과 가사를 확인하세요."
      d.runModal()
    }
  }
}
