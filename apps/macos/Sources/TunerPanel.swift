import ModuleSDK
import SwiftUI

/// The tuner's options panel above the tempo pill: a needle scale of ±50 cents with the nearest
/// note, the reading in cents or hertz, and the reference pitch.
struct TunerPanel: View {
  @ObservedObject var tuner: TunerController
  let audioRunning: Bool
  let dismiss: () -> Void
  private let metrics = UISize.compact.metrics

  var body: some View {
    let note = audioRunning ? tuner.note : nil
    SettingsPanel(title: "Tuner") {
      SettingsIconButton(
        systemName: "speaker.slash",
        label: tuner.settings.muted ? "Unmute output while tuning" : "Mute output while tuning",
        tint: tuner.settings.muted ? Theme.clip : nil
      ) {
        tuner.setMuted(!tuner.settings.muted)
      }
      .accessibilityValue(tuner.settings.muted ? "Muted" : "Not muted")
      SettingsIconButton(systemName: "xmark", label: "Close tuner", action: dismiss)
    } content: {
      TunerScale(note: note, metrics: metrics)
      HStack {
        SettingsSegmentedControl(
          title: "Tuner reading",
          options: [
            SettingsOption(id: TunerController.Display.cents.rawValue, title: "Cents"),
            SettingsOption(id: TunerController.Display.hertz.rawValue, title: "Hz"),
          ],
          selection: Binding(
            get: { tuner.settings.display.rawValue },
            set: { tuner.setDisplay(TunerController.Display(rawValue: $0) ?? .cents) })
        ).fixedSize()
        Spacer()
        Text(reading(note))
          .font(Theme.valueFont(metrics.font_size + 1))
          .foregroundStyle(note == nil ? Theme.secondary : Theme.primary)
          .accessibilityLabel("Tuner reading")
      }
      HStack(spacing: metrics.label_gap) {
        SettingsLabel("Reference A4")
        Spacer()
        SettingsIconButton(systemName: "minus", label: "Lower reference pitch") {
          tuner.setReference(tuner.settings.reference - TunerController.referenceStep)
        }
        .disabled(tuner.settings.reference <= TunerController.referenceRange.lowerBound)
        Text(String(format: "%.0f Hz", tuner.settings.reference))
          .font(Theme.valueFont(metrics.font_size)).foregroundStyle(Theme.primary)
          .frame(minWidth: 48)
          .accessibilityLabel("Reference pitch")
        SettingsIconButton(systemName: "plus", label: "Raise reference pitch") {
          tuner.setReference(tuner.settings.reference + TunerController.referenceStep)
        }
        .disabled(tuner.settings.reference >= TunerController.referenceRange.upperBound)
      }
      if !audioRunning {
        Text("Start audio to use the tuner")
          .font(Theme.font(metrics.label_font_size)).foregroundStyle(Theme.secondary)
      }
    }
    .controlPanel(dismiss: dismiss)
  }

  private func reading(_ note: TunerNote?) -> String {
    guard let note, let frequency = tuner.frequency else { return "—" }
    switch tuner.settings.display {
    case .cents: return note.centsText
    case .hertz: return TunerNote.hertzText(frequency)
    }
  }
}

/// A line from −50 to +50 cents with a circle naming the note at the deviation; the circle rests
/// empty in the middle without a reading.
private struct TunerScale: View {
  let note: TunerNote?
  let metrics: vs_ui_metrics
  private let diameter: CGFloat = 34

  var body: some View {
    HStack(spacing: metrics.label_gap) {
      Text("−50")
      GeometryReader { geometry in
        let travel = max(0, geometry.size.width - diameter) / 2
        ZStack {
          Rectangle().fill(Theme.track).frame(height: 2)
          Rectangle().fill(Theme.divider).frame(width: 1, height: diameter / 2)
          needle
            .offset(x: CGFloat((note?.cents ?? 0) / 50) * travel)
            .transaction(value: note?.midi) { $0.animation = nil }
            .animation(.easeOut(duration: 0.08), value: note?.cents)
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
      }
      .frame(height: diameter + 4)
      Text("+50")
    }
    .font(Theme.valueFont(metrics.label_font_size))
    .foregroundStyle(Theme.secondary)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Tuning")
    .accessibilityValue(accessibilityValue)
  }

  private var needle: some View {
    let inTune = note?.isInTune == true
    return ZStack {
      Circle().fill(inTune ? Theme.fill : note == nil ? Theme.panel : Theme.control)
      Circle().strokeBorder(
        note == nil ? Theme.border : inTune ? Theme.fill : Theme.label,
        lineWidth: Theme.borderWidth)
      if let note {
        Text(note.label)
          .font(Theme.font(metrics.font_size, weight: .semibold))
          .foregroundStyle(inTune ? Theme.onFill : Theme.primary)
          .minimumScaleFactor(0.7)
          .lineLimit(1)
          .padding(.horizontal, 3)
      }
    }
    .frame(width: diameter, height: diameter)
  }

  private var accessibilityValue: String {
    guard let note else { return "No pitch" }
    if note.isInTune { return "\(note.label), in tune" }
    let cents = Int(abs(note.cents).rounded())
    return "\(note.label), \(cents) cents \(note.cents < 0 ? "flat" : "sharp")"
  }
}
