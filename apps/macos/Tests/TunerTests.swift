import Foundation
import Testing

@testable import VesperaUI

private func frequency(midi: Int, cents: Double = 0, reference: Double = 440) -> Double {
  reference * pow(2, (Double(midi - 69) * 100 + cents) / 1200)
}

@Test func notesAreNamedWithSharpsAndOctaves() throws {
  let a4 = try #require(TunerNote(frequency: 440, reference: 440))
  #expect(a4.label == "A4" && a4.midi == 69 && a4.cents == 0 && a4.isInTune)
  #expect(TunerNote(frequency: 82.4069, reference: 440)?.label == "E2")
  #expect(TunerNote(frequency: frequency(midi: 66), reference: 440)?.label == "F♯4")
  #expect(TunerNote(frequency: frequency(midi: 60), reference: 440)?.label == "C4")
  #expect(TunerNote(frequency: frequency(midi: 59), reference: 440)?.label == "B3")
  let low = try #require(TunerNote(frequency: 30.87, reference: 440))
  #expect(low.label == "B0" && abs(low.cents) < 1)
  let high = try #require(TunerNote(frequency: 1318.51, reference: 440))
  #expect(high.label == "E6" && abs(high.cents) < 1)
  for midi in 0...127 {
    let note = try #require(TunerNote(frequency: frequency(midi: midi), reference: 440))
    #expect(note.midi == midi && abs(note.cents) < 1e-6, "\(midi)")
  }
}

@Test func deviationsStayWithinHalfASemitoneAndHalfwayReadsFlatOfTheUpperNote() throws {
  let sharp = try #require(TunerNote(frequency: frequency(midi: 40, cents: 49.9), reference: 440))
  #expect(sharp.label == "E2" && abs(sharp.cents - 49.9) < 1e-6)
  #expect(!sharp.isInTune)
  let flat = try #require(TunerNote(frequency: frequency(midi: 40, cents: -49.9), reference: 440))
  #expect(flat.label == "E2" && abs(flat.cents + 49.9) < 1e-6)

  let above = try #require(TunerNote(frequency: frequency(midi: 40, cents: 50), reference: 440))
  #expect(above.label == "F2" && above.cents == -50)
  let below = try #require(TunerNote(frequency: frequency(midi: 40, cents: -50), reference: 440))
  #expect(below.label == "E2" && below.cents == -50)

  #expect(TunerNote(frequency: frequency(midi: 40, cents: 3), reference: 440)?.isInTune == true)
  #expect(TunerNote(frequency: frequency(midi: 40, cents: -3), reference: 440)?.isInTune == true)
  #expect(TunerNote(frequency: frequency(midi: 40, cents: 3.1), reference: 440)?.isInTune == false)
}

@Test func theReferencePitchMovesEveryNote() throws {
  for reference in [415.0, 440, 466] {
    let a4 = try #require(TunerNote(frequency: reference, reference: reference))
    #expect(a4.label == "A4" && a4.cents == 0, "\(reference)")
    let flat = frequency(midi: 40, cents: -20, reference: reference)
    let e2 = try #require(TunerNote(frequency: flat, reference: reference))
    #expect(e2.label == "E2" && abs(e2.cents + 20) < 1e-6, "\(reference)")
  }
  // 440 Hz against A4 = 415 is a semitone up, A♯4.
  #expect(TunerNote(frequency: 440, reference: 415)?.label == "A♯4")
  // 440 Hz against A4 = 466 is about a semitone down, G♯4.
  #expect(TunerNote(frequency: 440, reference: 466)?.label == "G♯4")
}

@Test func unusableFrequenciesHaveNoNote() {
  for value in [0, -82.4, .nan, .infinity, -.infinity] {
    #expect(TunerNote(frequency: value, reference: 440) == nil, "\(value)")
  }
  for reference in [0, -440, .nan, .infinity] {
    #expect(TunerNote(frequency: 440, reference: reference) == nil, "\(reference)")
  }
}

@Test func readingsAreShownAsSignedCentsOrHertz() throws {
  func text(_ cents: Double) -> String? {
    TunerNote(frequency: frequency(midi: 40, cents: cents), reference: 440)?.centsText
  }
  #expect(text(12.4) == "+12 ¢")
  #expect(text(-7.6) == "−8 ¢")
  #expect(text(-0.4) == "0 ¢")
  #expect(TunerNote.hertzText(82.4069) == "82.4 Hz")
}

