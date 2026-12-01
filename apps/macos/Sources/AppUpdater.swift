import Combine
import Foundation
import Sparkle

/// In-app updates through Sparkle's standard user interface. Only a packaged release (an app bundle
/// whose Info.plist still names a feed) starts the updater; development builds and bare executables
/// stay inert.
@MainActor
final class AppUpdater: ObservableObject {
  enum State: Equatable {
    case unavailable(String)
    case ready
    case busy
  }

  @Published private(set) var state: State
  @Published private(set) var automaticallyChecks = false
  let version: String
  private let controller: SPUStandardUpdaterController?
  private var observations: [AnyCancellable] = []

  init(bundle: Bundle = .main) {
    version =
      bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      ?? "Development build"
    guard bundle.bundleURL.pathExtension == "app",
      (bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String)?.isEmpty == false
    else {
      controller = nil
      state = .unavailable("Updates are available in release builds only.")
      return
    }
    let controller = SPUStandardUpdaterController(
      startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    self.controller = controller
    do {
      try controller.updater.start()
    } catch {
      state = .unavailable("Updates are unavailable: \(error.localizedDescription)")
      return
    }
    state = .ready
    let updater = controller.updater
    observations = [
      updater.publisher(for: \.canCheckForUpdates).receive(on: DispatchQueue.main).sink {
        [weak self] canCheck in
        MainActor.assumeIsolated { self?.state = canCheck ? .ready : .busy }
      },
      updater.publisher(for: \.automaticallyChecksForUpdates).receive(on: DispatchQueue.main)
        .sink { [weak self] enabled in
          MainActor.assumeIsolated { self?.automaticallyChecks = enabled }
        },
    ]
  }

  func setAutomaticallyChecks(_ enabled: Bool) {
    controller?.updater.automaticallyChecksForUpdates = enabled
  }

  func checkForUpdates() {
    guard state == .ready else { return }
    controller?.checkForUpdates(nil)
  }
}
