import Foundation
import Testing

@testable import VesperaUI

private let first = UUID(uuidString: "11111111-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!
private let second = UUID(uuidString: "22222222-BBBB-4BBB-8BBB-BBBBBBBBBBBB")!

private func folders(_ json: String) throws -> PresetFolders {
  try PresetFolders.decode(Data(json.utf8))
}

@Test func folderIndexReadsAndWritesTheLibraryContract() throws {
  let index = try folders(
    """
    {"folders":[["Henson"],["Henson","Artists"]],
     "placements":{"\(first.uuidString)":["Henson","Artists"]}}
    """)
  #expect(index.folders == [["Henson"], ["Henson", "Artists"]])
  #expect(index.folder(of: first) == ["Henson", "Artists"])
  #expect(index.folder(of: second) == [])

  let written = try JSONSerialization.jsonObject(with: try index.encoded()) as? [String: Any]
  #expect(written?.keys.sorted() == ["folders", "placements"])
  #expect(written?["folders"] as? [[String]] == [["Henson"], ["Henson", "Artists"]])
  #expect(
    written?["placements"] as? [String: [String]] == [first.uuidString: ["Henson", "Artists"]])
  #expect(try PresetFolders.decode(try index.encoded()) == index)
  #expect(try folders("{}") == PresetFolders())
}

@Test func folderIndexAddsImpliedFoldersAndMergesSpellings() throws {
  let index = try folders(
    """
    {"folders":[["b","Deep"],["A 10"],["A 2"],["a 2","Inner"]],
     "placements":{"\(first.uuidString.lowercased())":["Unlisted","Below"],
                   "\(second.uuidString)":[]}}
    """)
  #expect(
    index.folders == [
      ["A 2"], ["A 2", "Inner"], ["A 10"], ["b"], ["b", "Deep"], ["Unlisted"],
      ["Unlisted", "Below"],
    ])
  #expect(index.folder(of: first) == ["Unlisted", "Below"])
  #expect(index.placements[second] == nil)
  #expect(try index.encoded().range(of: Data(first.uuidString.utf8)) != nil)
}

@Test func folderIndexRejectsWhatItCannotRepresent() {
  let deep = (0...PresetFolders.maximumDepth).map { "\"f\($0)\"" }.joined(separator: ",")
  for json in [
    "not json", "[]", #"{"folders":"Henson"}"#, #"{"folders":[[]]}"#, #"{"folders":[[" "]]}"#,
    #"{"folders":[[" padded"]]}"#, #"{"folders":[["two\nlines"]]}"#,
    #"{"folders":[["\#(String(repeating: "x", count: 65))"]]}"#, "{\"folders\":[[\(deep)]]}",
    #"{"placements":{"not-a-uuid":["Henson"]}}"#,
    """
    {"placements":{"\(first.uuidString)":["A"],"\(first.uuidString.lowercased())":["B"]}}
    """,
  ] {
    #expect(throws: AmpError.self, "\(json)") { try folders(json) }
  }
}

@Test func folderChangesCarryTheirContents() throws {
  var index = PresetFolders()
  #expect(try index.create(" Henson ", in: []) == ["Henson"])
  #expect(try index.create("Artists", in: ["Henson"]) == ["Henson", "Artists"])
  try index.create("Asato", in: [])
  #expect(throws: AmpError.self) { try index.create("henson", in: []) }
  #expect(throws: AmpError.self) { try index.create("", in: []) }
  #expect(throws: AmpError.self) { try index.create("Lost", in: ["Missing"]) }
  #expect(try index.create("Default", in: []) == ["Default"])
  index.remove(["Default"])

  try index.place(first, in: ["Henson", "Artists"])
  try index.place(second, in: ["Asato"])
  #expect(throws: AmpError.self) { try index.place(second, in: ["Missing"]) }
  #expect(index.folder(of: second) == ["Asato"])
  #expect(Set(index.presets(under: ["Henson"])) == [first])

  #expect(throws: AmpError.self) { try index.rename(["Henson"], to: "ASATO") }
  #expect(throws: AmpError.self) { try index.rename(["Missing"], to: "Found") }
  #expect(try index.rename(["Henson"], to: "henson") == ["henson"])
  #expect(try index.rename(["henson"], to: "Zebra") == ["Zebra"])
  #expect(index.folders == [["Asato"], ["Zebra"], ["Zebra", "Artists"]])
  #expect(index.folder(of: first) == ["Zebra", "Artists"])

  try index.place(second, in: [])
  #expect(index.placements[second] == nil)
  index.remove(["Zebra"])
  #expect(index.folders == [["Asato"]])
  #expect(index.placements.isEmpty)
  index.remove([])
  #expect(index.folders == [["Asato"]])
}

