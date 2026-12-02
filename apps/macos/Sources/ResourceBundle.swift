import Foundation

extension Bundle {
  /// The package's resources. SwiftPM's generated `Bundle.module` does not look in an app's
  /// `Contents/Resources` on every toolchain and then falls back to the build machine's path, so
  /// the packaged location is tried first.
  static let resources: Bundle = {
    let packaged = Bundle.main.resourceURL?.appendingPathComponent("VesperaUI_VesperaUI.bundle")
    return packaged.flatMap(Bundle.init(url:)) ?? .module
  }()
}
