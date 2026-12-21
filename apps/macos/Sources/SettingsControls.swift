import SwiftUI

struct SettingsOption: Identifiable, Equatable {
  let id: String
  let title: String
  /// The groups the option sits in, outermost first. Options sharing a group are reached through
  /// one expandable menu row; an option with no path is listed at the top level.
  let path: [String]
  /// What accessibility reads for the option when `title` is an abbreviation.
  let accessibilityName: String?
  /// A disabled option is listed, and shown when it is the selection, but cannot be chosen.
  let enabled: Bool

  init(
    id: String, title: String, group: String? = nil, path: [String] = [],
    accessibilityName: String? = nil, enabled: Bool = true
  ) {
    self.id = id
    self.title = title
    self.accessibilityName = accessibilityName
    self.enabled = enabled
    self.path = ((group.map { [$0] } ?? []) + path)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
  }

  /// The option's groups as one phrase, or nil at the top level.
  var groupTitle: String? { path.isEmpty ? nil : path.joined(separator: " / ") }
}

enum SettingsMenuLevel: Equatable {
  case root
  /// A group by its path, outermost first.
  case group([String])

  init(_ path: [String]) { self = path.isEmpty ? .root : .group(path) }

  var path: [String] {
    if case .group(let path) = self { return path }
    return []
  }

  var parent: SettingsMenuLevel { SettingsMenuLevel(Array(path.dropLast())) }
}

enum SettingsMenuRow: Identifiable, Equatable {
  case back(group: String)
  case group(String, count: Int, selected: SettingsOption?)
  case option(SettingsOption)

  enum ID: Hashable {
    case back
    case group(String)
    case option(String)
  }

  var id: ID {
    switch self {
    case .back: .back
    case .group(let name, _, _): .group(name)
    case .option(let option): .option(option.id)
    }
  }
}

/// How a dropdown's menu shows grouped options.
enum SettingsMenuStyle: Equatable {
  /// One list: opening a group replaces it with the group's contents and a back row.
  case drillIn
  /// Every opened group is listed in its own panel beside its row, with the top level under an
  /// optional heading.
  case cascade(heading: String?)
}

enum SettingsMenuAction: Equatable {
  case choose(String)
  case show(SettingsMenuLevel)
}

/// Menu structure for a dropdown. At each level the options of that level are listed directly
/// and deeper options beneath one row per group, in the order each first appears in `options`.
struct SettingsMenuContent {
  let options: [SettingsOption]
  let selection: String

  var grouped: Bool { options.contains { !$0.path.isEmpty } }

  func resolved(_ level: SettingsMenuLevel) -> SettingsMenuLevel {
    options.contains { $0.path.starts(with: level.path) } ? level : .root
  }

  func rows(at level: SettingsMenuLevel) -> [SettingsMenuRow] {
    let path = resolved(level).path
    var listed = Set<String>()
    let back = path.last.map { [SettingsMenuRow.back(group: $0)] } ?? []
    return back
      + options.compactMap { option in
        guard option.path.starts(with: path) else { return nil }
        guard option.path.count > path.count else { return .option(option) }
        let group = option.path[path.count]
        guard listed.insert(group).inserted else { return nil }
        let members = options.filter { $0.path.starts(with: path + [group]) }
        return .group(
          group, count: members.count, selected: members.first { $0.id == selection })
      }
  }

  var maximumRowCount: Int {
    var levels = [SettingsMenuLevel.root]
    for option in options {
      for depth in option.path.indices {
        let level = SettingsMenuLevel.group(Array(option.path[...depth]))
        if !levels.contains(level) { levels.append(level) }
      }
    }
    return levels.map { rows(at: $0).count }.max() ?? 0
  }

  /// The row highlighted on showing `level`: the group just left, otherwise the row holding
  /// the selection, otherwise the first option of a group.
  func initialHighlight(at level: SettingsMenuLevel, from previous: SettingsMenuLevel? = nil)
    -> SettingsMenuRow.ID?
  {
    let rows = rows(at: level)
    if let previous, previous != .root, previous.parent == resolved(level),
      let name = previous.path.last, rows.contains(where: { $0.id == .group(name) })
    {
      return .group(name)
    }
    if let row = rows.first(where: { $0.holdsSelection(selection) }) { return row.id }
    guard case .group = resolved(level) else { return nil }
    return rows.first { $0.id != .back }?.id
  }

  /// The next row in `direction` that can be activated; at either end the highlight stays.
  func highlight(
    after current: SettingsMenuRow.ID?, moving direction: Int, at level: SettingsMenuLevel
  ) -> SettingsMenuRow.ID? {
    let rows = rows(at: level)
    guard let index = rows.firstIndex(where: { $0.id == current }) else {
      return (direction > 0 ? rows.first(where: \.enabled) : rows.last(where: \.enabled))?.id
    }
    var next = index + direction
    while rows.indices.contains(next), !rows[next].enabled { next += direction }
    return rows.indices.contains(next) ? rows[next].id : rows[index].id
  }

