import Foundation
import Testing

@testable import VesperaUI

/// The JSON object `value` encodes to, as the audio side parses it.
func wireObject(_ value: some Encodable) throws -> [String: Any] {
  try #require(
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
}

/// The JSON objects `value` encodes to, as the audio side parses them.
func wireArray(_ value: some Encodable) throws -> [[String: Any]] {
  try #require(
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [[String: Any]])
}

/// The JSON object the bridge receives for `request`, `op` included.
func wireRequest(_ request: some BridgeRequest) throws -> [String: Any] {
  try #require(try JSONSerialization.jsonObject(with: request.wireData()) as? [String: Any])
}

/// Whether two parsed JSON values are equal, telling booleans, integers and fractional numbers
/// apart as the audio side's parser does.
func sameJSON(_ a: Any, _ b: Any) -> Bool {
  func kind(_ number: NSNumber) -> Int {
    CFGetTypeID(number) == CFBooleanGetTypeID() ? 0 : CFNumberIsFloatType(number) ? 2 : 1
  }
  switch (a, b) {
  case (let a as [String: Any], let b as [String: Any]):
    return a.count == b.count
      && a.allSatisfy { key, value in b[key].map { sameJSON(value, $0) } ?? false }
  case (let a as [Any], let b as [Any]):
    return a.count == b.count && zip(a, b).allSatisfy(sameJSON)
  case (let a as NSNumber, let b as NSNumber):
    return kind(a) == kind(b) && a == b
  case (let a as String, let b as String):
    return a == b
  case (is NSNull, is NSNull):
    return true
  default:
    return false
  }
}

/// One representative request per bridge operation and action, named as its fixture file.
enum BridgeFixtures {
  static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Fixtures/bridge")

  private static let package = "/Library/Audio/Plug-Ins/vespera/Amps/example.vespera"
  private static let hash = String(repeating: "0123456789abcdef", count: 4)

  static let amp = ModuleDescription(
    binary: "\(package)/amp.so", module: "org.example.amp", version: "1.2.0",
    parameters: [.init(id: 1, value: 1), .init(id: 2, value: 0.25)], resources: package,
    state: .init(schema: 2, data: "00ff10"),
    files: [
      .init(
        slot: 1, path: "\(package)/impulses/room.wav", state: "present", name: "room.wav",
        bytes: 48_000, sha256: hash),
      .init(slot: 2, path: "", state: "missing", name: "hall.wav", bytes: 96_000, sha256: hash),
    ])

  static let cabinet = ModuleDescription(
    slot: "cabinet", binary: "/Library/Audio/Plug-Ins/vespera/Cabinets/example.vespera/cab.so",
    module: "org.example.cab", version: "1.0.0", parameters: [.init(id: 1, value: 0.5)],
    resources: "/Library/Audio/Plug-Ins/vespera/Cabinets/example.vespera")

  static let equalizer = ModuleDescription(
    slot: "eq", binary: "\(package)/eq.so", module: "org.example.amp.eq", version: "1.2.0",
    parameters: [.init(id: 1, value: 1), .init(id: 2, value: 0.5)], resources: package)

  static let specialFX = [
    ModuleDescription(
      slot: "specialFX.org.example.chorus",
      binary: "/Library/Audio/Plug-Ins/vespera/Special FX/chorus.vespera/chorus.so",
      module: "org.example.chorus", version: "2.0.0",
      parameters: [.init(id: 1, value: 1), .init(id: 2, value: 0.5)],
      resources: "/Library/Audio/Plug-Ins/vespera/Special FX/chorus.vespera",
      route: .fixed(
        .afterEQ,
        ModuleManifest.Routing(input: "chain-input", mix: .init(parameter: 2, law: "crossfade")))),
    ModuleDescription(
      slot: "specialFX.org.example.reverb",
      binary: "/Library/Audio/Plug-Ins/vespera/Special FX/reverb.vespera/reverb.so",
      module: "org.example.reverb", version: "1.0.0",
      parameters: [.init(id: 1, value: 1), .init(id: 2, value: 0.75), .init(id: 3, value: 1)],
      resources: "/Library/Audio/Plug-Ins/vespera/Special FX/reverb.vespera",
      route: .selector(
        .init(
          parameter: 3,
          routes: [
            .init(placement: "before-pre-fx"),
            .init(
              placement: "after-eq",
              routing: .init(input: "chain-input", mix: .init(parameter: 2, law: "crossfade"))),
          ]))),
    ModuleDescription(
      slot: "specialFX.org.example.octave",
      binary: "/Library/Audio/Plug-Ins/vespera/Special FX/octave.vespera/octave.so",
      module: "org.example.octave", version: "1.0.0", parameters: [.init(id: 1, value: 0)],
      resources: "/Library/Audio/Plug-Ins/vespera/Special FX/octave.vespera",
      route: .fixed(.beforeAmp, nil)),
  ]

