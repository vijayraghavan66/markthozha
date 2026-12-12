import SwiftUI

/// Real mic/playback RMS (0–1), isolated so only level-driven views re-render.
@MainActor
final class AudioLevels: ObservableObject {
    @Published private(set) var mic: Float = 0
    @Published private(set) var play: Float = 0
    var peak: Float { max(mic, play) }

    /// Publishes only perceptible changes; snaps to exactly 0 so silence costs nothing.
    func update(mic m: Float, play p: Float) {
        let nm = m < 0.0005 ? 0 : m, np = p < 0.0005 ? 0 : p
        if abs(nm - mic) > 0.002 || (nm == 0 && mic != 0) { mic = nm }
        if abs(np - play) > 0.002 || (np == 0 && play != 0) { play = np }
    }
}

/// Level bar bound to live levels.
struct LiveLevelBar: View {
    @ObservedObject var levels: AudioLevels
    var source: KeyPath<AudioLevels, Float> = \.peak
    var body: some View { LevelBar(level: levels[keyPath: source]) }
}

/// Composer rim that brightens with real audio, without re-rendering its container.
struct LiveRim: View {
    @ObservedObject var levels: AudioLevels
    let active: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .stroke(active ? T.pearl.opacity(0.18 + Double(min(1, sqrt(Double(levels.peak)) * 2)) * 0.5) : T.hairline)
    }
}
