import AppKit
import LayoutRenderer
import SwiftUI

/// A module parameter as a `ControlKnob` shows it: the module's metadata display when it says how
/// values are shown, otherwise the raw value with two decimals.
struct ParameterReadout: KnobReadout {
  let parameter: ModuleParameter

  var range: ClosedRange<Double> { Double(parameter.minimum)...Double(parameter.maximum) }

  var step: Double {
    let span = Double(parameter.maximum - parameter.minimum)
    let steps = parameter.display.steps
    return steps >= 2 ? span / Double(steps - 1) : span / 100
  }

  func text(_ value: Double) -> String {
    if parameter.display.showsValues { return parameter.display.text(forValue: Float(value)) }
    let text = String(format: "%.2f", value)
    return text == "-0.00" ? "0.00" : text
  }

  func clamped(_ proposed: Double) -> Double? {
    guard proposed.isFinite else { return nil }
    return Double(parameter.display.nearestValue(Float(proposed)))
  }

  func value(from text: String) -> Double? {
    var parsed: Float = 0
    if parameter.display.showsValues {
      return parameter.display.parseText(text, value: &parsed) ? clamped(Double(parsed)) : nil
    }
    let number = text.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: ",", with: ".")
    return Double(number).flatMap(clamped)
  }
}

/// The values a cabinet panel shows, read from and written to the cabinet's control instance
/// through `LoadedModule`, the path native panels and host-rendered layouts use.
@MainActor
final class CabinetPanelModel: ObservableObject {
  let module: LoadedModule
  let panel: LoadedCabinetPanel
  private let parameters: [UInt32: ModuleParameter]
  @Published private(set) var values: [UInt32: Float] = [:]

  init(module: LoadedModule, panel: LoadedCabinetPanel) {
    self.module = module
    self.panel = panel
    parameters = Dictionary(uniqueKeysWithValues: module.parameters.map { ($0.id, $0) })
    refresh()
  }

  var channels: [CabinetPanelLayout.Channel] { panel.layout.channels }

  /// Reads every value the panel shows, publishing only when one changed, so that polling
  /// redraws the panel only for external changes such as MIDI or a preset load.
  func refresh() {
    var next: [UInt32: Float] = [:]
    for channel in channels {
      for id in channel.roles.values {
        next[id] = (try? module.value(id)) ?? 0
      }
    }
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

  func toggle(_ id: UInt32) { set(id, isOn(id) ? 0 : 1) }

  /// The value's place in the parameter's range, from 0 to 1.
  func fraction(_ id: UInt32) -> CGFloat {
    let parameter = parameter(id)
    let span = parameter.maximum - parameter.minimum
    return span > 0 ? CGFloat((value(id) - parameter.minimum) / span) : 0
  }

  func setFraction(_ id: UInt32, _ fraction: CGFloat) {
    let parameter = parameter(id)
    let clamped = Float(min(1, max(0, fraction)))
    set(id, parameter.minimum + clamped * (parameter.maximum - parameter.minimum))
  }

  /// The `microphones` entry nearest the channel's microphone value.
  func microphone(_ channel: CabinetPanelLayout.Channel) -> Int {
    let value = value(channel[.microphone])
    let microphones = panel.layout.microphones
    return microphones.indices.min {
      abs(microphones[$0].value - value) < abs(microphones[$1].value - value)
    }
      ?? 0
  }

  /// The microphone menu: one option per `microphones` entry, identified by its index, showing
  /// the short title and reading the full name to accessibility.
  var microphoneOptions: [SettingsOption] {
    panel.layout.microphones.enumerated().map { index, microphone in
      SettingsOption(
        id: String(index), title: microphone.title, group: microphone.group,
        accessibilityName: microphone.name, enabled: microphone.enabled)
    }
  }

  /// Chooses the next enabled microphone in menu order, stopping at either end.
  func stepMicrophone(_ direction: Int, for channel: CabinetPanelLayout.Channel) {
    let microphones = panel.layout.microphones
    var next = microphone(channel) + direction
    while microphones.indices.contains(next), !microphones[next].enabled { next += direction }
    selectMicrophone(next, for: channel)
  }

  func selectMicrophone(_ index: Int, for channel: CabinetPanelLayout.Channel) {
    let microphones = panel.layout.microphones
    guard microphones.indices.contains(index), microphones[index].enabled else { return }
    set(channel[.microphone], panel.layout.microphones[index].value)
  }

  func optionValues(_ id: UInt32) -> [Float] {
    let parameter = parameter(id)
    return CabinetPanelLayout.optionValues(
      display: parameter.display, minimum: parameter.minimum, maximum: parameter.maximum)
  }

  func options(_ id: UInt32) -> [SettingsOption] {
    let display = parameter(id).display
    return optionValues(id).enumerated().map { index, value in
      SettingsOption(id: String(index), title: display.text(forValue: value))
    }
  }

  func option(_ id: UInt32) -> Int {
    let values = optionValues(id)
    let value = value(id)
    return values.indices.min { abs(values[$0] - value) < abs(values[$1] - value) } ?? 0
  }

  func selectOption(_ index: Int, of id: UInt32) {
    let values = optionValues(id)
    guard values.indices.contains(index) else { return }
    set(id, values[index])
  }

  /// Where the channel's microphone image is drawn: a square anchored at the speaker centre less
  /// the radius, moved right by position and down by distance, and shrinking with distance.
  /// A radius of 85 reproduces the cabinets' former native panels.
  func microphoneRect(_ channel: CabinetPanelLayout.Channel) -> CGRect {
    Self.microphoneRect(
      center: channel.speakerCenter, radius: channel.speakerRadius,
      position: fraction(channel[.position]), distance: fraction(channel[.distance]))
  }

  nonisolated static func microphoneRect(
    center: CGPoint, radius: CGFloat, position: CGFloat, distance: CGFloat
  )
    -> CGRect
  {
    let side = 2 * radius * (1 - 7 / 34 * distance)
    return CGRect(
      x: center.x - radius + position * 14 / 17 * radius,
      y: center.y - radius + distance * 20 / 17 * radius, width: side, height: side)
  }
}

/// The standard host-drawn cabinet panel in the 1024 × 610 cabinet view: the cabinet artwork with
/// a microphone over each speaker, and per channel a microphone switch and model menu, position,
/// distance, level and pan knobs, a room send switch and level, an optional room distance menu,
/// and a phase button.
struct CabinetPanelView: View {
  @StateObject private var model: CabinetPanelModel
  /// The open menu's key, shared with the page so that its wheel input pauses while one is open.
  @Binding var expanded: String?

