import os

/// Intervals for the main-thread work that can stall the window, shown by Instruments' os_signpost
/// instrument under the subsystem dev.vespera.app.
enum Signposts {
  private static let signposter = OSSignposter(subsystem: "dev.vespera.app", category: "MainThread")

  static func interval<T>(_ name: StaticString, _ detail: String = "", _ work: () throws -> T)
    rethrows -> T
  {
    try signposter.withIntervalSignpost(name, "\(detail, privacy: .public)", around: work)
  }
}
