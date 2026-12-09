import Foundation

/// One request the audio bridge accepts: the fields it sends beside its `op`, and the value the
/// bridge replies with.
protocol BridgeRequest: Encodable {
  associatedtype Reply: Decodable
  static var op: BridgeOp { get }
}

@MainActor
protocol BridgeSender {
  func send<Request: BridgeRequest>(_ request: Request) throws -> Request.Reply
}

extension BridgeRequest {
  /// The JSON object the bridge receives: the request's fields and its `op`.
  func wireData() throws -> Data { try JSONEncoder().encode(BridgeEnvelope(request: self)) }
}

private struct BridgeEnvelope<Request: BridgeRequest>: Encodable {
  let request: Request
  private enum CodingKeys: String, CodingKey { case op }

  func encode(to encoder: Encoder) throws {
    try request.encode(to: encoder)
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(Request.op.rawValue, forKey: .op)
  }
}

extension KeyedEncodingContainer {
  /// Writes a parameter value as the exact value of its `Float`, so that a configuration the
  /// engine keeps as JSON compares equal to one in which the engine stored the same value itself.
  mutating func encode(parameterValue value: Float, forKey key: Key) throws {
    try encode(Double(value), forKey: key)
  }
}

// MARK: Replies

/// A reply whose value is not used.
struct IgnoredReply: Decodable {
  init(from decoder: Decoder) {}
}

/// A reply decoded when it can be, and nil otherwise, such as the null the bridge replies with
/// to a rig change while audio is stopped.
struct OptionalReply<Value: Decodable>: Decodable {
  let value: Value?

  init(from decoder: Decoder) { value = try? Value(from: decoder) }
}

/// What a request that can start replacing the rig learns from the audio status it replies with.
struct RigChangeStatus: Decodable {
  let candidate: CandidatePreparationStatus?
}

// MARK: Descriptions

/// A module as the audio side builds it: its binary and identity, its settings and, inside a
/// section, its slot.
struct ModuleDescription: Encodable {
  struct Parameter: Encodable {
    let id: UInt32
    var value: Float

    private enum CodingKeys: String, CodingKey { case id, value }

    func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(id, forKey: .id)
      try container.encode(parameterValue: value, forKey: .value)
    }
  }

  /// Opaque module state as lowercase hex digits.
  struct State: Encodable {
    let schema: UInt32
    let data: String
  }

  struct File: Encodable {
    let slot: UInt32
    let path: String
    /// `present`, or `missing` when the reference resolves to no file.
    let state: String
    let name: String
    let bytes: UInt64
    let sha256: String
  }

  var slot: String? = nil
  let binary: String
  let module: String
  let version: String
  var parameters: [Parameter]
  let resources: String
  var state: State? = nil
  var files: [File]? = nil
  /// True for a slot the host bypasses; absent otherwise.
  var bypassed: Bool? = nil
  /// Where a Special FX module processes; nil for every other section.
  var route: SpecialFXRouteDescription? = nil

  private enum CodingKeys: String, CodingKey {
    case slot, binary, module, version, parameters, resources, state, files, bypassed
    case placement, routing, routingSelector
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(slot, forKey: .slot)
    try container.encode(binary, forKey: .binary)
    try container.encode(module, forKey: .module)
    try container.encode(version, forKey: .version)
    try container.encode(parameters, forKey: .parameters)
    try container.encode(resources, forKey: .resources)
    try container.encodeIfPresent(state, forKey: .state)
    try container.encodeIfPresent(files, forKey: .files)
    try container.encodeIfPresent(bypassed, forKey: .bypassed)
    switch route {
    case .selector(let selector):
      try container.encode(selector, forKey: .routingSelector)
    case .fixed(let placement, let routing):
      try container.encode(placement.rawValue, forKey: .placement)
      try container.encodeIfPresent(routing, forKey: .routing)
    case nil: break
    }
  }

  /// Sets the parameter `id`, if described, to `value`.
  mutating func setParameter(_ id: UInt32?, to value: Float) {
    for index in parameters.indices where parameters[index].id == id {
      parameters[index].value = value
    }
  }
}

/// A Special FX module's routes as its descriptions carry them, unresolved: a static placement
/// and optional routing, or the selector for the audio side to resolve.
enum SpecialFXRouteDescription: Equatable {
  case fixed(SpecialFXPlacement, ModuleManifest.Routing?)
  case selector(ModuleManifest.RoutingSelector)
}

/// Every module section and the global controls; with `audio` and `tempo` it is everything audio
/// starts with.
struct RigConfiguration: Encodable {
  var amp: ModuleDescription?
  var cabinet: [ModuleDescription]
  var eq: [ModuleDescription]
  var specialFX: [ModuleDescription]
  var preFX: [ModuleDescription]
  var postFX: [ModuleDescription]
  var globals: GlobalControlSettings
  var audio: AudioConfiguration? = nil
  var tempo: TempoSettings? = nil

  private enum CodingKeys: String, CodingKey {
    case amp, cabinet, eq, specialFX, preFX, postFX, globals, audio, tempo
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    // Preset requests require the key; null means no amp.
    try container.encode(amp, forKey: .amp)
    try container.encode(cabinet, forKey: .cabinet)
    try container.encode(eq, forKey: .eq)
    try container.encode(specialFX, forKey: .specialFX)
    try container.encode(preFX, forKey: .preFX)
    try container.encode(postFX, forKey: .postFX)
    try container.encode(globals, forKey: .globals)
    try container.encodeIfPresent(audio, forKey: .audio)
    try container.encodeIfPresent(tempo, forKey: .tempo)
  }
}

