import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The preset header: previous/next, Delete, Save and Save As above the preset dropdown. The
/// more button swaps the buttons for Folders, Move, Import and Reset.
struct PresetControls: View {
  static let defaultOption = "default"
  static let emptyFolderPrefix = "folder:"
  static let menuTitle = "Preset"
  @ObservedObject var presets: PresetController
  @State private var expanded: String?
  @State private var showsActions = false

  /// A folder holding nothing lists one disabled row so that it can still be opened.
  static func options(
    entries: [PresetStore.Entry], folders: [PresetFolders.Path],
    title: (PresetStore.Entry) -> String = { $0.name }
  ) -> [SettingsOption] {
    func listed(in folder: PresetFolders.Path) -> [SettingsOption] {
      let inside =
        entries.filter { $0.folder == folder }.map {
          SettingsOption(id: $0.id.uuidString, title: title($0), path: $0.folder)
        }
        + folders.filter { $0.count == folder.count + 1 && $0.starts(with: folder) }
        .flatMap(listed)
      guard inside.isEmpty, !folder.isEmpty else { return inside }
      return [
        SettingsOption(
          id: emptyFolderPrefix + folder.joined(separator: "\n"), title: "No presets",
          path: folder, enabled: false)
      ]
    }
    return [SettingsOption(id: defaultOption, title: PresetStore.defaultName)] + listed(in: [])
  }

  private var options: [SettingsOption] {
    Self.options(entries: presets.entries, folders: presets.folders) { entry in
      presets.selection == .named(entry.id) ? presets.title : entry.name
    }
  }

  private var selectionID: Binding<String> {
    Binding(
      get: {
        switch presets.selection {
        case .defaultPreset: Self.defaultOption
        case .named(let id): id.uuidString
        }
      },
      set: { id in
        presets.select(UUID(uuidString: id).map { .named($0) } ?? .defaultPreset)
      })
  }

  var body: some View {
    VStack(spacing: 22) {
      HStack(spacing: 13) {
        if showsActions {
          Spacer(minLength: 8)
          action("FOLDERS", enabled: true, help: "Create, rename or delete preset folders") {
            presets.editFolder()
          }
          action(
            "MOVE", enabled: !presets.isDefault && !presets.folders.isEmpty,
            help: "Move this preset to another folder"
          ) { presets.move() }
          action("IMPORT", enabled: true, help: "Import a preset file") { presets.importPreset() }
          Rectangle().fill(Theme.separator).frame(width: 1, height: 18)
          action(
            "RESET", enabled: !presets.isDefault,
            help: "Load the saved Default into this preset; Save keeps it"
          ) { presets.reset() }
          iconButton("xmark", label: "Close preset actions") { showsActions = false }
        } else {
          iconButton(
            "arrow.left", label: "Previous preset", enabled: presets.order.count > 1
          ) { presets.step(-1) }
          Rectangle().fill(Theme.separator).frame(width: 1, height: 18)
          iconButton("arrow.right", label: "Next preset", enabled: presets.order.count > 1) {
            presets.step(1)
          }
          Spacer(minLength: 8)
          action("DELETE", enabled: !presets.isDefault, help: "Delete this preset") {
            presets.delete()
          }
          action("SAVE", enabled: presets.canSave, help: "Save changes to this preset") {
            presets.save()
          }
          action("SAVE AS…", enabled: true, help: "Save the current settings as a new preset") {
            presets.saveAs()
          }
          iconButton("ellipsis", label: "More preset actions", rotated: true) {
            showsActions = true
          }
        }
      }
      .frame(height: 18)

      SettingsDropdown(
        title: Self.menuTitle, options: options, selection: selectionID, expanded: $expanded,
        placeholder: PresetStore.defaultName, surface: .raised,
        menu: .cascade(heading: "PRESETS")
      )
      .uiSize(.standard)
      .padding(.vertical, 3)
      .frame(height: 42)
    }
    .overlay(alignment: .bottomLeading) {
      if let error = presets.error {
        Text(error).statusMessage().foregroundStyle(Theme.warning)
          .lineLimit(1).truncationMode(.tail)
          .help(error)
          .offset(y: 16)
          .accessibilityLabel("Preset error: \(error)")
      } else if let notice = presets.notice {
        Text(notice).statusMessage()
          .lineLimit(1).truncationMode(.tail)
          .help(notice)
          .offset(y: 16)
          .accessibilityLabel("Preset notice: \(notice)")
      }
    }
  }

