import SwiftUI

struct CabinetStackLayout {
  // The cabinet packages' support plane is a 459.5-point amp-head mount scaled to 620 wide.
  static let mountY: CGFloat = 278.212890625

  static func headSize(viewSize: CGSize, previewHeight: CGFloat) -> CGSize {
    let mountHeight = max(1, viewSize.height - previewHeight)
    let scale = min(620 / viewSize.width, mountY / mountHeight)
    return CGSize(width: viewSize.width * scale, height: viewSize.height * scale)
  }
}

struct AmpPresentation: View {
  let amp: LoadedModule
  let cabinet: LoadedModule?

  var body: some View {
    GeometryReader { geometry in
      let scale = min(
        geometry.size.width / amp.preferredViewSize.width,
        geometry.size.height / amp.preferredViewSize.height)
      ZStack(alignment: .bottom) {
        if let preview = cabinet?.cabinetPreview, amp.cabinetPreviewHeight > 0 {
          CabinetPreview(
            image: preview, width: amp.preferredViewSize.width * scale,
            height: amp.cabinetPreviewHeight * scale
          )
          .allowsHitTesting(false)
        }
        ModulePanel(module: amp)
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
    }
  }
}

struct CabinetPreview: View {
  let image: NSImage
  let width: CGFloat
  let height: CGFloat

  var body: some View {
    Image(nsImage: image)
      .resizable().interpolation(.high)
      .frame(width: width, height: width * image.size.height / image.size.width)
      .frame(width: width, height: height, alignment: .top)
      .clipped()
  }
}

struct CabinetPage: View {
  @ObservedObject var catalog: CabinetCatalog

  @State private var expanded: String?

  var body: some View {
    ZStack(alignment: .bottom) {
      GeometryReader { geometry in
        let scale = min(geometry.size.width / 1024, geometry.size.height / 610)
        ZStack(alignment: .top) {
          if let cabinet = catalog.activeCabinet {
            if let panel = cabinet.cabinetPanel {
              CabinetPanelView(module: cabinet, panel: panel, expanded: $expanded)
                .id(cabinet.id)
            } else {
              ModulePanel(module: cabinet)
                .id(cabinet.id)
                .frame(width: 1024, height: 610)
            }
          }
          if let amp = catalog.amp {
            let size = CabinetStackLayout.headSize(
              viewSize: amp.preferredViewSize, previewHeight: amp.cabinetPreviewHeight)
            ModulePanel(module: amp)
              .frame(width: size.width, height: size.height)
              .offset(
                y: CabinetStackLayout.mountY - size.height
                  * (1 - amp.cabinetPreviewHeight / amp.preferredViewSize.height)
              )
              .allowsHitTesting(false)
          }
        }
        .frame(width: 1024, height: 610, alignment: .top)
        .clipped()
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: 1024 * scale, height: 610 * scale, alignment: .topLeading)
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)
      }
      BottomScrim()
      HStack(spacing: 12) {
        Button(action: catalog.toggleEnabled) {
          CarouselControlIcon(name: "power")
            .frame(width: 56, height: 56).contentShape(Rectangle())
            .opacity(catalog.enabled ? 1 : 0.4)
        }
        .buttonStyle(.plain)
        .disabled(catalog.activeCabinet == nil)
        .help(catalog.enabled ? "Bypass cabinet" : "Enable cabinet")
        .accessibilityLabel("Cabinet power")
        .accessibilityValue(catalog.enabled ? "On" : "Off")
        BrowsableCarousel(
          modules: catalog.cabinets, selectedIndex: catalog.selectedIndex,
          label: "Cabinet selection", browseTitle: "Browse cabinets",
          disabledHint: catalog.locked ? "Unlink cabinet to choose another" : nil,
          expanded: $expanded, onSelect: catalog.select
        )
        Button(action: catalog.toggleLock) {
          CarouselControlIcon(name: catalog.locked ? "link" : "unlink")
            .frame(width: 56, height: 56).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(catalog.locked ? "Unlink cabinet from amplifier" : "Link cabinet to amplifier")
        .accessibilityLabel(
          catalog.locked ? "Unlink cabinet from amplifier" : "Link cabinet to amplifier")
      }
      .padding(.bottom, 12)
    }
    .background {
      if expanded == nil, !catalog.locked {
        CarouselScrollInput(
          onStep: CarouselNavigation(
            count: catalog.cabinets.count, selectedIndex: catalog.selectedIndex,
            onSelect: catalog.select
          ).step)
      }
    }
    .overlay(alignment: .top) {
      if let error = catalog.error {
        Text(error).statusMessage()
      }
    }
  }

}