@Test func nestedMenusDrillThroughEveryLevel() {
  let options = [
    SettingsOption(id: "default", title: "Default"),
    SettingsOption(id: "lead", title: "Lead", path: ["Henson", "Artists"]),
    SettingsOption(id: "clean", title: "Clean", path: ["Henson"]),
    SettingsOption(id: "none", title: "No presets", path: ["Spare"], enabled: false),
    SettingsOption(id: "loose", title: "Loose", group: " Family "),
    SettingsOption(id: "top", title: "Top", group: " ", path: ["", "\n"]),
  ]
  #expect(options[4].path == ["Family"] && options[5].path.isEmpty)
  #expect(options[1].groupTitle == "Henson / Artists" && options[0].groupTitle == nil)
  let menu = SettingsMenuContent(options: options, selection: "lead")
  let henson = SettingsMenuLevel.group(["Henson"])
  let artists = SettingsMenuLevel.group(["Henson", "Artists"])
  #expect(menu.grouped)
  #expect(
    menu.rows(at: .root) == [
      .option(options[0]), .group("Henson", count: 2, selected: options[1]),
      .group("Spare", count: 1, selected: nil), .group("Family", count: 1, selected: nil),
      .option(options[5]),
    ])
  #expect(
    menu.rows(at: henson) == [
      .back(group: "Henson"), .group("Artists", count: 1, selected: options[1]),
      .option(options[2]),
    ])
  #expect(menu.rows(at: artists) == [.back(group: "Artists"), .option(options[1])])
  #expect(menu.maximumRowCount == 5)

  #expect(menu.initialHighlight(at: .root) == .group("Henson"))
  #expect(menu.action(for: .group("Henson"), at: .root) == .show(henson))
  #expect(menu.initialHighlight(at: henson, from: .root) == .group("Artists"))
  #expect(menu.action(for: .group("Artists"), at: henson) == .show(artists))
  #expect(menu.initialHighlight(at: artists, from: henson) == .option("lead"))
  #expect(menu.action(for: .option("lead"), at: artists) == .choose("lead"))
  #expect(menu.action(for: .option("lead"), at: henson) == nil)
  #expect(menu.action(for: .back, at: artists) == .show(henson))
  #expect(menu.initialHighlight(at: henson, from: artists) == .group("Artists"))
  #expect(menu.action(for: .back, at: henson) == .show(.root))
  #expect(menu.initialHighlight(at: .root, from: henson) == .group("Henson"))

  let spare = SettingsMenuLevel.group(["Spare"])
  #expect(menu.action(for: .option("none"), at: spare) == nil)
  #expect(menu.highlight(after: .back, moving: 1, at: spare) == .back)
  #expect(menu.resolved(.group(["Henson", "Removed"])) == .root)
  #expect(menu.rows(at: .group(["Removed"])) == menu.rows(at: .root))

  let flat = SettingsMenuContent(options: [options[0], options[5]], selection: "top")
  #expect(!flat.grouped && flat.rows(at: .root) == [.option(options[0]), .option(options[5])])
}