  private func action(
    _ title: String, enabled: Bool, help: String, perform: @escaping () -> Void
  ) -> some View {
    Button(title, action: perform)
      .buttonStyle(.plain)
      .foregroundStyle(enabled ? Theme.primary : Theme.muted)
      .disabled(!enabled)
      .help(help)
      .accessibilityLabel(title.capitalized)
  }

  private func iconButton(
    _ symbol: String, label: String, enabled: Bool = true, rotated: Bool = false,
    perform: @escaping () -> Void
  ) -> some View {
    Button(action: perform) {
      Image(systemName: symbol)
        .rotationEffect(.degrees(rotated ? 90 : 0))
        .frame(minWidth: 14, minHeight: 18)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .foregroundStyle(enabled ? Theme.primary : Theme.muted)
    .disabled(!enabled)
    .help(label)
    .accessibilityLabel(label)
  }
}

extension PresetController.Prompts {
  /// Modal AppKit alerts and the open panel.
  @MainActor static let standard = PresetController.Prompts(
    unsavedChanges: { name in
      let alert = NSAlert()
      alert.messageText = "Save changes to “\(name)”?"
      alert.informativeText = "Your changes to this preset are lost if you discard them."
      alert.addButton(withTitle: "Save")
      alert.addButton(withTitle: "Cancel")
      alert.addButton(withTitle: "Discard")
      switch alert.runModal() {
      case .alertFirstButtonReturn: return .save
      case .alertThirdButtonReturn: return .discard
      default: return .cancel
      }
    },
    saveAs: { suggestion, folders in
      let alert = NSAlert()
      alert.messageText = "Save Preset As"
      alert.informativeText =
        folders.isEmpty ? "Name the new preset." : "Name the new preset and choose its folder."
      let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
      field.stringValue = suggestion.name
      let picker = FolderPicker(folders: folders, selected: suggestion.folder)
      alert.accessoryView = folders.isEmpty ? field : PromptForm.stack([field, picker.button])
      alert.addButton(withTitle: "Save")
      alert.addButton(withTitle: "Cancel")
      alert.window.initialFirstResponder = field
      guard alert.runModal() == .alertFirstButtonReturn else { return nil }
      return .init(name: field.stringValue, folder: picker.folder)
    },
    confirmDelete: { name in
      let alert = NSAlert()
      alert.messageText = "Delete “\(name)”?"
      alert.informativeText = "The preset file is removed. Default is loaded instead."
      alert.addButton(withTitle: "Delete")
      alert.addButton(withTitle: "Cancel")
      alert.buttons.first?.hasDestructiveAction = true
      return alert.runModal() == .alertFirstButtonReturn
    },
    importFile: { suggestion, folders in
      let panel = NSOpenPanel()
      panel.title = "Import Preset"
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = false
      panel.allowedContentTypes =
        [UTType(filenameExtension: RigPreset.fileExtension), .json].compactMap { $0 }
      let picker = FolderPicker(folders: folders, selected: suggestion)
      if !folders.isEmpty {
        panel.accessoryView = PromptForm.row("Import into:", picker.button)
        panel.isAccessoryViewDisclosed = true
      }
      guard panel.runModal() == .OK, let url = panel.url else { return nil }
      return .init(file: url, folder: picker.folder)
    },
    moveDestination: { name, current, folders in
      let alert = NSAlert()
      alert.messageText = "Move “\(name)”"
      alert.informativeText = "Choose the folder to move this preset to."
      let picker = FolderPicker(folders: folders, selected: current)
      alert.accessoryView = picker.button
      alert.addButton(withTitle: "Move")
      alert.addButton(withTitle: "Cancel")
      return alert.runModal() == .alertFirstButtonReturn ? picker.folder : nil
    },
    folderEdit: { folders in FolderEditForm(folders: folders).run() },
    confirmDeleteFolder: { folder, presets in
      let alert = NSAlert()
      alert.messageText = "Delete the folder “\(PresetFolders.title(folder))”?"
      alert.informativeText =
        "The \(presets == 1 ? "preset" : "\(presets) presets") inside it \(presets == 1 ? "is" : "are") deleted too. This cannot be undone."
      alert.addButton(withTitle: "Delete")
      alert.addButton(withTitle: "Cancel")
      alert.buttons.first?.hasDestructiveAction = true
      return alert.runModal() == .alertFirstButtonReturn
    })
}

@MainActor
private enum PromptForm {
  static let width: CGFloat = 260

