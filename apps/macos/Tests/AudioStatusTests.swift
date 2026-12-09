import Foundation
import Testing

@testable import VesperaUI

private func status(_ state: String, candidate: String, error: String = "") throws -> AudioStatus {
  let json = """
    {"state": "\(state)", "recovery": "none", "lastError": 0, "input": [0, 0], "output": [0, 0],
     "candidate": {"generation": 1, "state": "\(candidate)", "error": "\(error)",
                   "activeGeneration": 0}}
    """
  return try JSONDecoder().decode(AudioStatus.self, from: Data(json.utf8))
}

@Test func anOpenStreamWhoseFirstRigFailedIsReportedAsFailed() throws {
  #expect(try status("running", candidate: "idle").failure == nil)
  #expect(try status("running", candidate: "failed", error: "Module failed").failure == nil)
  #expect(try status("prepared", candidate: "preparing").failure == nil)
  #expect(try status("prepared", candidate: "ready").failure == nil)
  #expect(
    try status("prepared", candidate: "failed", error: "Module failed").failure
      == "Audio could not start: Module failed")
  #expect(try status("stopped", candidate: "idle").failure?.hasPrefix("Audio stopped") == true)
  #expect(
    try status("recovery_required", candidate: "idle").failure?.hasPrefix("Audio stopped") == true)
}