@MainActor
@Test func presetMenuListsPresetsBeforeSubfolders() {
  func entry(_ name: String, _ folder: [String]) -> PresetStore.Entry {
    PresetStore.Entry(id: UUID(), name: name, folder: folder)
  }
  let listed = PresetStore.sorted([
    entry("Zulu", []), entry("Alpha", []), entry("Default", ["Henson"]),
    entry("Take 10", ["Henson", "Artists"]), entry("Take 2", ["Henson", "Artists"]),
    entry("Solo", ["Asato"]),
  ])
  #expect(listed.map(\.name) == ["Alpha", "Zulu", "Solo", "Default", "Take 2", "Take 10"])

  let folders = [["Asato"], ["Empty"], ["Henson"], ["Henson", "Artists"], ["Henson", "Spare"]]
  let options = PresetControls.options(entries: listed, folders: folders) { "\($0.name)!" }
  #expect(
    options.map(\.title) == [
      "Default", "Alpha!", "Zulu!", "Solo!", "No presets", "Default!", "Take 2!", "Take 10!",
      "No presets",
    ])
  #expect(
    options.map(\.path) == [
      [], [], [], ["Asato"], ["Empty"], ["Henson"], ["Henson", "Artists"], ["Henson", "Artists"],
      ["Henson", "Spare"],
    ])
  #expect(options.filter { !$0.enabled }.map(\.title) == ["No presets", "No presets"])
  #expect(Set(options.map(\.id)).count == options.count)
  #expect(options[0].id == PresetControls.defaultOption)
  let selectable = options.filter(\.enabled).dropFirst().map(\.id)
  #expect(selectable == listed.map(\.id.uuidString))

  let menu = SettingsMenuContent(options: options, selection: listed[3].id.uuidString)
  #expect(
    menu.rows(at: .root).map(\.id) == [
      .option(PresetControls.defaultOption), .option(listed[0].id.uuidString),
      .option(listed[1].id.uuidString), .group("Asato"), .group("Empty"), .group("Henson"),
    ])
  #expect(
    menu.rows(at: .group(["Henson"])).map(\.id) == [
      .back, .option(listed[3].id.uuidString), .group("Artists"), .group("Spare"),
    ])
  #expect(
    PresetControls.options(entries: [], folders: []).map(\.id) == [PresetControls.defaultOption])
}

/// A preset library in a temporary directory with an audio controller that has no modules, so
/// rigs differ only in their global controls.
@MainActor
private final class Library {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let store: PresetStore
  let audio: AudioController
  var newPreset: PresetController.NewPreset?
  var importing: PresetController.Import?
  var destination: PresetFolders.Path?
  var edit: PresetController.FolderEdit?
  var confirmsFolderDeletion = true
  var askedFolderDeletion: [Int] = []
  var askedUnsavedChanges = 0
  var offeredFolders: [[PresetFolders.Path]] = []
  var suggested: [PresetFolders.Path] = []

  init() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    store = PresetStore(directory: root.appendingPathComponent("Presets"))
    let empty = root.appendingPathComponent("modules")
    audio = AudioController(
      amps: AmpCatalog(directory: empty), preFX: PedalCatalog(directory: empty),
      postFX: PedalCatalog(position: .post, directory: empty),
      cabinets: CabinetCatalog(directory: empty), specialFX: SpecialFXCatalog(directory: empty),
      defaults: MemoryDefaults(), takeDirectory: root.appendingPathComponent("takes"))
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  func controller() -> PresetController {
    let controller = PresetController(
      audio: audio, store: store,
      prompts: .init(
        unsavedChanges: { [unowned self] _ in
          askedUnsavedChanges += 1
          return .discard
        },
        saveAs: { [unowned self] suggestion, folders in
          suggested.append(suggestion.folder)
          offeredFolders.append(folders)
          return newPreset
        },
        confirmDelete: { _ in true },
        importFile: { [unowned self] suggestion, _ in
          suggested.append(suggestion)
          return importing
        },
        moveDestination: { [unowned self] _, _, _ in destination },
        folderEdit: { [unowned self] _ in edit },
        confirmDeleteFolder: { [unowned self] _, count in
          askedFolderDeletion.append(count)
          return confirmsFolderDeletion
        }))
    controller.restore()
    return controller
  }

  func write(_ name: String, as id: UUID = UUID(), gain: Double = 0) throws -> UUID {
    var rig = try audio.captureRig()
    rig.globals.outputGain = gain
    try store.save(RigPreset(name: name, rig: rig), as: id)
    return id
  }

  func setOutputGain(_ gain: Double) {
    var globals = audio.globals
    globals.outputGain = gain
    audio.updateGlobals(globals)
  }

  func writeFolders(_ json: String) throws {
    try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
    try Data(json.utf8).write(to: store.foldersURL)
  }

  var savedFolders: PresetFolders? {
    guard case .readable(let folders) = store.loadFolders() else { return nil }
    return folders
  }

  var namedFiles: [String] {
    let named = store.directory.appendingPathComponent("Named")
    return ((try? FileManager.default.contentsOfDirectory(atPath: named.path)) ?? []).sorted()
  }
}