  func action(for id: SettingsMenuRow.ID, at level: SettingsMenuLevel) -> SettingsMenuAction? {
    guard let row = rows(at: level).first(where: { $0.id == id }), row.enabled else { return nil }
    let level = resolved(level)
    switch row {
    case .back: return .show(level.parent)
    case .group(let name, _, _): return .show(.group(level.path + [name]))
    case .option(let option): return .choose(option.id)
    }
  }
}

extension SettingsMenuRow {
  /// Whether activating the row does anything: every row except a disabled option.
  var enabled: Bool {
    if case .option(let option) = self { return option.enabled }
    return true
  }

  fileprivate func holdsSelection(_ selection: String) -> Bool {
    switch self {
    case .back: false
    case .group(_, _, let selected): selected != nil
    case .option(let option): option.id == selection
    }
  }
}

private struct DropdownAnchor {
  let key: String
  let bounds: Anchor<CGRect>
  let options: [SettingsOption]
  let selection: String
  let size: UISize
  let browse: Bool
  let menu: SettingsMenuStyle
  let choose: (String) -> Void
  let dismiss: () -> Void
}

private struct DropdownPreference: PreferenceKey {
  static var defaultValue: [DropdownAnchor] { [] }
  static func reduce(value: inout [DropdownAnchor], nextValue: () -> [DropdownAnchor]) {
    value.append(contentsOf: nextValue())
  }
}

struct SettingsPanel<Trailing: View, Content: View>: View {
  let title: String
  @ViewBuilder var trailing: Trailing
  @ViewBuilder var content: Content
  @Environment(\.uiSize) private var size

  var body: some View {
    let metrics = size.metrics
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: metrics.label_gap) {
        Text(title).font(Theme.font(metrics.title_font_size)).foregroundStyle(Theme.primary)
        Spacer(minLength: metrics.field_gap)
        trailing
      }
      .padding(.horizontal, metrics.panel_padding)
      .padding(.vertical, metrics.stack_spacing)
      .background(Theme.header)
      VStack(alignment: .leading, spacing: metrics.stack_spacing) { content }
        .padding(metrics.panel_padding)
    }
    .font(Theme.font(metrics.font_size))
    .foregroundStyle(Theme.label)
    .background(Theme.panel)
    .clipShape(RoundedRectangle(cornerRadius: Theme.panelRadius))
    .overlay {
      RoundedRectangle(cornerRadius: Theme.panelRadius)
        .strokeBorder(Theme.border, lineWidth: Theme.borderWidth)
    }
  }
}

extension SettingsPanel where Trailing == EmptyView {
  init(title: String, @ViewBuilder content: () -> Content) {
    self.init(title: title, trailing: { EmptyView() }, content: content)
  }
}

struct SettingsField<Content: View>: View {
  let label: String
  @ViewBuilder var content: Content
  @Environment(\.uiSize) private var size

  var body: some View {
    VStack(alignment: .leading, spacing: size.metrics.label_gap) {
      SettingsLabel(label)
      content
    }
  }
}

struct SettingsLabel: View {
  let text: String
  @Environment(\.uiSize) private var size

  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text).font(Theme.font(size.metrics.label_font_size)).foregroundStyle(Theme.label)
      .lineLimit(1)
  }
}

struct SettingsDivider: View {
  var body: some View { Rectangle().fill(Theme.divider).frame(height: 1) }
}

/// Inset cell for read-only values and empty table cells.
struct SettingsCell<Content: View>: View {
  var placeholder = false
  @ViewBuilder var content: Content
  @Environment(\.uiSize) private var size

  var body: some View {
    let metrics = size.metrics
    content
      .lineLimit(1).truncationMode(.middle)
      .foregroundStyle(Theme.primary)
      .padding(.horizontal, metrics.horizontal_padding)
      .frame(maxWidth: .infinity, minHeight: metrics.control_height, alignment: .leading)
      .background(
        placeholder ? Theme.placeholder : Theme.inset,
        in: RoundedRectangle(cornerRadius: metrics.corner_radius))
  }
}

struct SettingsEmptyCell: View {
  @Environment(\.uiSize) private var size

  var body: some View {
    RoundedRectangle(cornerRadius: size.metrics.corner_radius).fill(Theme.placeholder)
      .frame(height: size.metrics.control_height)
      .accessibilityHidden(true)
  }
}

struct SettingsDropdown: View {
  /// `raised` matches the preset selector for dropdowns placed on dark boards rather than panels.
  enum Surface {
    case inset
    case raised
  }

  let title: String
  let options: [SettingsOption]
  @Binding var selection: String
  @Binding var expanded: String?
  var placeholder = "Select device"
  var surface = Surface.inset
  var browse = false
  var menu = SettingsMenuStyle.drillIn
  var helpText: String?
  @Environment(\.uiSize) private var size
  @Environment(\.isEnabled) private var enabled
  @State private var hovered = false

