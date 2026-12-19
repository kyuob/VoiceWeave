import LyricSplice
import SwiftUI

let panel = Color(red: 0.082, green: 0.11, blue: 0.145)
let base = Color(red: 0.052, green: 0.071, blue: 0.096)
let mint = Color(red: 0.42, green: 0.91, blue: 0.76)
let sky = Color(red: 0.47, green: 0.69, blue: 1)
let muted = Color(red: 0.64, green: 0.70, blue: 0.76)

struct ActionStyle: ButtonStyle {
  var primary = false
  var active = false
  @Environment(\.isEnabled) var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 13, weight: .semibold))
      .padding(.horizontal, 13).frame(height: 34)
      .foregroundStyle(primary ? base : active ? mint : Color.white)
      .background(
        primary ? mint : active ? mint.opacity(0.14) : Color.white.opacity(0.075),
        in: RoundedRectangle(cornerRadius: 8)
      )
      .opacity(!enabled ? 0.32 : configuration.isPressed ? 0.65 : 1)
  }
}

struct EditorView: View {
  @Bindable var vm: Studio
  @State private var lyrics = false
  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      if vm.session != nil {
        HStack(spacing: 0) {
          sidebar.frame(width: 226)
          Divider()
          center.frame(maxWidth: .infinity, maxHeight: .infinity).padding(20).background(base)
          Divider()
          VStack(spacing: 8) {
            Picker("검사 도구", selection: $vm.tab) {
              ForEach(StudioTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 14).padding(.top, 16)
            ScrollView {
              VStack(alignment: .leading, spacing: 12) {
                switch vm.tab {
                case .edit: inspector
                case .measure: MeasurePanel(vm: vm)
                case .lyrics: WordsPanel(vm: vm)
                }
                if !vm.notice.isEmpty { Text(vm.notice).foregroundStyle(mint).lineSpacing(3) }
              }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }.id(vm.tab)
          }.frame(width: 274)
        }
        Divider()
        transport
      } else {
        welcome
      }
    }
    .frame(minWidth: 1120, minHeight: 720)
    .background(panel)
    .foregroundStyle(.white)
    .preferredColorScheme(.dark)
    .tint(mint)
    .onChange(of: vm.notice) { _, text in Studio.speakStatus(text) }
    .onChange(of: vm.recoveryMessage) { _, text in
      if text.contains("실패") { Studio.speakStatus(text) }
    }
    .onChange(of: vm.requestedB) { _, b in
      if vm.currentB != b { Studio.speakStatus(b ? "다음 반복에서 B" : "다음 반복에서 A") }
    }
    .disabled(!vm.busy.isEmpty)
    .dropDestination(for: URL.self) { files, _ in vm.dropped(files) }
    .sheet(item: $vm.setup) { page in
      VoiceSetup(page: page, recovery: vm.recovery?.root)
    }
    .sheet(item: $vm.pending) { request in
      ImportCheck(input: request, confirm: vm.confirmImport)
    }
    .overlay {
      if !vm.busy.isEmpty {
        ZStack {
          Color.black.opacity(0.54)
          VStack(spacing: 14) {
            ProgressView()
            Text(vm.busy)
            if vm.operation != nil {
              Button("취소") { vm.operation?.cancel() }.keyboardShortcut(.cancelAction)
            }
          }.padding(30).background(panel, in: RoundedRectangle(cornerRadius: 14))
        }
      }
    }
    .alert(
      "작업을 확인해 주세요",
      isPresented: Binding(get: { vm.failure != nil }, set: { if !$0 { vm.failure = nil } })
    ) {
      Button("확인") { vm.failure = nil }
    } message: {
      Text(vm.failure ?? "")
    }
    .sheet(isPresented: $lyrics) {
      VStack(alignment: .leading, spacing: 16) {
        Text("가사 추가").font(.title2.bold())
        Text("노랫말을 붙여 넣으면 한 줄씩 나누어 추가합니다.").foregroundStyle(.secondary)
        TextEditor(text: $vm.lyricInput).font(.body).frame(width: 425, height: 230)
        HStack {
          Button("텍스트 파일 추가") { vm.textFile() }
          Spacer()
          Button("취소") { lyrics = false }
          Button("추가") {
            vm.addLyrics()
            lyrics = false
          }.keyboardShortcut(.defaultAction)
            .disabled(vm.lyricInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }.padding(24)
    }
  }
  var header: some View {
    HStack(spacing: 14) {
      Image(systemName: "waveform").font(.system(size: 22, weight: .bold)).foregroundStyle(mint)
      Text(AppIdentity.name).font(.system(size: 16, weight: .bold))
      Button { vm.setup = .start } label: {
        Label("설정 및 도움말", systemImage: "gearshape").labelStyle(.iconOnly)
      }.buttonStyle(ActionStyle()).help("설정 및 도움말 (⌘,)")
      if vm.session != nil {
        Divider().frame(height: 20)
        Text(vm.work.title).fontWeight(.medium).lineLimit(1)
        if vm.dirty { Circle().fill(mint).frame(width: 6, height: 6).help("저장하지 않은 변경") }
        Spacer()
        RecoveryMenu(vm: vm)
        Menu("가져오기") {
          Button("보컬과 반주") { vm.importTracks(true) }
          Button("보컬 한 파일") { vm.importTracks(false) }
          Button("완성곡 열기") { vm.importTracks(false, review: true) }
          Button("프로젝트 열기") { vm.openProject() }
        }.frame(width: 106)
        Button {
          vm.undo()
        } label: {
          Image(systemName: "arrow.uturn.backward")
        }.disabled(vm.history.isEmpty).help("실행 취소").accessibilityLabel("실행 취소")
        Button("사본 저장") { vm.save() }.buttonStyle(ActionStyle())
        if vm.canEdit {
          Menu {
            Button("곡 전체 내보내기") { vm.export(clip: false) }
            Button("반복 구간 내보내기") { vm.export(clip: true) }
          } label: {
            Label("WAV 내보내기", systemImage: "square.and.arrow.up")
          }
          .menuStyle(.borderlessButton).frame(width: 128).foregroundStyle(mint)
        }
      } else {
        Spacer()
        RecoveryMenu(vm: vm)
        Button("프로젝트 열기") { vm.openProject() }.buttonStyle(ActionStyle())
      }
    }.padding(.horizontal, 22).frame(height: 64)
  }
  var welcome: some View {
    VStack(spacing: 18) {
      Spacer()
      HStack(alignment: .center, spacing: 4) {
        ForEach(0..<61, id: \.self) { i in
          let center = Double(i) - 30
          let h = 8 + abs(sin(Double(i) * 0.35)) * exp(-center * center / 370) * 102
          Capsule().fill(i > 27 && i < 37 ? mint : sky.opacity(0.55)).frame(width: 3, height: h)
        }
      }.frame(height: 116)
      Text("어떤 소절을 분석할까요?").font(.system(size: 32, weight: .bold))
      Text("완성곡은 분석용으로 열립니다. 발음을 직접 보정하려면 보컬 WAV를 준비하세요.")
        .font(.title3).foregroundStyle(muted)
      HStack(spacing: 12) {
        Button {
          vm.importTracks(true)
        } label: {
          Label("보컬과 반주 열기", systemImage: "waveform.badge.plus")
        }.buttonStyle(ActionStyle(primary: true))
        Button("보컬만 열기") { vm.importTracks(false) }.buttonStyle(ActionStyle())
        Button("완성곡 열기") { vm.importTracks(false, review: true) }.buttonStyle(ActionStyle())
      }
      Text("완성곡 MP3 또는 WAV · 보컬과 반주는 WAV · 44.1 또는 48 kHz · 최대 10분")
        .font(.callout).foregroundStyle(muted)
      HStack(spacing: 18) {
        Button("여러 곡 준비") { vm.prepareCollection() }
        Button("처음 사용하시나요?") { vm.setup = .start }
      }
      HStack(spacing: 16) {
        method(.local, "desktopcomputer", "기기에서만 대조", "API 키 없이 한국어 받아쓰기로 비교합니다.\nmacOS 26 이상과 한국어 음성 데이터가 필요해요.", "지원 환경 확인")
        method(.astra, "waveform", "Astra 6.3 분석 · 선택 사항", "설치한 Codex의 ChatGPT 로그인으로 분석합니다.\n개인 API 키도 선택할 수 있고 동의한 구간만 전송합니다.", "Codex 및 API 설정")
      }
      Spacer()
      Label("음원을 열거나 설정을 확인할 때는 오디오를 보내지 않습니다.", systemImage: "lock").foregroundStyle(muted).padding(
        .bottom, 30)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(
        LinearGradient(
          colors: [base, panel, base], startPoint: .topLeading, endPoint: .bottomTrailing))
  }
  private func method(_ page: SetupPage, _ symbol: String, _ title: String, _ detail: String,
                      _ action: String) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(title, systemImage: symbol).font(.headline).foregroundStyle(mint)
      Text(detail).lineSpacing(3).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
      Button(action) { vm.setup = page }.buttonStyle(ActionStyle())
    }.padding(18).frame(width: 376, alignment: .leading)
      .background(Color.white.opacity(0.045), in: .rect(cornerRadius: 14))
  }

