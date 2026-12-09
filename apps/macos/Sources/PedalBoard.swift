import ModuleSDK
import SwiftUI

enum PedalBoardLayout {
  static let pedalHeight: CGFloat = 380
  static let defaultPedal = CGSize(width: 215, height: 380)
  static let maximumWidth: CGFloat = 960
  static let pedalSpacing: CGFloat = 32
  /// The most artwork is enlarged beyond its declared size.
  static let maximumScale: CGFloat = 1.1
  static let maximumHeaderWidth: CGFloat = 320
  static let headerSpacing: CGFloat = 14
  static var headerHeight: CGFloat { UISize.standard.metrics.control_height }

  struct Frames: Equatable {
    /// The gap between adjacent spans.
    var spacing: CGFloat
    /// Each span's width: its columns and the gaps between them.
    var spans: [CGFloat]
    /// Each span's editor or placeholder size, centred in its span.
    var editors: [CGSize]
  }

  /// Frames for spans of `units` board columns showing artwork of `size` within `bounds`.
  ///
  /// Every unit is a column of the same width, set by the bounds alone: a full board of default
  /// pedals and their gaps fills the width. Artwork is normalised to `pedalHeight`, and all
  /// spans share one scale, the largest at which each artwork fits its span and the available
  /// height without exceeding `maximumScale` of its declared size. Free units count as default
  /// pedals. Never taller than bounds.
  static func frames(_ spans: [(units: Int, size: CGSize)], in bounds: CGSize) -> Frames {
    let height = max(0, bounds.height - headerHeight - headerSpacing)
    let width = max(0, min(maximumWidth, bounds.width))
    let capacity = CGFloat(PedalEditorLayout.capacity)
    let board = defaultPedal.width * capacity + pedalSpacing * (capacity - 1)
    let grid = min(maximumScale, width / board, height / pedalHeight)
    let widths = spans.map {
      (defaultPedal.width * CGFloat($0.units) + pedalSpacing * CGFloat($0.units - 1)) * grid
    }
    let normalised = spans.map { $0.size.width * pedalHeight / $0.size.height }
    let scale = spans.indices.map {
      min(widths[$0] / normalised[$0], maximumScale * spans[$0].size.height / pedalHeight)
    }
    .reduce(height / pedalHeight, min)
    return Frames(
      spacing: pedalSpacing * grid, spans: widths,
      editors: normalised.map { CGSize(width: $0 * scale, height: pedalHeight * scale) })
  }
}

struct PedalModuleBoard: View {
  @ObservedObject var catalog: PedalCatalog
  @State private var expanded: String?
  @State private var showsChain = false

