import AppKit
import ModuleSDK
import SwiftUI

/// SwiftUI adapter for the canonical tokens in `include/vespera/ui_tokens.h`.
enum UISize: Sendable {
  case standard
  case compact

  var metrics: vs_ui_metrics {
    vs_ui_metrics_for(self == .compact ? VS_UI_SIZE_COMPACT : VS_UI_SIZE_STANDARD)
  }
  var dropdownAccessoryWidth: CGFloat {
    vs_ui_dropdown_accessory_width(self == .compact ? VS_UI_SIZE_COMPACT : VS_UI_SIZE_STANDARD)
  }
}

extension Color {
  init(_ gray: vs_ui_gray) { self.init(white: gray.white, opacity: gray.alpha) }
  init(_ rgb: vs_ui_rgb) { self.init(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue) }
}

extension NSColor {
  convenience init(_ gray: vs_ui_gray) { self.init(white: gray.white, alpha: gray.alpha) }

  /// A palette role resolved against the appearance it is drawn in. Components are sRGB, as
  /// SwiftUI's `Color(white:opacity:)` uses, so dark-appearance output is unchanged.
  convenience init(role: @escaping @Sendable (vs_ui_palette) -> vs_ui_gray) {
    self.init(name: nil) { appearance in
      let gray = role(WindowAppearance(appearance).palette)
      return NSColor(srgbRed: gray.white, green: gray.white, blue: gray.white, alpha: gray.alpha)
    }
  }

  convenience init(role: @escaping @Sendable (vs_ui_palette) -> vs_ui_rgb) {
    self.init(name: nil) { appearance in
      let rgb = role(WindowAppearance(appearance).palette)
      return NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    }
  }
}

/// The window's colour scheme, one for the whole window: `dark` is the default look, `light`
/// puts dark controls and text on a bright backdrop.
enum WindowAppearance: String, Sendable, Equatable {
  case dark
  case light

  init(_ appearance: NSAppearance) {
    self = appearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? .light : .dark
  }

  var token: vs_ui_appearance { self == .light ? VS_UI_APPEARANCE_LIGHT : VS_UI_APPEARANCE_DARK }
  var palette: vs_ui_palette { vs_ui_palette_for(token) }
  var colorScheme: ColorScheme { self == .light ? .light : .dark }
  var nsAppearance: NSAppearance {
    NSAppearance(named: self == .light ? .aqua : .darkAqua) ?? NSAppearance.currentDrawing()
  }
}

extension Image.TemplateRenderingMode {
  /// Monochrome host and module icons keep their drawn colour in the dark appearance and become
  /// templates, for tinting with the primary text colour, in the light one.
  static func icon(_ colorScheme: ColorScheme) -> Self {
    colorScheme == .light ? .template : .original
  }
}

private func role(_ role: @escaping @Sendable (vs_ui_palette) -> vs_ui_gray) -> Color {
  Color(nsColor: NSColor(role: role))
}

private func role(_ role: @escaping @Sendable (vs_ui_palette) -> vs_ui_rgb) -> Color {
  Color(nsColor: NSColor(role: role))
}

/// Token colours, resolved against the appearance of the view drawing them.
enum Theme {
  static let window = role { $0.surface_window }
  static let panel = role { $0.surface_panel }
  static let header = role { $0.surface_header }
  static let inset = role { $0.surface_inset }
  static let insetHover = role { $0.surface_inset_hover }
  static let highlight = role { $0.surface_highlight }
  static let control = role { $0.surface_control }
  static let placeholder = role { $0.surface_placeholder }
  static let track = role { $0.surface_track }
  static let raised = role { $0.surface_raised }
  static let hoverWash = role { $0.hover_wash }
  static let separator = role { $0.separator }
  static let dialTrack = role { $0.dial_track }
  static let dialFace = role { $0.dial_face }
  static let meterTrack = role { $0.meter_track }
  static let meterLevel = role { $0.meter_level }
  static let borderSubtle = role { $0.border_subtle }
  static let muted = role { $0.text_muted }
  static let border = role { $0.border }
  static let borderHover = role { $0.border_hover }
  static let divider = role { $0.divider }
  static let focus = role { $0.focus }
  static let scrim = role { $0.scrim }
  static let bottomScrim = role { $0.scrim_bottom }
  static let primary = role { $0.text_primary }
  static let label = role { $0.text_label }
  static let secondary = role { $0.text_secondary }
  static let onFill = role { $0.text_on_fill }
  static let fill = role { $0.fill_strong }
  static let offBorder = role { $0.fill_off_border }
  static let warning = role { $0.status_warning }
  static let clip = role { $0.status_clip }

