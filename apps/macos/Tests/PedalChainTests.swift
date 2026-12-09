import Foundation
import Testing

@testable import VesperaUI

/// A catalog over three installed modules: `a` (with a power parameter), `b` (without one) and
/// `rack` (four board units wide, with a power parameter), discovered in that order.
@MainActor
private final class ChainFixture {
  let root: URL
  let packages: [TestModulePackage]
  let board: PedalCatalog
  var changes: [[[String: Any]]] = []

  init(position: PedalCatalog.Position = .post) throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    packages = [
      try TestModulePackage(category: position.rawValue, id: "org.example.a", parent: root),
      try TestModulePackage(
        category: position.rawValue, id: "org.example.b", bypass: nil, parent: root),
      try TestModulePackage(
        category: position.rawValue, id: "org.example.rack", boardWidth: 4, parent: root),
    ]
    board = PedalCatalog(position: position, directory: root)
    board.onChange = { [unowned self] in changes.append(try wireArray($0)) }
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  func id(_ module: String, _ occurrence: Int = 0) -> String {
    board.chain.filter { $0.module.id == "org.example.\(module)" }[occurrence].id
  }

  /// The audio-relevant state: descriptions serialized with sorted keys.
  func audioState() throws -> Data {
    try JSONSerialization.data(
      withJSONObject: wireArray(board.audioDescriptions()), options: .sortedKeys)
  }
}

@MainActor
@Test func choosingEditorsNeverChangesTheProcessingChain() throws {
  let fixture = try ChainFixture()
  let board = fixture.board
  #expect(board.error == nil)
  #expect(board.chain.map(\.module.id) == ["org.example.a", "org.example.b", "org.example.rack"])
  #expect(board.editors == .pedals([fixture.id("a"), fixture.id("b"), nil]))
  let modules = board.chain.map(\.module)
  try board.chain[0].module.setValue(2, 0.8)
  let before = try fixture.audioState()

  board.showEditor(fixture.id("rack"))
  #expect(board.editors == .rack(fixture.id("rack")))
  #expect(board.editors.spans == [.editor(fixture.id("rack"), width: 4)])
  #expect(board.hiddenInstances.map(\.id) == [fixture.id("a"), fixture.id("b")])
  board.chooseEditor(fixture.id("b"), in: 0)
  #expect(board.editors == .pedals([fixture.id("b"), nil, nil]))
  board.chooseEditor(fixture.id("a"), in: 2)
  board.chooseEditor(fixture.id("b"), in: 2)
  #expect(board.editors == .pedals([fixture.id("a"), nil, fixture.id("b")]))
  board.chooseEditor("", in: 0)
  board.chooseEditor("", in: 2)
  #expect(board.editors.visible.isEmpty)
  #expect(board.hiddenInstances.count == 3)

  #expect(fixture.changes.isEmpty)
  #expect(try fixture.audioState() == before)
  #expect(zip(board.chain.map(\.module), modules).allSatisfy { $0 === $1 })
  #expect(try board.chain[0].module.value(2) == 0.8)
  let slots = try wireArray(board.audioDescriptions()).map { $0["slot"] as? String }
  #expect(slots == board.chain.map(\.id))
}

@MainActor
@Test func duplicatesHaveIndependentIdentityAndState() throws {
  let fixture = try ChainFixture(position: .pre)
  let board = fixture.board
  let original = fixture.id("a")
  try board.chain[0].module.setValue(2, 0.9)
  try board.chain[0].module.setValue(1, 1)
  board.duplicate(original)
  #expect(fixture.changes.count == 1)
  #expect(board.chain[0].id == original)
  let copy = board.chain[1]
  #expect(copy.id != original && copy.module.id == "org.example.a")
  #expect(copy.module !== board.chain[0].module)
  #expect(copy.title == "External Test Amp 2")
  #expect(try copy.module.value(2) == 0.9 && copy.module.value(1) == 1)
  try copy.module.setValue(2, 0.2)
  #expect(try board.chain[0].module.value(2) == 0.9)
  #expect(board.editors.visible.contains(copy.id))

  board.add("org.example.a")
  let third = try #require(board.chain.last)
  #expect(third.title == "External Test Amp 3")
  #expect(try third.module.value(2) == 0.5)
  board.remove(copy.id)
  board.add("org.example.a")
  #expect(board.chain.last?.title == "External Test Amp 2")
  let ids = board.chain.map(\.id)
  #expect(Set(ids).count == ids.count)
  let slots = try #require(fixture.changes.last).map { $0["slot"] as? String }
  #expect(slots == ids)
}