// MARK: Requests

struct DevicesRequest: BridgeRequest {
  typealias Reply = [AudioDeviceInfo]
  static let op = BridgeOp.devices
}

struct StatusRequest: BridgeRequest {
  typealias Reply = AudioStatus
  static let op = BridgeOp.status
}

/// Opens the stream and builds the rig `configuration` describes, which carries `audio` and
/// `tempo`.
struct StartRequest: BridgeRequest {
  typealias Reply = AudioStatus
  static let op = BridgeOp.start
  let configuration: RigConfiguration
}

struct StopRequest: BridgeRequest {
  typealias Reply = IgnoredReply
  static let op = BridgeOp.stop
}

/// A live parameter change; the active amp's own parameters have no slot.
struct ParameterRequest: BridgeRequest {
  typealias Reply = IgnoredReply
  static let op = BridgeOp.parameter
  let slot: String?
  let id: UInt32
  let value: Float

  private enum CodingKeys: String, CodingKey { case slot, id, value }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(slot, forKey: .slot)
    try container.encode(id, forKey: .id)
    try container.encode(parameterValue: value, forKey: .value)
  }
}

/// Replaces the amp and the cabinet and EQ sections together.
struct RigRequest: BridgeRequest {
  typealias Reply = OptionalReply<RigChangeStatus>
  static let op = BridgeOp.rig
  let amp: ModuleDescription?
  let cabinet: [ModuleDescription]
  let eq: [ModuleDescription]

  private enum CodingKeys: String, CodingKey { case amp, cabinet, eq }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    // The audio side requires the key; null means no amp.
    try container.encode(amp, forKey: .amp)
    try container.encode(cabinet, forKey: .cabinet)
    try container.encode(eq, forKey: .eq)
  }
}

/// Replaces every module section and the global controls in one change.
struct PresetRequest: BridgeRequest {
  typealias Reply = OptionalReply<RigChangeStatus>
  static let op = BridgeOp.preset
  let rig: RigConfiguration

  func encode(to encoder: Encoder) throws { try rig.encode(to: encoder) }
}

struct PreFXRequest: BridgeRequest {
  typealias Reply = OptionalReply<RigChangeStatus>
  static let op = BridgeOp.preFX
  let modules: [ModuleDescription]
}

struct PostFXRequest: BridgeRequest {
  typealias Reply = OptionalReply<RigChangeStatus>
  static let op = BridgeOp.postFX
  let modules: [ModuleDescription]
}

struct SpecialFXRequest: BridgeRequest {
  typealias Reply = OptionalReply<RigChangeStatus>
  static let op = BridgeOp.specialFX
  let modules: [ModuleDescription]
}

/// Routes note MIDI from `source` (0 for none) on `channel` to `slot`.
struct MIDIRequest: BridgeRequest {
  typealias Reply = IgnoredReply
  static let op = BridgeOp.midi
  let source: Int32
  let channel: UInt32
  let slot: String
}

struct MIDIDevicesRequest: BridgeRequest {
  typealias Reply = [MIDISourceInfo]
  static let op = BridgeOp.midiDevices
}

struct MIDIPanicRequest: BridgeRequest {
  typealias Reply = IgnoredReply
  static let op = BridgeOp.midiPanic
}

struct TapRequest: BridgeRequest {
  typealias Reply = TempoSettings
  static let op = BridgeOp.tap
}

struct TempoRequest: BridgeRequest {
  typealias Reply = IgnoredReply
  static let op = BridgeOp.tempo
  let tempo: TempoSettings
}

struct GlobalsRequest: BridgeRequest {
  typealias Reply = IgnoredReply
  static let op = BridgeOp.globals
  let globals: GlobalControlSettings
}

/// Starts a take of the raw input at `path` and, with `processedPath`, of the processed output.
struct RecordStartRequest: BridgeRequest {
  typealias Reply = OptionalReply<AudioStatus>
  static let op = BridgeOp.record
  let action = "start"
  let path: String
  let processedPath: String?
}

struct RecordStopRequest: BridgeRequest {
  typealias Reply = OptionalReply<AudioStatus>
  static let op = BridgeOp.record
  let action = "stop"
}

/// Renders the recorded `input` through `configuration` into `output`.
struct ReampStartRequest: BridgeRequest {
  typealias Reply = OptionalReply<ReampStatus>
  static let op = BridgeOp.reamp
  let action = "start"
  let input: String
  let output: String
  let configuration: RigConfiguration
  let bpm: Double
  let beat: Double
  let blockSize: Int
}

struct ReampCancelRequest: BridgeRequest {
  typealias Reply = OptionalReply<ReampStatus>
  static let op = BridgeOp.reamp
  let action = "cancel"
}

/// Switches pitch detection on or off and, while it is on, whether the output is silenced.
/// Switching it off also releases the mute.
struct TunerRequest: BridgeRequest {
  typealias Reply = IgnoredReply
  static let op = BridgeOp.tuner
  let enabled: Bool
  let muted: Bool
}
