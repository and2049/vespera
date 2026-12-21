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

/// A preset library in a temporary directory with an audio controller that has no modules, so
/// rigs differ only in their global controls.
@MainActor
private final class Library {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let store: PresetStore
  let audio: AudioController
  var newPreset: PresetController.NewPreset?
  var edit: PresetController.FolderEdit?
  var askedUnsavedChanges = 0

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
        saveAs: { [unowned self] _, _ in newPreset },
        confirmDelete: { _ in true },
        importFile: { _, _ in nil },
        moveDestination: { _, _, _ in nil },
        folderEdit: { [unowned self] _ in edit },
        confirmDeleteFolder: { _, _ in true }))
    controller.restore()
    return controller
  }

  func write(_ name: String, gain: Double = 0) throws -> UUID {
    var rig = try audio.captureRig()
    rig.globals.outputGain = gain
    let id = UUID()
    try store.save(RigPreset(name: name, rig: rig), as: id)
    return id
  }

  func setOutputGain(_ gain: Double) {
    var globals = audio.globals
    globals.outputGain = gain
    audio.updateGlobals(globals)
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
@Test func unreadableFolderIndexIsReportedAndNeverReplaced() throws {
  let library = try Library()
  let nested = try library.write("Default", gain: 4)
  let other = try library.write("Other")
  try FileManager.default.createDirectory(
    at: library.store.directory, withIntermediateDirectories: true)
  try Data(#"{"folders":[["Henson"]],"placements":{"broken":["Henson"]}}"#.utf8).write(
    to: library.store.foldersURL)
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
