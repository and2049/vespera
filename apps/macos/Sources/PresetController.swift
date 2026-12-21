import Foundation

/// The preset selection and its saved baseline. Default is reserved: it is saved automatically
/// while selected and can be neither deleted nor saved explicitly. A named preset changes only
/// through Save; while its current settings differ from the saved ones it is dirty, and those
/// settings are kept beside the library so that quitting never asks and the next launch resumes
/// them, still unsaved. Named presets sit in folders, which change where a preset is listed and
/// never what it holds.
@MainActor
final class PresetController: ObservableObject {
  enum Decision { case save, discard, cancel }

  /// Questions put to the user, replaceable for tests.
  struct Prompts {
    /// Whether to save, discard or keep the unsaved changes to the named preset before another
    /// preset replaces them.
    var unsavedChanges: (String) -> Decision
    /// A name and folder for a new preset, starting from a suggestion; nil cancels.
    var saveAs: (_ suggestion: NewPreset, _ folders: [PresetFolders.Path]) -> NewPreset?
    var confirmDelete: (String) -> Bool
    /// A preset file to import and the folder to put it in, starting from a suggested folder;
    /// nil cancels.
    var importFile: (_ suggestion: PresetFolders.Path, _ folders: [PresetFolders.Path]) -> Import?
    /// The folder to move the named preset to; nil cancels.
    var moveDestination:
      (_ name: String, _ current: PresetFolders.Path, _ folders: [PresetFolders.Path])
        -> PresetFolders.Path?
    /// A change to the folders themselves; nil cancels.
    var folderEdit: (_ folders: [PresetFolders.Path]) -> FolderEdit?
    /// Whether to delete a folder together with the given number of presets inside it.
    var confirmDeleteFolder: (_ folder: PresetFolders.Path, _ presets: Int) -> Bool
  }

  struct NewPreset: Equatable {
    var name: String
    var folder: PresetFolders.Path
  }

  struct Import: Equatable {
    var file: URL
    var folder: PresetFolders.Path
  }

  enum FolderEdit: Equatable {
    case create(String, in: PresetFolders.Path)
    case rename(PresetFolders.Path, to: String)
    case delete(PresetFolders.Path)
  }

  /// What the selection's saved document holds.
  enum Baseline: Equatable {
    case saved(RigSnapshot)
    /// The saved document could not be loaded; nothing is saved automatically over it.
    case unavailable
  }

  static let autosaveDelay: TimeInterval = 0.3

  let store: PresetStore
  private let audio: AudioController
  private let prompts: Prompts
  /// Named presets in menu order.
  @Published private(set) var entries: [PresetStore.Entry] = []
  /// Every folder, parents before their children.
  @Published private(set) var folders: [PresetFolders.Path] = []
  private var index = PresetStore.FolderIndex.readable(PresetFolders())
  @Published private(set) var selection = PresetStore.Selection.defaultPreset
  @Published private(set) var dirty = false
  @Published var error: String?
  /// Information about the loaded preset that needs no action, such as module versions that
  /// differ from the ones that saved it. Replaced by each load; cleared by saving.
  @Published private(set) var notice: String?
  private(set) var baseline = Baseline.unavailable
  private var pendingEvaluation: DispatchWorkItem?
  /// The unsaved settings last written for the selection.
  private var keptUnsaved: RigSnapshot?

  init(audio: AudioController, store: PresetStore, prompts: Prompts) {
    self.audio = audio
    self.store = store
    self.prompts = prompts
    audio.onRigEdit = { [weak self] in self?.scheduleEvaluation() }
  }

  var selectedName: String {
    switch selection {
    case .defaultPreset: PresetStore.defaultName
    case .named(let id): entries.first { $0.id == id }?.name ?? PresetStore.defaultName
    }
  }

  /// The dropdown title: a named preset with unsaved changes is marked with an asterisk.
  var title: String { dirty ? "* \(selectedName)" : selectedName }
  var isDefault: Bool { selection == .defaultPreset }
  var canSave: Bool { !isDefault && dirty }

  /// The folder holding the selection; the top level for Default.
  var selectedFolder: PresetFolders.Path {
    guard case .named(let id) = selection else { return [] }
    return entries.first { $0.id == id }?.folder ?? []
  }

  /// Default first, then named presets folder by folder: the order of the dropdown and of
  /// stepping.
  var order: [PresetStore.Selection] { [.defaultPreset] + entries.map { .named($0.id) } }

  // MARK: Startup