private func status(tuner: String?) throws -> AudioStatus {
  let field = tuner.map { #", "tuner": \#($0)"# } ?? ""
  let json = """
    {"state": "running", "recovery": "none", "lastError": 0, "input": [0, 0], "output": [0, 0],
     "candidate": null\(field)}
    """
  return try JSONDecoder().decode(AudioStatus.self, from: Data(json.utf8))
}

@Test func statusCarriesTheTunerOnlyWhileItIsEnabled() throws {
  #expect(try status(tuner: nil).tuner == nil)
  #expect(try status(tuner: #"{"frequency": 82.41}"#).tuner == TunerStatus(frequency: 82.41))
  #expect(try status(tuner: #"{"frequency": null}"#).tuner == TunerStatus(frequency: nil))
}

/// A tuner over in-memory defaults, with a bridge that records each request and can refuse them.
@MainActor
private final class TunerFixture: BridgeSender {
  let defaults = MemoryDefaults()
  var requests: [[String: Any]] = []
  var errors: [String] = []
  var refuses = false

  lazy var tuner = controller()

  func controller() -> TunerController {
    TunerController(
      defaults: defaults, bridge: { [unowned self] in self },
      report: { [unowned self] in errors.append($0.localizedDescription) })
  }

  func send<Request: BridgeRequest>(_ request: Request) throws -> Request.Reply {
    if refuses { throw AmpError.message("Unknown operation: tuner") }
    requests.append(try wireRequest(request))
    return try JSONDecoder().decode(Request.Reply.self, from: Data("null".utf8))
  }

  func sent() -> [String] {
    requests.map { "\($0["op"]!) \($0["enabled"]!) \($0["muted"]!)" }
  }
}

@MainActor
@Test func openingTogglingMuteAndClosingSendExactlyTheirRequests() throws {
  let fixture = TunerFixture()
  #expect(fixture.tuner.state == .closed && fixture.tuner.settings.muted)
  fixture.tuner.open()
  fixture.tuner.open()
  #expect(fixture.tuner.state == .open)
  let opening: [[String: Any]] = [["op": "tuner", "enabled": true, "muted": true]]
  #expect(sameJSON(fixture.requests, opening))
  fixture.tuner.setMuted(false)
  fixture.tuner.setMuted(false)
  fixture.tuner.close()
  fixture.tuner.close()
  #expect(fixture.tuner.state == .closed)
  #expect(fixture.sent() == ["tuner 1 1", "tuner 1 0", "tuner 0 0"])
  let closing: [String: Any] = ["op": "tuner", "enabled": false, "muted": false]
  #expect(sameJSON(fixture.requests.last!, closing))

  // Mute changed while closed is remembered and sent with the next opening.
  fixture.tuner.setMuted(true)
  #expect(fixture.requests.count == 3)
  fixture.tuner.open()
  #expect(fixture.sent().last == "tuner 1 1")
  #expect(fixture.errors.isEmpty)
}

@MainActor
@Test func tunerSettingsAreRememberedButItAlwaysStartsClosed() {
  let fixture = TunerFixture()
  fixture.tuner.open()
  fixture.tuner.setMuted(false)
  fixture.tuner.setReference(441)
  fixture.tuner.setDisplay(.hertz)
  let next = fixture.controller()
  #expect(next.state == .closed)
  #expect(next.settings == .init(muted: false, reference: 441, display: .hertz))

  fixture.tuner.setReference(500)
  #expect(fixture.tuner.settings.reference == 466)
  fixture.tuner.setReference(.nan)
  fixture.tuner.setReference(400)
  #expect(fixture.controller().settings.reference == 415)

  fixture.defaults.set(
    try? JSONEncoder().encode(TunerController.Settings(muted: false, reference: 1000)),
    forKey: TunerController.settingsKey)
  #expect(fixture.controller().settings == .init())
}

@MainActor
@Test func readingsArriveOnlyWhileOpen() {
  let fixture = TunerFixture()
  fixture.tuner.apply(TunerStatus(frequency: 82.41))
  #expect(fixture.tuner.frequency == nil)
  fixture.tuner.open()
  fixture.tuner.apply(TunerStatus(frequency: 82.41))
  #expect(fixture.tuner.note?.label == "E2")
  fixture.tuner.apply(TunerStatus(frequency: nil))
  #expect(fixture.tuner.frequency == nil)
  fixture.tuner.apply(TunerStatus(frequency: .infinity))
  #expect(fixture.tuner.frequency == nil)
  fixture.tuner.apply(TunerStatus(frequency: 110))
  fixture.tuner.close()
  #expect(fixture.tuner.frequency == nil)
}

@MainActor
@Test func aRefusedTunerRequestIsReportedAndChangesNothing() {
  let fixture = TunerFixture()
  fixture.refuses = true
  fixture.tuner.open()
  #expect(fixture.tuner.state == .closed)
  #expect(fixture.errors == ["Unknown operation: tuner"])

  fixture.refuses = false
  fixture.tuner.open()
  fixture.refuses = true
  fixture.tuner.setMuted(false)
  #expect(fixture.tuner.settings.muted)
  fixture.tuner.close()
  #expect(fixture.tuner.state == .closed)
  #expect(fixture.errors.count == 3)
}