  static let preFX = [
    ModuleDescription(
      slot: "pre-fx.0", binary: "/Library/Audio/Plug-Ins/vespera/Pre FX/drive.vespera/drive.so",
      module: "org.example.drive", version: "1.0.0",
      parameters: [.init(id: 1, value: 1), .init(id: 2, value: 0.5)],
      resources: "/Library/Audio/Plug-Ins/vespera/Pre FX/drive.vespera"),
    ModuleDescription(
      slot: "a1b2c3d4-0000-4000-8000-000000000001",
      binary: "/Library/Audio/Plug-Ins/vespera/Pre FX/fuzz.vespera/fuzz.so",
      module: "org.example.fuzz", version: "1.0.0", parameters: [.init(id: 1, value: 0)],
      resources: "/Library/Audio/Plug-Ins/vespera/Pre FX/fuzz.vespera", bypassed: true),
  ]

  static let postFX = [
    ModuleDescription(
      slot: "post-fx.0", binary: "/Library/Audio/Plug-Ins/vespera/Post FX/delay.vespera/delay.so",
      module: "org.example.delay", version: "1.0.0",
      parameters: [.init(id: 1, value: 1), .init(id: 2, value: 0.375)],
      resources: "/Library/Audio/Plug-Ins/vespera/Post FX/delay.vespera",
      state: .init(schema: 1, data: "0a0b"))
  ]

  static let globals = GlobalControlSettings(
    inputGain: 3, gateEnabled: true, gateThreshold: -60, transpose: 0, stereoInput: false,
    doublerEnabled: true, doublerTime: 12.5, outputGain: -1.5)

  static let rig = RigConfiguration(
    amp: amp, cabinet: [cabinet], eq: [equalizer], specialFX: specialFX, preFX: preFX,
    postFX: postFX, globals: globals)

  static let emptyRig = RigConfiguration(
    amp: nil, cabinet: [], eq: [], specialFX: [], preFX: [], postFX: [],
    globals: GlobalControlSettings())

  static var requests: [(name: String, request: any BridgeRequest)] {
    var start = rig
    start.audio = AudioConfiguration(
      inputDevice: "BuiltInMicrophoneDevice", outputDevice: "BuiltInSpeakerDevice",
      inputChannels: [0, 1], outputChannels: [0, 1], sampleRate: 48_000, bufferSize: 128)
    start.tempo = TempoSettings(bpm: 96.5, enabled: true, level: -12)
    return [
      ("devices", DevicesRequest()),
      ("status", StatusRequest()),
      ("start", StartRequest(configuration: start)),
      ("stop", StopRequest()),
      ("parameter", ParameterRequest(slot: "pre-fx.0", id: 2, value: 0.75)),
      ("rig", RigRequest(amp: amp, cabinet: [cabinet], eq: [equalizer])),
      ("preset", PresetRequest(rig: rig)),
      ("preFX", PreFXRequest(modules: preFX)),
      ("postFX", PostFXRequest(modules: postFX)),
      ("specialFX", SpecialFXRequest(modules: specialFX)),
      ("midi", MIDIRequest(source: 0, channel: 1, slot: "specialFX")),
      ("midiDevices", MIDIDevicesRequest()),
      ("midiPanic", MIDIPanicRequest()),
      ("tap", TapRequest()),
      ("tempo", TempoRequest(tempo: TempoSettings(bpm: 132, enabled: false, level: -18))),
      ("globals", GlobalsRequest(globals: globals)),
      (
        "record-start",
        RecordStartRequest(
          path: "/Users/Shared/vespera/Takes/2026-12-05/Take 2026-12-05 09.30.00.wav",
          processedPath:
            "/Users/Shared/vespera/Takes/2026-12-05/Take 2026-12-05 09.30.00 processed.wav")
      ),
      ("record-stop", RecordStopRequest()),
      (
        "reamp-start",
        ReampStartRequest(
          input: "/Users/Shared/vespera/Takes/2026-12-05/Take 2026-12-05 09.30.00.wav",
          output: "/private/tmp/vespera reamp 6F1C2E1A-0000-4000-8000-000000000000.wav",
          configuration: emptyRig, bpm: 97, beat: 12.5, blockSize: 128)
      ),
      ("reamp-cancel", ReampCancelRequest()),
      ("tuner", TunerRequest(enabled: true, muted: true)),
    ]
  }
}