@MainActor
@Test func unsavedChangesResumeAfterQuittingWithoutAsking() throws {
  let library = try Library()
  let lead = try library.write("Lead", gain: 3)
  var presets = library.controller()
  presets.select(.named(lead))
  library.setOutputGain(7)
  presets.prepareToTerminate()
  #expect(presets.dirty && library.askedUnsavedChanges == 0)

  library.setOutputGain(0)
  presets = library.controller()
  #expect(presets.selection == .named(lead) && presets.dirty && presets.error == nil)
  #expect(presets.title == "* Lead" && library.audio.globals.outputGain == 7)
  #expect(try library.store.load(lead).rig.globals.outputGain == 3)

  // Returning to the saved settings by hand leaves nothing to resume.
  library.setOutputGain(3)
  presets.flush()
  #expect(try !presets.dirty && library.store.loadUnsaved(lead) == nil)

  library.setOutputGain(7)
  presets.flush()
  #expect(try library.store.loadUnsaved(lead)?.rig.globals.outputGain == 7)
  #expect(presets.save())
  #expect(try library.store.loadUnsaved(lead) == nil)
  presets = library.controller()
  #expect(!presets.dirty && library.audio.globals.outputGain == 7)

  // Changes discarded for another preset are not resumed.
  library.setOutputGain(9)
  presets.flush()
  presets.select(.defaultPreset)
  #expect(try library.askedUnsavedChanges == 1 && library.store.loadUnsaved(lead) == nil)
  presets.select(.named(lead))
  #expect(!presets.dirty && library.audio.globals.outputGain == 7)

  // Unsaved settings that cannot be read are reported and the saved preset loads.
  library.setOutputGain(9)
  presets.prepareToTerminate()
  let kept = library.store.directory.appendingPathComponent(
    "Unsaved/\(lead.uuidString).vesperapreset")
  #expect(FileManager.default.fileExists(atPath: kept.path))
  try Data("damaged".utf8).write(to: kept)
  presets = library.controller()
  #expect(presets.selection == .named(lead) && !presets.dirty)
  #expect(presets.error?.contains("Unsaved changes were lost") == true)
  #expect(library.audio.globals.outputGain == 7)
  #expect(!FileManager.default.fileExists(atPath: kept.path))
}

@MainActor
@Test func existingLibrariesStayFlatAndUnchanged() throws {
  let library = try Library()
  let lead = try library.write("Lead", gain: 3)
  let clean = try library.write("Clean")
  let reserved = try library.write("Default")
  let presets = library.controller()
  #expect(presets.entries.map(\.id) == [clean, lead])
  #expect(presets.entries.allSatisfy { $0.folder.isEmpty } && presets.folders.isEmpty)
  #expect(presets.error?.contains("\(reserved.uuidString).vesperapreset") == true)
  #expect(presets.order == [.defaultPreset, .named(clean), .named(lead)])

  presets.select(.named(lead))
  #expect(presets.selection == .named(lead) && presets.error == nil)
  #expect(library.audio.globals.outputGain == 3)
  library.newPreset = .init(name: "Copy", folder: [])
  presets.saveAs()
  #expect(presets.error == nil && presets.selectedName == "Copy" && presets.selectedFolder == [])
  #expect(library.suggested == [[]] && library.offeredFolders == [[]])
  presets.delete()
  #expect(presets.selection == .defaultPreset && presets.entries.count == 2)
  #expect(!FileManager.default.fileExists(atPath: library.store.foldersURL.path))
  #expect(library.namedFiles.count == 3)
}