  /// Restores the last selected preset, falling back to Default when it cannot be loaded.
  func restore() {
    index = store.loadFolders()
    folders = index.folders.folders
    let listed = store.entries(in: index)
    entries = listed.entries
    var messages = listed.failures
    if case .unreadable(let reason) = index { messages.insert(reason, at: 0) }
    let saved = store.loadSelection()
    if case .named(let id) = saved, !entries.contains(where: { $0.id == id }) {
      messages.append("The last selected preset is no longer in the library; Default was loaded.")
    }
    if case .named(let id) = saved, entries.contains(where: { $0.id == id }) {
      do {
        var unsaved: RigPreset?
        do { unsaved = try store.loadUnsaved(id) } catch {
          messages.append("Unsaved changes were lost: \(error.localizedDescription)")
        }
        try apply(try store.load(id))
        try commit(saved)
        if let unsaved {
          do {
            try apply(unsaved)
            evaluate()
          } catch {
            messages.append(
              "Could not restore the unsaved changes to \(selectedName): \(error.localizedDescription)"
            )
          }
        }
        error = messages.isEmpty ? nil : messages.joined(separator: " ")
        return
      } catch {
        messages.append("Could not restore the last preset: \(error.localizedDescription)")
      }
    }
    do {
      try loadDefault()
    } catch {
      selection = .defaultPreset
      baseline = .unavailable
      messages.append("Could not load Default: \(error.localizedDescription)")
    }
    error = messages.isEmpty ? nil : messages.joined(separator: " ")
  }

  // MARK: Selection

  func select(_ target: PresetStore.Selection) {
    guard target != selection, order.contains(target) else { return }
    guard resolveUnsavedChanges() else { return }
    do {
      switch target {
      case .defaultPreset: try loadDefault()
      case .named(let id):
        try apply(try store.load(id))
        try commit(target)
      }
      error = nil
    } catch {
      self.error = "Could not load \(name(of: target)): \(error.localizedDescription)"
    }
  }

  func step(_ direction: Int) {
    let order = order
    guard order.count > 1, let index = order.firstIndex(of: selection) else { return }
    select(order[((index + direction) % order.count + order.count) % order.count])
  }

  // MARK: Saving

  @discardableResult
  func save() -> Bool {
    guard case .named(let id) = selection, dirty else { return false }
    do {
      let current = try audio.captureRig()
      try store.save(RigPreset(name: selectedName, rig: current), as: id)
      baseline = .saved(current)
      dirty = false
      notice = nil
      error = nil
      keepUnsaved(nil)
      return true
    } catch {
      self.error = "Could not save \(selectedName): \(error.localizedDescription)"
      return false
    }
  }

  func saveAs() {
    let suggestion = NewPreset(name: isDefault ? "" : selectedName, folder: selectedFolder)
    guard let proposed = prompts.saveAs(suggestion, folders) else { return }
    do {
      let name = try PresetStore.validName(proposed.name, in: proposed.folder)
      try requireFree(name, in: proposed.folder)
      flush()
      let current = try audio.captureRig()
      let id = UUID()
      try add(RigPreset(name: name, rig: current), as: id, in: proposed.folder)
      selection = .named(id)
      baseline = .saved(current)
      dirty = false
      notice = nil
      error = nil
      persistSelection()
      keepUnsaved(nil)
    } catch {
      self.error = error.localizedDescription
    }
  }

  // MARK: Delete, reset and import

  /// Deletes the selected named preset and loads Default.
  func delete() {
    guard case .named(let id) = selection, prompts.confirmDelete(selectedName) else { return }
    pendingEvaluation?.cancel()
    do { try store.delete(id) } catch {
      self.error = error.localizedDescription
      return
    }
    let placed = entries.first { $0.id == id }?.folder.isEmpty == false
    entries.removeAll { $0.id == id }
    var failure: String?
    if placed {
      do { try editFolders { $0.forget(id) } } catch { failure = error.localizedDescription }
    }
    loadDefaultAfterDeletion()
    if let failure, error == nil { error = failure }
  }

  private func loadDefaultAfterDeletion() {
    do {
      try loadDefault()
      error = nil
    } catch {
      selection = .defaultPreset
      baseline = .unavailable
      dirty = false
      persistSelection()
      keepUnsaved(nil)
      self.error = "Could not load Default: \(error.localizedDescription)"
    }
  }

  /// Loads the saved Default into the selected named preset, which then needs Save to keep it.
  func reset() {
    guard case .named = selection else { return }
    guard resolveUnsavedChanges() else { return }
    do {
      guard let saved = try store.loadDefault() else {
        throw AmpError.message("Default has not been saved yet")
      }
      try apply(saved)
      evaluate()
      error = nil
    } catch {
      self.error = "Could not reset to Default: \(error.localizedDescription)"
    }
  }

