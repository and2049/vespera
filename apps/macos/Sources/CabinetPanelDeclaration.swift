import AppKit
import Foundation
import LayoutRenderer
import ModuleSDK

extension ModuleManifest {
  /// A cabinet's request for the host-drawn microphone panel instead of a layout or native view.
  /// Numbers decode as any JSON number so that validation can name a field that is out of range.
  struct CabinetPanel: Codable, Equatable {
    struct Artwork: Codable, Equatable {
      let image: String
      let rect: [Double]
    }
    struct Speaker: Codable, Equatable {
      let center: [Double]
      let radius: Double
    }
    struct Channel: Codable, Equatable {
      let title: String
      let accessibilityName: String
      let active: Double
      let microphone: Double
      let position: Double
      let distance: Double
      let level: Double
      let pan: Double
      let phase: Double
      let roomActive: Double
      let roomSend: Double
      var roomDistance: Double? = nil
      let speaker: Speaker
    }
    struct Microphone: Codable, Equatable {
      let value: Double
      let name: String
      var title: String? = nil
      var group: String? = nil
      var image: String? = nil
      /// False lists the entry, so its value still shows by name, without letting it be chosen.
      var enabled: Bool? = nil
    }
    let version: Int
    var style: String? = nil
    let artwork: Artwork
    let channels: [Channel]
    let microphones: [Microphone]
  }

