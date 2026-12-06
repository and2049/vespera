import LayoutRenderer
import ModuleSDK
import SwiftUI

extension ModuleManifest {
  /// A Special FX module's request for host-drawn controls beside its layout artwork, so that
  /// the package ships no knob or switch images. Numbers decode as any JSON number so that
  /// validation can name a field that is out of range.
  struct ControlPanel: Codable, Equatable {
    struct Control: Codable, Equatable {
      let parameter: Double
      let title: String
    }
    let version: Int
    /// The controls from top to bottom; the controls of one row sit side by side.
    let rows: [[Control]]
  }

  /// The validated control panel declaration; parameters are checked once the module is loaded
  /// (`ControlPanelLayout.validate`).
  func controlPanelLayout() throws -> ControlPanelLayout? {
    guard let panel = controlPanel else { return nil }
    func fail(_ field: String, _ problem: String) -> AmpError {
      .message("controlPanel\(field) \(problem)")
    }
    guard category == "special-fx" else {
      throw fail("", "may only be declared by special-fx modules")
    }
    guard ui != nil else { throw fail("", "needs a ui layout for the module's artwork") }
    guard panel.version == ControlPanelLayout.version else {
      throw fail(".version", "must be \(ControlPanelLayout.version)")
    }
    guard !panel.rows.isEmpty else { throw fail(".rows", "must not be empty") }
    var seen: Set<UInt32> = []
    let rows = try panel.rows.enumerated().map { index, row in
      guard (1...ControlPanelLayout.maximumRowControls).contains(row.count) else {
        throw fail(
          ".rows[\(index)]", "must hold 1 to \(ControlPanelLayout.maximumRowControls) controls")
      }
      return try row.enumerated().map { column, control in
        let field = ".rows[\(index)][\(column)]"
        guard let id = UInt32(exactly: control.parameter) else {
          throw fail("\(field).parameter", "must be a parameter ID")
        }
        guard seen.insert(id).inserted else {
          throw fail("\(field).parameter", "repeats parameter \(id)")
        }
        let title = control.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= ControlPanelLayout.maximumTitleLength else {
          throw fail(
            "\(field).title",
            "must be 1 to \(ControlPanelLayout.maximumTitleLength) characters")
        }
        return ControlPanelLayout.Control(id: id, title: title)
      }
    }
    return ControlPanelLayout(rows: rows)
  }

  /// Rejects keys a control panel declaration does not define, which decoding would ignore.
  static func validateControlPanelKeys(_ manifest: Any) throws {
    guard let panel = (manifest as? [String: Any])?["controlPanel"] as? [String: Any] else {
      return
    }
    func check(_ object: [String: Any], _ name: String, _ allowed: [String]) throws {
      if let unknown = object.keys.sorted().first(where: { !allowed.contains($0) }) {
        throw AmpError.message("Unknown key \"\(unknown)\" in \(name)")
      }
    }
    try check(panel, "controlPanel", ["version", "rows"])
    for (index, row) in (panel["rows"] as? [Any] ?? []).enumerated() {
      for (column, control) in (row as? [Any] ?? []).enumerated() {
        guard let control = control as? [String: Any] else { continue }
        try check(control, "controlPanel.rows[\(index)][\(column)]", ["parameter", "title"])
      }
    }
  }
}

/// The controls the host draws beside a module's artwork: a switch for each parameter with two
/// values and a knob for each continuous one, sized and styled by the host alone.
struct ControlPanelLayout {
  static let version = 1
  static let maximumRowControls = 2
  static let maximumTitleLength = 16

  struct Control {
    let id: UInt32
    let title: String
  }
  let rows: [[Control]]

  static func isSwitch(_ display: VesperaParameterDisplay) -> Bool { display.steps == 2 }