@MainActor
@Test func nestedPresetsLoadStepSaveImportAndMove() throws {
  let library = try Library()
  let nestedDefault = try library.write("Default", gain: 6)
  let take = try library.write("Take", gain: 2)
  let loose = try library.write("Loose", gain: -3)
  try library.writeFolders(
    """
    {"folders":[["Henson"],["Henson","Artists"],["Spare"]],
     "placements":{"\(nestedDefault.uuidString)":["Henson"],
                   "\(take.uuidString)":["Henson","Artists"],
                   "\(UUID().uuidString)":["Spare"]}}
    """)
  let untouched = try Data(contentsOf: library.store.foldersURL)
  let presets = library.controller()
  #expect(presets.error == nil)
  #expect(presets.folders == [["Henson"], ["Henson", "Artists"], ["Spare"]])
  #expect(
    presets.order == [.defaultPreset, .named(loose), .named(nestedDefault), .named(take)])

  presets.step(-1)
  #expect(presets.selection == .named(take) && presets.selectedFolder == ["Henson", "Artists"])
  presets.step(1)
  presets.step(1)
  #expect(presets.selection == .named(loose))
  presets.step(1)
  #expect(presets.selection == .named(nestedDefault) && !presets.isDefault)
  #expect(presets.selectedName == "Default" && library.audio.globals.outputGain == 6)
  #expect(try Data(contentsOf: library.store.foldersURL) == untouched)

  library.setOutputGain(9)
  presets.flush()
  #expect(presets.canSave && presets.save())
  #expect(try library.store.load(nestedDefault).rig.globals.outputGain == 9)
  #expect(try library.store.loadDefault()?.rig.globals.outputGain != 9)

  library.newPreset = .init(name: "default", folder: ["Henson"])
  presets.saveAs()
  #expect(presets.error?.contains("already exists in Henson") == true)
  library.newPreset = .init(name: "Default", folder: [])
  presets.saveAs()
  #expect(presets.error?.contains("reserved") == true)
  library.newPreset = .init(name: "Lost", folder: ["Missing"])
  presets.saveAs()
  #expect(presets.error?.contains("no longer exists") == true)
  #expect(presets.selection == .named(nestedDefault) && library.namedFiles.count == 3)

  library.newPreset = .init(name: "Take", folder: ["Spare"])
  presets.saveAs()
  #expect(presets.error == nil && presets.selectedFolder == ["Spare"])
  #expect(library.suggested.last == ["Henson"])
  guard case .named(let copy) = presets.selection else {
    Issue.record("Save As did not select the new preset")
    return
  }
  #expect(library.savedFolders?.folder(of: copy) == ["Spare"])
  #expect(library.savedFolders?.placements.count == 4)
  #expect(
    presets.order == [
      .defaultPreset, .named(loose), .named(nestedDefault), .named(take), .named(copy),
    ])

  library.importing = .init(file: library.store.url(for: nestedDefault), folder: ["Spare"])
  presets.importPreset()
  #expect(presets.error == nil && presets.selectedName == "Default")
  #expect(presets.selectedFolder == ["Spare"] && library.suggested.last == ["Spare"])
  presets.importPreset()
  #expect(presets.selectedName == "Default 2" && presets.selectedFolder == ["Spare"])
  let source = library.root.appendingPathComponent("Shared.vesperapreset")
  try FileManager.default.copyItem(at: library.store.url(for: nestedDefault), to: source)
  library.importing = .init(file: source, folder: [])
  presets.importPreset()
  #expect(presets.selectedName == "Shared" && presets.selectedFolder == [])

  presets.select(.named(copy))
  library.destination = ["Henson", "Artists"]
  presets.move()
  #expect(presets.error?.contains("already exists in Henson / Artists") == true)
  #expect(presets.selectedFolder == ["Spare"])
  library.destination = ["Henson"]
  library.setOutputGain(-7)
  presets.flush()
  presets.move()
  #expect(presets.error == nil && presets.selectedFolder == ["Henson"] && presets.dirty)
  #expect(presets.selection == .named(copy))
  #expect(library.savedFolders?.folder(of: copy) == ["Henson"])
  #expect(try library.store.load(copy).rig.globals.outputGain == 9)
  library.destination = []
  presets.move()
  #expect(presets.error == nil && presets.selectedFolder == [])
  #expect(library.savedFolders?.placements[copy] == nil)

  presets.select(.named(nestedDefault))
  presets.move()
  #expect(presets.error?.contains("reserved") == true && presets.selectedFolder == ["Henson"])
  library.destination = nil
  presets.move()
  #expect(presets.selectedFolder == ["Henson"])

  let reopened = library.controller()
  #expect(reopened.selection == .named(nestedDefault) && reopened.error == nil)
  #expect(reopened.entries == presets.entries && reopened.folders == presets.folders)
}