  init(module: LoadedModule, panel: LoadedCabinetPanel, expanded: Binding<String?>) {
    _model = StateObject(wrappedValue: CabinetPanelModel(module: module, panel: panel))
    _expanded = expanded
  }

  static let space = "cabinetPanel"

  /// Control geometry in cabinet view points, matching the cabinets' former native panels.
  enum Metrics {
    static let columns: [CGFloat] = [28, 824]
    static let columnWidth: CGFloat = 172
    static let switchY: CGFloat = 20
    static let switchHeight: CGFloat = 28
    static let menuY: CGFloat = 56
    static let knobRows: [CGFloat] = [112, 232]
    static let knobColumnSpacing: CGFloat = 100
    static let knobWidth: CGFloat = 72
    static let knobDiameter: CGFloat = 66
    static let captionOffset: CGFloat = 96
    static let separators: [CGFloat] = [342, 500]
    static let roomSwitchY: CGFloat = 350
    static let roomKnobY: CGFloat = 384
    /// With a room distance selector the room level knob moves to the first knob column and the
    /// selector fills the rest of the row, level with the knob's centre.
    static let roomDistanceX: CGFloat = 86
    static let roomDistanceWidth: CGFloat = 86
    static let phaseY: CGFloat = 512
    static let phaseSize = CGSize(width: 92, height: 28)
  }

  var body: some View {
    let layout = model.panel.layout
    ZStack(alignment: .topLeading) {
      Image(nsImage: model.panel.artwork)
        .resizable().interpolation(.high)
        .frame(width: layout.artworkRect.width, height: layout.artworkRect.height)
        .offset(x: layout.artworkRect.minX, y: layout.artworkRect.minY)
        .accessibilityHidden(true)
      ForEach(Metrics.columns.indices, id: \.self) { side in
        ForEach(Metrics.separators, id: \.self) { y in
          Rectangle().fill(Theme.separator)
            .frame(width: Metrics.columnWidth, height: 1)
            .offset(x: Metrics.columns[side], y: y)
            .accessibilityHidden(true)
        }
      }
      ForEach(layout.channels.indices.reversed(), id: \.self) { side in
        MicrophoneImage(model: model, side: side)
      }
      ForEach(layout.channels.indices, id: \.self) { side in
        CabinetChannelControls(
          model: model, channel: layout.channels[side], x: Metrics.columns[side],
          expanded: $expanded)
      }
    }
    .frame(
      width: CabinetPanelLayout.canvas.width, height: CabinetPanelLayout.canvas.height,
      alignment: .topLeading
    )
    .clipped()
    .coordinateSpace(name: Self.space)
    .background { CabinetPanelPolling(model: model) }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(model.module.name) microphones")
  }
}

/// One channel's microphone image, dimmed while the channel is off; dragging it sets position
/// horizontally and distance vertically on the scales it is drawn with.
private struct MicrophoneImage: View {
  @ObservedObject var model: CabinetPanelModel
  let side: Int