  /// Copies a validated preset file into the chosen folder of the library, without linking to
  /// the original, and loads it. A name already in use there gets a number rather than replacing
  /// anything.
  func importPreset() {
    guard let chosen = prompts.importFile(selectedFolder, folders) else { return }
    let url = chosen.file
    let imported: RigPreset
    do {
      imported = try PresetStore.read(url)
      _ = try audio.stageRig(imported.rig)
    } catch {
      self.error = "Could not import \(url.lastPathComponent): \(error.localizedDescription)"
      return
    }
    guard resolveUnsavedChanges() else { return }
    let folder = chosen.folder
    let fileName = url.deletingPathExtension().lastPathComponent
    let base =
      (try? PresetStore.validName(imported.name, in: folder))
      ?? ((try? PresetStore.validName(fileName, in: folder)) ?? "Imported")
    let name = PresetStore.uniqueName(base, among: entries, in: folder)
    let id = UUID()
    do { try add(RigPreset(name: name, rig: imported.rig), as: id, in: folder) } catch {
      self.error = "Could not import \(url.lastPathComponent): \(error.localizedDescription)"
      return
    }
    do {
      try apply(imported)
      try commit(.named(id))
      error = nil
    } catch {
      self.error = "Imported \(name), but could not load it: \(error.localizedDescription)"
    }
  }

  // MARK: Folders

  /// Moves the selected named preset to another folder. Its file, settings and unsaved changes
  /// are untouched.
  func move() {
    guard case .named(let id) = selection, let entry = entries.first(where: { $0.id == id }),
      let folder = prompts.moveDestination(entry.name, entry.folder, folders),
      folder != entry.folder
    else { return }
    do {
      _ = try PresetStore.validName(entry.name, in: folder)
      try requireFree(entry.name, in: folder)
      try editFolders { try $0.place(id, in: folder) }
      error = nil
    } catch {
      self.error = "Could not move \(entry.name): \(error.localizedDescription)"
    }
  }

  /// Asks for a change to the folders and makes it.
  func editFolder() {
    guard let edit = prompts.folderEdit(folders) else { return }
    do {
      switch edit {
      case .create(let name, let parent): try editFolders { try $0.create(name, in: parent) }
      case .rename(let folder, let name): try editFolders { try $0.rename(folder, to: name) }
      case .delete(let folder): try deleteFolder(folder)
      }
      error = nil
    } catch {
      self.error = error.localizedDescription
    }
  }

  /// Deletes a folder, its subfolders and every preset inside them; Default is loaded when the
  /// selection was one of them.
  private func deleteFolder(_ folder: PresetFolders.Path) throws {
    guard !folder.isEmpty, folders.contains(folder) else {
      throw AmpError.message("The folder \(PresetFolders.title(folder)) no longer exists.")
    }
    let doomed = entries.filter { $0.folder.starts(with: folder) }
    guard doomed.isEmpty || prompts.confirmDeleteFolder(folder, doomed.count) else { return }
    guard case .readable = store.loadFolders() else { throw indexUnreadable }
    let losesSelection = doomed.contains { .named($0.id) == selection }
    var failure: Error?
    for entry in doomed {
      do { try store.delete(entry.id) } catch {
        failure = error
        break
      }
      entries.removeAll { $0.id == entry.id }
    }
    if failure == nil {
      do { try editFolders { $0.remove(folder) } } catch let error { failure = error }
    }
    if losesSelection, !entries.contains(where: { .named($0.id) == selection }) {
      loadDefaultAfterDeletion()
      if let failure, error == nil { error = failure.localizedDescription }
      return
    }
    if let failure { throw failure }
  }

  private var indexUnreadable: AmpError {
    .message(
      "\(PresetFolders.fileName) cannot be read, so preset folders cannot be changed. Repair or remove the file and relaunch."
    )
  }

  /// Changes the folder index as it is on disk now, so placements another process wrote since
  /// launch survive. Nothing is written when the change alters nothing.
  private func editFolders(_ change: (inout PresetFolders) throws -> Void) throws {
    let found = store.loadFolders()
    guard case .readable(let saved) = found else {
      index = found
      throw indexUnreadable
    }
    var changed = saved
    try change(&changed)
    if changed != saved { try store.saveFolders(changed) }
    index = .readable(changed)
    folders = changed.folders
    entries = PresetStore.sorted(
      entries.map {
        PresetStore.Entry(id: $0.id, name: $0.name, folder: changed.folder(of: $0.id))
      })
  }