  /// The validated cabinet panel declaration with package paths resolved; parameters are checked
  /// once the module is loaded (`CabinetPanelLayout.validate`).
  func cabinetPanelLayout(relativeTo directory: URL) throws -> CabinetPanelLayout? {
    guard let panel = cabinetPanel else { return nil }
    func fail(_ field: String, _ problem: String) -> AmpError {
      .message("cabinetPanel\(field) \(problem)")
    }
    guard category == "cab" else { throw fail("", "may only be declared by cab modules") }
    guard ui == nil else { throw fail("", "cannot be combined with a ui layout") }
    guard panel.version == CabinetPanelLayout.version else {
      throw fail(".version", "must be \(CabinetPanelLayout.version)")
    }
    let styleName = panel.style ?? CabinetPanelLayout.Style.standard.rawValue
    guard let style = CabinetPanelLayout.Style(rawValue: styleName) else {
      throw fail(".style", "\"\(styleName)\" is unknown: use standard")
    }
    guard let viewSize, viewSize.width == CabinetPanelLayout.canvas.width,
      viewSize.height == CabinetPanelLayout.canvas.height
    else {
      throw AmpError.message(
        "cabinetPanel requires viewSize \(Int(CabinetPanelLayout.canvas.width))×"
          + "\(Int(CabinetPanelLayout.canvas.height))")
    }
    let resources = try resource(self.resources, relativeTo: directory)
    func image(_ path: String, _ field: String) throws -> URL {
      let url: URL
      do { url = try resource(path, relativeTo: directory) } catch {
        throw fail(field, "must be a relative path inside the package: \(path)")
      }
      guard url.path.hasPrefix(resources.path + "/") else {
        throw fail(field, "must be inside the package resources: \(path)")
      }
      guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
        throw fail(field, "names a missing file: \(path)")
      }
      return url
    }
    func finite(_ values: [Double]) -> Bool { values.allSatisfy(\.isFinite) }
    let artworkURL = try image(panel.artwork.image, ".artwork.image")
    let rect = panel.artwork.rect
    guard rect.count == 4, finite(rect), rect[2] > 0, rect[3] > 0 else {
      throw fail(".artwork.rect", "must be [x, y, width, height] with a positive size")
    }
    let declaredRect = CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
    guard declaredRect.intersects(CGRect(origin: .zero, size: CabinetPanelLayout.canvas)) else {
      throw fail(".artwork.rect", "lies outside the 1024×610 cabinet view")
    }
    let drop = max(0, CabinetPanelLayout.canvas.height - declaredRect.maxY)
    let artworkRect = declaredRect.offsetBy(dx: 0, dy: drop)
    guard panel.channels.count == 2 else { throw fail(".channels", "must list exactly two") }
    var channels: [CabinetPanelLayout.Channel] = []
    for (index, channel) in panel.channels.enumerated() {
      let field = ".channels[\(index)]"
      let title = channel.title.trimmingCharacters(in: .whitespacesAndNewlines)
      let name = channel.accessibilityName.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !title.isEmpty else { throw fail("\(field).title", "must not be empty") }
      guard !name.isEmpty else { throw fail("\(field).accessibilityName", "must not be empty") }
      var roles: [CabinetPanelLayout.Role: UInt32] = [:]
      for role in CabinetPanelLayout.Role.allCases {
        guard let value = role.declared(by: channel) else { continue }
        guard value.isFinite, value.rounded() == value, value >= 0, value <= Double(UInt32.max)
        else { throw fail("\(field).\(role.rawValue)", "must be a parameter ID") }
        roles[role] = UInt32(value)
      }
      let speaker = channel.speaker
      guard speaker.center.count == 2, finite(speaker.center) else {
        throw fail("\(field).speaker.center", "must be [x, y]")
      }
      guard speaker.radius.isFinite, speaker.radius > 0 else {
        throw fail("\(field).speaker.radius", "must be positive")
      }
      channels.append(
        .init(
          title: title, accessibilityName: name, roles: roles,
          speakerCenter: CGPoint(x: speaker.center[0], y: speaker.center[1] + drop),
          speakerRadius: speaker.radius))
    }
    if channels[0].accessibilityName.lowercased() == channels[1].accessibilityName.lowercased() {
      throw fail(".channels[1].accessibilityName", "must differ from the first channel's")
    }
    var assigned = Set<UInt32>()
    for (index, channel) in channels.enumerated() {
      for role in CabinetPanelLayout.Role.allCases {
        guard let id = channel.roles[role], !assigned.insert(id).inserted else { continue }
        throw fail(".channels[\(index)].\(role.rawValue)", "repeats parameter \(id)")
      }
    }
    guard !panel.microphones.isEmpty else { throw fail(".microphones", "must not be empty") }
    var microphones: [CabinetPanelLayout.Microphone] = []
    for (index, microphone) in panel.microphones.enumerated() {
      let field = ".microphones[\(index)]"
      guard microphone.value.isFinite, Float(microphone.value).isFinite else {
        throw fail("\(field).value", "must be a finite number")
      }
      guard !microphones.contains(where: { $0.value == Float(microphone.value) }) else {
        throw fail("\(field).value", "repeats \(NSNumber(value: microphone.value))")
      }
      let name = microphone.name.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { throw fail("\(field).name", "must not be empty") }
      guard !microphones.contains(where: { $0.name.lowercased() == name.lowercased() }) else {
        throw fail("\(field).name", "repeats \"\(name)\"")
      }
      let title = microphone.title?.trimmingCharacters(in: .whitespacesAndNewlines)
      if title?.isEmpty == true { throw fail("\(field).title", "must not be empty") }
      let group = microphone.group?.trimmingCharacters(in: .whitespacesAndNewlines)
      if group?.isEmpty == true { throw fail("\(field).group", "must not be empty") }
      microphones.append(
        .init(
          value: Float(microphone.value), name: name, title: title ?? name, group: group,
          image: try microphone.image.map { try image($0, "\(field).image") },
          enabled: microphone.enabled ?? true))
    }
    guard microphones.contains(where: \.enabled) else {
      throw fail(".microphones", "must enable at least one entry")
    }
    return CabinetPanelLayout(
      style: style, artwork: artworkURL, artworkRect: artworkRect, drop: drop,
      channels: channels, microphones: microphones)
  }

  /// Rejects members the cabinet panel declaration does not define, so that a misspelt optional
  /// field fails instead of being ignored.
  static func validateCabinetPanelKeys(_ manifest: Any) throws {
    guard let panel = (manifest as? [String: Any])?["cabinetPanel"], !(panel is NSNull) else {
      return
    }
    func check(_ value: Any?, _ name: String, _ allowed: [String]) throws {
      guard let object = value as? [String: Any] else { return }
      if let unknown = object.keys.sorted().first(where: { !allowed.contains($0) }) {
        throw AmpError.message("Unknown key \"\(unknown)\" in \(name)")
      }
    }
    try check(panel, "cabinetPanel", ["version", "style", "artwork", "channels", "microphones"])
    let object = panel as? [String: Any]
    try check(object?["artwork"], "cabinetPanel.artwork", ["image", "rect"])
    for (index, channel) in (object?["channels"] as? [Any] ?? []).enumerated() {
      let name = "cabinetPanel.channels[\(index)]"
      try check(
        channel, name,
        ["title", "accessibilityName", "speaker"] + CabinetPanelLayout.Role.allCases.map(\.rawValue)
      )
      try check((channel as? [String: Any])?["speaker"], "\(name).speaker", ["center", "radius"])
    }
    for (index, microphone) in (object?["microphones"] as? [Any] ?? []).enumerated() {
      try check(
        microphone, "cabinetPanel.microphones[\(index)]",
        ["value", "name", "title", "group", "image", "enabled"])
    }
  }
}

