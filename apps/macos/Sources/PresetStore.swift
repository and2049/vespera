import Foundation

/// The managed preset library: one reserved Default document, named presets each in its own
/// file, the folders they are arranged in, and the last selection. Every write replaces its
/// file atomically.
struct PresetStore {
  enum Selection: Codable, Equatable, Hashable {
    case defaultPreset
    case named(UUID)
  }

  struct Entry: Identifiable, Equatable {
    let id: UUID
    let name: String
    var folder: PresetFolders.Path = []
  }

  /// The folder index as found on disk. An index that cannot be read is never replaced: every
  /// preset is then listed at the top level and folders cannot be changed.
  enum FolderIndex: Equatable {
    case readable(PresetFolders)
    case unreadable(String)

    var folders: PresetFolders {
      if case .readable(let folders) = self { return folders }
      return PresetFolders()
    }
  }

  static let defaultName = "Default"
  static let maximumFileBytes = 48 * 1024 * 1024
  static let maximumNameLength = 64

  let directory: URL

  static var standardDirectory: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("vespera/Presets", isDirectory: true)
  }

  init(directory: URL = PresetStore.standardDirectory) {
    self.directory = directory
  }

  private var namedDirectory: URL { directory.appendingPathComponent("Named", isDirectory: true) }
  private var defaultURL: URL {
    directory.appendingPathComponent("Default").appendingPathExtension(RigPreset.fileExtension)
  }
  private var selectionURL: URL { directory.appendingPathComponent("selection.json") }
  var foldersURL: URL { directory.appendingPathComponent(PresetFolders.fileName) }
  private var unsavedDirectory: URL {
    directory.appendingPathComponent("Unsaved", isDirectory: true)
  }
  private func unsavedURL(for id: UUID) -> URL {
    unsavedDirectory.appendingPathComponent(id.uuidString).appendingPathExtension(
      RigPreset.fileExtension)
  }
  func url(for id: UUID) -> URL {
    namedDirectory.appendingPathComponent(id.uuidString).appendingPathExtension(
      RigPreset.fileExtension)
  }

  /// Named presets in menu order, each in the folder `index` places it, plus a message for each
  /// file that could not be read. Files that cannot be read are reported, never removed.
  func entries(in index: FolderIndex) -> (entries: [Entry], failures: [String]) {
    let folders = index.folders
    // Without a readable index a preset's folder is unknown, so no name is refused as Default.
    let placed: Bool
    if case .readable = index { placed = true } else { placed = false }
    let files: [URL]
    do {
      files = try FileManager.default.contentsOfDirectory(
        at: namedDirectory, includingPropertiesForKeys: nil)
    } catch {
      if (error as NSError).code == NSFileReadNoSuchFileError { return ([], []) }
      return ([], ["Cannot read presets in \(namedDirectory.path): \(error.localizedDescription)"])
    }
    var entries: [Entry] = []
    var failures: [String] = []
    for file in files where file.pathExtension == RigPreset.fileExtension {
      guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else {
        continue
      }
      do {
        let name = try Self.read(file).name
        let folder = folders.folder(of: id)
        guard (try? Self.validName(name, in: placed ? folder : [Self.defaultName])) == name else {
          throw AmpError.message("\(file.lastPathComponent) has an invalid preset name")
        }
        entries.append(Entry(id: id, name: name, folder: folder))
      } catch {
        failures.append(error.localizedDescription)
      }
    }
    return (Self.sorted(entries), failures)
  }

  /// Menu and stepping order: each folder's own presets, then its subfolders by name.
  static func sorted(_ entries: [Entry]) -> [Entry] {
    entries.sorted { first, second in
      guard first.folder == second.folder else {
        return PresetFolders.precedes(first.folder, second.folder)
      }
      let order = first.name.localizedStandardCompare(second.name)
      return order == .orderedSame
        ? first.id.uuidString < second.id.uuidString : order == .orderedAscending
    }
  }

  func loadFolders() -> FolderIndex {
    guard FileManager.default.fileExists(atPath: foldersURL.path) else {
      return .readable(PresetFolders())
    }
    do {
      let size = try foldersURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size <= PresetFolders.maximumFileBytes else {
        throw AmpError.message("\(PresetFolders.fileName) is too large")
      }
      return .readable(try PresetFolders.decode(try Data(contentsOf: foldersURL)))
    } catch {
      return .unreadable(
        "Preset folders are unavailable (\(error.localizedDescription)); presets are listed without them."
      )
    }
  }

  func saveFolders(_ folders: PresetFolders) throws {
    try ensureDirectory(directory)
    try atomicWrite(try folders.encoded(), to: foldersURL)
  }

  func loadDefault() throws -> RigPreset? {
    guard FileManager.default.fileExists(atPath: defaultURL.path) else { return nil }
    let preset = try Self.read(defaultURL)
    guard preset.name == Self.defaultName else {
      throw AmpError.message("\(defaultURL.lastPathComponent) is not the Default preset")
    }
    return preset
  }

  func saveDefault(_ rig: RigSnapshot) throws {
    try write(RigPreset(name: Self.defaultName, rig: rig), to: defaultURL)
  }

  func load(_ id: UUID) throws -> RigPreset { try Self.read(url(for: id)) }

  func save(_ preset: RigPreset, as id: UUID) throws {
    try write(preset, to: url(for: id))
  }

  func delete(_ id: UUID) throws {
    do { try FileManager.default.removeItem(at: url(for: id)) } catch {
      throw AmpError.message(
        "Cannot delete \(url(for: id).path): \(error.localizedDescription)")
    }
  }

  /// The settings a named preset was left with when they differed from its saved ones; nil when
  /// it was left as saved.
  func loadUnsaved(_ id: UUID) throws -> RigPreset? {
    let url = unsavedURL(for: id)
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    return try Self.read(url)
  }

  func saveUnsaved(_ preset: RigPreset, for id: UUID) throws {
    try write(preset, to: unsavedURL(for: id))
  }

  /// Forgets unsaved settings. Only the selection has any, so everything kept is removed.
  func clearUnsaved() throws {
    guard FileManager.default.fileExists(atPath: unsavedDirectory.path) else { return }
    do { try FileManager.default.removeItem(at: unsavedDirectory) } catch {
      throw AmpError.message(
        "Cannot remove \(unsavedDirectory.path): \(error.localizedDescription)")
    }
  }

  func loadSelection() -> Selection {
    guard let data = try? Data(contentsOf: selectionURL),
      let saved = try? JSONDecoder().decode(SavedSelection.self, from: data),
      saved.schemaVersion == 1
    else { return .defaultPreset }
    return saved.selection
  }

  func saveSelection(_ selection: Selection) throws {
    try ensureDirectory(directory)
    try atomicWrite(
      try JSONEncoder().encode(SavedSelection(schemaVersion: 1, selection: selection)),
      to: selectionURL)
  }

  private struct SavedSelection: Codable {
    let schemaVersion: Int
    let selection: Selection
  }

  /// Reads and validates a preset file, bounding its size before reading it.
  static func read(_ url: URL) throws -> RigPreset {
    let size: Int
    do {
      size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    } catch {
      throw AmpError.message("Cannot read \(url.path): \(error.localizedDescription)")
    }
    guard size <= maximumFileBytes else {
      throw AmpError.message("\(url.lastPathComponent) is too large to be a vespera preset")
    }
    let data: Data
    do { data = try Data(contentsOf: url) } catch {
      throw AmpError.message("Cannot read \(url.path): \(error.localizedDescription)")
    }
    do { return try RigPreset.decode(data) } catch {
      throw AmpError.message("\(url.lastPathComponent): \(error.localizedDescription)")
    }
  }

  /// `Default` is reserved at the top level only; inside a folder it is an ordinary name.
  static func validName(_ proposed: String, in folder: PresetFolders.Path) throws -> String {
    let name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw AmpError.message("Enter a preset name.") }
    guard name.count <= maximumNameLength, !name.contains(where: \.isNewline) else {
      throw AmpError.message("Preset names are at most \(maximumNameLength) characters.")
    }
    guard
      !folder.isEmpty || name.compare(defaultName, options: .caseInsensitive) != .orderedSame
    else {
      throw AmpError.message("\(defaultName) is reserved at the top level.")
    }
    return name
  }

  /// `name`, or the first of "name 2", "name 3", … that no entry in `folder` uses.
  static func uniqueName(
    _ name: String, among entries: [Entry], in folder: PresetFolders.Path
  ) -> String {
    let used = Set(
      entries.filter { $0.folder == folder }.map { $0.name.lowercased() }
        + (folder.isEmpty ? [defaultName.lowercased()] : []))
    guard used.contains(name.lowercased()) else { return name }
    return (2...).lazy.map { "\(name) \($0)" }.first { !used.contains($0.lowercased()) }!
  }

  private func write(_ preset: RigPreset, to url: URL) throws {
    let data = try preset.encoded()
    guard data.count <= Self.maximumFileBytes else {
      throw AmpError.message("The preset is too large to save")
    }
    try ensureDirectory(url.deletingLastPathComponent())
    try atomicWrite(data, to: url)
  }

  private func ensureDirectory(_ url: URL) throws {
    do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) } catch
    {
      throw AmpError.message("Cannot create \(url.path): \(error.localizedDescription)")
    }
  }

  private func atomicWrite(_ data: Data, to url: URL) throws {
    do { try data.write(to: url, options: .atomic) } catch {
      throw AmpError.message("Cannot save \(url.path): \(error.localizedDescription)")
    }
  }
}