  var body: some View {
    let metrics = size.metrics
    let open = expanded == title
    let selected = options.first { $0.id == selection }
    Button {
      expanded = open ? nil : title
    } label: {
      if browse {
        CarouselControlIcon(name: "browse")
          .opacity(hovered || open ? 1 : 0.7)
      } else {
        HStack(spacing: 0) {
          Text(selected?.title ?? placeholder)
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: open ? "chevron.up" : "chevron.down")
            .font(Theme.chevronFont(metrics))
            .foregroundStyle(Theme.secondary)
            .frame(width: size.dropdownAccessoryWidth - metrics.horizontal_padding)
        }
        .font(Theme.font(metrics.font_size))
        .foregroundStyle(Theme.primary)
        .padding(.leading, metrics.horizontal_padding)
        .padding(.trailing, metrics.horizontal_padding)
        .frame(height: metrics.control_height)
        .background(
          fill(active: enabled && (hovered || open)),
          in: RoundedRectangle(cornerRadius: metrics.corner_radius)
        )
        .overlay {
          RoundedRectangle(cornerRadius: metrics.corner_radius)
            .strokeBorder(
              Theme.borderHover.opacity(enabled && (hovered || open) ? 1 : 0),
              lineWidth: Theme.borderWidth)
        }
        .contentShape(Rectangle())
      }
    }
    .buttonStyle(FocusRingButtonStyle(radius: metrics.corner_radius))
    .disabled(options.isEmpty)
    .opacity(enabled && !options.isEmpty ? 1 : Theme.disabledOpacity)
    .onHover { hovered = $0 }
    .accessibilityLabel(title)
    .accessibilityValue(
      selected.map { option in
        option.accessibilityName ?? option.groupTitle.map { "\(option.title), \($0)" }
          ?? option.title
      } ?? "No selection"
    )
    .help(
      helpText
        ?? selected.flatMap { option in option.groupTitle.map { "\($0) — \(option.title)" } }
        ?? ""
    )
    .anchorPreference(key: DropdownPreference.self, value: .bounds) { anchor in
      open
        ? [
          DropdownAnchor(
            key: title, bounds: anchor, options: options, selection: selection, size: size,
            browse: browse, menu: menu,
            choose: {
              selection = $0
              expanded = nil
            }, dismiss: { expanded = nil })
        ] : []
    }
  }

  private func fill(active: Bool) -> Color {
    switch surface {
    case .inset: active ? Theme.insetHover : Theme.inset
    case .raised: active ? Theme.track : Theme.raised
    }
  }
}

private struct FocusRingButtonStyle: ButtonStyle {
  let radius: CGFloat
  @Environment(\.isFocused) private var focused

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(configuration.isPressed ? Theme.pressedOpacity : 1)
      .focusRing(focused, radius: radius)
  }
}

extension View {
  func settingsDropdownOverlay() -> some View {
    overlayPreferenceValue(DropdownPreference.self) { anchors in
      GeometryReader { geometry in
        if let dropdown = anchors.first {
          Color.clear
            .contentShape(Rectangle())
            .onTapGesture { dropdown.dismiss() }
            .accessibilityLabel("Dismiss menu")
          switch dropdown.menu {
          case .drillIn:
            SettingsDropdownMenu(
              dropdown: dropdown, bounds: geometry[dropdown.bounds], container: geometry.size
            )
            .id(dropdown.key)
          case .cascade(let heading):
            SettingsCascadeMenu(
              dropdown: dropdown, heading: heading, bounds: geometry[dropdown.bounds],
              container: geometry.size
            )
            .id(dropdown.key)
          }
        }
      }
    }
    // Menus open in the nearest overlay only, so nested overlays never show one menu twice.
    .transformPreference(DropdownPreference.self) { $0.removeAll() }
  }
}

/// Grouped menus may extend past a narrow dropdown so that group names remain readable.
private let groupedMenuMinimumWidth: CGFloat = 240

private struct SettingsDropdownMenu: View {
  let dropdown: DropdownAnchor
  let bounds: CGRect
  let container: CGSize
  @State private var level = SettingsMenuLevel.root
  @State private var highlighted: SettingsMenuRow.ID?
  @FocusState private var focused: Bool

  private var content: SettingsMenuContent {
    SettingsMenuContent(options: dropdown.options, selection: dropdown.selection)
  }

  private func menuHeight(rows: Int) -> CGFloat {
    min(
      CGFloat(rows) * CGFloat(dropdown.size.metrics.menu_row_height) + 2 * Theme.menuInset,
      Theme.menuMaxHeight)
  }