  private enum Drag {
    case idle
    case moving(position: CGFloat, distance: CGFloat)
  }
  @State private var drag = Drag.idle

  var body: some View {
    let channel = model.channels[side]
    let rect = model.microphoneRect(channel)
    let radius = channel.speakerRadius
    let image = model.panel.microphoneImages[model.microphone(channel)]
    let grip = 6 / 17 * radius
    ZStack {
      if let image {
        Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
          .opacity(model.isOn(channel[.active]) ? 1 : 0.3)
      }
    }
    .frame(width: rect.width, height: rect.height)
    .contentShape(Rectangle().inset(by: min(grip, rect.width / 2)))
    .gesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .named(CabinetPanelView.space))
        .onChanged { gesture in
          if case .idle = drag {
            drag = .moving(
              position: model.fraction(channel[.position]),
              distance: model.fraction(channel[.distance]))
          }
          guard case .moving(let position, let distance) = drag else { return }
          model.setFraction(
            channel[.position], position + gesture.translation.width / (14 / 17 * radius))
          model.setFraction(
            channel[.distance], distance + gesture.translation.height / (20 / 17 * radius))
        }
        .onEnded { _ in drag = .idle }
    )
    .offset(x: rect.minX, y: rect.minY)
    .help("Drag to move the microphone: across for position, down for distance")
    .accessibilityHidden(true)
  }
}

private struct CabinetChannelControls: View {
  @ObservedObject var model: CabinetPanelModel
  let channel: CabinetPanelLayout.Channel
  let x: CGFloat
  @Binding var expanded: String?

  private typealias Metrics = CabinetPanelView.Metrics

  private var name: String { channel.accessibilityName }

  var body: some View {
    let microphones = model.panel.layout.microphones
    ZStack(alignment: .topLeading) {
      PanelSwitch(
        model: model, id: channel[.active], title: channel.title, label: "\(name) microphone"
      )
      .frame(width: Metrics.columnWidth, height: Metrics.switchHeight)
      .offset(x: x, y: Metrics.switchY)
      SettingsDropdown(
        title: "\(name) microphone model",
        options: model.microphoneOptions,
        selection: Binding(
          get: { String(model.microphone(channel)) },
          set: { model.selectMicrophone(Int($0) ?? -1, for: channel) }),
        expanded: $expanded,
        helpText: microphones[model.microphone(channel)].name
      )
      .uiSize(.standard)
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: model.stepMicrophone(1, for: channel)
        case .decrement: model.stepMicrophone(-1, for: channel)
        @unknown default: break
        }
      }
      .frame(width: Metrics.columnWidth)
      .offset(x: x, y: Metrics.menuY)
      knob(.position, "POSITION", "position", column: 0, y: Metrics.knobRows[0])
      knob(.distance, "DISTANCE", "distance", column: 1, y: Metrics.knobRows[0])
      knob(.level, "LEVEL", "level", column: 0, y: Metrics.knobRows[1])
      knob(.pan, "PAN", "pan", column: 1, y: Metrics.knobRows[1])
      PanelSwitch(
        model: model, id: channel[.roomActive], title: "ROOM SEND", label: "\(name) room send"
      )
      .frame(width: 124, height: Metrics.switchHeight)
      .offset(x: x + 24, y: Metrics.roomSwitchY)
      if let distance = channel.roles[.roomDistance] {
        knob(.roomSend, "LEVEL", "room send level", column: 0, y: Metrics.roomKnobY)
        roomDistance(distance)
      } else {
        knob(.roomSend, "LEVEL", "room send level", column: 0.5, y: Metrics.roomKnobY)
      }
      PhaseButton(model: model, id: channel[.phase], label: "\(name) phase")
        .frame(width: Metrics.phaseSize.width, height: Metrics.phaseSize.height)
        .offset(x: x + (Metrics.columnWidth - Metrics.phaseSize.width) / 2, y: Metrics.phaseY)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(channel.title.capitalized)
  }

  private func roomDistance(_ id: UInt32) -> some View {
    let size = UISize.compact
    let center = Metrics.roomKnobY + 3 + Metrics.knobDiameter / 2
    let options = model.options(id)
    return ZStack(alignment: .top) {
      SettingsDropdown(
        title: "\(name) room distance",
        options: options,
        selection: Binding(
          get: { String(model.option(id)) },
          set: { model.selectOption(Int($0) ?? -1, of: id) }),
        expanded: $expanded,
        helpText: "Room microphone distance"
      )
      .uiSize(size)
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: model.selectOption(model.option(id) + 1, of: id)
        case .decrement: model.selectOption(model.option(id) - 1, of: id)
        @unknown default: break
        }
      }
      .offset(y: center - size.metrics.control_height / 2 - Metrics.roomKnobY)
      Text("DISTANCE")
        .font(Theme.font(UISize.compact.metrics.label_font_size))
        .foregroundStyle(Theme.label)
        .offset(y: Metrics.captionOffset)
        .accessibilityHidden(true)
    }
    .frame(width: Metrics.roomDistanceWidth, alignment: .top)
    .offset(x: x + Metrics.roomDistanceX, y: Metrics.roomKnobY)
  }

  private func knob(
    _ role: CabinetPanelLayout.Role, _ caption: String, _ label: String, column: CGFloat,
    y: CGFloat
  ) -> some View {
    let id = channel[role]
    let parameter = model.parameter(id)
    let left = x + column * Metrics.knobColumnSpacing
    return ZStack(alignment: .top) {
      ControlKnob(
        title: "\(name) \(label)",
        value: Binding(get: { Double(model.value(id)) }, set: { model.set(id, Float($0)) }),
        readout: ParameterReadout(parameter: parameter),
        defaultValue: Double(parameter.defaultValue),
        diameter: Metrics.knobDiameter,
        readoutFont: Theme.valueFont(UISize.standard.metrics.value_font_size),
        keyboardAdjustable: true
      )
      .padding(.top, 3)
      Text(caption)
        .font(Theme.font(UISize.compact.metrics.label_font_size))
        .foregroundStyle(Theme.label)
        .offset(y: Metrics.captionOffset)
        .accessibilityHidden(true)
    }
    .frame(width: Metrics.knobWidth + 12, alignment: .top)
    .offset(x: left - 6, y: y)
  }
}