  static func stack(_ views: [NSView]) -> NSView {
    let stack = NSStackView(views: views)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 8
    for view in views {
      view.translatesAutoresizingMaskIntoConstraints = false
      view.widthAnchor.constraint(equalToConstant: width).isActive = true
    }
    stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
    return stack
  }

  static func row(_ label: String, _ control: NSView) -> NSView {
    let row = NSStackView(views: [NSTextField(labelWithString: label), control])
    row.orientation = .horizontal
    row.spacing = 8
    row.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
    row.frame = NSRect(origin: .zero, size: row.fittingSize)
    return row
  }
}

/// A pop-up button listing the top level and every folder by its full path.
@MainActor
private final class FolderPicker {
  let button = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: PromptForm.width, height: 26))
  private var choices: [PresetFolders.Path] = []

  init(folders: [PresetFolders.Path], selected: PresetFolders.Path, topLevel: Bool = true) {
    show(folders, selected: selected, topLevel: topLevel)
  }

  var folder: PresetFolders.Path {
    choices.indices.contains(button.indexOfSelectedItem) ? choices[button.indexOfSelectedItem] : []
  }

  func show(_ folders: [PresetFolders.Path], selected: PresetFolders.Path, topLevel: Bool) {
    choices = (topLevel ? [[]] : []) + folders
    button.removeAllItems()
    // Items are added through the menu because a pop-up button drops repeated titles.
    for choice in choices {
      button.menu?.addItem(
        NSMenuItem(title: PresetFolders.title(choice), action: nil, keyEquivalent: ""))
    }
    button.selectItem(at: choices.firstIndex(of: selected) ?? 0)
    button.setAccessibilityLabel("Folder")
  }
}

/// The folder management alert: one of New, Rename or Delete, the folder it applies to and,
/// except for Delete, a name.
@MainActor
private final class FolderEditForm: NSObject {
  private enum Action: Int, CaseIterable {
    case create, rename, delete

    var title: String {
      switch self {
      case .create: "New Folder"
      case .rename: "Rename Folder"
      case .delete: "Delete Folder"
      }
    }
  }

  private let folders: [PresetFolders.Path]
  private let actions = NSPopUpButton(
    frame: NSRect(x: 0, y: 0, width: PromptForm.width, height: 26))
  private let picker: FolderPicker
  private let name = NSTextField(frame: NSRect(x: 0, y: 0, width: PromptForm.width, height: 24))

  init(folders: [PresetFolders.Path]) {
    self.folders = folders
    picker = FolderPicker(folders: folders, selected: [])
    super.init()
    actions.addItems(withTitles: Action.allCases.map(\.title))
    actions.autoenablesItems = false
    for action in [Action.rename, .delete] {
      actions.item(at: action.rawValue)?.isEnabled = !folders.isEmpty
    }
    actions.setAccessibilityLabel("Folder action")
    actions.target = self
    actions.action = #selector(actionChanged)
    picker.button.target = self
    picker.button.action = #selector(folderChanged)
    name.placeholderString = "Folder name"
    actionChanged()
  }

  private var action: Action { Action(rawValue: actions.indexOfSelectedItem) ?? .create }

  @objc private func actionChanged() {
    let chosen = picker.folder
    picker.show(folders, selected: chosen, topLevel: action == .create)
    name.isEnabled = action != .delete
    folderChanged()
  }

  @objc private func folderChanged() {
    if action == .rename { name.stringValue = picker.folder.last ?? "" }
  }

  func run() -> PresetController.FolderEdit? {
    let alert = NSAlert()
    alert.messageText = "Preset Folders"
    alert.informativeText =
      "A new folder is created inside the chosen folder. Deleting a folder deletes the presets inside it."
    alert.accessoryView = PromptForm.stack([actions, picker.button, name])
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = name
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    switch action {
    case .create: return .create(name.stringValue, in: picker.folder)
    case .rename: return .rename(picker.folder, to: name.stringValue)
    case .delete: return .delete(picker.folder)
    }
  }
}