  var sidebar: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("가사").font(.headline)
        Spacer()
        Button {
          lyrics = true
        } label: {
          Image(systemName: "plus")
        }.help("가사 추가").accessibilityLabel("가사 추가")
      }
      if vm.work.lines.isEmpty {
        Text("가사를 붙여 넣고 현재 구간에 연결하세요.").foregroundStyle(muted).lineSpacing(4)
        Button("가사 붙여넣기") { lyrics = true }.buttonStyle(ActionStyle())
      }
      ScrollView {
        LazyVStack(spacing: 5) {
          ForEach(vm.work.lines) { row in
            let on = vm.selected == row.id
            Button {
              vm.selectLine(row)
            } label: {
              VStack(alignment: .leading, spacing: 6) {
                Text(row.start.map { clockText($0, vm.rate) } ?? "미연결")
                  .font(.caption.monospacedDigit()).foregroundStyle(on ? mint : muted)
                Text(row.text.isEmpty ? "가사를 입력하세요" : row.text).multilineTextAlignment(.leading)
                  .lineLimit(4)
                if let result = row.cause {
                  let value = result.diagnosis(row.text)
                  Text(value.title).font(.caption).foregroundStyle(
                    value.cause == .uncertain ? Color.orange : mint)
                } else if row.different {
                  Label("대조 필요", systemImage: "ear").font(.caption).foregroundStyle(.orange)
                }
              }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(
                  on ? mint.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            }.buttonStyle(.plain)
          }
        }
      }
      Button {
        vm.mark()
      } label: {
        Label(vm.selected == nil ? "구간 표시" : "현재 구간에 연결", systemImage: "link")
      }.buttonStyle(ActionStyle())
      if let id = vm.selected, let i = vm.work.lines.firstIndex(where: { $0.id == id }) {
        TextField("가사", text: $vm.work.lines[i].text)
        TextField("메모", text: $vm.work.lines[i].note, axis: .vertical).lineLimit(2...4)
        HStack {
          Button("재녹음 요청문 복사") { vm.prompt() }
          Spacer()
          Button {
            vm.push()
            vm.work.lines.remove(at: i)
            vm.selected = nil
          } label: {
            Image(systemName: "trash")
          }.help("가사 행 삭제")
        }
      }
    }.padding(16)
  }
  var center: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack {
        Text(vm.work.reviewOnly ? "완성곡 분석" : "파형 편집").font(.title2.bold())
        Spacer()
        if !vm.recoveryMessage.isEmpty {
          Text(vm.recoveryMessage).font(.caption).foregroundStyle(
            vm.recoveryMessage.contains("실패") ? Color.orange : muted
          ).lineLimit(2)
        }
        Text(String(format: "%.1f kHz", Double(vm.rate) / 1000)).foregroundStyle(muted)
        Button("선택 확대") { vm.fitSelection() }
        Button("전체") { vm.show(0..<vm.frames) }
      }
      if let row = vm.work.lines.first(where: { $0.id == vm.selected }) {
        Text(row.text).font(.system(size: 19, weight: .semibold)).lineLimit(1).foregroundStyle(mint)
      }
      WaveView(vm: vm).frame(minHeight: 210, maxHeight: .infinity)
      Text(
        vm.method.consonant
          ? "파형을 클릭해 자음 첫소리를 맞추세요. 앞 60ms부터 보정합니다." : "드래그로 구간을 선택하세요. 한 번 클릭하면 선택 영역을 옮깁니다."
      )
      .foregroundStyle(muted).font(.callout)
      HStack {
        if vm.method.consonant {
          field("첫소리", vm.anchor) { vm.target($0) }
        } else {
          field("시작", vm.work.start) { vm.choose($0, vm.work.end) }
          field("끝", vm.work.end) { vm.choose(vm.work.start, $0) }
        }
        Spacer()
        Text(
          String(format: "%.0f ms", Double(vm.work.end - vm.work.start) / Double(vm.rate) * 1000)
        )
        .monospacedDigit().foregroundStyle(muted)
      }
      Divider()
      HStack {
        Text("적용한 보정").font(.headline)
        Text("\(vm.work.applied.count)").foregroundStyle(mint)
        Spacer()
        if vm.work.trim != 0 {
          Button(String(format: "전체 %.1f dB  ×", vm.work.trim)) {
            vm.push()
            vm.invalidate()
            vm.work.trim = 0
          }
        }
      }
      ScrollView {
        VStack(spacing: 6) {
          if vm.work.applied.isEmpty {
            Text(vm.work.reviewOnly ? "보컬과 반주를 불러오면 음량을 따로 조절할 수 있습니다." : "보정을 적용하면 여기에 표시됩니다.")
              .foregroundStyle(muted)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          ForEach(Array(vm.work.applied.enumerated()), id: \.element.id) { i, g in
            HStack {
              Button {
                vm.toggle(i)
              } label: {
                Image(
                  systemName: g.effects.first?.enabled == true ? "checkmark.circle.fill" : "circle"
                ).foregroundStyle(mint)
              }
              .accessibilityLabel(g.label + (g.effects.first?.enabled == true ? " 끄기" : " 켜기"))
              Button(g.label) {
                if let e = g.effects.last {
                  vm.choose(e.start, e.end)
                  vm.fitSelection()
                }
              }.buttonStyle(.plain)
              Spacer()
              Button {
                vm.push()
                vm.invalidate()
                vm.work.applied.remove(at: i)
              } label: {
                Image(systemName: "trash")
              }
              .accessibilityLabel(g.label + " 삭제")
            }
          }
        }
      }.frame(height: 74)
    }
  }
  func field(_ name: String, _ frame: Int, _ set: @escaping (Int) -> Void) -> some View {
    HStack(spacing: 6) {
      Text(name).foregroundStyle(muted)
      TextField(
        name,
        value: Binding(
          get: { Double(frame) / Double(vm.rate) },
          set: { x in
            if x.isFinite && x >= 0 && x < 601 { set(Int((x * Double(vm.rate)).rounded())) }
          }), format: .number.precision(.fractionLength(3))
      )
      .multilineTextAlignment(.trailing).monospacedDigit().frame(width: 85)
      Stepper(
        name, onIncrement: { set(frame + max(1, vm.rate / 1000)) },
        onDecrement: { set(frame - max(1, vm.rate / 1000)) }
      ).labelsHidden()
    }
  }
  var inspector: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("프로젝트").font(.headline)
      TextField("곡 이름", text: $vm.work.title)
      if vm.canEdit {
        Divider()
        Text("구간 보정").font(.headline)
        Picker("방식", selection: Binding(get: { vm.method }, set: vm.setMethod)) {
          ForEach(
            LyricSplice.Method.allCases.filter { $0.onVoice || vm.session?.backing != nil },
            id: \.self
          ) { Text($0.display).tag($0) }
        }.labelsHidden()
        if !vm.method.consonant || vm.session?.backing != nil {
          HStack {
            Text(vm.method == .vocal ? "보컬 음량" : "반주 음량")
            Spacer()
            Text(String(format: "%+.1f dB", vm.amount)).foregroundStyle(mint).monospacedDigit()
          }
          Slider(
            value: Binding(
              get: { vm.amount },
              set: {
                vm.invalidate()
                vm.amount = $0
              }), in: -6...3, step: 0.5)
        }
        if vm.method == .borrow {
          Text("같은 노랫말이 나오는 다른 위치를 고르세요. 시간은 가져올 소리의 시작점입니다.").foregroundStyle(muted).lineSpacing(4)
          Button("비슷한 구절 찾기") { vm.findSource() }.buttonStyle(ActionStyle())
          if !vm.matches.isEmpty {
            ForEach(vm.matches, id: \.source) { hit in
              Button {
                vm.invalidate()
                vm.work.donor = hit.source
                vm.startPlayback(b: false, source: true)
              } label: {
                HStack {
                  Image(systemName: "play.fill")
                  Text(clockText(hit.source, vm.rate)).monospacedDigit()
                  Spacer()
                  if vm.work.donor == hit.source { Image(systemName: "checkmark") }
                }
              }.buttonStyle(ActionStyle(active: vm.work.donor == hit.source))
            }
          }
          field("원본", vm.work.donor ?? 0) { n in
            vm.invalidate()
            vm.work.donor = max(0, min(vm.frames - 1, n))
          }
          Button("원본 구절 듣기") { vm.startPlayback(b: false, source: true) }.disabled(
            vm.work.donor == nil)
        }
        if vm.method == .borrow || vm.method == .release {
          Toggle(
            "A에서 자음 강조와 비교",
            isOn: Binding(
              get: { vm.useFocus },
              set: { x in
                vm.invalidate()
                vm.useFocus = x
              })
          )
          .disabled(vm.method == .borrow && vm.work.donor == nil)
        }
        Text(hint).font(.callout).lineSpacing(4).foregroundStyle(muted)
        if vm.focusComparison {
          HStack {
            Button("A 적용") { vm.apply(focus: true) }.buttonStyle(ActionStyle())
            Button("B 적용") { vm.apply() }.buttonStyle(ActionStyle())
          }
        } else {
          Button {
            vm.apply()
          } label: {
            Label("이 구간에 적용", systemImage: "checkmark").frame(maxWidth: .infinity)
          }
          .buttonStyle(ActionStyle(primary: true)).disabled(
            vm.method == .borrow && vm.work.donor == nil)
        }
        if let db = vm.levelDelta, db.isFinite {
          Text(String(format: "선택 구간 변화  %+.2f dB RMS", db)).font(.callout).foregroundStyle(muted)
        }
      }
      Divider()
      Text("반복 구간").font(.headline)
      Text(
        clockText(vm.loopRange.lowerBound, vm.rate) + "  –  "
          + clockText(vm.loopRange.upperBound, vm.rate)
      )
      .foregroundStyle(muted).monospacedDigit()
      if vm.loopRange.upperBound < vm.work.end {
        Text("미리듣기는 앞부분 30초까지입니다.").foregroundStyle(.orange)
      }
      if vm.work.reviewOnly { Text("완성곡은 발음 분석과 메모가 가능합니다.").foregroundStyle(muted) }
    }
  }
  var hint: String {
    switch vm.method {
    case .focus: "자음 앞의 숨을 줄이고 첫소리를 짧게 살립니다."
    case .borrow: "후보는 음량과 음색의 흐름으로 찾습니다. 발음 일치는 보장되지 않습니다."
    case .release: "기존 목소리에 짧은 파열음을 합성합니다. 첫소리가 거칠어질 수 있습니다."
    case .band: "반주에서 1~5 kHz 대역만 조절합니다."
    default: "양 끝을 부드럽게 연결합니다. 적용하기 전 B를 눌러 비교하세요."
    }
  }
  var transport: some View {
    HStack(spacing: 12) {
      Button {
        if vm.playhead == nil { vm.startPlayback(b: vm.requestedB) } else { vm.stop() }
      } label: {
        Image(systemName: vm.playhead == nil ? "play.fill" : "stop.fill").font(.headline).frame(
          width: 20)
      }.buttonStyle(ActionStyle(primary: true)).help("재생 또는 정지")
        .accessibilityLabel(vm.playhead == nil ? "재생" : "정지")
      Button {
        vm.stop()
        vm.repeatOn.toggle()
      } label: {
        Image(systemName: "repeat")
      }.buttonStyle(ActionStyle(active: vm.repeatOn)).help("반복")
        .accessibilityLabel(vm.repeatOn ? "반복 끄기" : "반복 켜기")
        .accessibilityValue(vm.repeatOn ? "켜짐" : "꺼짐")
      Text(clockText(vm.playhead ?? vm.work.start, vm.rate)).font(
        .system(size: 16, weight: .medium, design: .monospaced))
      if vm.session?.backing != nil && !vm.originalComparison {
        Picker(
          "듣기",
          selection: Binding(
            get: { vm.mode },
            set: { v in
              vm.invalidate()
              vm.mode = v
            })
        ) {
          Text("함께").tag(Monitor.mix)
          Text("보컬").tag(Monitor.voice)
          Text("반주").tag(Monitor.backing)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 182)
      }
      Spacer()
      Text(
        vm.soloName
          ?? (vm.currentB != vm.requestedB ? (vm.requestedB ? "다음 반복에서 B" : "다음 반복에서 A") : "")
      )
      .foregroundStyle(mint)
      if vm.canEdit {
        Button(vm.originalComparison ? "A   원곡" : (vm.focusComparison ? "A   자음 강조" : "A   적용본")) {
          vm.compare(false)
        }.buttonStyle(
          ActionStyle(active: !vm.currentB)
        ).accessibilityValue(!vm.currentB ? "선택됨" : "")
        Button(
          vm.originalComparison
            ? "B   합산본" : (vm.focusComparison && vm.method == .borrow ? "B   자음 이식" : "B   수정안")
        ) {
          vm.compare(true)
        }.buttonStyle(ActionStyle(active: vm.currentB)).accessibilityValue(vm.currentB ? "선택됨" : "")
      }
    }.padding(.horizontal, 20).frame(height: 72)
  }
}

