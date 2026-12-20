import AppKit
import LyricSplice
import SwiftUI

enum AppIdentity {
  static var name: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "VoiceWeave"
  }
}

@MainActor final class StudioWindow: NSWindow {
  weak var shortcuts: StudioApplication?
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, let shortcuts, shortcuts.key(event) == nil { return }
    super.sendEvent(event)
  }
}

@main @MainActor final class StudioApplication: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private let model = Studio()
  private var window: NSWindow?

  static func main() {
    let app = NSApplication.shared
    let owner = StudioApplication()
    let args = Array(CommandLine.arguments.dropFirst())
    if args.first == "--render-view" {
      do {
        _ = app.setActivationPolicy(.accessory)
        try owner.snapshot(args)
        exit(0)
      } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(1)
      }
    }
    owner.model.enableRecovery()
    app.delegate = owner
    _ = app.setActivationPolicy(.regular)
    withExtendedLifetime(owner) { app.run() }
  }

  @objc private func openUpdates() { UpdateWindow.shared.open() }
  @objc private func openSetup() {
    guard window?.attachedSheet == nil, model.busy.isEmpty else { return }
    model.setup = .start
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    Updates.shared.mayRestart = { [weak self] automatic in
      guard let self, self.model.canRestartForUpdate(automatic: automatic),
        self.window?.attachedSheet == nil, NSApp.modalWindow == nil
      else { return false }
      return true
    }
    let main = NSMenu()
    let app = NSMenuItem()
    main.addItem(app)
    let menu = NSMenu(title: AppIdentity.name)
    menu.addItem(withTitle: updateText("업데이트 확인…", "Check for Updates…"), action: #selector(openUpdates), keyEquivalent: "").target = self
    menu.addItem(withTitle: "설정…", action: #selector(openSetup), keyEquivalent: ",").target = self
    menu.addItem(.separator())
    menu.addItem(
      withTitle: "\(AppIdentity.name) 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    app.submenu = menu
    let doc = NSMenuItem()
    main.addItem(doc)
    let files = NSMenu(title: "파일")
    for (name, action, key) in [
      ("프로젝트 열기", #selector(openFile), "o"), ("프로젝트 사본 저장", #selector(saveFile), "s"),
      ("WAV 내보내기", #selector(exportFile), "e"),
    ] {
      let item = files.addItem(withTitle: name, action: action, keyEquivalent: key)
      item.target = self
    }
    doc.submenu = files
    let edit = NSMenuItem()
    main.addItem(edit)
    let submenu = NSMenu(title: "편집")
    for (label, action, key) in [
      ("실행 취소", "undo:", "z"), ("잘라내기", "cut:", "x"), ("복사", "copy:", "c"), ("붙여넣기", "paste:", "v"),
      ("전체 선택", "selectAll:", "a"),
    ] {
      submenu.addItem(withTitle: label, action: Selector(action), keyEquivalent: key)
    }
    edit.submenu = submenu
    NSApp.mainMenu = main
    let w = StudioWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1230, height: 780),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
    )
    w.title = AppIdentity.name
    w.appearance = NSAppearance(named: .darkAqua)
    w.contentView = NSHostingView(rootView: EditorView(vm: model))
    w.contentMinSize = NSSize(width: 1120, height: 720)
    w.delegate = self
    w.isReleasedWhenClosed = false
    w.center()
    w.makeKeyAndOrderFront(nil)
    window = w
    NSApp.activate(ignoringOtherApps: true)
    w.shortcuts = self
    Updates.shared.configure()
  }
  func key(_ event: NSEvent) -> NSEvent? {
    guard event.window === window, !(window?.firstResponder is NSTextView),
      model.busy.isEmpty, model.session != nil, window?.attachedSheet == nil
    else { return event }
    let key = event.charactersIgnoringModifiers?.lowercased()
    if event.modifierFlags.contains(.command) && key == "z" {
      model.undo()
      return nil
    }
    guard event.modifierFlags.intersection([.control, .command, .option]).isEmpty else {
      return event
    }
    switch key {
    case " ":
      if model.playhead == nil { model.startPlayback(b: model.requestedB) } else { model.stop() }
    case "a": model.compare(false)
    case "b": if model.canEdit { model.compare(true) }
    case "l":
      model.stop()
      model.repeatOn.toggle()
    case "i": if let p = model.playhead { model.choose(p, max(p + 8, model.work.end)) }
    case "o": if let p = model.playhead { model.choose(min(model.work.start, p - 8), p) }
    default: return event
    }
    return nil
  }
  @objc func openFile() { model.openProject() }
  @objc func saveFile() { if model.busy.isEmpty { model.save() } }
  @objc func exportFile() { if model.busy.isEmpty { model.export(clip: false) } }
  func application(_ sender: NSApplication, open urls: [URL]) {
    if let first = urls.first(where: { $0.pathExtension == "lyricstudio" }) {
      model.openProject(first)
    }
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    NSApp.terminate(nil)
    return false
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    let updates = Updates.shared
    if updates.phase == .restarting {
      guard updates.mayRestart(updates.automaticInstall) else {
        updates.restartCancelled()
        return .terminateCancel
      }
    } else if !model.busy.isEmpty || !model.discardOK() {
      return .terminateCancel
    }
    model.stop()
    model.busy = "복구본 정리 중"
    Task {
      do {
        try await model.prepareToClose()
        let quit = updates.finishQuit()
        if !quit { model.busy = "" }
        sender.reply(toApplicationShouldTerminate: quit)
      } catch {
        updates.restartCancelled()
        model.busy = ""
        model.failure = "복구본을 정리하지 못했습니다. 프로젝트 사본을 먼저 저장하세요."
        sender.reply(toApplicationShouldTerminate: false)
      }
    }
    return .terminateLater
  }
  private func snapshot(_ args: [String]) throws {
    guard (2...4).contains(args.count) else { throw AudioError.selection }
    if args.count >= 3 {
      let u = URL(fileURLWithPath: args[2])
      model.load(try Project.open(u), saved: u)
      // Render the same initial selection a user sees when opening this project.
      if let s = model.session {
        let r = model.display
        var tracks = [try s.voice.peaks(r, columns: 1500)]
        if let b = s.backing { tracks.append(try b.peaks(r, columns: 1500)) }
        model.peaks = tracks
        if args.count == 4, args[3] == "measure" {
          model.tab = .measure
          let base =
            model.focusComparison
            ? try Recipe.consonant(
              .focus, at: model.anchor, rate: model.rate, backing: s.backing != nil,
              backingDB: model.amount) : []
          model.context = try ListeningLevel.evaluate(
            s, work: model.work, base: base, proposal: model.draft(), whole: false)
        } else if args.count == 4, args[3] == "lyrics" {
          model.tab = .lyrics
        }
      }
    }
    let content = AnyView(EditorView(vm: model))
    let view = NSHostingView(rootView: content)
    let frame = CGRect(x: 0, y: 0, width: 1230, height: 780)
    let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    w.contentView = view
    view.frame = frame
    view.layoutSubtreeIfNeeded()
    w.displayIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    view.layoutSubtreeIfNeeded()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: frame) else {
      throw AudioError.changed
    }
    view.cacheDisplay(in: frame, to: rep)
    guard let data = rep.representation(using: .png, properties: [:]) else {
      throw AudioError.changed
    }
    try data.write(to: URL(fileURLWithPath: args[1]), options: .withoutOverwriting)
  }
}

extension Studio {
  func canRestartForUpdate(automatic: Bool) -> Bool {
    busy.isEmpty && !dirty && playhead == nil && pending == nil && setup == nil && failure == nil
      && (!automatic || session == nil)
  }
}
