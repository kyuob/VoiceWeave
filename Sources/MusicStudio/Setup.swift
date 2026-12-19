import Speech
import SwiftUI

enum SetupPage: String, Identifiable, CaseIterable {
  case start = "시작하기"
  case local = "기기 내 대조"
  case astra = "Astra 6.3"
  case storage = "저장 및 앱 정보"
  var id: Self { self }
}

enum SpeechReadiness: Equatable {
  case checking, os, unavailable, missing, primary, both

  static func resolve(available: Bool, recognition: [Locale], dictation: [Locale]) -> Self {
    guard available else { return .unavailable }
    guard let ko = recognition.first(where: { $0.language.languageCode?.identifier == "ko" })
    else { return .missing }
    return dictation.contains { $0.identifier == ko.identifier } ? .both : .primary
  }

  static func read() async -> Self {
    guard #available(macOS 26, *) else { return .os }
    guard SpeechTranscriber.isAvailable else { return .unavailable }
    let recognition = await SpeechTranscriber.installedLocales
    let dictation = await DictationTranscriber.installedLocales
    return resolve(available: true, recognition: recognition, dictation: dictation)
  }

  var status: String {
    switch self {
    case .checking: "이 Mac 확인 중…"
    case .os: "macOS 26 이상 필요"
    case .unavailable: "이 Mac에서 음성 인식을 사용할 수 없음"
    case .missing: "한국어 음성 데이터 필요"
    case .primary: "한국어 인식 가능 · 추가 받아쓰기 데이터 없음"
    case .both: "한국어 인식과 추가 받아쓰기 사용 가능"
    }
  }
}

struct VoiceSetup: View {
  @Environment(\.dismiss) private var dismiss
  @State private var page: SetupPage
  @State private var readiness = SpeechReadiness.checking
  @State private var refresh = 0
  @State private var downloading = false
  @State private var downloadNotice = ""
  let recovery: URL?

