import ModuleSDK
import SwiftUI

struct TempoSettings: Codable, Equatable {
  var bpm = 120.0
  var enabled = false
  var level = -18.0

  var isValid: Bool {
    bpm.isFinite && (40...240).contains(bpm) && level.isFinite && (-60...0).contains(level)
  }
}

struct TempoControls: View {
  @ObservedObject var audio: AudioController
  private enum Panel { case tempo, midi, tuner }
  @State private var panel: Panel?
  @State private var editing = false
  @State private var draft = ""
  @State private var dragStart: Double?
  @FocusState private var focused: Bool

  private var pulse: Bool { audio.state == .running && audio.beatPulse }

  private func setBpm(_ value: Double) {
    guard value.isFinite else { return }
    var next = audio.tempo
    next.bpm = min(240, max(40, value))
    audio.updateTempo(next)
  }

  private func commit() {
    if let value = Double(draft) { setBpm(value) }
    editing = false
    focused = false
  }

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      if panel != nil {
        ControlPanelDismissLayer { panel = nil }
      }
      VStack(alignment: .trailing, spacing: 8) {
        if panel == .tempo { options }
        if panel == .midi { MIDIControls(audio: audio, dismiss: { panel = nil }) }
        if panel == .tuner {
          TunerPanel(
            tuner: audio.tuner, audioRunning: audio.state == .running, dismiss: { panel = nil })
        }
        pill
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    .onChange(of: audio.showsSettings) { _, shown in
      if shown {
        panel = nil
      }
    }
    .onChange(of: panel) { previous, current in
      if current == .tuner {
        audio.tuner.open()
      } else if previous == .tuner {
        audio.tuner.close()
      }
    }
    .onDisappear { audio.tuner.close() }
  }

  private let metrics = UISize.compact.metrics

  private var pill: some View {
    HStack(spacing: metrics.label_gap) {
      Button("MIDI") {
        panel = panel == .midi ? nil : .midi
      }.font(Theme.font(metrics.label_font_size))
        .foregroundStyle(panel == .midi ? Theme.primary : Theme.label)
        .accessibilityLabel("MIDI settings and mappings")
      ControlPillDivider(metrics: metrics)
      Circle().fill(Theme.primary.opacity(pulse ? 1 : 0.25)).frame(width: 5, height: 5)
        .accessibilityHidden(true)
      Group {
        if editing {
          TextField("BPM", text: $draft)
            .textFieldStyle(.plain).focused($focused).onSubmit { commit() }
            .onChange(of: focused) { _, value in if !value && editing { commit() } }
        } else {
          Text(audio.tempo.bpm, format: .number.precision(.fractionLength(0...1)))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .contentShape(Rectangle())
            .onTapGesture {
              draft = String(format: "%.1f", audio.tempo.bpm)
              editing = true
              focused = true
            }
            .gesture(
              DragGesture(minimumDistance: 4).onChanged { value in
                if dragStart == nil { dragStart = audio.tempo.bpm }
                setBpm((dragStart ?? audio.tempo.bpm) - Double(value.translation.height) / 2)
              }.onEnded { _ in dragStart = nil })
        }
      }
      .frame(width: 42)
      .font(Theme.valueFont(metrics.font_size + 1))
      .foregroundStyle(Theme.primary)
      .accessibilityLabel("Tempo in beats per minute")
      .accessibilityAdjustableAction { direction in
        setBpm(audio.tempo.bpm + (direction == .increment ? 1 : -1))
      }
      .help("Click to enter BPM; drag vertically to adjust")
      Text("BPM").font(Theme.font(metrics.label_font_size)).foregroundStyle(Theme.secondary)
      ControlPillDivider(metrics: metrics)
      Button {
        var next = audio.tempo
        next.enabled.toggle()
        audio.updateTempo(next)
      } label: {
        Image(systemName: "metronome").font(Theme.iconFont(metrics, grow: 1, weight: .regular))
          .foregroundStyle(audio.tempo.enabled ? Theme.primary : Theme.secondary)
      }
      .help(audio.tempo.enabled ? "Mute metronome" : "Enable metronome")
      .accessibilityLabel("Metronome")
      .accessibilityValue(audio.tempo.enabled ? "On" : "Off")
      Button {
        panel = panel == .tempo ? nil : .tempo
      } label: {
        Image(systemName: panel == .tempo ? "chevron.up" : "chevron.down")
          .font(Theme.disclosureChevronFont(metrics)).foregroundStyle(Theme.label)
      }
      .accessibilityLabel("Tempo options")
      ControlPillDivider(metrics: metrics)
      Button {
        panel = panel == .tuner ? nil : .tuner
      } label: {
        Image(systemName: "tuningfork").font(Theme.iconFont(metrics, grow: 1, weight: .regular))
          .foregroundStyle(panel == .tuner ? Theme.primary : Theme.secondary)
      }
      .help(panel == .tuner ? "Close tuner" : "Open tuner")
      .accessibilityLabel("Tuner")
      .accessibilityValue(panel == .tuner ? "Open" : "Closed")
    }
    .controlPill(metrics)
  }

  private var options: some View {
    SettingsPanel(title: "Metronome") {
      Text("4/4").font(Theme.valueFont(metrics.label_font_size)).foregroundStyle(Theme.secondary)
    } content: {
      VStack(alignment: .leading, spacing: metrics.label_gap) {
        HStack {
          SettingsLabel("Level")
          Spacer()
          Text("\(Int(audio.tempo.level)) dB").font(Theme.valueFont(metrics.font_size))
            .foregroundStyle(Theme.primary)
        }
        SettingsSlider(
          label: "Metronome level",
          value: Binding(
            get: { audio.tempo.level },
            set: { value in
              var next = audio.tempo
              next.level = value
              audio.updateTempo(next)
            }), range: -60...0, valueDescription: { "\(Int($0)) decibels" })
      }
      Button {
        audio.tapTempo()
      } label: {
        HStack {
          Text("Tap tempo")
          Spacer()
          Text(audio.tempo.bpm, format: .number.precision(.fractionLength(0...1)))
            .font(Theme.valueFont(metrics.font_size)).foregroundStyle(Theme.secondary)
        }
      }.buttonStyle(SettingsButtonStyle())
      Text(
        audio.state == .running
          ? "40–240 BPM · accented first beat" : "Start audio to hear the metronome"
      )
      .font(Theme.font(metrics.label_font_size)).foregroundStyle(Theme.secondary)
    }
    .controlPanel { panel = nil }
  }
}
