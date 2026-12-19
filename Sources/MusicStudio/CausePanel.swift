import AppKit
import LyricSplice
import SwiftUI

extension LyricDiagnosis {
  var title: String {
    switch cause {
    case .masking: return "반주 가림 가능성"
    case .recognition: return "음성 인식 오류 가능성"
    case .pronunciation: return "발음 차이 가능성"
    case .match: return "가사와 일치"
    case .uncertain: return "판단 보류"
    case .accepted: return "의도한 표현"
    }
  }
  var explanation: String {
    switch reason {
    case .machineMatch: return "Astra가 음원에서 인식한 문구가 가사와 일치합니다."
    case .machineDifference: return "Astra와 기기 내 인식기가 보컬의 같은 음절에서 한 가지 차이를 감지했습니다."
    case .machineRecognition: return "Astra가 분명하게 인식한 문구는 가사와 같고 기기 내 받아쓰기는 달랐습니다."
    case .machineMasking: return "합산본에서 같은 음절이 반복해 가려졌습니다. 보컬과 반주를 낮춘 구간에서는 가사와 맞았습니다."
    case .acousticUnclear: return "뚜렷한 보컬을 분리해 판단할 근거가 부족합니다. 더 짧은 구간으로 분석해 보세요."
    case .agrees: return "기기 내 인식 문구가 가사와 일치합니다."
    case .intended: return "발음이나 가사 변형을 의도한 것으로 표시했습니다."
    case .checkSource: return "버전이나 분리 과정의 차이를 확인하세요. 분리 전 원곡과 비교해 보세요."
    case .missing: return "비교할 말이 부족합니다. 가사와 구간을 다시 맞춰 주세요."
    case .complex: return "한 음절로 좁히기 어렵습니다. 짧은 한 줄과 같은 구간을 연결하세요."
    case .possibleVariant: return "‘의’는 쓰임에 따라 다르게 들립니다. 조사인지, 허용한 표현인지 확인하세요."
    case .conflict: return "확인 결과가 엇갈립니다. 더 짧은 가사 한 줄로 분석해 보세요."
    case .mixOnly: return "완성곡만으로 가림과 가창을 구분하기 어렵습니다. 보컬과 반주를 따로 열어 확인하세요."
    case .noRecheck: return "반복 확인이 충분하지 않습니다. 일치하는 추가 인식 결과가 필요합니다."
    case .unstable: return "같은 소리에서 한 방식만 가사와 맞습니다. 소리를 고치기 전에 단어를 확인하세요."
    case .heardClearly: return "이전 비교 기록과 받아쓰기가 다릅니다."
    case .isolatedClear: return "보컬만 들을 때는 분명하다고 기록했습니다. 반주를 낮춘 결과가 없어 가림은 보류합니다."
    case .backingProbe: return "합산본에서는 차이가 반복됐습니다. 보컬만 들을 때와 반주만 낮췄을 때는 가사와 맞았습니다."
    case .heardDifference: return "기존 기록에 차이가 있습니다. 새로 분석하세요."
    case .repeatedDifference: return "합산본과 보컬에서 같은 차이가 반복됩니다. Astra로 구간을 분석할 수 있습니다."
    }
  }
}

