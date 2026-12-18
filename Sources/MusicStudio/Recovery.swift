import Darwin
import Foundation
import LyricSplice

enum DiskSpace {
  static func check(_ target: URL, needed: Int64, available: Int64? = nil) throws {
    let dir = target.deletingLastPathComponent()
    let free =
      available
      ?? (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        .volumeAvailableCapacityForImportantUsage)
    if let free, free < needed { throw CocoaError(.fileWriteOutOfSpace) }
  }
}

struct Backup: Identifiable, Sendable {
  let id: UUID
  let date: Date
}

// Each document has its own recovery directory. A serialized writer coalesces edits without
// copying the original audio after the initial snapshot. Retired identifiers cannot be reused.
actor RecoveryStore {
  let root: URL
  private var retired = Set<UUID>()
  private var written = Set<UUID>()
  private let fm = FileManager.default
  private var lease: FileHandle?
  // An exclusive directory lease lets only one app process recover or discard these files.
  private func prepare() throws {
    if lease != nil { return }
    try fm.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    guard safeFolder(root) else { throw AudioError.changed }
    let fd = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard fd >= 0 else { throw AudioError.changed }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      Darwin.close(fd)
      throw AudioError.changed
    }
    lease = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    for path in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
      let name = path.lastPathComponent
      if [".draft-", ".trash-", ".idle-"].contains(where: {
        name.hasPrefix($0) && UUID(uuidString: String(name.dropFirst($0.count))) != nil
      }),
        safeFolder(path)
      {
        try? fm.removeItem(at: path)
      }
    }
  }
  private func idle(_ id: UUID) -> URL { root.appendingPathComponent(".idle-" + id.uuidString) }
  func hide(_ id: UUID) throws {
    guard written.contains(id), safeFolder(folder(id)) else { return }
    try fm.moveItem(at: folder(id), to: idle(id))
  }
  init(root: URL) { self.root = root }
  func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
  func list() throws -> [Backup] {
    try prepare()
    return try fm.contentsOfDirectory(
      at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
    ).compactMap { url in
      guard let id = UUID(uuidString: url.lastPathComponent),
        safeFolder(url), !retired.contains(id),
        let date = try? url.appendingPathComponent("project.json").resourceValues(forKeys: [
          .contentModificationDateKey
        ]).contentModificationDate
      else { return nil }
      return Backup(id: id, date: date)
    }.sorted { $0.date > $1.date }
  }
  private func safeFolder(_ url: URL) -> Bool {
    let r = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    return r?.isDirectory == true && r?.isSymbolicLink != true
  }
  func read(_ id: UUID) throws -> Project {
    try prepare()
    let path = folder(id)
    guard safeFolder(path), !retired.contains(id) else { throw AudioError.changed }
    let p = try Project.open(path)
    written.insert(id)
    return p
  }
  func write(_ p: Project, id: UUID) throws {
    try Task.checkCancellation()
    guard !retired.contains(id) else { throw AudioError.changed }
    try prepare()
    let url = folder(id)
    if written.contains(id) {
      let resting = safeFolder(idle(id))
      let active = resting ? idle(id) : url
      guard safeFolder(active) else { throw AudioError.changed }
      try p.updateRecovery(active)
      if resting { try fm.moveItem(at: active, to: url) }
    } else {
      try p.save(to: url)
      written.insert(id)
    }
  }
  func retire(_ id: UUID) throws {
    guard !retired.contains(id) else { return }
    if written.contains(id) {
      let path = safeFolder(idle(id)) ? idle(id) : folder(id)
      if safeFolder(path) {
        let trash = root.appendingPathComponent(".trash-" + UUID().uuidString)
        try fm.moveItem(at: path, to: trash)
        try fm.removeItem(at: trash)
      }
    }
    retired.insert(id)
    written.remove(id)
  }
}

extension Studio {
  func enableRecovery(at location: URL? = nil) {
    let base =
      location
      ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("kyuob Music Studio/Recovery", isDirectory: true)
    recovery = RecoveryStore(root: base)
    listBackups()
  }
  func listBackups() {
    guard let recovery else { return }
    Task {
      do { backups = try await recovery.list().filter { $0.id != recoveryID } } catch {
        recoveryMessage = "복구본 목록을 확인할 수 없습니다."
      }
    }
  }
  func changed() {
    guard !loading, let recovery, let session else { return }
    writer?.cancel()
    let id = recoveryID
    let next = Project(session: session, work: work)
    let needed = dirty
    recoveryMessage = needed ? "복구본 준비 중" : ""
    writer = Task { [weak self] in
      do {
        if !needed {
          try await recovery.hide(id)
          return
        }
        try await Task.sleep(for: .milliseconds(450))
        try await recovery.write(next, id: id)
        guard !Task.isCancelled, let self, self.recoveryID == id else { return }
        self.recoveryMessage = "자동 복구본 저장됨"
      } catch is CancellationError {} catch {
        guard !Task.isCancelled, let self, self.recoveryID == id else { return }
        self.recoveryMessage = "자동 저장 실패 · 사본 저장을 이용하세요."
      }
    }
  }
  func retireBackup() {
    guard let recovery else { return }
    writer?.cancel()
    let id = recoveryID
    recoveryID = UUID()
    recoveryMessage = ""
    let previous = retiring
    retiring = Task {
      await previous?.value
      do { try await recovery.retire(id) } catch { recoveryMessage = "이전 복구본 정리에 실패했습니다." }
      listBackups()
    }
  }
  func prepareToClose() async throws {
    writer?.cancel()
    await writer?.value
    await retiring?.value
    if let recovery { try await recovery.retire(recoveryID) }
  }
  func restore(_ backup: Backup) {
    guard busy.isEmpty, let recovery, discardOK() else { return }
    stop()
    busy = "복구본을 확인하고 있습니다"
    Task {
      defer { busy = "" }
      do {
        let p = try await recovery.read(backup.id)
        load(p, recovered: backup.id)
        notice = "작업을 복구했습니다. 새 프로젝트로 저장해 주세요."
      } catch { failure = error.localizedDescription }
    }
  }
}
