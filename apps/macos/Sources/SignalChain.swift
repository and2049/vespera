import ModuleSDK
import SwiftUI

/// The button that opens a section's signal chain panel, followed by the chain as chips.
struct SignalChainBar: View {
  struct Entry: Identifiable {
    let id: String
    let title: String
    let family: String?
    let bypassed: Bool
    /// Whether the entry's editor is on screen.
    let visible: Bool
  }

  /// The section's name, such as "Pre FX".
  let title: String
  let entries: [Entry]
  /// How many effects are on the page but switched off, outside the chain.
  let off: Int
  @Binding var showsChain: Bool
  let show: (String) -> Void

  var body: some View {
    HStack(spacing: 10) {
      Button {
        showsChain = true
      } label: {
        Label("Signal chain", systemImage: "list.bullet")
      }
      .buttonStyle(SettingsButtonStyle())
      .environment(\.uiSize, .compact)
      .help("Show the \(title) effects in the signal chain and switch them on or off")
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 6) {
          ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
            if index > 0 {
              Image(systemName: "chevron.right").font(Theme.chainChevronFont())
                .foregroundStyle(Theme.muted).accessibilityHidden(true)
            }
            chip(entry)
          }
          if entries.isEmpty { Text("Empty chain").statusMessage() }
        }
        Text("\(entries.count) \(entries.count == 1 ? "effect" : "effects")")
          .statusMessage()
      }
    }
    .frame(maxWidth: PedalBoardLayout.maximumWidth, alignment: .leading)
    .frame(height: UISize.compact.metrics.control_height)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(title) signal chain")
    .accessibilityValue(summary)
  }

  private var summary: String {
    let hidden = entries.filter { !$0.visible && !$0.bypassed }.count
    let bypassed = entries.filter(\.bypassed).count
    var parts = ["\(entries.count) \(entries.count == 1 ? "effect" : "effects")"]
    if hidden > 0 { parts.append("\(hidden) active without editor") }
    if bypassed > 0 { parts.append("\(bypassed) bypassed") }
    if off > 0 { parts.append("\(off) off") }
    return parts.joined(separator: " · ")
  }

  private func chip(_ entry: Entry) -> some View {
    Button {
      show(entry.id)
    } label: {
      HStack(spacing: 4) {
        Circle().fill(entry.bypassed ? Theme.offBorder : Theme.fill)
          .frame(width: 5, height: 5)
        Text(entry.title).lineLimit(1)
      }
      .font(Theme.font(UISize.compact.metrics.label_font_size))
      .foregroundStyle(entry.visible ? Theme.primary : Theme.secondary)
      .padding(.horizontal, 7)
      .frame(height: 20)
      .background(
        RoundedRectangle(cornerRadius: UISize.compact.metrics.corner_radius).strokeBorder(
          entry.visible ? Theme.border : Theme.borderSubtle,
          style: StrokeStyle(lineWidth: Theme.borderWidth, dash: entry.visible ? [] : [3, 3]))
      )
      .opacity(entry.bypassed ? 0.6 : 1)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(
      "\(entry.family.map { "\($0) — " } ?? "")\(entry.title): "
        + "\(entry.bypassed ? "bypassed" : "active"), "
        + "\(entry.visible ? "editor shown" : "editor hidden; click to show")"
    )
    .accessibilityLabel(entry.title)
    .accessibilityValue(
      "\(entry.bypassed ? "Bypassed" : "Active"), \(entry.visible ? "editor shown" : "editor hidden")"
    )
    .accessibilityHint("Shows its editor")
  }
}

/// A signal chain panel's rows: the chain in processing order, then the effects that are off,
/// growing with its rows up to a fixed height and scrolling beyond it.
struct SignalChainList<Chain: View, Off: View>: View {
  let isEmpty: Bool
  let hasOff: Bool
  @ViewBuilder var chain: Chain
  @ViewBuilder var off: Off
  private let metrics = UISize.standard.metrics
  private static var maximumHeight: CGFloat { 360 }

  var body: some View {
    ViewThatFits(in: .vertical) {
      list.frame(maxHeight: Self.maximumHeight).fixedSize(horizontal: false, vertical: true)
      list.frame(maxHeight: Self.maximumHeight)
    }
  }

  private var list: some View {
    ScrollView {
      VStack(spacing: 2) {
        chain
        if isEmpty {
          Text("No effects").statusMessage()
            .frame(maxWidth: .infinity, minHeight: metrics.control_height)
        }
        if hasOff {
          Text("Off").statusMessage()
            .frame(maxWidth: .infinity, minHeight: metrics.control_height, alignment: .leading)
          off
        }
      }
    }
  }
}

/// One effect in a signal chain panel: its power checkbox, name, show-editor button and the
/// section's own actions. An effect outside the chain is shown off, and switching it on adds it.
struct SignalChainRow<Actions: View>: View {
  /// The effect's place in the chain, from 1, where the section orders its effects.
  var number: Int? = nil
  /// Keeps the number column, so that rows with and without a number line up.
  var numbered = false
  let title: String
  let subtitle: String
  let inChain: Bool
  let bypassed: Bool
  /// Whether the effect's editor is on screen.
  let visible: Bool
  let setOn: (Bool) -> Void
  let show: () -> Void
  @ViewBuilder var actions: Actions
  private let metrics = UISize.standard.metrics

  var body: some View {
    let on = inChain && !bypassed
    HStack(spacing: 8) {
      if numbered {
        Text(number.map(String.init) ?? "").monospacedDigit().foregroundStyle(Theme.secondary)
          .frame(width: 22, alignment: .trailing)
      }
      Toggle("\(title) active", isOn: Binding(get: { on }, set: { setOn($0) }))
        .toggleStyle(SettingsCheckboxStyle(labelHidden: true))
        .help(
          !inChain
            ? "Switch on \(title) and add it to the signal chain"
            : bypassed ? "Enable \(title)" : "Bypass \(title)")
      VStack(alignment: .leading, spacing: 1) {
        Text(title).foregroundStyle(Theme.primary).lineLimit(1)
        Text(subtitle)
          .font(Theme.font(UISize.compact.metrics.label_font_size))
          .foregroundStyle(Theme.secondary).lineLimit(1)
      }
      .opacity(on ? 1 : Theme.offOpacity)
      .frame(maxWidth: .infinity, alignment: .leading)
      if inChain && bypassed { Text("Bypassed").statusMessage() }
      SettingsIconButton(
        systemName: visible ? "eye.fill" : "eye",
        label: visible ? "\(title) editor shown" : "Show \(title) editor", action: show)
      actions
    }
    .padding(.horizontal, 6)
    .frame(minHeight: metrics.control_height + 8)
    .background(
      RoundedRectangle(cornerRadius: metrics.corner_radius)
        .fill(visible ? Theme.inset : Color.clear)
    )
    .accessibilityElement(children: .contain)
    .accessibilityLabel(
      !inChain ? "\(title), not in chain" : number.map { "\($0). \(title)" } ?? title)
  }
}