struct CausePanel: View {
  @Bindable var vm: Studio
  let line: Line
  private var valid: CauseRecord? { vm.validRecord(for: line) }
  private var record: CauseRecord { valid ?? CauseRecord(layout: vm.causeLayout) }
  @ViewBuilder func detail(_ source: String, _ reading: String?) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(source).font(.caption).foregroundStyle(muted)
      Text(reading?.isEmpty == false ? (reading ?? "") : "확인 불가").textSelection(.enabled).fixedSize(
        horizontal: false, vertical: true)
    }
  }
  var body: some View {
    let state = record
    let verdict = state.diagnosis(line.text)
    let name = state.layout == .pair ? "합산본" : (state.layout == .master ? "완성곡" : "보컬")
    VStack(alignment: .leading, spacing: 10) {
      Picker("Astra 6.3 연결 방식", selection: $vm.analysisConnection) {
        ForEach(AnalysisConnection.allCases, id: \.self) { connection in
          Text(connection.rawValue).tag(connection)
        }
      }.pickerStyle(.segmented).labelsHidden().disabled(!vm.busy.isEmpty)
      Button {
        vm.analyzeAudio(line)
      } label: {
        let action = state.astra == nil ? "분석" : "다시 분석"
        Label("\(vm.analysisConnection.label)로 \(action)", systemImage: "waveform")
      }.buttonStyle(ActionStyle(primary: true))
      if vm.analysisConnection == .codex {
        Text("Astra 6.3 · ChatGPT 로그인과 Codex 사용 한도를 이용합니다.").font(.caption).foregroundStyle(muted)
        Button("Codex 연결 설정") { vm.setup = .astra }.buttonStyle(.link)
      } else {
        Text("Astra 6.3 · 개인 API 키 필요 · 별도 과금").font(.caption).foregroundStyle(muted)
      }
      Button("기기에서만 대조") { vm.diagnose(line) }.buttonStyle(ActionStyle())
      if line.cause != nil && valid == nil {
        Text("음원 구성이 달라졌습니다. 다시 분석해 주세요.").foregroundStyle(.orange)
      }
      if valid != nil && state.ran {
        VStack(alignment: .leading, spacing: 7) {
          Text(state.astra == nil ? "기기 내 대조" : "Astra 6.3 · 오디오 분석").font(.caption)
            .foregroundStyle(muted)
          Label(
            verdict.title, systemImage: verdict.cause == .uncertain ? "questionmark.circle" : "ear"
          )
          .font(.headline).foregroundStyle(verdict.cause == .uncertain ? Color.orange : mint)
          if let main = state.passes.main, Korean.tokens(main) != Korean.tokens(line.text),
            let detail = LyricCheck.report(expected: line.text, heard: main).first
          {
            Text(detail).font(.subheadline.weight(.medium)).foregroundStyle(sky)
          }
          Text(verdict.explanation).fixedSize(horizontal: false, vertical: true).lineSpacing(2)
          if state.ran && state.partial {
            Text("일부 받아쓰기 결과가 없습니다.").font(.caption).foregroundStyle(.orange)
          }
          if verdict.reason == .backingProbe || verdict.reason == .machineMasking,
            let span = state.probe, vm.canEdit
          {
            if vm.work.edits.contains(where: { $0.enabled && span.overlaps($0.start..<$0.end) }) {
              Text("기존 보정과 겹칩니다. 먼저 적용 내역을 확인하세요.").foregroundStyle(.orange)
            } else {
              Button("반주 −2 dB 미리듣기") { vm.previewCheck(line) }
                .buttonStyle(ActionStyle(primary: true))
            }
          }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
          .background(mint.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
      }
      if Korean.tokens(line.text).count == 1 {
        Text("한 음절만 적혀 있습니다. 구간 전체의 가사를 입력하면 앞뒤 말을 함께 대조할 수 있습니다.").font(.caption).foregroundStyle(
          muted)
      }
      if state.ran {
        DisclosureGroup("분석 근거") {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(state.issues.keys.sorted(), id: \.self) { key in
              let label =
                [
                  "alternate": name + " 보조", "voice": "보컬", "voiceAlternate": "보컬 보조",
                  "control": "합산본 재확인", "quieter": "반주 조절",
                ][key] ?? "분석"
              Text(label + " · " + (state.issues[key]?.description ?? "")).font(.caption)
                .foregroundStyle(.orange)
            }
            detail(name + (state.astra?.main.label ?? ""), state.passes.main)
            detail(name + " · 기기 내 보조 인식", state.passes.alternate)
            if state.layout == .pair {
              detail("보컬" + (state.astra?.voice?.label ?? ""), state.passes.voice)
              detail("보컬 · 기기 내 보조 인식", state.passes.voiceAlternate)
              if let span = state.probe {
                detail("같은 합산본 다시 확인" + (state.astra?.control?.label ?? ""), state.passes.control)
                detail("반주 −2 dB" + (state.astra?.quieter?.label ?? ""), state.passes.quieter)
                Text(
                  "추정 구간 " + clockText(span.lowerBound, vm.rate) + " – "
                    + clockText(span.upperBound, vm.rate)
                ).font(.caption)
              }
            }
          }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      if line.cause != nil {
        Button("분석 기록 지우기") { vm.setCheck(nil, for: line) }
        Text("가사나 구간, 개별 받아쓰기를 바꾸면 분석 기록이 지워집니다.").font(.caption).foregroundStyle(muted)
      }
    }.disabled(!vm.busy.isEmpty)
  }
}
extension Studio {
  func validRecord(for line: Line) -> CauseRecord? {
    guard let c = line.cause, let a = line.start, let b = line.end, a >= 0, b <= frames, b > a,
      c.isValid(layout: causeLayout, range: a..<b, rate: rate)
    else { return nil }
    return c
  }
  func previewCheck(_ line: Line) {
    guard let s = session, selectedLine == line, let c = validRecord(for: line), let span = c.probe,
      [.backingProbe, .machineMasking].contains(c.diagnosis(line.text).reason), let a = line.start,
      let b = line.end,
      let text = c.passes.main
    else {
      notice = "선택한 줄과 분석 기록을 다시 확인하세요."
      return
    }
    do {
      let result = try s.suggest(
        expected: line.text, mix: text, voiceReading: c.passes.voice,
        line: a..<b, marked: span, existing: work.edits)
      guard result.edit != nil else {
        notice =
          result.reason == .overlap ? "기존 보정과 겹칩니다. 적용 내역을 먼저 확인하세요." : "미리듣기 조건이 바뀌었습니다. 다시 분석하세요."
        return
      }
      cue(result)
    } catch { failure = error.localizedDescription }
  }
}

extension AudioEvidence.Quality {
  var label: String {
    switch self {
    case .clear: " · 분명"
    case .masked: " · 반주에 가림"
    case .ambiguous: " · 불명확"
    case .noVoice: " · 보컬 미검출"
    }
  }
}
