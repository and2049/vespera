import SwiftUI

/// Shade behind the bottom row of the amp and cabinet pages, keeping the row legible over
/// cabinet artwork.
struct BottomScrim: View {
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    // Dark ink needs a pale field across the whole row, so the light scrim reaches full strength
    // above the icons rather than at the bottom edge.
    LinearGradient(
      stops: [
        .init(color: Theme.bottomScrim.opacity(0), location: 0),
        .init(color: Theme.bottomScrim, location: colorScheme == .light ? 0.55 : 1),
      ], startPoint: .top, endPoint: .bottom
    )
    .frame(height: 100)
    .allowsHitTesting(false)
  }
}

struct AmpCarousel: View {
  @ObservedObject var catalog: AmpCatalog
  var showsPanel = true
  var cabinet: LoadedModule? = nil
  var showsEqualizer = false
  @State private var expanded: String?

  var body: some View {
    ZStack(alignment: .bottom) {
      if showsPanel, showsEqualizer, let equalizer = catalog.activeAmp?.equalizer {
        ModulePanel(module: equalizer)
          .id(equalizer.id)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if showsPanel, !showsEqualizer, let amp = catalog.activeAmp {
        AmpPresentation(amp: amp, cabinet: cabinet)
          .id(amp.id)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        Spacer()
      }
      if showsPanel, cabinet != nil {
        BottomScrim()
      }
      VStack(spacing: 0) {
        if let error = catalog.error {
          Text(error)
            .statusMessage()
            .padding(.horizontal, 50)
        }
        BrowsableCarousel(
          modules: catalog.amps, selectedIndex: catalog.selectedIndex,
          label: "Amplifier selection", browseTitle: "Browse amplifiers", expanded: $expanded,
          onSelect: catalog.select)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background {
      if expanded == nil {
        CarouselScrollInput(
          onStep: CarouselNavigation(
            count: catalog.amps.count, selectedIndex: catalog.selectedIndex,
            onSelect: catalog.select
          ).step)
      }
    }
  }
}
