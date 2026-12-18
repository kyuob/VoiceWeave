import AVFoundation
import LyricSplice
import SwiftUI

struct ImportSelection: Identifiable, Sendable {
  let id = UUID()
  var voice: URL
  var music: URL?
  var review = false

  static func suggest(_ files: [URL]) -> Self? {
    guard (1...2).contains(files.count),
      files.allSatisfy({ $0.isFileURL && $0.pathExtension.lowercased() == "wav" })
    else { return nil }
    if files.count == 1 { return Self(voice: files[0], review: true) }
    func rank(_ url: URL) -> Int {
      let name = url.deletingPathExtension().lastPathComponent.lowercased()
        .precomposedStringWithCanonicalMapping
      if ["instrument", "backing", "반주", "no vocal", "karaoke"].contains(where: name.contains) {
        return -1
      }
      if ["vocal", "voice", "보컬"].contains(where: name.contains) { return 1 }
      return 0
    }
    let i = rank(files[1]) > rank(files[0]) ? 1 : 0
    return Self(voice: files[i], music: files[1 - i])
  }
}

struct ImportCheck: View {
  @State var input: ImportSelection
  let confirm: (ImportSelection) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var player: AVAudioPlayer?
  @State private var error: String?
  func row(_ title: String, _ file: URL) -> some View {
    HStack {
      Text(title).frame(width: 60, alignment: .leading).foregroundStyle(mint)
      Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle)
      Spacer()
      Button("들어보기") {
        player?.stop()
        do {
          let track = try AVAudioPlayer(contentsOf: file)
          track.volume = 0.55
          if track.duration > 25 { track.currentTime = track.duration * 0.35 }
          guard track.play() else { throw AudioError.wave }
          player = track
          error = nil
        } catch let issue { error = issue.localizedDescription }
      }
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("음원 확인").font(.title2.bold())
      Text("보컬과 반주에 사용할 파일을 지정하세요.").foregroundStyle(.secondary)
      row(input.review ? "완성곡" : "보컬", input.voice)
      if let music = input.music {
        row("반주", music)
        Button("보컬과 반주 바꾸기") {
          player?.stop()
          input.music = input.voice
          input.voice = music
        }
      } else {
        Picker("불러오기", selection: $input.review) {
          Text("완성곡 분석").tag(true)
          Text("보컬 편집").tag(false)
        }.pickerStyle(.segmented)
      }
      if let error { Text(error).foregroundStyle(.orange) }
      HStack {
        Button("정지") { player?.stop() }
        Spacer()
        Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("이대로 열기") {
          player?.stop()
          confirm(input)
        }.keyboardShortcut(.defaultAction)
      }
    }.padding(26).frame(width: 510).onDisappear { player?.stop() }
  }
}
