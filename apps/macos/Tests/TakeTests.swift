import Foundation
import Testing

@testable import VesperaUI

/// A take controller over a scratch folder, with a bridge that records each request, finishes a
/// take as soon as it is stopped, and finishes a render as soon as it starts.
@MainActor
private final class TakeFixture {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let defaults = MemoryDefaults()
  var date = Date(timeIntervalSince1970: 1_796_480_000)
  var requests: [[String: Any]] = []
  var saveFolders: [URL] = []
  var errors: [String] = []
  private var recordingPaths: [String: Any] = [:]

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
    if request["op"] as? String == "reamp" {
      return try JSONSerialization.data(withJSONObject: [
        "state": "done", "progress": 1, "output": request["output"]!, "peak": 0.5,
      ])
    }
    var recording: [String: Any] = ["frames": 96000, "sampleRate": 48000, "channels": 1]
    if request["action"] as? String == "start" {
      recordingPaths = request.filter { $0.key == "path" || $0.key == "processedPath" }
      recording["state"] = "recording"
    } else {
      recording["state"] = "idle"
      try Data().write(to: URL(fileURLWithPath: recordingPaths["path"] as! String))
    }
    recording.merge(recordingPaths) { current, _ in current }
    return try JSONSerialization.data(withJSONObject: [
      "state": "running", "recovery": "", "lastError": 0, "input": [Double](),
      "output": [Double](), "recording": recording,
    ])
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  /// Starts a take, then stops it, and returns the start request's paths.
  func record() -> (path: URL, processed: URL?) {
    takes.startRecording()
    takes.stopRecording()
    let start = requests[requests.count - 2]
    return (
      URL(fileURLWithPath: start["path"] as! String),
      (start["processedPath"] as? String).map(URL.init(fileURLWithPath:))
    )
  }
}

extension TakeFixture: BridgeSender {
  func send<Request: BridgeRequest>(_ request: Request) throws -> Request.Reply {
    try JSONDecoder().decode(Request.Reply.self, from: reply(to: wireRequest(request)))
  }
}

@MainActor
@Test func takesGoIntoAFolderForTheirLocalDay() throws {
  let fixture = TakeFixture()
  let day = TakeController.folderName(fixture.date)
  #expect(day.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil)

  let first = fixture.record()
  #expect(
    first.path.deletingLastPathComponent().path == fixture.root.appendingPathComponent(day).path)
  #expect(first.path.lastPathComponent == "\(TakeController.takeName(fixture.date)).wav")
  #expect(first.path.lastPathComponent.hasPrefix("Take \(day) "))
  #expect(first.processed == nil)
  var isDirectory: ObjCBool = false
  #expect(
    FileManager.default.fileExists(
      atPath: first.path.deletingLastPathComponent().path, isDirectory: &isDirectory)
      && isDirectory.boolValue)

  // A take that would overwrite an existing take, or an existing processed file, gets a number.
  let second = fixture.record()
  #expect(second.path.lastPathComponent == "\(TakeController.takeName(fixture.date)) 2.wav")
  try FileManager.default.removeItem(at: second.path)
  try Data().write(to: TakeController.processedURL(for: second.path))
  #expect(
    fixture.record().path.lastPathComponent == "\(TakeController.takeName(fixture.date)) 3.wav")

  // The next local day starts a new folder.
  fixture.date += 86_400
  let later = fixture.record()
  let nextDay = TakeController.folderName(fixture.date)
  #expect(nextDay != day)
  #expect(later.path.deletingLastPathComponent().lastPathComponent == nextDay)
  #expect(fixture.errors.isEmpty)
}

@MainActor
@Test func processedRecordingIsAPersistentChoiceForTheNextTake() {
  let fixture = TakeFixture()
  #expect(!fixture.takes.recordsProcessed)
  fixture.takes.setRecordsProcessed(true)
  #expect(fixture.controller().recordsProcessed)

  let take = fixture.record()
  #expect(take.processed == TakeController.processedURL(for: take.path))
  #expect(
    take.processed?.lastPathComponent
      == "\(TakeController.takeName(fixture.date)) processed.wav")
  #expect(take.processed?.deletingLastPathComponent() == take.path.deletingLastPathComponent())

  fixture.takes.setRecordsProcessed(false)
  #expect(!fixture.controller().recordsProcessed)
  #expect(fixture.record().processed == nil)
}

@MainActor
@Test func aFinishedTakeRemembersItsProcessedFile() throws {
  let fixture = TakeFixture()
  fixture.takes.setRecordsProcessed(true)
  let take = fixture.record()
  #expect(fixture.takes.recording == .idle)
  let last = try #require(fixture.takes.lastTake)
  #expect(last.path == take.path.path && last.processedPath == take.processed?.path)
  #expect(last.summary == "0:02 · 48 kHz · Mono · + processed")
  #expect(fixture.controller().lastTake == last)

  fixture.takes.setRecordsProcessed(false)
  fixture.date += 1
  _ = fixture.record()
  #expect(fixture.takes.lastTake?.processedPath == nil)
  #expect(fixture.takes.lastTake?.summary == "0:02 · 48 kHz · Mono")

  // Takes stored before processed files existed still decode.
  let stored = try JSONDecoder().decode(
    Take.self,
    from: Data(
      #"{"path":"/a.wav","frames":1,"sampleRate":48000,"channels":1,"droppedFrames":0}"#.utf8))
  #expect(stored.processedPath == nil)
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