/// A validated `cabinetPanel` declaration: the host-drawn microphone panel of a cabinet.
struct CabinetPanelLayout {
  static let version = 1
  static let canvas = CGSize(width: 1024, height: 610)

  enum Style: String {
    case standard
  }

  /// The parameter each channel control edits, named as the declaration names it.
  enum Role: String, CaseIterable {
    case active, microphone, position, distance, level, pan, phase, roomActive, roomSend
    /// Optional: a channel without it draws the room section without a distance selector.
    case roomDistance

    func declared(by channel: ModuleManifest.CabinetPanel.Channel) -> Double? {
      switch self {
      case .active: channel.active
      case .microphone: channel.microphone
      case .position: channel.position
      case .distance: channel.distance
      case .level: channel.level
      case .pan: channel.pan
      case .phase: channel.phase
      case .roomActive: channel.roomActive
      case .roomSend: channel.roomSend
      case .roomDistance: channel.roomDistance
      }
    }

    /// `choice` is the microphone menu, whose entries the declaration lists; `options` is a menu
    /// of the values the parameter takes, titled by its metadata.
    enum Control { case toggle, choice, options, knob }

    var control: Control {
      switch self {
      case .active, .phase, .roomActive: .toggle
      case .microphone: .choice
      case .roomDistance: .options
      case .position, .distance, .level, .pan, .roomSend: .knob
      }
    }
  }

  struct Channel {
    let title: String
    let accessibilityName: String
    let roles: [Role: UInt32]
    let speakerCenter: CGPoint
    let speakerRadius: CGFloat

    /// A role every channel declares; optional roles are read from `roles`.
    subscript(role: Role) -> UInt32 { roles[role]! }
  }

  struct Microphone {
    let value: Float
    let name: String
    let title: String
    let group: String?
    let image: URL?
    let enabled: Bool
  }

  let style: Style
  let artwork: URL
  let artworkRect: CGRect
  /// How far the cabinet sits below its declared position so that artwork shorter than the view
  /// rests on the view's bottom edge. `artworkRect` and the speaker centres already include it;
  /// the amp head standing on the cabinet moves down by the same amount.
  let drop: CGFloat
  let channels: [Channel]
  let microphones: [Microphone]