  init(page: SetupPage, recovery: URL?) {
    _page = State(initialValue: page)
    self.recovery = recovery
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        Image(systemName: "waveform").foregroundStyle(mint).font(.title)
        Text("말결 설정").font(.title2.bold())
        Spacer()
        Label("분석 전 직접 선택", systemImage: "lock").foregroundStyle(muted)
      }
      Picker("설정 항목", selection: $page) {
        ForEach(SetupPage.allCases) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented).labelsHidden()
      ScrollView {
        VStack(alignment: .leading, spacing: 17) {
          switch page {
          case .start: start
          case .astra: astra
          case .local: local
          case .storage: storage
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
          .padding(.trailing, 8).lineSpacing(4).textSelection(.enabled)
      }.id(page)
      Divider()
      HStack {
        Text("오디오나 API 키를 보내지 않고 설정을 확인합니다.").font(.callout).foregroundStyle(muted)
        Spacer()
        Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(primary: true))
      }
    }.padding(26).frame(width: 650, height: 540)
      .foregroundStyle(.white).background(panel).tint(mint).preferredColorScheme(.dark)
      .buttonStyle(ActionStyle())
      .task(id: refresh) {
        readiness = .checking
        let result = await SpeechReadiness.read()
        if !Task.isCancelled { readiness = result }
      }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
        refresh += 1
      }
  }

  @ViewBuilder private var start: some View {
    tip("1. 음원 열기", "완성곡 MP3나 WAV 한 개로는 발음만 분석할 수 있어요. 보정 후 WAV로 내보내려면 보컬 WAV를 여세요. 반주까지 준비하면 소리가 가려지는지 비교하기 좋습니다. 두 WAV는 시작점, 길이와 샘플레이트를 맞춰 주세요.")
    tip("2. 가사와 구간 연결", "파형에서 0.4~15초를 드래그하세요. ‘가사 붙여넣기’로 추가한 한 줄을 선택하고 ‘현재 구간에 연결’을 누르세요.")
    tip("3. ‘가사 대조’에서 분석 방법 선택", "기기 내 대조는 한국어 인식기를 사용합니다. Astra는 동의한 구절을 외부로 보내며 개인 API 요금이 발생합니다. 두 방식 모두 ACE-Step은 필요 없어요.")
    HStack {
      Button("기기 내 대조 준비") { page = .local }
      Button("Astra 준비 방법") { page = .astra }
    }
  }

  @ViewBuilder private var local: some View {
    Label(readiness.status, systemImage: "desktopcomputer")
      .font(.headline).foregroundStyle(mint)
    tip("한국어 음성 데이터 확인", "macOS 26 이상에서 한국어 음성 데이터가 필요합니다. 기본 인식만으로도 대조할 수 있습니다. 추가 받아쓰기는 시스템 설정에서 ‘받아쓰기’를 검색해 한국어 지원 여부를 확인하세요.")
    if #available(macOS 26, *), readiness == .missing {
      Button(downloading ? "다운로드 중…" : "Apple에서 한국어 음성 데이터 받기") {
        downloading = true
        downloadNotice = ""
        Task {
          defer { downloading = false }
          do {
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ko_KR"))
            else { readiness = .unavailable; return }
            let module = SpeechTranscriber(locale: locale, preset: .transcription)
            try await AssetInventory.assetInstallationRequest(supporting: [module])?.downloadAndInstall()
            readiness = await SpeechReadiness.read()
            if readiness == .missing { downloadNotice = "잠시 후 지원 환경을 다시 확인하세요." }
          } catch { downloadNotice = "인터넷 연결과 저장 공간을 확인하고 다시 시도하세요." }
        }
      }.disabled(downloading)
      if !downloadNotice.isEmpty { Text(downloadNotice).foregroundStyle(.orange) }
    }
    Button("지원 환경 다시 확인") { refresh += 1 }.disabled(readiness == .checking || downloading)
    tip("이 Mac에서만 대조하기", "‘가사 대조’에서 ‘기기에서만 대조’를 누르세요. 음원을 외부로 보내지 않으며 개인 API 키도 필요 없습니다. 인식 결과와 가사가 달라도 반주나 인식 오류 때문일 수 있어요.")
    Text("음성 인식을 사용할 수 없어도 직접 듣기와 보컬 편집은 가능합니다.").foregroundStyle(muted)
  }

  @ViewBuilder private var astra: some View {
    tip("1. 개인 OpenAI API 계정 확인", "API 프로젝트의 모델 접근 권한과 사용 한도, 결제 상태를 확인하세요. 오디오 분석에 Astra 6.3을 사용할 수 있는지는 계정에 따라 달라집니다.")
    HStack {
      Link("API 키 관리 ↗", destination: URL(string: "https://platform.openai.com/api-keys")!)
      Link("프로젝트와 한도 확인 ↗", destination: URL(string: "https://platform.openai.com/settings/organization/limits")!)
      Link("요금 확인 ↗", destination: URL(string: "https://openai.com/api/pricing/")!)
    }.foregroundStyle(mint)
    tip("2. 분석할 때만 키 입력", "‘가사 대조’에서 ‘Astra 6.3으로 분석’을 누르고 개인 API 키를 입력하세요. 키는 이번 분석에만 사용하고 저장하지 않습니다. 설정 화면에서 연결을 시험하거나 음원을 보내지 않습니다.")
    tip("3. 전송 범위와 비용 확인", "외부 분석 권한이 있는 음원만 사용하세요. 전송에 동의하면 선택 구간의 소리를 보냅니다. 음원 하나는 1회, 보컬과 반주를 함께 열면 최대 4회 요청합니다. 가사는 이 Mac에서 비교합니다. 취소해도 이미 보낸 요청에는 비용이 발생할 수 있어요.")
    Text("인증 오류가 나면 키와 모델 권한을, 한도 오류가 나면 사용 내역을 확인하세요.").foregroundStyle(muted)
  }

  @ViewBuilder private var storage: some View {
    tip("프로젝트와 복구본", "‘사본 저장’에서 직접 정한 위치에 프로젝트를 저장합니다. 프로젝트와 복구본에는 원본 음원, 가사, 편집 및 인식 기록이 포함될 수 있으니 공유 전에 확인하세요.")
    if let recovery {
      Text(recovery.path).font(.callout).foregroundStyle(muted)
      Button("복구 폴더 열기") { NSWorkspace.shared.open(recovery) }
        .disabled(!FileManager.default.fileExists(atPath: recovery.path))
    }
    if let bytes = try? FileManager.default.homeDirectoryForCurrentUser
      .resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity {
      Text("홈 폴더 디스크 여유 공간   " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
    }
    Divider()
    Text("말결 " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "개발 빌드"))
    Button(updateText("업데이트 확인…", "Check for Updates…"), systemImage: "arrow.down.circle") { UpdateWindow.shared.open() }
  }

  private func tip(_ title: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.headline)
      Text(text).foregroundStyle(Color(white: 0.82)).fixedSize(horizontal: false, vertical: true)
    }
  }
}