  var body: some View {
    VStack(spacing: 12) {
      SignalChainSummary(catalog: catalog, showsChain: $showsChain)
      GeometryReader { geometry in
        editors(in: geometry.size)
          .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
      }
      if let error = catalog.error {
        Text(error).statusMessage().padding(.horizontal, 50).lineLimit(2)
      }
    }
    .padding(.top, 8)
    .settingsDropdownOverlay()
    .overlay(alignment: .top) {
      if showsChain {
        SignalChainOverlay(catalog: catalog) { showsChain = false }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(catalog.position.title) pedalboard")
  }

  private func editors(in bounds: CGSize) -> some View {
    let spans = catalog.editors.spans
    let units = catalog.editors.units
    let instances = spans.map { $0.id.flatMap(catalog.instance) }
    let frames = PedalBoardLayout.frames(
      spans.indices.map {
        (spans[$0].width, instances[$0]?.module.preferredViewSize ?? PedalBoardLayout.defaultPedal)
      }, in: bounds)
    return HStack(alignment: .top, spacing: frames.spacing) {
      ForEach(spans.indices, id: \.self) { index in
        VStack(spacing: PedalBoardLayout.headerSpacing) {
          SettingsDropdown(
            title: "\(catalog.position.title) editor \(units[index] + 1)",
            options: catalog.editorOptions,
            selection: Binding(
              get: { spans[index].id ?? "" },
              set: { catalog.chooseEditor($0, in: units[index]) }),
            expanded: $expanded, placeholder: "Choose an editor", surface: .raised
          )
          .frame(maxWidth: PedalBoardLayout.maximumHeaderWidth)
          .frame(height: PedalBoardLayout.headerHeight)
          if let instance = instances[index] {
            ModulePanel(module: instance.module).id(instance.id)
              .frame(width: frames.editors[index].width, height: frames.editors[index].height)
          } else {
            RoundedRectangle(cornerRadius: Theme.panelRadius + 2)
              .strokeBorder(
                Theme.borderSubtle,
                style: StrokeStyle(lineWidth: Theme.borderWidth, dash: [5, 6])
              )
              .overlay { Text("Choose an editor above").statusMessage() }
              .frame(width: frames.editors[index].width, height: frames.editors[index].height)
          }
        }
        .frame(width: frames.spans[index])
        .zIndex(Double(spans.count - index))
      }
    }
  }
}

/// The chain panel over a dimmed board, kept within the board's bounds: the list scrolls rather
/// than the panel growing past the board.
struct SignalChainOverlay: View {
  static let inset: CGFloat = 8
  @ObservedObject var catalog: PedalCatalog
  let dismiss: () -> Void

  var body: some View {
    ZStack(alignment: .top) {
      Theme.scrim.contentShape(Rectangle())
        .onTapGesture(perform: dismiss)
        .accessibilityLabel("Close signal chain")
      SignalChainPanel(catalog: catalog, dismiss: dismiss)
        .frame(width: 640)
        .padding(.vertical, Self.inset)
    }
  }
}

/// The chain in processing order, marking which instances are hidden or bypassed, so that
/// processing without a visible editor stays discoverable.
struct SignalChainSummary: View {
  @ObservedObject var catalog: PedalCatalog
  @Binding var showsChain: Bool

  var body: some View {
    let visible = Set(catalog.editors.visible)
    SignalChainBar(
      title: catalog.position.title,
      entries: catalog.chain.map {
        .init(
          id: $0.id, title: $0.title, family: $0.module.pluginFamily, bypassed: $0.bypassed,
          visible: visible.contains($0.id))
      },
      off: catalog.drafts.count, showsChain: $showsChain, show: { catalog.showEditor($0) })
  }
}

struct SignalChainPanel: View {
  @ObservedObject var catalog: PedalCatalog
  let dismiss: () -> Void
  @State private var expanded: String?

  var body: some View {
    SettingsPanel(title: "\(catalog.position.title) signal chain") {
      SettingsIconButton(systemName: "xmark", label: "Close signal chain", action: dismiss)
    } content: {
      SignalChainList(isEmpty: catalog.chain.isEmpty, hasOff: !catalog.drafts.isEmpty) {
        ForEach(Array(catalog.chain.enumerated()), id: \.element.id) { index, instance in
          row(instance, index: index)
        }
      } off: {
        ForEach(catalog.drafts) { row($0, index: nil) }
      }
      SettingsDivider()
      SettingsField(label: "Add effect") {
        SettingsDropdown(
          title: "Add \(catalog.position.title) effect", options: catalog.libraryOptions,
          selection: Binding(get: { "" }, set: { catalog.add($0) }), expanded: $expanded,
          placeholder: "Choose an installed module")
      }
      if let error = catalog.error { Text(error).statusMessage().lineLimit(3) }
    }
    .settingsDropdownOverlay()
  }

  /// A chain row at `index`, or a switched-off draft's row when `index` is nil.
  @ViewBuilder private func row(_ instance: PedalInstance, index: Int?) -> some View {
    let row = SignalChainRow(
      number: index.map { $0 + 1 }, numbered: true, title: instance.title,
      subtitle: instance.module.pluginFamily ?? "No plugin family", inChain: index != nil,
      bypassed: instance.bypassed, visible: catalog.editors.visible.contains(instance.id),
      setOn: { on in
        if index != nil || on { catalog.setBypassed(instance.id, !on) }
      },
      show: { catalog.showEditor(instance.id) },
      actions: {
        if let index {
          SettingsIconButton(systemName: "chevron.up", label: "Move \(instance.title) earlier") {
            catalog.move(instance.id, by: -1)
          }
          .disabled(index == 0)
          SettingsIconButton(systemName: "chevron.down", label: "Move \(instance.title) later") {
            catalog.move(instance.id, by: 1)
          }
          .disabled(index == catalog.chain.count - 1)
          SettingsIconButton(
            systemName: "plus.square.on.square", label: "Duplicate \(instance.title)"
          ) { catalog.duplicate(instance.id) }
        }
        SettingsIconButton(systemName: "trash", label: "Remove \(instance.title)") {
          catalog.remove(instance.id)
        }
      })
    if let index {
      row.contentShape(Rectangle())
        .draggable(instance.id) {
          Text(instance.title).padding(6).background(Theme.raised)
        }
        .dropDestination(for: String.self) { ids, _ in
          guard let id = ids.first, catalog.instance(id) != nil else { return false }
          catalog.move(id, to: index)
          return true
        }
    } else {
      row
    }
  }
}