@Test func everyBridgeRequestEncodesAsItsWireFixture() throws {
  let requests = BridgeFixtures.requests
  let names = requests.map(\.name)
  #expect(Set(names).count == names.count)
  let files = try FileManager.default.contentsOfDirectory(atPath: BridgeFixtures.folder.path)
    .filter { $0.hasSuffix(".json") }
  #expect(Set(files) == Set(names.map { "\($0).json" }))
  #expect(Set(requests.map { type(of: $0.request).op }).count == BridgeOp.allCases.count)
  for (name, request) in requests {
    let fixture = try JSONSerialization.jsonObject(
      with: Data(contentsOf: BridgeFixtures.folder.appendingPathComponent("\(name).json")))
    let encoded = try JSONSerialization.jsonObject(with: request.wireData())
    #expect(sameJSON(encoded, fixture), "\(name)")
    #expect((encoded as? [String: Any])?["op"] as? String == type(of: request).op.rawValue)
  }
}

@Test func wireComparisonTellsKindsAndAbsenceApart() throws {
  func parse(_ text: String) throws -> Any {
    try JSONSerialization.jsonObject(with: Data(text.utf8))
  }
  let value = #"{"a":[1,0.5,true,null,"x",{"b":-2}]}"#
  #expect(sameJSON(try parse(value), try parse(value)))
  for (left, right) in [
    (#"{"a":1}"#, #"{"a":1.5}"#), (#"{"a":1}"#, #"{"a":1.0}"#), (#"{"a":1}"#, #"{"a":true}"#),
    (#"{"a":0}"#, #"{"a":false}"#), (#"{"a":null}"#, #"{}"#), (#"{"a":1}"#, #"{"a":"1"}"#),
    (#"{"a":[1,2]}"#, #"{"a":[2,1]}"#), (#"{"a":1}"#, #"{"a":1,"b":2}"#),
  ] {
    #expect(!sameJSON(try parse(left), try parse(right)), "\(left) \(right)")
  }
}

@Test func optionalValuesKeepTheirWireForm() throws {
  let amp = BridgeFixtures.amp
  var bare = amp
  bare.state = nil
  bare.files = nil
  let encoded = try wireObject(bare)
  #expect(Set(encoded.keys) == ["binary", "module", "version", "parameters", "resources"])
  #expect(try wireRequest(ParameterRequest(slot: nil, id: 1, value: 1))["slot"] == nil)
  #expect(
    try wireRequest(RecordStartRequest(path: "/a.wav", processedPath: nil)).keys.sorted() == [
      "action", "op", "path",
    ])
  let rig = try wireRequest(RigRequest(amp: nil, cabinet: [], eq: []))
  #expect(rig["amp"] is NSNull)
  let configuration = try wireObject(BridgeFixtures.emptyRig)
  #expect(configuration["amp"] is NSNull)
  #expect(configuration["audio"] == nil && configuration["tempo"] == nil)
  // A parameter value is the exact value of its Float, not the shortest decimal for it.
  let value = try wireRequest(ParameterRequest(slot: nil, id: 1, value: 0.8))["value"]
  #expect((value as? NSNumber)?.doubleValue == Double(Float(0.8)))
}
