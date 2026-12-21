import Foundation

/// The folder tree of the preset library and the folder each named preset sits in, stored as
/// `folders.json` beside the presets. A folder is identified by its names from the top level
/// down; the empty path is the top level, where every preset without a placement sits. Folder
/// names are unique among siblings ignoring case.
struct PresetFolders: Equatable {
  typealias Path = [String]

  static let fileName = "folders.json"
  static let maximumDepth = 8
  static let maximumFolders = 4096
  static let maximumFileBytes = 4 * 1024 * 1024
  static let topLevelTitle = "Top Level"

  /// Every folder, ancestors included, parents before their children and siblings by name.
  private(set) var folders: [Path] = []
  private(set) var placements: [UUID: Path] = [:]

  private struct File: Codable {
    var folders: [Path]?
    var placements: [String: Path]?
  }

  init() {}

  /// Reads the file, adding any ancestor or placement folder it does not list. Folders differing
  /// only in case are one folder, spelled as first listed.
  static func decode(_ data: Data) throws -> PresetFolders {
    let file: File
    do { file = try JSONDecoder().decode(File.self, from: data) } catch {
      throw AmpError.message("\(fileName) is damaged or incomplete")
    }
    var result = PresetFolders()
    for path in file.folders ?? [] {
      guard !path.isEmpty else { throw AmpError.message("\(fileName) lists a folder with no name") }
      _ = try result.insert(path)
    }
    for (key, path) in (file.placements ?? [:]).sorted(by: { $0.key < $1.key }) {
      guard let id = UUID(uuidString: key) else {
        throw AmpError.message("\(fileName) places \(key), which is not a preset identity")
      }
      guard result.placements[id] == nil else {
        throw AmpError.message("\(fileName) places \(id.uuidString) twice")
      }
      if !path.isEmpty { result.placements[id] = try result.insert(path) }
    }
    return result
  }

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(
      File(
        folders: folders,
        placements: Dictionary(
          uniqueKeysWithValues: placements.map { ($0.key.uuidString, $0.value) })))
  }

  static func title(_ path: Path) -> String {
    path.isEmpty ? topLevelTitle : path.joined(separator: " / ")
  }

  static func validName(_ proposed: String) throws -> String {
    let name = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw AmpError.message("Enter a folder name.") }
    guard name.count <= PresetStore.maximumNameLength, !name.contains(where: \.isNewline) else {
      throw AmpError.message(
        "Folder names are at most \(PresetStore.maximumNameLength) characters.")
    }
    return name
  }

  /// Order of names within one folder.
  static func precedes(_ first: String, _ second: String) -> Bool {
    let order = first.localizedStandardCompare(second)
    return order == .orderedSame ? first < second : order == .orderedAscending
  }

  static func precedes(_ first: Path, _ second: Path) -> Bool {
    for (a, b) in zip(first, second) where a != b { return precedes(a, b) }
    return first.count < second.count
  }

  func contains(_ path: Path) -> Bool { path.isEmpty || folders.contains(path) }

  func folder(of id: UUID) -> Path { placements[id] ?? [] }

  func children(of path: Path) -> [Path] {
    folders.filter { $0.count == path.count + 1 && $0.starts(with: path) }
  }

  /// Presets placed in `path` or any folder beneath it.
  func presets(under path: Path) -> [UUID] {
    placements.filter { $0.value.starts(with: path) }.map(\.key)
  }

  @discardableResult
  mutating func create(_ proposed: String, in parent: Path) throws -> Path {
    let name = try Self.validName(proposed)
    guard contains(parent) else {
      throw AmpError.message("The folder \(Self.title(parent)) no longer exists.")
    }
    guard sibling(named: name, in: parent) == nil else {
      throw AmpError.message(
        "A folder named \(name) already exists in \(Self.title(parent)).")
    }
    return try insert(parent + [name])
  }

  /// Renames a folder in place, carrying its subfolders and presets with it.
  @discardableResult
  mutating func rename(_ path: Path, to proposed: String) throws -> Path {
    let name = try Self.validName(proposed)
    guard !path.isEmpty, folders.contains(path) else {
      throw AmpError.message("The folder \(Self.title(path)) no longer exists.")
    }
    let parent = Path(path.dropLast())
    if let existing = sibling(named: name, in: parent), existing != path {
      throw AmpError.message(
        "A folder named \(name) already exists in \(Self.title(parent)).")
    }
    let renamed = parent + [name]
    func moved(_ candidate: Path) -> Path {
      candidate.starts(with: path) ? renamed + candidate.dropFirst(path.count) : candidate
    }
    folders = folders.map(moved).sorted(by: Self.precedes)
    placements = placements.mapValues(moved)
    return renamed
  }

  /// Removes a folder, its subfolders and every placement inside them.
  mutating func remove(_ path: Path) {
    guard !path.isEmpty else { return }
    folders.removeAll { $0.starts(with: path) }
    placements = placements.filter { !$0.value.starts(with: path) }
  }

  mutating func place(_ id: UUID, in path: Path) throws {
    guard contains(path) else {
      throw AmpError.message("The folder \(Self.title(path)) no longer exists.")
    }
    placements[id] = path.isEmpty ? nil : path
  }

  mutating func forget(_ id: UUID) { placements[id] = nil }

  private func sibling(named name: String, in parent: Path) -> Path? {
    children(of: parent).first { $0.last?.caseInsensitiveCompare(name) == .orderedSame }
  }

  /// Adds `path` and its missing ancestors, returning it as the tree spells it.
  private mutating func insert(_ path: Path) throws -> Path {
    guard path.count <= Self.maximumDepth else {
      throw AmpError.message(
        "Preset folders nest at most \(Self.maximumDepth) deep: \(Self.title(path))")
    }
    var current: Path = []
    for name in path {
      guard (try? Self.validName(name)) == name else {
        throw AmpError.message("\(Self.fileName) has an invalid folder name in \(Self.title(path))")
      }
      if let existing = sibling(named: name, in: current) {
        current = existing
        continue
      }
      guard folders.count < Self.maximumFolders else {
        throw AmpError.message("The library holds at most \(Self.maximumFolders) preset folders.")
      }
      current.append(name)
      folders.append(current)
    }
    folders.sort(by: Self.precedes)
    return current
  }
}
