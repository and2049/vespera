import SwiftUI

/// One control instance per installed Special FX module. Showing an editor never changes
/// processing. A module outside the signal chain always shows its own power control off;
/// switching that control on adds the module to the chain, and switching it off afterwards
/// bypasses the module in place until it is removed from the chain.
@MainActor
final class SpecialFXCatalog: ObservableObject {
  static let slotPrefix = "specialFX."

  let modules: [LoadedModule]
  @Published private(set) var shownIndex = 0
  /// IDs of the modules in the signal chain.
  @Published private(set) var active: Set<String> = []
  @Published private(set) var error: String?
  /// Receives the whole Special FX section a change of `active` would process; throwing rejects
  /// the change.
  var onChange: (([[String: Any]]) throws -> Void)?

  var shownModule: LoadedModule? {
    modules.indices.contains(shownIndex) ? modules[shownIndex] : nil
  }
  /// The modules in the signal chain, in catalog order.
  var activeModules: [LoadedModule] { modules.filter { active.contains($0.id) } }

  init(directory: URL? = nil) {
    let (loaded, failures) = ModuleDiscovery.catalog(
      category: "special-fx",
      directories: directory.map { [$0] } ?? ModuleDiscovery.searchDirectories(),
      make: {
        try LoadedModule(
          manifest: $0.manifest, directory: $0.directory, category: "special-fx")
      },
      orderKey: \.familyOrderKey)
    modules = loaded
    if !failures.isEmpty { error = failures.joined(separator: " ") }
    for module in modules { setPower(module, false) }
  }

  static func slot(_ id: String) -> String { slotPrefix + id }

  func isActive(_ id: String) -> Bool { active.contains(id) }

  /// Whether a module's own power control is off. A module without one is never bypassed.
  func isBypassed(_ module: LoadedModule) -> Bool {
    module.bypassParameter.map { ((try? module.value($0)) ?? 1) < 0.5 } ?? false
  }

  /// Runs before a module's control instance takes a value; throwing leaves the value unchanged.
  /// Switching on a module outside the chain adds it, with the power value in the same request.
  /// Returns whether the audio side still needs the value as a parameter change.
  func parameterWillChange(_ module: LoadedModule, _ id: UInt32, _ value: Float) throws -> Bool {
    if id == module.bypassParameter {
      Task { @MainActor in self.objectWillChange.send() }
      if !isActive(module.id) {
        if value >= 0.5 {
          try commit(active.union([module.id]), power: (module.id, value))
        }
        return false
      }
    }
    return isActive(module.id)
  }

  /// Redraws what depends on a module's route after a parameter change that may select another.
  func parameterChanged(_ module: LoadedModule, _ id: UInt32) {
    if id == module.routeSelector { objectWillChange.send() }
  }

  /// Shows a module's editor. Never changes processing.
  func show(_ index: Int) {
    guard modules.indices.contains(index) else { return }
    shownIndex = index
  }

  /// Adds a module to the signal chain switched on, or removes it and switches it off, once the
  /// audio side accepts the section. A rejected change leaves everything as it was and reports
  /// why.
  func setActive(_ id: String, _ on: Bool) {
    guard let module = modules.first(where: { $0.id == id }), isActive(id) != on else { return }
    var next = active
    if on { next.insert(id) } else { next.remove(id) }
    do {
      try commit(next, power: on ? (id, 1) : nil)
      setPower(module, on)
    } catch { self.error = error.localizedDescription }
  }

  /// Switches a module in the chain on, or bypasses it in place.
  func setBypassed(_ id: String, _ bypassed: Bool) {
    guard isActive(id), let module = modules.first(where: { $0.id == id }),
      let bypass = module.bypassParameter
    else { return }
    do {
      try module.setValue(bypass, bypassed ? 0 : 1)
      error = nil
    } catch { self.error = error.localizedDescription }
  }

  private func commit(_ next: Set<String>, power: (id: String, value: Float)?) throws {
    do {
      try onChange?(try audioDescriptions(active: next, power: power))
      active = next
      error = nil
    } catch {
      self.error = error.localizedDescription
      throw error
    }
  }

  /// Sets a module's own power control on its control instance alone.
  private func setPower(_ module: LoadedModule, _ on: Bool) {
    guard let bypass = module.bypassParameter else { return }
    let handler = module.onParameterChange
    module.onParameterChange = nil
    try? module.setValue(bypass, on ? 1 : 0)
    module.onParameterChange = handler
  }

  /// Takes a shown editor and chain the audio side already processes, without calling
  /// `onChange`. Modules outside the chain are shown switched off.
  func restore(shown: Int?, active: Set<String>) {
    if let shown, modules.indices.contains(shown) { shownIndex = shown }
    self.active = active.filter { id in modules.contains { $0.id == id } }
    for module in modules where !isActive(module.id) { setPower(module, false) }
    error = nil
  }

  /// One description per module in `active` (the current chain by default), in catalog order,
  /// with staged settings where given. `power` is the value a module's power control is about
  /// to take.
  func audioDescriptions(
    active: Set<String>? = nil, staged: [String: StagedModuleSettings] = [:],
    power: (id: String, value: Float)? = nil
  ) throws -> [[String: Any]] {
    let active = active ?? self.active
    return try modules.filter { active.contains($0.id) }.map { module in
      var description =
        try staged[module.id].map { try module.audioDescription($0) }
        ?? module.audioDescription()
      description["slot"] = Self.slot(module.id)
      description.merge(module.routeDescription) { _, route in route }
      if let power, power.id == module.id,
        var parameters = description["parameters"] as? [[String: Any]]
      {
        for index in parameters.indices
        where parameters[index]["id"] as? UInt32 == module.bypassParameter {
          parameters[index]["value"] = power.value
        }
        description["parameters"] = parameters
      }
      return description
    }
  }
}
