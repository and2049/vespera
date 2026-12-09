import Foundation

/// What the audio side reports while the tuner is enabled.
struct TunerStatus: Decodable, Equatable {
  /// The detected pitch in hertz, already steadied by the engine; nil while there is none or
  /// audio is not running.
  let frequency: Double?
}

/// The equal-tempered note nearest a frequency, and how far the frequency is from it.
struct TunerNote: Equatable {
  static let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
  /// Deviations within this many cents count as in tune.
  static let inTuneCents = 3.0

  /// MIDI note number: 69 is A4.
  let midi: Int
  /// From −50 inclusive to +50 exclusive; a frequency exactly halfway between two notes reads
  /// as 50 cents flat of the upper one.
  let cents: Double

  /// The note nearest `frequency` with A4 tuned to `reference`, or nil when either is not a
  /// positive finite number.
  init?(frequency: Double, reference: Double) {
    guard frequency.isFinite, frequency > 0, reference.isFinite, reference > 0 else { return nil }
    let offset = 1200 * log2(frequency / reference)
    guard offset.isFinite else { return nil }
    // Snapping to a millionth of a cent keeps frequencies computed for an exact boundary on the
    // side the half-open range promises.
    let snapped = (offset * 1e6).rounded() / 1e6
    let steps = ((snapped + 50) / 100).rounded(.down)
    midi = 69 + Int(steps)
    cents = snapped - steps * 100
  }

  var name: String { Self.names[(midi % 12 + 12) % 12] }
  var octave: Int { Int((Double(midi) / 12).rounded(.down)) - 1 }
  /// Name and octave, such as "E2" or "F♯3".
  var label: String { "\(name)\(octave)" }
  var isInTune: Bool { abs(cents) <= Self.inTuneCents }

  /// Whole cents with their sign, such as "+12 ¢", "−3 ¢" or "0 ¢".
  var centsText: String {
    let value = Int(cents.rounded())
    return value > 0 ? "+\(value) ¢" : value < 0 ? "−\(-value) ¢" : "0 ¢"
  }

  /// A frequency to one decimal, such as "82.4 Hz".
  static func hertzText(_ frequency: Double) -> String { String(format: "%.1f Hz", frequency) }
}

/// The tuner panel's pitch detection: open while the panel shows, with its settings remembered
/// between launches. Opening sends the engine the remembered mute; closing switches detection off,
/// which also releases the mute, and the tuner always starts closed.
@MainActor
final class TunerController: ObservableObject {
  enum State: Equatable {
    case closed
    /// The engine accepted the request to detect pitch with the current mute setting.
    case open
  }

  enum Display: String, Codable, CaseIterable {
    case cents
    case hertz
  }

  struct Settings: Codable, Equatable {
    /// Whether the output is silenced while the tuner is open.
    var muted = true
    /// A4 in hertz.
    var reference = 440.0
    var display = Display.cents

    var isValid: Bool { reference.isFinite && TunerController.referenceRange.contains(reference) }
  }

  static let settingsKey = "tuner.settings"
  nonisolated static let referenceRange = 415.0...466.0
  nonisolated static let referenceStep = 1.0

  @Published private(set) var state = State.closed
  @Published private(set) var settings: Settings
  /// The latest detected pitch while open; nil without one.
  @Published private(set) var frequency: Double?

  private let defaults: UserDefaults
  private let bridge: () throws -> any BridgeSender
  private let report: (Error) -> Void

  init(
    defaults: UserDefaults, bridge: @escaping () throws -> any BridgeSender,
    report: @escaping (Error) -> Void
  ) {
    self.defaults = defaults
    self.bridge = bridge
    self.report = report
    if let data = defaults.data(forKey: Self.settingsKey),
      let saved = try? JSONDecoder().decode(Settings.self, from: data), saved.isValid
    {
      settings = saved
    } else {
      settings = Settings()
    }
  }

  /// The note the latest pitch is nearest, against the reference pitch.
  var note: TunerNote? {
    frequency.flatMap { TunerNote(frequency: $0, reference: settings.reference) }
  }

  func open() {
    guard state == .closed else { return }
    do {
      _ = try bridge().send(TunerRequest(enabled: true, muted: settings.muted))
      state = .open
    } catch { report(error) }
  }

  func close() {
    guard state == .open else { return }
    state = .closed
    frequency = nil
    do { _ = try bridge().send(TunerRequest(enabled: false, muted: false)) } catch { report(error) }
  }

  /// Remembers `muted` and, while open, applies it; a rejected change keeps the previous one.
  func setMuted(_ muted: Bool) {
    guard muted != settings.muted else { return }
    if state == .open {
      do { _ = try bridge().send(TunerRequest(enabled: true, muted: muted)) } catch {
        report(error)
        return
      }
    }
    settings.muted = muted
    persist()
  }

  func setReference(_ reference: Double) {
    guard reference.isFinite else { return }
    let range = Self.referenceRange
    let clamped = min(range.upperBound, max(range.lowerBound, reference))
    guard clamped != settings.reference else { return }
    settings.reference = clamped
    persist()
  }

  func setDisplay(_ display: Display) {
    guard display != settings.display else { return }
    settings.display = display
    persist()
  }

  /// Takes the tuner part of a status, or nil when audio is not running.
  func apply(_ status: TunerStatus?) {
    let next =
      state == .open ? status?.frequency.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } : nil
    if next != frequency { frequency = next }
  }

  private func persist() {
    defaults.set(try? JSONEncoder().encode(settings), forKey: Self.settingsKey)
  }
}