  /// Checks the declaration against the loaded module's parameters: every role names a distinct
  /// parameter of a suitable kind other than the bypass, and `microphones` lists exactly the
  /// values each microphone parameter takes.
  func validate(
    parameters: [vs_parameter_descriptor], displays: [VesperaParameterDisplay], bypass: UInt32?
  ) throws {
    for (index, channel) in channels.enumerated() {
      for role in Role.allCases {
        guard let id = channel.roles[role] else { continue }
        let field = "cabinetPanel.channels[\(index)].\(role.rawValue)"
        guard let position = parameters.firstIndex(where: { $0.id == id }) else {
          throw AmpError.message(
            "\(field) names parameter \(id), which the module does not declare")
        }
        guard id != bypass else {
          throw AmpError.message("\(field) cannot be the bypass parameter \(id)")
        }
        let descriptor = parameters[position]
        let display = displays[position]
        switch role.control {
        case .toggle:
          let toggle =
            display.described
            ? display.kind == .toggle : descriptor.minimum == 0 && descriptor.maximum == 1
          guard toggle else {
            throw AmpError.message("\(field) parameter \(id) must be a toggle")
          }
        case .choice:
          guard display.described, display.kind == .enumerated || display.kind == .stepped else {
            throw AmpError.message(
              "\(field) parameter \(id) must be an enumerated or stepped parameter")
          }
          let values = Set(microphones.map(\.value))
          guard microphones.count == display.steps,
            values.allSatisfy({ display.nearestValue($0) == $0 })
          else {
            throw AmpError.message(
              "cabinetPanel.microphones must list each of the \(display.steps) values of "
                + "parameter \(id) once")
          }
        case .options:
          guard display.described,
            display.kind == .enumerated || (display.kind == .stepped && display.showsValues)
          else {
            throw AmpError.message(
              "\(field) parameter \(id) must be enumerated, or stepped with a display, so that "
                + "its values have names")
          }
          let names = Self.optionValues(display: display, descriptor: descriptor).map {
            display.text(forValue: $0).trimmingCharacters(in: .whitespacesAndNewlines)
          }
          guard !names.contains(where: \.isEmpty),
            Set(names.map { $0.lowercased() }).count == names.count
          else {
            throw AmpError.message(
              "\(field) parameter \(id) must show a distinct, non-empty name for each value")
          }
        case .knob:
          guard !display.described || display.kind == .continuous || display.kind == .stepped
          else {
            throw AmpError.message("\(field) parameter \(id) must be continuous or stepped")
          }
        }
      }
    }
  }

  static func optionValues(
    display: VesperaParameterDisplay, descriptor: vs_parameter_descriptor
  ) -> [Float] {
    optionValues(display: display, minimum: descriptor.minimum, maximum: descriptor.maximum)
  }

  static func optionValues(display: VesperaParameterDisplay, minimum: Float, maximum: Float)
    -> [Float]
  {
    let steps = display.steps
    guard steps >= 2 else { return [display.nearestValue(minimum)] }
    return (0..<steps).map {
      display.nearestValue(minimum + (maximum - minimum) * Float($0) / Float(steps - 1))
    }
  }

  /// The declaration with every image it draws decoded once.
  func loaded() throws -> LoadedCabinetPanel {
    func load(_ url: URL) throws -> NSImage {
      guard let image = NSImage(contentsOf: url), image.isValid, image.size.width > 0,
        image.size.height > 0
      else {
        throw AmpError.message("cabinetPanel image cannot be decoded: \(url.lastPathComponent)")
      }
      return image
    }
    var decoded: [URL: NSImage] = [:]
    for url in microphones.compactMap(\.image) where decoded[url] == nil {
      decoded[url] = try load(url)
    }
    return LoadedCabinetPanel(
      layout: self, artwork: try load(artwork),
      microphoneImages: microphones.map { $0.image.flatMap { decoded[$0] } })
  }
}

/// A cabinet panel declaration with its images, kept by the cabinet's `LoadedModule`.
struct LoadedCabinetPanel {
  let layout: CabinetPanelLayout
  let artwork: NSImage
  /// The image of each entry of `layout.microphones`, in the same order.
  let microphoneImages: [NSImage?]
}
