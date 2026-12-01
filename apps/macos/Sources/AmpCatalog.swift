import ModuleSDK
import SwiftUI

/// What the window shows behind its content for the active amp: the decoded background image and
/// the appearance chosen with it, so that both always change together.
struct WindowBackdrop {
  let image: CGImage?
  let appearance: WindowAppearance

  static let plain = WindowBackdrop(image: nil, appearance: .dark)

  /// The amp's declared appearance when it has one; otherwise `light` over a background at least
  /// as bright as `WindowAppearance.lightBackgroundLuminance`, and `dark` over a darker one or
  /// none.
  init(image: CGImage?, declared: WindowAppearance?) {
    self.image = image
    appearance =
      declared ?? image.map {
        WindowAppearance.luminance(of: $0) >= WindowAppearance.lightBackgroundLuminance
          ? .light : .dark
      } ?? .dark
  }

  private init(image: CGImage?, appearance: WindowAppearance) {
    self.image = image
    self.appearance = appearance
  }
}

extension WindowAppearance {
  /// Mean relative luminance (WCAG, linear sRGB) at and above which a background takes the light
  /// appearance: about where the two palettes' primary text colours have equal contrast against
  /// it, so each side keeps the more legible ink.
  static let lightBackgroundLuminance = 0.17

  /// Mean relative luminance of `image` drawn over the dark window colour, as `WindowBackgroundView`
  /// shows it, sampled from a 32×32 downscaled copy.
  static func luminance(of image: CGImage) -> Double {
    let side = 32
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return 0 }
    let window = VS_UI_PALETTE_DARK.surface_window
    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    context.setFillColor(
      CGColor(srgbRed: window.white, green: window.white, blue: window.white, alpha: 1))
    context.fill(bounds)
    context.interpolationQuality = .medium
    context.draw(image, in: bounds)
    guard let data = context.data else { return 0 }
    let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
    func linear(_ component: UInt8) -> Double {
      let value = Double(component) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    var total = 0.0
    for pixel in 0..<(side * side) {
      let offset = pixel * 4
      total +=
        0.2126 * linear(pixels[offset]) + 0.7152 * linear(pixels[offset + 1]) + 0.0722
        * linear(pixels[offset + 2])
    }
    return total / Double(side * side)
  }
}

@MainActor
final class AmpCatalog: ObservableObject {
  var onSelection: ((LoadedModule) throws -> Void)?
  let amps: [LoadedModule]
  @Published private(set) var selectedIndex = 0
  @Published private(set) var error: String?
  /// The active amp's decoded window background and appearance. Only the active amp's image is
  /// kept; it is decoded before the selection changes, so the new amp never shows without it.
  @Published private(set) var backdrop = WindowBackdrop.plain
  var windowBackground: CGImage? { backdrop.image }
  var appearance: WindowAppearance { backdrop.appearance }
  var activeAmp: LoadedModule? { amps.isEmpty ? nil : amps[selectedIndex] }

  init(directory: URL? = nil) {
    let directories = directory.map { [$0] } ?? ModuleDiscovery.searchDirectories()
    let (loaded, failures) = ModuleDiscovery.catalog(
      category: "amp", directories: directories,
      make: { try LoadedModule(manifest: $0.manifest, directory: $0.directory) },
      orderKey: \.familyOrderKey)
    amps = loaded
    if amps.isEmpty {
      error =
        "Install amp .vespera packages in \(directories.map { $0.appendingPathComponent("amps").path }.joined(separator: ", ")) and relaunch. "
        + failures.joined(separator: " ")
    } else {
      select(0)
      if !failures.isEmpty { error = ([error].compactMap { $0 } + failures).joined(separator: " ") }
    }
  }

  func index(offset: Int) -> Int {
    guard !amps.isEmpty else { return 0 }
    return ((selectedIndex + offset) % amps.count + amps.count) % amps.count
  }

  func offset(for index: Int) -> Int {
    guard !amps.isEmpty else { return 0 }
    let distance = (index - selectedIndex + amps.count) % amps.count
    return distance > amps.count / 2 ? distance - amps.count : distance
  }

  /// Selects an amp whose window background decodes and whose selection the audio side accepts;
  /// otherwise the selection stays and `error` says why.
  func select(_ index: Int) {
    guard amps.indices.contains(index) else { return }
    do {
      let background = try backdrop(of: index)
      try onSelection?(amps[index])
      if index != selectedIndex { activeAmp?.release() }
      selectedIndex = index
      show(background, of: index)
      error = nil
    } catch { self.error = error.localizedDescription }
  }

  func step(_ direction: Int) { select(index(offset: direction)) }

  /// Takes a selection the audio side already processes, without calling `onSelection`. An amp
  /// whose background does not decode is still taken, over the plain window colour in its declared
  /// appearance.
  func restore(selecting index: Int) {
    guard amps.indices.contains(index) else { return }
    let background = Result { try self.backdrop(of: index) }
    if index != selectedIndex { activeAmp?.release() }
    selectedIndex = index
    switch background {
    case .success(let backdrop):
      show(backdrop, of: index)
      error = nil
    case .failure(let failure):
      show(WindowBackdrop(image: nil, declared: amps[index].appearance), of: nil)
      error = failure.localizedDescription
    }
  }

  /// The amp whose decoded image `backdrop` holds.
  private var backdropIndex: Int?

  private func show(_ backdrop: WindowBackdrop, of index: Int?) {
    self.backdrop = backdrop
    backdropIndex = index
  }

  /// The backdrop of the amp at `index`, reusing the shown one instead of decoding it again.
  private func backdrop(of index: Int) throws -> WindowBackdrop {
    if index == backdropIndex { return backdrop }
    let amp = amps[index]
    return WindowBackdrop(
      image: try amp.windowBackground.map(WindowBackgroundImage.decode), declared: amp.appearance)
  }
}