  /// Writes a new preset and lists it in `folder`; the file is removed again if it cannot be
  /// placed there.
  private func add(_ preset: RigPreset, as id: UUID, in folder: PresetFolders.Path) throws {
    try store.save(preset, as: id)
    if !folder.isEmpty {
      do { try editFolders { try $0.place(id, in: folder) } } catch {
        try? store.delete(id)
        throw error
      }
    }
    entries = PresetStore.sorted(
      entries + [PresetStore.Entry(id: id, name: preset.name, folder: folder)])
  }

  private func requireFree(_ name: String, in folder: PresetFolders.Path) throws {
    guard
      !entries.contains(where: {
        $0.folder == folder && $0.name.caseInsensitiveCompare(name) == .orderedSame
      })
    else {
      throw AmpError.message(
        "A preset named \(name) already exists in \(PresetFolders.title(folder)).")
    }
  }

  // MARK: Change tracking

  func scheduleEvaluation() {
    pendingEvaluation?.cancel()
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated { self?.evaluate() }
    }
    pendingEvaluation = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.autosaveDelay, execute: work)
  }

  /// Runs any pending change evaluation now, saving Default when it is selected.
  func flush() {
    pendingEvaluation?.cancel()
    pendingEvaluation = nil
    evaluate()
  }

  /// Compares the current rig with the saved baseline: saves it when Default is selected,
  /// otherwise updates the dirty state.
  private func evaluate() {
    pendingEvaluation = nil
    guard case .saved(let saved) = baseline else {
      dirty = false
      return
    }
    let current: RigSnapshot
    do { current = try audio.captureRig() } catch {
      self.error = "Could not read the current settings: \(error.localizedDescription)"
      return
    }
    switch selection {
    case .defaultPreset:
      dirty = false
      guard current != saved else { return }
      do {
        try store.saveDefault(current)
        baseline = .saved(current)
        notice = nil
      } catch {
        self.error = "Could not save Default: \(error.localizedDescription)"
      }
    case .named:
      dirty = current != saved
      keepUnsaved(dirty ? current : nil)
    }
  }

  /// Keeps `rig` as the selection's unsaved settings for the next launch, or forgets any kept.
  private func keepUnsaved(_ rig: RigSnapshot?) {
    do {
      if let rig, case .named(let id) = selection {
        guard rig != keptUnsaved else { return }
        try store.saveUnsaved(RigPreset(name: selectedName, rig: rig), for: id)
        keptUnsaved = rig
      } else {
        keptUnsaved = nil
        try store.clearUnsaved()
      }
    } catch {
      self.error = error.localizedDescription
    }
  }

  /// Brings the saved state up to date before quitting: Default is saved, and a named preset's
  /// unsaved changes are kept for the next launch.
  func prepareToTerminate() { flush() }

  // MARK: Transitions

  /// Saves Default if selected, then asks about unsaved changes to a named preset. False when
  /// the user cancels or saving fails, leaving everything as it was.
  private func resolveUnsavedChanges() -> Bool {
    flush()
    guard case .named = selection, dirty else { return true }
    switch prompts.unsavedChanges(selectedName) {
    case .save: return save()
    case .discard: return true
    case .cancel: return false
    }
  }

  /// Loads the saved Default, creating it from the current settings the first time.
  private func loadDefault() throws {
    if let saved = try store.loadDefault() {
      try apply(saved)
    } else {
      try store.saveDefault(try audio.captureRig())
    }
    try commit(.defaultPreset)
  }

  /// Makes `next` the selection with the settings just loaded as its clean baseline.
  private func commit(_ next: PresetStore.Selection) throws {
    let current = try audio.captureRig()
    pendingEvaluation?.cancel()
    pendingEvaluation = nil
    selection = next
    baseline = .saved(current)
    dirty = false
    persistSelection()
    keepUnsaved(nil)
  }

  /// Loads a preset and shows its notices.
  private func apply(_ preset: RigPreset) throws {
    let notices = try audio.applyRig(preset.rig)
    notice =
      notices.isEmpty
      ? nil : "Preset notices: \(notices.joined(separator: "; "))."
  }

  private func persistSelection() {
    do { try store.saveSelection(selection) } catch {
      self.error = error.localizedDescription
    }
  }

  private func name(of selection: PresetStore.Selection) -> String {
    switch selection {
    case .defaultPreset: PresetStore.defaultName
    case .named(let id): entries.first { $0.id == id }?.name ?? "the preset"
    }
  }
}