  var body: some View {
    let size = dropdown.size
    let metrics = size.metrics
    let radius = metrics.corner_radius + 1
    let content = content
    let rows = content.rows(at: level)
    let height = menuHeight(rows: rows.count)
    let below = bounds.maxY + Theme.menuOffset
    let opensBelow =
      !dropdown.browse
      && below + menuHeight(rows: content.maximumRowCount)
        <= container.height - 2 * Theme.menuOffset
    let y =
      opensBelow ? below : max(2 * Theme.menuOffset, bounds.minY - height - Theme.menuOffset)
    let width =
      content.grouped || dropdown.browse
      ? min(max(bounds.width, groupedMenuMinimumWidth), container.width - 2 * Theme.menuOffset)
      : bounds.width
    let anchorX = dropdown.browse ? bounds.maxX - width : bounds.minX
    let x =
      content.grouped || dropdown.browse
      ? max(Theme.menuOffset, min(anchorX, container.width - Theme.menuOffset - width))
      : bounds.minX
    ScrollViewReader { proxy in
      ScrollView {
        VStack(spacing: 0) {
          ForEach(rows) { row in
            Button {
              activate(row.id)
            } label: {
              label(row, size: size)
                .padding(.leading, metrics.horizontal_padding - Theme.menuInset)
                .frame(height: metrics.menu_row_height)
                .background(
                  highlighted == row.id ? Theme.highlight : Color.clear,
                  in: RoundedRectangle(cornerRadius: metrics.corner_radius - 2)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!row.enabled)
            .modifier(MenuRowAccessibility(row: row, selection: dropdown.selection))
            .onHover { if $0, row.enabled { highlighted = row.id } }
            .id(row.id)
          }
        }.padding(Theme.menuInset)
      }
      .onAppear {
        highlighted = content.initialHighlight(at: level)
        focused = true
        if let highlighted { proxy.scrollTo(highlighted, anchor: .center) }
      }
      .onChange(of: highlighted) { _, value in
        if let value { proxy.scrollTo(value) }
      }
    }
    .font(Theme.font(metrics.font_size))
    .background(Theme.inset, in: RoundedRectangle(cornerRadius: radius))
    .overlay {
      RoundedRectangle(cornerRadius: radius).strokeBorder(
        Theme.border, lineWidth: Theme.borderWidth)
    }
    .focusable().focusEffectDisabled().focused($focused)
    .onKeyPress(.escape) {
      dropdown.dismiss()
      return .handled
    }
    .onKeyPress(.upArrow) {
      highlighted = content.highlight(after: highlighted, moving: -1, at: level)
      return .handled
    }
    .onKeyPress(.downArrow) {
      highlighted = content.highlight(after: highlighted, moving: 1, at: level)
      return .handled
    }
    .onKeyPress(.rightArrow) {
      guard case .group? = highlighted else { return .ignored }
      activate(highlighted)
      return .handled
    }
    .onKeyPress(.leftArrow) {
      guard case .group = level else { return .ignored }
      activate(.back)
      return .handled
    }
    .onKeyPress(.return) {
      activate(highlighted)
      return .handled
    }
    .onKeyPress(.space) {
      activate(highlighted)
      return .handled
    }
    .onKeyPress(.tab) {
      dropdown.dismiss()
      return .ignored
    }
    .frame(width: width, height: height)
    .offset(x: x, y: y)
  }

  @ViewBuilder
  private func label(_ row: SettingsMenuRow, size: UISize) -> some View {
    let metrics = size.metrics
    let chevron = Theme.chevronFont(metrics)
    switch row {
    case .back(let group):
      HStack(spacing: 0) {
        Image(systemName: "chevron.left").font(chevron)
          .frame(width: metrics.checkbox_size, alignment: .leading)
        Text(group).lineLimit(1).truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .foregroundStyle(Theme.secondary)
      .padding(.trailing, metrics.horizontal_padding - Theme.menuInset)
    case .group(let name, _, let selected):
      HStack(spacing: 0) {
        Text(name).lineLimit(1).truncationMode(.tail)
          .foregroundStyle(selected == nil ? Theme.label : Theme.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
        if selected != nil {
          CheckMark().fill(Theme.fill)
            .frame(width: metrics.checkbox_size, height: metrics.checkbox_size)
        }
        Image(systemName: "chevron.right").font(chevron)
          .foregroundStyle(Theme.secondary)
          .frame(width: size.dropdownAccessoryWidth)
      }
    case .option(let option):
      let selected = option.id == dropdown.selection
      HStack(spacing: 0) {
        Text(option.title).lineLimit(1).truncationMode(.tail)
          .foregroundStyle(!option.enabled ? Theme.muted : selected ? Theme.primary : Theme.label)
          .frame(maxWidth: .infinity, alignment: .leading)
        CheckMark().fill(Theme.fill)
          .frame(width: metrics.checkbox_size, height: metrics.checkbox_size)
          .opacity(selected ? 1 : 0)
          .frame(width: size.dropdownAccessoryWidth)
      }
    }
  }

  private func activate(_ id: SettingsMenuRow.ID?) {
    guard let id, let action = content.action(for: id, at: level) else { return }
    switch action {
    case .choose(let option):
      dropdown.choose(option)
    case .show(let next):
      let previous = level
      level = next
      highlighted = content.initialHighlight(at: next, from: previous)
    }
  }
}

private let cascadePanelWidth: CGFloat = 300
private let cascadePanelGap: CGFloat = 2
/// How long the pointer rests on another row before an open group gives way, so that it can
/// cross neighbouring rows on its way into the group's panel.
private let cascadeHoverDelay: TimeInterval = 0.2

/// Where each group row currently is, in the cascade menu's coordinate space.
private struct CascadeRowFrames: PreferenceKey {
  struct Key: Hashable {
    let depth: Int
    let group: String
  }

  static var defaultValue: [Key: CGRect] { [:] }
  static func reduce(value: inout [Key: CGRect], nextValue: () -> [Key: CGRect]) {
    value.merge(nextValue()) { $1 }
  }
}

/// A menu whose groups open in panels of their own: the top level below the dropdown, and each
/// opened group beside the row that opened it.
private struct SettingsCascadeMenu: View {
  /// An opened group and where its row was when it opened.
  struct Opened: Equatable {
    let name: String
    let row: CGRect
  }

  struct Cursor: Equatable {
    var depth: Int
    var row: SettingsMenuRow.ID
  }

  struct Panel {
    let rows: [SettingsMenuRow]
    let frame: CGRect
  }

  /// Row frames are read when a group opens; holding them outside view state keeps scrolling
  /// from redrawing the menu.
  final class RowFrames: @unchecked Sendable {
    var values: [CascadeRowFrames.Key: CGRect] = [:]
  }

  static let space = "settings-cascade-menu"

  let dropdown: DropdownAnchor
  let heading: String?
  let bounds: CGRect
  let container: CGSize
  @State private var opened: [Opened] = []
  @State private var cursor: Cursor?
  @State private var frames = RowFrames()
  @State private var pendingHover: DispatchWorkItem?
  @FocusState private var focused: Bool

  private var content: SettingsMenuContent {
    SettingsMenuContent(options: dropdown.options, selection: dropdown.selection)
  }

  private var rowHeight: CGFloat { CGFloat(dropdown.size.metrics.menu_row_height) }
  private var headingHeight: CGFloat { heading == nil ? 0 : rowHeight + 1 }

  private func rows(at depth: Int) -> [SettingsMenuRow]? {
    rows(in: opened.prefix(depth).map(\.name))
  }

  private func rows(in path: [String]) -> [SettingsMenuRow]? {
    let level = SettingsMenuLevel(path)
    let content = content
    guard content.resolved(level) == level else { return nil }
    return content.rows(at: level).filter { $0.id != .back }
  }

  /// The top level hangs below the dropdown. Each group's panel starts level with its row and
  /// moves up as far as it must to fit the window. Panels run rightwards until one does not
  /// fit, then leftwards, so that a panel covers its parent only when neither side has room.
  private var panels: [Panel] {
    let margin = Theme.menuOffset
    var result: [Panel] = []
    var rightwards = true
    for depth in 0...opened.count {
      guard let rows = rows(at: depth) else { break }
      let wanted = CGFloat(rows.count) * rowHeight + 2 * Theme.menuInset
      guard let parent = result.last?.frame else {
        let width = min(
          max(bounds.width, groupedMenuMinimumWidth), container.width - 2 * margin)
        let x = max(margin, min(bounds.minX, container.width - margin - width))
        let y = bounds.maxY + margin
        let height = min(wanted + headingHeight, max(0, container.height - margin - y))
        result.append(Panel(rows: rows, frame: CGRect(x: x, y: y, width: width, height: height)))
        continue
      }
      let width = min(cascadePanelWidth, container.width - 2 * margin)
      let height = min(wanted, container.height - 2 * margin)
      let right = parent.maxX + cascadePanelGap
      let left = parent.minX - cascadePanelGap - width
      let fitsRight = right + width <= container.width - margin
      let fitsLeft = left >= margin
      if fitsRight != fitsLeft { rightwards = fitsRight }
      let x =
        fitsRight || fitsLeft
        ? (rightwards ? right : left) : container.width - margin - width
      let row = opened[depth - 1].row.minY
      let level = min(max(row, parent.minY), parent.maxY - rowHeight) - Theme.menuInset
      let y = max(margin, min(level, container.height - margin - height))
      result.append(Panel(rows: rows, frame: CGRect(x: x, y: y, width: width, height: height)))
    }
    return result
  }

  var body: some View {
    let panels = panels
    ZStack(alignment: .topLeading) {
      ForEach(Array(panels.enumerated()), id: \.offset) { depth, panel in
        self.panel(panel, depth: depth)
          .frame(width: panel.frame.width, height: panel.frame.height)
          .padding(.leading, panel.frame.minX)
          .padding(.top, panel.frame.minY)
      }
    }
    .frame(width: container.width, height: container.height, alignment: .topLeading)
    .coordinateSpace(name: Self.space)
    .onPreferenceChange(CascadeRowFrames.self) { [frames] in frames.values = $0 }
    .font(Theme.font(dropdown.size.metrics.font_size))
    .focusable().focusEffectDisabled().focused($focused)
    .onAppear {
      cursor = content.initialHighlight(at: .root).map { Cursor(depth: 0, row: $0) }
      focused = true
    }
    .onDisappear { pendingHover?.cancel() }
    .onKeyPress(.escape) {
      dropdown.dismiss()
      return .handled
    }
    .onKeyPress(.upArrow) {
      moveCursor(-1)
      return .handled
    }
    .onKeyPress(.downArrow) {
      moveCursor(1)
      return .handled
    }
    .onKeyPress(.rightArrow) {
      guard let cursor, case .group = cursor.row else { return .ignored }
      activate(cursor.row, depth: cursor.depth, entering: true)
      return .handled
    }
    .onKeyPress(.leftArrow) {
      guard let depth = cursor?.depth, depth > 0, opened.indices.contains(depth - 1) else {
        return .ignored
      }
      cursor = Cursor(depth: depth - 1, row: .group(opened[depth - 1].name))
      opened = Array(opened.prefix(depth - 1))
      return .handled
    }
    .onKeyPress(.return) {
      if let cursor { activate(cursor.row, depth: cursor.depth, entering: true) }
      return .handled
    }
    .onKeyPress(.space) {
      if let cursor { activate(cursor.row, depth: cursor.depth, entering: true) }
      return .handled
    }
    .onKeyPress(.tab) {
      dropdown.dismiss()
      return .ignored
    }
  }

  private func panel(_ panel: Panel, depth: Int) -> some View {
    let size = dropdown.size
    let metrics = size.metrics
    let radius = metrics.corner_radius + 1
    return VStack(spacing: 0) {
      if depth == 0, let heading {
        Text(heading)
          .font(Theme.font(metrics.label_font_size)).foregroundStyle(Theme.label)
          .padding(.horizontal, metrics.horizontal_padding)
          .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
          .accessibilityAddTraits(.isHeader)
        Rectangle().fill(Theme.divider).frame(height: 1)
      }
      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 0) {
            ForEach(panel.rows) { row in
              Button {
                activate(row.id, depth: depth, entering: false)
              } label: {
                label(row, size: size)
                  .padding(.leading, metrics.horizontal_padding - Theme.menuInset)
                  .frame(height: rowHeight)
                  .background(
                    highlights(row, depth: depth) ? Theme.highlight : Color.clear,
                    in: RoundedRectangle(cornerRadius: metrics.corner_radius - 2)
                  )
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .disabled(!row.enabled)
              .modifier(MenuRowAccessibility(row: row, selection: dropdown.selection))
              .onHover { hover(row, depth: depth, inside: $0) }
              .background { rowFrame(row, depth: depth) }
              .id(row.id)
            }
          }.padding(Theme.menuInset)
        }
        .onAppear {
          if let cursor, cursor.depth == depth { proxy.scrollTo(cursor.row, anchor: .center) }
        }
        .onChange(of: cursor) { _, value in
          if let value, value.depth == depth { proxy.scrollTo(value.row) }
        }
      }
    }
    .background(Theme.inset, in: RoundedRectangle(cornerRadius: radius))
    .overlay {
      RoundedRectangle(cornerRadius: radius).strokeBorder(
        Theme.border, lineWidth: Theme.borderWidth)
    }
  }

  @ViewBuilder
  private func rowFrame(_ row: SettingsMenuRow, depth: Int) -> some View {
    if case .group(let name, _, _) = row {
      GeometryReader { geometry in
        Color.clear.preference(
          key: CascadeRowFrames.self,
          value: [.init(depth: depth, group: name): geometry.frame(in: .named(Self.space))])
      }
    }
  }

  /// The row under the cursor, and the row of every opened group.
  private func highlights(_ row: SettingsMenuRow, depth: Int) -> Bool {
    if cursor == Cursor(depth: depth, row: row.id) { return true }
    guard opened.indices.contains(depth) else { return false }
    return row.id == .group(opened[depth].name)
  }

  @ViewBuilder
  private func label(_ row: SettingsMenuRow, size: UISize) -> some View {
    let metrics = size.metrics
    switch row {
    case .back:
      EmptyView()
    case .group(let name, _, let selected):
      HStack(spacing: 0) {
        Image(systemName: "folder")
          .foregroundStyle(Theme.secondary)
          .frame(width: metrics.checkbox_size + metrics.label_gap, alignment: .leading)
        Text(name).lineLimit(1).truncationMode(.tail)
          .foregroundStyle(selected == nil ? Theme.label : Theme.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
        if selected != nil {
          CheckMark().fill(Theme.fill)
            .frame(width: metrics.checkbox_size, height: metrics.checkbox_size)
        }
        Image(systemName: "chevron.right").font(Theme.chevronFont(metrics))
          .foregroundStyle(Theme.secondary)
          .frame(width: size.dropdownAccessoryWidth)
      }
    case .option(let option):
      let selected = option.id == dropdown.selection
      HStack(spacing: 0) {
        Text(option.title).lineLimit(1).truncationMode(.tail)
          .foregroundStyle(!option.enabled ? Theme.muted : selected ? Theme.primary : Theme.label)
          .frame(maxWidth: .infinity, alignment: .leading)
        CheckMark().fill(Theme.fill)
          .frame(width: metrics.checkbox_size, height: metrics.checkbox_size)
          .opacity(selected ? 1 : 0)
          .frame(width: size.dropdownAccessoryWidth)
      }
    }
  }

  /// Shows what is under the pointer: a group's panel, or nothing deeper for an option.
  private func hover(_ row: SettingsMenuRow, depth: Int, inside: Bool) {
    pendingHover?.cancel()
    pendingHover = nil
    guard inside, row.enabled else { return }
    cursor = Cursor(depth: depth, row: row.id)
    var group: String?
    if case .group(let name, _, _) = row { group = name }
    let current = opened.indices.contains(depth) ? opened[depth].name : nil
    guard group != current else { return }
    guard current != nil else {
      show(group, at: depth)
      return
    }
    let work = DispatchWorkItem { MainActor.assumeIsolated { show(group, at: depth) } }
    pendingHover = work
    DispatchQueue.main.asyncAfter(deadline: .now() + cascadeHoverDelay, execute: work)
  }

  /// Closes every panel deeper than `depth`, then opens `group` from that panel if given.
  private func show(_ group: String?, at depth: Int) {
    var next = Array(opened.prefix(depth))
    if let group {
      next.append(
        Opened(name: group, row: frames.values[.init(depth: depth, group: group)] ?? .zero))
    }
    opened = next
  }

  private func moveCursor(_ direction: Int) {
    let depth = min(cursor?.depth ?? 0, opened.count)
    guard let rows = rows(at: depth) else { return }
    var next: SettingsMenuRow.ID?
    if let index = rows.firstIndex(where: { $0.id == cursor?.row }) {
      var candidate = index + direction
      while rows.indices.contains(candidate), !rows[candidate].enabled { candidate += direction }
      next = rows.indices.contains(candidate) ? rows[candidate].id : rows[index].id
    } else {
      next = (direction > 0 ? rows.first(where: \.enabled) : rows.last(where: \.enabled))?.id
    }
    guard let next else { return }
    cursor = Cursor(depth: depth, row: next)
    if opened.indices.contains(depth), next != .group(opened[depth].name) { show(nil, at: depth) }
  }

  /// Chooses an option or opens a group; `entering` also moves the cursor into the group.
  private func activate(_ id: SettingsMenuRow.ID, depth: Int, entering: Bool) {
    pendingHover?.cancel()
    pendingHover = nil
    guard let row = rows(at: depth)?.first(where: { $0.id == id }), row.enabled else { return }
    switch row {
    case .back:
      return
    case .option(let option):
      dropdown.choose(option.id)
    case .group(let name, _, _):
      show(name, at: depth)
      cursor = Cursor(depth: depth, row: id)
      let inside = rows(in: opened.prefix(depth).map(\.name) + [name])
      if entering, let first = inside?.first(where: \.enabled) {
        cursor = Cursor(depth: depth + 1, row: first.id)
      }
    }
  }
}

private struct MenuRowAccessibility: ViewModifier {
  let row: SettingsMenuRow
  let selection: String

  func body(content: Content) -> some View {
    switch row {
    case .back(let group):
      content.accessibilityLabel("Back").accessibilityHint("Leaves \(group)")
    case .group(let name, let count, let selected):
      content.accessibilityLabel(name)
        .accessibilityValue(selected.map { $0.accessibilityName ?? $0.title } ?? "")
        .accessibilityHint("Shows \(count) \(count == 1 ? "option" : "options")")
        .accessibilityAddTraits(selected == nil ? [] : .isSelected)
    case .option(let option):
      content.accessibilityLabel(option.accessibilityName ?? option.title)
        .accessibilityAddTraits(option.id == selection ? .isSelected : [])
    }
  }
}

/// The reference checkbox: a light filled square with a dark tick when on.
struct SettingsCheckboxStyle: ToggleStyle {
  var labelHidden = false
  @Environment(\.isEnabled) private var enabled
  @Environment(\.uiSize) private var size

  func makeBody(configuration: Configuration) -> some View {
    let metrics = size.metrics
    let shape = RoundedRectangle(cornerRadius: metrics.checkbox_radius)
    Button {
      configuration.isOn.toggle()
    } label: {
      HStack(spacing: metrics.label_gap) {
        ZStack {
          shape.fill(configuration.isOn ? Theme.fill : Theme.insetHover)
          if configuration.isOn {
            CheckMark().fill(Theme.onFill)
          } else {
            shape.strokeBorder(Theme.offBorder, lineWidth: Theme.borderWidth)
          }
        }
        .frame(width: metrics.checkbox_size, height: metrics.checkbox_size)
        if !labelHidden {
          configuration.label.font(Theme.font(metrics.font_size)).foregroundStyle(Theme.label)
            .opacity(configuration.isOn ? 1 : Theme.offOpacity)
        }
      }
      .opacity(enabled ? 1 : Theme.disabledOpacity).contentShape(Rectangle())
    }
    .buttonStyle(FocusRingButtonStyle(radius: metrics.checkbox_radius + 2))
    .accessibilityValue(configuration.isOn ? "On" : "Off")
  }
}

struct SettingsButtonStyle: ButtonStyle {
  var primary = false
  @Environment(\.isEnabled) private var enabled
  @Environment(\.isFocused) private var focused
  @Environment(\.uiSize) private var size

  func makeBody(configuration: Configuration) -> some View {
    let metrics = size.metrics
    configuration.label
      .font(Theme.font(metrics.font_size))
      .lineLimit(1)
      .foregroundStyle(primary ? Theme.onFill : Theme.primary)
      .padding(.horizontal, metrics.horizontal_padding + 4)
      .frame(minHeight: metrics.control_height)
      .background(
        primary ? Theme.fill : Theme.control,
        in: RoundedRectangle(cornerRadius: metrics.corner_radius)
      )
      .focusRing(focused, radius: metrics.corner_radius)
      .opacity(
        !enabled ? Theme.disabledOpacity : configuration.isPressed ? Theme.pressedOpacity : 1)
  }
}

struct SettingsIconButton: View {
  let systemName: String
  let label: String
  /// A colour that replaces the hover colours while the button shows something switched on.
  var tint: Color? = nil
  let action: () -> Void
  @Environment(\.uiSize) private var size
  @Environment(\.isEnabled) private var enabled
  @State private var hovered = false

  var body: some View {
    let metrics = size.metrics
    Button(action: action) {
      Image(systemName: systemName)
        .font(Theme.iconFont(metrics))
        .foregroundStyle(tint ?? (hovered && enabled ? Theme.primary : Theme.secondary))
        .frame(width: metrics.control_height, height: metrics.control_height)
        .opacity(enabled ? 1 : Theme.disabledOpacity)
        .contentShape(Rectangle())
    }
    .buttonStyle(FocusRingButtonStyle(radius: metrics.corner_radius))
    .onHover { hovered = $0 }
    .accessibilityLabel(label)
    .help(label)
  }
}

struct SettingsSegmentedControl: View {
  let title: String
  let options: [SettingsOption]
  @Binding var selection: String
  @Environment(\.uiSize) private var size

  var body: some View {
    let metrics = size.metrics
    HStack(spacing: 2) {
      ForEach(options) { option in
        let selected = option.id == selection
        Button {
          selection = option.id
        } label: {
          Text(option.title)
            .foregroundStyle(selected ? Theme.primary : Theme.secondary)
            .padding(.horizontal, metrics.horizontal_padding)
            .frame(maxHeight: .infinity)
            .background(
              selected ? Theme.highlight : Color.clear,
              in: RoundedRectangle(cornerRadius: metrics.corner_radius - 2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(FocusRingButtonStyle(radius: metrics.corner_radius - 2))
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
    .font(Theme.font(metrics.font_size))
    .padding(2)
    .frame(height: metrics.control_height)
    .background(Theme.inset, in: RoundedRectangle(cornerRadius: metrics.corner_radius))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(title)
  }
}

struct SettingsNumberField: View {
  let label: String
  @Binding var value: Int
  let range: ClosedRange<Int>
  @Environment(\.uiSize) private var size
  @FocusState private var focused: Bool

  var body: some View {
    numberCell(
      TextField(
        label,
        value: Binding(
          get: { value }, set: { value = min(range.upperBound, max(range.lowerBound, $0)) }),
        format: .number), size: size, focused: $focused)
  }
}

struct SettingsDecimalField: View {
  let label: String
  @Binding var value: Double
  let range: ClosedRange<Double>
  @Environment(\.uiSize) private var size
  @FocusState private var focused: Bool

  var body: some View {
    numberCell(
      TextField(
        label,
        value: Binding(
          get: { value },
          set: { value = $0.isFinite ? min(range.upperBound, max(range.lowerBound, $0)) : 0 }),
        format: .number), size: size, focused: $focused)
  }
}

@MainActor
private func numberCell(_ field: TextField<Text>, size: UISize, focused: FocusState<Bool>.Binding)
  -> some View
{
  let metrics = size.metrics
  return
    field
    .textFieldStyle(.plain).multilineTextAlignment(.center)
    .font(Theme.valueFont(metrics.font_size))
    .foregroundStyle(Theme.primary)
    .focused(focused)
    .frame(height: metrics.control_height)
    .background(Theme.inset, in: RoundedRectangle(cornerRadius: metrics.corner_radius))
    .focusRing(focused.wrappedValue, radius: metrics.corner_radius)
}

struct SettingsSlider: View {
  let label: String
  @Binding var value: Double
  let range: ClosedRange<Double>
  var step = 1.0
  var valueDescription: (Double) -> String = { String(format: "%.0f", $0) }
  @FocusState private var focused: Bool

  private func set(_ proposed: Double) {
    value = min(range.upperBound, max(range.lowerBound, proposed))
  }

  var body: some View {
    let knob: CGFloat = 12
    GeometryReader { geometry in
      let width = max(1, geometry.size.width - knob)
      let span = range.upperBound - range.lowerBound
      let position = CGFloat((value - range.lowerBound) / span) * width
      ZStack(alignment: .leading) {
        Capsule().fill(Theme.track).frame(height: 3)
        Capsule().fill(Theme.label).frame(width: position + knob / 2, height: 3)
        Circle().fill(Theme.primary).frame(width: knob, height: knob)
          .overlay {
            Circle().strokeBorder(Theme.focus.opacity(focused ? 1 : 0), lineWidth: Theme.focusWidth)
              .padding(-3)
          }
          .offset(x: position)
      }
      .frame(height: 22)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { gesture in
          set(range.lowerBound + Double((gesture.location.x - knob / 2) / width) * span)
        })
    }
    .frame(height: 22)
    .accessibilityElement()
    .accessibilityLabel(label)
    .accessibilityValue(valueDescription(value))
    .accessibilityAdjustableAction { direction in
      set(value + (direction == .increment ? step : -step))
    }
    .focusable().focusEffectDisabled().focused($focused)
    .onKeyPress(.leftArrow) {
      set(value - step)
      return .handled
    }
    .onKeyPress(.rightArrow) {
      set(value + step)
      return .handled
    }
  }
}
