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