  static let disabledOpacity = VS_UI_OPACITY_DISABLED
  /// Dims the name of something that is switched off but can still be switched on.
  static let offOpacity = 0.5
  static let pressedOpacity = VS_UI_OPACITY_PRESSED
  static let borderWidth = CGFloat(VS_UI_BORDER_WIDTH)
  static let focusWidth = CGFloat(VS_UI_FOCUS_WIDTH)
  static let menuInset = CGFloat(VS_UI_MENU_INSET)
  static let menuMaxHeight = CGFloat(VS_UI_MENU_MAX_HEIGHT)
  static let menuOffset = CGFloat(VS_UI_MENU_OFFSET)
  static let panelRadius = CGFloat(VS_UI_PANEL_RADIUS)
  static let captionSize = VS_UI_CAPTION_FONT_SIZE

  static func font(_ size: Double, weight: Font.Weight = .medium) -> Font {
    .system(size: size, weight: weight)
  }
  static func valueFont(_ size: Double) -> Font {
    .system(size: size, weight: .regular).monospacedDigit()
  }

  /// Chevrons inside settings dropdowns and their menu rows: two points below label text.
  static func chevronFont(_ metrics: vs_ui_metrics) -> Font {
    .system(size: metrics.label_font_size - 2, weight: .semibold)
  }

  /// A disclosure chevron one point below label text, such as the tempo panel's toggle.
  static func disclosureChevronFont(_ metrics: vs_ui_metrics) -> Font {
    .system(size: metrics.label_font_size - 1, weight: .semibold)
  }

  /// The chevron separating a pedal board's chain chips.
  static func chainChevronFont() -> Font { .system(size: 9) }

  /// SF symbol icons sized from the current UI metrics' icon size.
  static func iconFont(_ metrics: vs_ui_metrics, grow: Double = 0, weight: Font.Weight = .light)
    -> Font
  {
    .system(size: metrics.icon_size + grow, weight: weight)
  }
}

private struct UISizeKey: EnvironmentKey {
  static let defaultValue = UISize.standard
}

extension EnvironmentValues {
  var uiSize: UISize {
    get { self[UISizeKey.self] }
    set { self[UISizeKey.self] = newValue }
  }
}

extension View {
  /// Selects standard or compact metrics for every design-system control below this view.
  func uiSize(_ size: UISize) -> some View { environment(\.uiSize, size) }

  /// Inline status or error text beneath host controls.
  func statusMessage() -> some View {
    font(Theme.font(UISize.compact.metrics.font_size)).foregroundStyle(Theme.secondary)
  }

  func focusRing(_ visible: Bool, radius: CGFloat) -> some View {
    overlay {
      RoundedRectangle(cornerRadius: radius)
        .strokeBorder(Theme.focus.opacity(visible ? 1 : 0), lineWidth: Theme.focusWidth)
    }
  }
}

/// Check-mark geometry shared with `vs_ui_draw_check` in `module_controls_macos.h`.
struct CheckMark: Shape {
  func path(in rect: CGRect) -> Path {
    let unit = rect.width / 20
    var path = Path()
    path.move(to: CGPoint(x: rect.minX + 5.5 * unit, y: rect.minY + 10.5 * unit))
    path.addLine(to: CGPoint(x: rect.minX + 8.5 * unit, y: rect.minY + 13.5 * unit))
    path.addLine(to: CGPoint(x: rect.minX + 14.5 * unit, y: rect.minY + 6.5 * unit))
    return path.strokedPath(
      StrokeStyle(lineWidth: max(1.5, 2 * unit), lineCap: .round, lineJoin: .round))
  }
}
