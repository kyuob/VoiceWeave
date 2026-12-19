import AppKit
import Foundation
import LyricSplice

extension Studio {
  func analyzeAudio(_ line: Line) {
    guard let session, busy.isEmpty, selectedLine == line,
      let a = line.start, let b = line.end, a >= 0, b > a, b <= session.frames,
      (rate * 2 / 5...rate * 15).contains(b - a), (1...200).contains(Korean.tokens(line.text).count)
    else {
      notice = "분석할 가사 한 줄을 0.4~15초 구간에 연결하세요."
      return
    }
    let project = recoveryID
    let layout = causeLayout
    let connection = analysisConnection
    let useAPI = connection == .api
    if !useAPI && CodexAudio.executable() == nil {
      setup = .astra
      return
    }
    let paired = layout == .pair
    let number = paired ? 4 : 1
    let clips =
      paired ? "보정 전 합산본과 보컬, 필요하면 합산본 재검사와 반주 −2 dB 구간" : (layout == .master ? "완성곡" : "보컬")
    let bytes = (46 + 3 * session.channels * (b - a)) * number
    let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    let prompt = NSAlert()
    let usage = useAPI
      ? "개인 API 요금이 발생합니다. 입력한 키는 이번 분석에만 사용합니다."
      : "Codex의 ChatGPT 사용량이 차감될 수 있습니다. 연결에 실패하면 분석을 중단합니다."
    prompt.messageText = "\(connection.label)로 이 구간을 분석할까요?"
    prompt.informativeText = """
      \(clockText(a,rate)) – \(clockText(b,rate)) · \(clips)
      OpenAI의 Astra 6.3으로 선택한 구간을 최대 \(number)회 보냅니다. WAV 합계 약 \(size) 이내이며 인코딩하면 전송량이 늘어납니다. 제목·파일명·정답 가사는 보내지 않습니다.

      \(usage) 전송 후 취소해도 사용량에 반영될 수 있습니다. 전송한 음원에는 OpenAI의 데이터 처리 정책이 적용됩니다.

      분석이 끝나면 이 줄의 이전 원인 기록을 교체합니다.
      """
    let field = NSSecureTextField(frame: NSRect(x: 0, y: 38, width: 374, height: 26))
    field.placeholderString = "개인 OpenAI API 키 · 저장하지 않음"
    let consent = NSButton(
      checkboxWithTitle: useAPI ? "전송 권한을 확인했으며 API 요금에 동의합니다."
        : "전송 권한을 확인했으며 Codex 사용에 동의합니다.", target: nil, action: nil)
    consent.frame = NSRect(x: 0, y: 0, width: 390, height: 30)
    let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 390, height: useAPI ? 72 : 30))
    if useAPI { accessory.addSubview(field) }
    accessory.addSubview(consent)
    prompt.accessoryView = accessory
    prompt.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
    prompt.addButton(withTitle: "이 구간만 전송")
    if useAPI { prompt.window.initialFirstResponder = field }
    defer { field.stringValue = "" }
    guard prompt.runModal() == .alertSecondButtonReturn else { return }
    guard selectedLine == line, recoveryID == project, causeLayout == layout,
      analysisConnection == connection, busy.isEmpty
    else {
      notice = AstraFailure.mismatch.rawValue
      return
    }
    do {
      let approval = try AudioPermit(
        line: line, rate: rate, layout: layout,
        consent: consent.state == .on,
        token: useAPI ? field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
      perform("\(connection.label) · Astra 6.3이 선택 구간을 분석하고 있습니다") {
        try await Astra.scan(session, row: line, layout: layout, permit: approval)
      } done: { result in
        guard self.recoveryID == project, self.selectedLine == line, self.causeLayout == layout
        else {
          self.notice = "선택한 줄이나 구간이 바뀌어 응답을 저장하지 않았습니다."
          return
        }
        self.setCheck(result, for: line)
        self.notice = "\(connection.label) · Astra 6.3 · " + result.diagnosis(line.text).title
      }
    } catch { failure = error.localizedDescription }
  }
}