@MainActor
@Test func reorderingAndBypassPreserveIdentitySettingsAndPosition() throws {
  let fixture = try ChainFixture()
  let board = fixture.board
  let a = fixture.id("a")
  let b = fixture.id("b")
  let rack = fixture.id("rack")
  let editors = board.editors
  try board.chain[0].module.setValue(2, 0.7)
  board.move(a, to: 2)
  #expect(board.chain.map(\.id) == [b, rack, a])
  #expect(try board.instance(a)?.module.value(2) == 0.7)
  board.move(rack, by: -1)
  #expect(board.chain.map(\.id) == [rack, b, a])
  #expect(board.editors == editors)

  board.setBypassed(b, true)
  #expect(board.instance(b)?.bypassed == true)
  #expect(board.chain.map(\.id) == [rack, b, a])
  let description = try #require(fixture.changes.last)
  #expect(description.map { $0["slot"] as? String } == [rack, b, a])
  #expect(description[1]["bypassed"] as? Bool == true)
  board.move(b, to: 0)
  #expect(board.instance(b)?.bypassed == true)
  #expect(try wireArray(board.audioDescriptions())[0]["bypassed"] as? Bool == true)
  board.setBypassed(b, false)
  #expect(try wireArray(board.audioDescriptions())[0]["bypassed"] == nil)

  let changes = fixture.changes.count
  try board.instance(a)?.module.setValue(1, 1)
  #expect(board.instance(a)?.bypassed == false)
  var parameters: [(String, UInt32, Float)] = []
  board.onParameterChange = { parameters.append(($0, $1, $2)) }
  board.setBypassed(a, true)
  #expect(board.instance(a)?.bypassed == true)
  #expect(parameters.count == 1 && parameters[0].0 == a && parameters[0].1 == 1)
  #expect(parameters[0].2 == 0)
  #expect(fixture.changes.count == changes)
  #expect(try wireArray(board.audioDescriptions()).map { $0["slot"] as? String } == [b, rack, a])
}

@MainActor
@Test func rejectedChainChangesRollBackModelAndEditors() throws {
  let fixture = try ChainFixture()
  let board = fixture.board
  try board.chain[0].module.setValue(1, 1)
  let ids = board.chain.map(\.id)
  let editors = board.editors
  let before = try fixture.audioState()
  board.onChange = { _ in throw AmpError.message("Rejected") }
  board.add("org.example.a")
  board.duplicate(ids[0])
  board.remove(ids[0])
  board.move(ids[0], to: 2)
  board.setBypassed(ids[1], true)
  #expect(board.chain.map(\.id) == ids)
  #expect(board.editors == editors)
  #expect(board.instance(ids[1])?.bypassed == false)
  #expect(board.error == "Rejected")
  #expect(try fixture.audioState() == before)

  board.onChange = nil
  board.onParameterChange = { _, _, _ in throw AmpError.message("Refused") }
  board.setBypassed(ids[0], true)
  #expect(board.instance(ids[0])?.bypassed == false)
  #expect(board.error == "Refused")
}

@MainActor
@Test func onlyADeclaredBypassParameterBypassesTheModule() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let package = try TestModulePackage(
    category: "post-fx", id: "org.example.level", bypass: nil, parent: root)
  let board = PedalCatalog(position: .post, directory: root)
  let instance = try #require(board.chain.first)
  #expect(instance.module.id == package.manifest.id && instance.module.bypassParameter == nil)
  #expect(instance.module.parameters.first?.name == "Enabled")
  var parameters = 0
  board.onParameterChange = { _, _, _ in parameters += 1 }
  board.setBypassed(instance.id, true)
  #expect(parameters == 0 && board.instance(instance.id)?.bypassed == true)
  #expect(try wireArray(board.audioDescriptions())[0]["bypassed"] as? Bool == true)
  #expect(try board.chain[0].module.value(1) == 0)
}

@MainActor
@Test func aBypassParameterOtherThanParameterOneBypassesTheModule() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let package = try TestModulePackage(
    category: "post-fx", id: "org.example.second", bypass: 2, parent: root)
  let board = PedalCatalog(position: .post, directory: root)
  let instance = try #require(board.chain.first)
  #expect(instance.module.id == package.manifest.id && instance.module.bypassParameter == 2)
  var changes: [UInt32] = []
  board.onParameterChange = { _, id, _ in changes.append(id) }
  board.setBypassed(instance.id, true)
  #expect(changes == [2] && board.instance(instance.id)?.bypassed == true)
  #expect(try board.chain[0].module.value(2) == 0)
  #expect(try board.chain[0].module.value(1) == 0)
  #expect(try wireArray(board.audioDescriptions())[0]["bypassed"] == nil)
  board.setBypassed(instance.id, false)
  #expect(changes == [2, 2] && board.instance(instance.id)?.bypassed == false)
  #expect(try board.chain[0].module.value(2) == 1)
}