struct WaveView: View {
  @Bindable var vm: Studio
  var body: some View {
    GeometryReader { g in
      let r = vm.display
      let w = max(1, g.size.width)
      let h = g.size.height
      let x: (Int) -> CGFloat = { CGFloat($0 - r.lowerBound) * w / CGFloat(max(1, r.count)) }
      let at: (CGFloat) -> Int = { r.lowerBound + Int((min(w, max(0, $0)) / w) * CGFloat(r.count)) }
      ZStack(alignment: .topLeading) {
        RoundedRectangle(cornerRadius: 12).fill(panel)
        Canvas { context, size in
          let count = vm.peaks.count
          let step = (size.height - 30) / CGFloat(max(1, count))
          for j in 0..<count {
            let samples = vm.peaks[j]
            let tint = j == 0 ? mint : sky
            let mid = 32 + step * (CGFloat(j) + 0.55)
            let maxValue = max(Float(0.006), samples.max() ?? 0.6)
            var bars = Path()
            for i in 0..<Int(w / 2) {
              let pos = CGFloat(i) * 2
              let idx = min(samples.count - 1, Int(pos / w * CGFloat(samples.count)))
              if idx < 0 { continue }
              let v = max(0.5, CGFloat(samples[idx] / maxValue) * step * 0.35)
              bars.move(to: CGPoint(x: pos, y: mid - v))
              bars.addLine(to: CGPoint(x: pos, y: mid + v))
            }
            context.stroke(bars, with: .color(tint.opacity(0.82)), lineWidth: 1.25)
            let title = j == 0 ? (vm.work.reviewOnly ? "완성곡" : "보컬") : "반주"
            context.draw(
              Text(title).font(.caption.bold()).foregroundColor(tint),
              at: CGPoint(x: 10, y: 41 + CGFloat(j) * step), anchor: .leading)
          }
          for i in 0...4 {
            let point = CGFloat(i) * w / 4
            let t = clockText(r.lowerBound + r.count * i / 4, vm.rate)
            context.draw(
              Text(t).font(.system(size: 10, design: .monospaced)).foregroundColor(muted),
              at: CGPoint(x: max(36, min(w - 36, point)), y: 15))
            context.fill(
              Path(CGRect(x: point, y: 27, width: 1, height: h - 27)),
              with: .color(.white.opacity(0.09)))
          }
          let left = x(vm.work.start)
          let right = x(vm.work.end)
          let fill = CGRect(x: left, y: 28, width: max(2, right - left), height: h - 28)
          context.fill(Path(fill), with: .color(mint.opacity(0.14)))
          context.stroke(Path(fill), with: .color(mint), lineWidth: 1.3)
          if vm.method.consonant {
            context.fill(
              Path(CGRect(x: x(vm.anchor), y: 27, width: 2, height: h - 27)), with: .color(.orange))
          }
          if let head = vm.playhead {
            context.fill(
              Path(CGRect(x: x(head), y: 24, width: 2, height: h - 24)), with: .color(.white))
          }
        }.clipShape(RoundedRectangle(cornerRadius: 12))
        if vm.peaks.isEmpty { ProgressView().position(x: w / 2, y: h / 2) }
      }.contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("선택한 파형")
        .accessibilityValue(vm.time + " ~ " + clockText(vm.work.end, vm.rate))
        .accessibilityHint("시작과 끝 또는 첫소리 입력란에서 초 단위로 조절할 수 있습니다.")
        .gesture(
          DragGesture(minimumDistance: 0).onEnded { d in
            let a = at(d.startLocation.x)
            let b = at(d.location.x)
            if vm.method.consonant {
              vm.target(b)
            } else if abs(d.translation.width) < 3 {
              let len = vm.work.end - vm.work.start
              let start = max(0, min(vm.frames - len, b - len / 2))
              vm.choose(start, start + len)
            } else {
              vm.choose(min(a, b), max(a, b))
            }
          })
    }
  }
}