@MainActor
@Test func foldersAreCreatedRenamedAndDeletedWithTheirPresets() throws {
  let library = try Library()
  let presets = library.controller()
  library.edit = .create("Henson", in: [])
  presets.editFolder()
  library.edit = .create("Artists", in: ["Henson"])
  presets.editFolder()
  #expect(presets.error == nil && presets.folders == [["Henson"], ["Henson", "Artists"]])
  presets.editFolder()
  #expect(presets.error?.contains("already exists") == true)
  library.edit = .create("Orphan", in: ["Missing"])
  presets.editFolder()
  #expect(presets.error != nil && presets.folders.count == 2)

  library.newPreset = .init(name: "Inner", folder: ["Henson", "Artists"])
  presets.saveAs()
  let inner = presets.selection
  library.newPreset = .init(name: "Outer", folder: ["Henson"])
  presets.saveAs()
  library.newPreset = .init(name: "Top", folder: [])
  presets.saveAs()
  let top = presets.selection
  #expect(presets.error == nil && presets.entries.count == 3)

  // Another process adds a folder and a placement after launch; later edits keep both.
  let foreign = UUID()
  var external = try #require(library.savedFolders)
  try external.create("Installed", in: [])
  try external.place(foreign, in: ["Installed"])
  try library.store.saveFolders(external)

  library.edit = .rename(["Henson"], to: "Tim")
  presets.editFolder()
  #expect(presets.error == nil)
  #expect(presets.folders == [["Installed"], ["Tim"], ["Tim", "Artists"]])
  #expect(presets.entries.map(\.folder) == [[], ["Tim"], ["Tim", "Artists"]])
  #expect(library.savedFolders?.folder(of: foreign) == ["Installed"])
  library.edit = .rename(["Tim"], to: "installed")
  presets.editFolder()
  #expect(presets.error?.contains("already exists") == true)

  presets.select(inner)
  library.confirmsFolderDeletion = false
  library.edit = .delete(["Tim"])
  presets.editFolder()
  #expect(library.askedFolderDeletion == [2] && presets.entries.count == 3)
  #expect(presets.selection == inner && library.namedFiles.count == 3)

  library.confirmsFolderDeletion = true
  presets.editFolder()
  #expect(presets.error == nil && presets.selection == .defaultPreset)
  #expect(presets.folders == [["Installed"]] && presets.entries.map(\.name) == ["Top"])
  #expect(library.namedFiles.count == 1)
  #expect(library.savedFolders?.placements == [foreign: ["Installed"]])
  presets.editFolder()
  #expect(presets.error?.contains("no longer exists") == true)

  library.edit = .delete(["Installed"])
  presets.select(top)
  presets.editFolder()
  #expect(presets.error == nil && presets.folders.isEmpty && presets.selection == top)
  #expect(library.askedFolderDeletion == [2, 2])

  library.newPreset = .init(name: "Placed", folder: ["Kept"])
  library.edit = .create("Kept", in: [])
  presets.editFolder()
  presets.saveAs()
  #expect(presets.selectedFolder == ["Kept"])
  presets.delete()
  #expect(presets.error == nil && library.savedFolders?.placements.isEmpty == true)
  #expect(presets.folders == [["Kept"]])
}

@MainActor
@Test func unreadableFolderIndexIsReportedAndNeverReplaced() throws {
  let library = try Library()
  let nested = try library.write("Default", gain: 4)
  let other = try library.write("Other")
  try library.writeFolders(#"{"folders":[["Henson"]],"placements":{"broken":["Henson"]}}"#)
  let damaged = try Data(contentsOf: library.store.foldersURL)
  let presets = library.controller()
  #expect(presets.error?.contains("Preset folders are unavailable") == true)
  #expect(presets.folders.isEmpty && presets.entries.map(\.id) == [nested, other])

  presets.select(.named(nested))
  #expect(presets.selection == .named(nested) && library.audio.globals.outputGain == 4)
  library.edit = .create("New", in: [])
  presets.editFolder()
  #expect(presets.error?.contains("cannot be read") == true && presets.folders.isEmpty)
  library.newPreset = .init(name: "Flat", folder: [])
  presets.saveAs()
  #expect(presets.error == nil && presets.selectedName == "Flat")
  presets.delete()
  #expect(presets.error == nil && presets.entries.count == 2)
  #expect(try Data(contentsOf: library.store.foldersURL) == damaged)
}