/// A channel's on/off switch with its caption, brighter while on.
private struct PanelSwitch: View {
  @ObservedObject var model: CabinetPanelModel
  let id: UInt32
  let title: String
  let label: String

  var body: some View {
    let on = model.isOn(id)
    CompactSwitch(
      title: title, enabled: Binding(get: { on }, set: { model.set(id, $0 ? 1 : 0) }),
      spread: true
    )
    .font(Theme.font(UISize.compact.metrics.label_font_size))
    .foregroundStyle(on ? Theme.primary : Theme.secondary)
    .accessibilityLabel(label)
    .accessibilityAddTraits(.isToggle)
  }
}

/// The polarity button: filled while the channel's phase is inverted.
private struct PhaseButton: View {
  @ObservedObject var model: CabinetPanelModel
  let id: UInt32
  let label: String

  var body: some View {
    let on = model.isOn(id)
    let radius = UISize.standard.metrics.corner_radius
    Button {
      model.toggle(id)
    } label: {
      Text("Ø  PHASE")
        .font(Theme.font(UISize.compact.metrics.label_font_size + 1))
        .foregroundStyle(on ? Theme.onFill : Theme.label)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(on ? Theme.fill : Theme.inset, in: RoundedRectangle(cornerRadius: radius))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Invert the microphone's polarity")
    .accessibilityLabel(label)
    .accessibilityValue(on ? "On" : "Off")
    .accessibilityAddTraits(.isToggle)
  }
}

/// Refreshes the panel from its module while it is in a visible window, so MIDI, automation and
/// preset changes show; like `NativeModulePanel`, polling pauses while the window is hidden.
private struct CabinetPanelPolling: NSViewRepresentable {
  let model: CabinetPanelModel

  func makeNSView(context: Context) -> Poller {
    Poller(refresh: { [weak model] in model?.refresh() })
  }
  func updateNSView(_ view: Poller, context: Context) {}
  static func dismantleNSView(_ view: Poller, coordinator: ()) { view.stop() }

  final class Poller: NSView {
    enum Polling {
      case paused
      case active(Timer)
      case stopped
    }
    private(set) var polling = Polling.paused
    private let refresh: @MainActor () -> Void
    private var occlusionObserver: NSObjectProtocol?

    init(refresh: @escaping @MainActor () -> Void) {
      self.refresh = refresh
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
      occlusionObserver = nil
      if let window {
        occlusionObserver = NotificationCenter.default.addObserver(
          forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.updatePolling() }
        }
      }
      updatePolling()
    }

    func updatePolling() {
      let visible = window.map { $0.occlusionState.contains(.visible) } ?? false
      switch polling {
      case .stopped: return
      case .active(let timer) where !visible:
        timer.invalidate()
        polling = .paused
      case .paused where visible:
        refresh()
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
          MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 1 / 120
        RunLoop.main.add(timer, forMode: .default)
        polling = .active(timer)
      default: break
      }
    }

    func stop() {
      if case .active(let timer) = polling { timer.invalidate() }
      polling = .stopped
      if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
      occlusionObserver = nil
    }
  }
}