  func validate(parameters: [vs_parameter_descriptor], displays: [VesperaParameterDisplay]) throws {
    for (index, row) in rows.enumerated() {
      for (column, control) in row.enumerated() {
        let field = "controlPanel.rows[\(index)][\(column)].parameter"
        guard let position = parameters.firstIndex(where: { $0.id == control.id }) else {
          throw AmpError.message(
            "\(field) names parameter \(control.id), which the module does not declare")
        }
        guard displays[position].steps == 0 || Self.isSwitch(displays[position]) else {
          throw AmpError.message(
            "\(field) parameter \(control.id) must be continuous or take two values")
        }
      }
    }
  }
}

/// The values a host-drawn panel shows, read from and written to the module's control instance
/// through `LoadedModule`, the path native panels and host-rendered layouts use.
@MainActor
class ParameterPanelModel: ObservableObject {
  let module: LoadedModule
  private let ids: [UInt32]
  private let parameters: [UInt32: ModuleParameter]
  @Published private(set) var values: [UInt32: Float] = [:]

  init(module: LoadedModule, ids: [UInt32]) {
    self.module = module
    self.ids = ids
    parameters = Dictionary(uniqueKeysWithValues: module.parameters.map { ($0.id, $0) })
    refresh()
  }

  /// Reads every value the panel shows, publishing only when one changed, so that polling
  /// redraws the panel only for external changes such as MIDI or a preset load.
  func refresh() {
    var next: [UInt32: Float] = [:]
    for id in ids { next[id] = (try? module.value(id)) ?? 0 }
    if next != values { values = next }
  }

  func parameter(_ id: UInt32) -> ModuleParameter { parameters[id]! }

  func value(_ id: UInt32) -> Float { values[id] ?? 0 }

  func isOn(_ id: UInt32) -> Bool { value(id) >= 0.5 }

  /// Sets a parameter as the module takes it; a rejected value leaves the panel showing the
  /// value the module kept.
  func set(_ id: UInt32, _ value: Float) {
    let next = parameter(id).display.nearestValue(value)
    if next != self.value(id) { try? module.setValue(id, next) }
    refresh()
  }
}

/// A module's control panel: a centred column of host switches and knobs.
struct ControlPanelView: View {
  @StateObject private var model: ParameterPanelModel
  private let layout: ControlPanelLayout

  init(module: LoadedModule, layout: ControlPanelLayout) {
    _model = StateObject(
      wrappedValue: ParameterPanelModel(
        module: module, ids: layout.rows.flatMap { $0.map(\.id) }))
    self.layout = layout
  }

  private enum Metrics {
    static let rowSpacing: CGFloat = 22
    static let columnSpacing: CGFloat = 20
    static let knobWidth: CGFloat = 84
    static let captionSpacing: CGFloat = 5
  }

  var body: some View {
    VStack(spacing: Metrics.rowSpacing) {
      ForEach(layout.rows.indices, id: \.self) { row in
        HStack(alignment: .top, spacing: Metrics.columnSpacing) {
          ForEach(layout.rows[row], id: \.id) { control in
            if ControlPanelLayout.isSwitch(model.parameter(control.id).display) {
              PanelSwitch(
                model: model, id: control.id, title: control.title,
                label: model.parameter(control.id).name, spread: false)
            } else {
              knob(control)
            }
          }
        }
      }
    }
    .fixedSize()
    .background { PanelPolling { [weak model] in model?.refresh() } }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(model.module.name) controls")
  }

  private func knob(_ control: ControlPanelLayout.Control) -> some View {
    let parameter = model.parameter(control.id)
    return VStack(spacing: Metrics.captionSpacing) {
      ControlKnob(
        title: parameter.name,
        value: Binding(
          get: { Double(model.value(control.id)) }, set: { model.set(control.id, Float($0)) }),
        readout: ParameterReadout(parameter: parameter),
        defaultValue: Double(parameter.defaultValue),
        keyboardAdjustable: true)
      Text(control.title)
        .font(Theme.font(UISize.compact.metrics.label_font_size))
        .foregroundStyle(Theme.label)
        .accessibilityHidden(true)
    }
    .frame(width: Metrics.knobWidth)
  }
}
