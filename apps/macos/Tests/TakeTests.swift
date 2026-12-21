import Foundation
import Testing

@testable import VesperaUI

/// A take controller over a scratch folder, with a bridge that records each request and finishes
/// a render as soon as it starts.
@MainActor
private final class TakeFixture {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let defaults = MemoryDefaults()
  var date = Date(timeIntervalSince1970: 1_796_480_000)
  var requests: [[String: Any]] = []
  var saveFolders: [URL] = []
  var errors: [String] = []

  lazy var takes = controller()

  func controller() -> TakeController {
    TakeController(
      directory: root, defaults: defaults,
      prompts: .init(
        chooseInput: { nil },
        saveOutput: { [unowned self] _, folder in
          saveFolders.append(folder)
          return nil
        }),
      bridge: { [unowned self] in self }, isAudioRunning: { true },
      configuration: {
        RigConfiguration(
          amp: nil, cabinet: [], eq: [], specialFX: [], preFX: [], postFX: [],
          globals: GlobalControlSettings())
      }, bpm: { 111 },
      blockSize: { 256 }, report: { [unowned self] in errors.append($0.localizedDescription) },
      notify: { _ in }, now: { [unowned self] in date })
  }

  private func reply(to request: [String: Any]) throws -> Data {
    requests.append(request)
    return try JSONSerialization.data(withJSONObject: [
      "state": "done", "progress": 1, "output": request["output"]!, "peak": 0.5,
    ])
  }

  deinit { try? FileManager.default.removeItem(at: root) }
}

extension TakeFixture: BridgeSender {
  func send<Request: BridgeRequest>(_ request: Request) throws -> Request.Reply {
    try JSONDecoder().decode(Request.Reply.self, from: reply(to: wireRequest(request)))
  }
}

@MainActor
@Test func aReampStartsAtTheTakeBeatAndSavesBesideItsSource() throws {
  let fixture = TakeFixture()
  let folder = fixture.root.appendingPathComponent("2026-12-05")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let source = folder.appendingPathComponent("Take.wav")
  try Data().write(to: source)
  try Data(#"{"bpm": 97, "beat": 12.5, "blockSize": 128}"#.utf8)
    .write(to: folder.appendingPathComponent("Take.json"))

  fixture.takes.startReamp(source)
  var request = try #require(fixture.requests.last)
  #expect(request["bpm"] as? Double == 97)
  #expect(request["beat"] as? Double == 12.5)
  #expect(request["blockSize"] as? Int == 128)

  // The save panel opens in the source's folder; declining it leaves the render unsaved.
  #expect(fixture.saveFolders.map(\.path) == [folder.path])
  #expect(fixture.takes.reamp == .finished(peak: 0.5, destination: nil))

  // A file without a sidecar renders at the current tempo from beat zero.
  let bare = folder.appendingPathComponent("Other.wav")
  try Data().write(to: bare)
  let other = TakeFixture()
  other.takes.startReamp(bare)
  request = try #require(other.requests.last)
  #expect(request["bpm"] as? Double == 111)
  #expect(request["beat"] as? Double == 0)
  #expect(request["blockSize"] as? Int == 256)
}
