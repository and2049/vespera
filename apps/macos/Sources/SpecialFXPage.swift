import ModuleSDK
import SwiftUI

struct SpecialFXPage: View {
  @ObservedObject var catalog: SpecialFXCatalog
  @State private var expanded: String?
  @State private var showsChain = false

  var body: some View {
    VStack(spacing: 8) {
      SignalChainBar(
        title: "Special FX",
        entries: catalog.activeModules.map {
          .init(
            id: $0.id, title: $0.name, family: $0.pluginFamily,
            bypassed: catalog.isBypassed($0), visible: $0 === catalog.shownModule)
        },
        off: catalog.modules.count - catalog.active.count, showsChain: $showsChain,
        show: show)
      if let module = catalog.shownModule {
        if let controls = module.controlPanel {
          HStack(spacing: 48) {
            ModulePanel(module: module)
              .aspectRatio(module.preferredViewSize, contentMode: .fit)
            ControlPanelView(module: module, layout: controls)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .id(module.id)
        } else {
          ModulePanel(module: module).id(module.id)
        }
      } else {
        Text("Install a Special FX module to get started.")
          .foregroundStyle(Theme.secondary).frame(maxHeight: .infinity)
      }
      if let error = catalog.error {
        Text(error).statusMessage()
      }
      BrowsableCarousel(
        modules: catalog.modules, selectedIndex: catalog.shownIndex,
        label: "Special FX editor", browseTitle: "Browse Special FX", marked: catalog.active,
        expanded: $expanded, onSelect: catalog.show)
    }
    .padding(.top, 8)
    .padding(.horizontal, 38)
    .overlay(alignment: .top) {
      if showsChain {
        ZStack(alignment: .top) {
          Theme.scrim.contentShape(Rectangle())
            .onTapGesture { showsChain = false }
            .accessibilityLabel("Close signal chain")
          SpecialFXChainPanel(catalog: catalog, show: show) { showsChain = false }
            .frame(width: 640)
            .padding(.vertical, SignalChainOverlay.inset)
        }
      }
    }
    .carouselSwipe(
      count: catalog.modules.count, selectedIndex: catalog.shownIndex,
      enabled: expanded == nil && !showsChain, onSelect: catalog.show)
  }

  private func show(_ id: String) {
    if let index = catalog.modules.firstIndex(where: { $0.id == id }) { catalog.show(index) }
  }
}

/// Every installed Special FX module: those in the signal chain first, each where its route
/// places it, then the ones that are off.
struct SpecialFXChainPanel: View {
  @ObservedObject var catalog: SpecialFXCatalog
  let show: (String) -> Void
  let dismiss: () -> Void

  var body: some View {
    let off = catalog.modules.filter { !catalog.isActive($0.id) }
    SettingsPanel(title: "Special FX signal chain") {
      SettingsIconButton(systemName: "xmark", label: "Close signal chain", action: dismiss)
    } content: {
      SignalChainList(isEmpty: catalog.active.isEmpty, hasOff: !off.isEmpty) {
        ForEach(catalog.activeModules, id: \.id) { row($0, inChain: true) }
      } off: {
        ForEach(off, id: \.id) { row($0, inChain: false) }
      }
      if let error = catalog.error { Text(error).statusMessage().lineLimit(3) }
    }
  }

  private func row(_ module: LoadedModule, inChain: Bool) -> some View {
    SignalChainRow(
      title: module.name,
      subtitle: [module.pluginFamily, inChain ? module.route.phrase : nil].compactMap { $0 }
        .joined(separator: " · "),
      inChain: inChain, bypassed: catalog.isBypassed(module),
      visible: module === catalog.shownModule,
      setOn: { on in
        if inChain {
          catalog.setBypassed(module.id, !on)
        } else if on {
          catalog.setActive(module.id, true)
        }
      },
      show: { show(module.id) },
      actions: {
        if inChain {
          SettingsIconButton(systemName: "trash", label: "Remove \(module.name) from the chain") {
            catalog.setActive(module.id, false)
          }
        }
      })
  }
}
