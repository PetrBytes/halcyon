import AppKit
import HUDKit
import SwiftUI

/// What's playing in Spotify, with playback controls where the widget can be clicked.
public struct SpotifyWidget: HUDWidget {
    public static let info = WidgetInfo(
        id: "integrations.spotify", title: "Spotify", symbol: "music.note",
        summary: "What's playing in Spotify, with playback controls in the Halcyon window.",
        features: [
            WidgetFeature("artwork", "Album art"),
            WidgetFeature("progress", "Progress and time"),
            WidgetFeature("album", "Album name", on: false),
            WidgetFeature("controls", "Playback controls (in the Halcyon window)"),
        ],
        width: 280, defaultPosition: HUDPosition(x: 0.5, y: 1))

    @MainActor public static func content(_ context: WidgetContext) -> some View {
        SpotifyWidgetView(context: context)
    }

    @MainActor public static func settings(_ context: WidgetContext) -> some View {
        SpotifyWidgetSettings()
    }
}

private struct SpotifyWidgetView: View {
    let context: WidgetContext
    private var monitor: SpotifyMonitor { .shared }

    var body: some View {
        let showArt = context.isOn("artwork")
        HUDCard("Spotify", symbol: "music.note") {
            if !monitor.isRunning {
                notRunning
            } else if let track = monitor.track {
                nowPlaying(track, showArt: showArt)
            } else {
                Text("Play something in Spotify to see it here.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } accessory: {
            if monitor.isRunning, monitor.track != nil, monitor.state != .playing { Text("Paused") }
        }
        .task { await monitor.demand() }
        .task(id: "\(monitor.track?.id ?? "")|\(showArt)") {
            if showArt { await monitor.loadArtwork() }
        }
    }

    @ViewBuilder private var notRunning: some View {
        HStack(spacing: 8) {
            Text(monitor.isInstalled ? "Spotify isn't open" : "Spotify isn't installed")
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            if context.isInteractive, monitor.isInstalled {
                Button("Open Spotify") { monitor.openSpotify() }.controlSize(.small)
            }
        }
    }

    @ViewBuilder private func nowPlaying(_ track: SpotifyTrack, showArt: Bool) -> some View {
        HStack(spacing: 10) {
            if showArt { CoverArt(image: monitor.artwork) }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                if !track.artist.isEmpty {
                    Text(track.artist).foregroundStyle(.secondary).lineLimit(1)
                }
                if context.isOn("album"), !track.album.isEmpty {
                    Text(track.album).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        if context.isOn("progress"), track.duration > 0 {
            PlaybackBar(position: monitor.position, since: monitor.positionDate,
                        playing: monitor.state == .playing, duration: track.duration)
        }
        if context.isOn("controls"), context.isInteractive {
            controls
        }
    }

    @ViewBuilder private var controls: some View {
        if monitor.controlAccess == .denied {
            HUDPlaceholder(symbol: "hand.raised", title: "Controls are turned off",
                           message: "Allow Halcyon to control Spotify in System Settings › Privacy & Security › Automation.",
                           actionTitle: "Open Automation Settings") { monitor.openPrivacySettings() }
        } else {
            HStack(spacing: 20) {
                if let shuffling = monitor.shuffling {
                    ControlButton(symbol: "shuffle", size: 12, help: shuffling ? "Turn shuffle off" : "Turn shuffle on") {
                        monitor.send(.shuffle(!shuffling))
                    }
                    .foregroundStyle(shuffling ? Palette.good : Color.secondary)
                }
                ControlButton(symbol: "backward.fill", help: "Previous") { monitor.send(.previous) }
                ControlButton(symbol: monitor.state == .playing ? "pause.fill" : "play.fill", size: 18,
                              help: monitor.state == .playing ? "Pause" : "Play") { monitor.send(.playPause) }
                ControlButton(symbol: "forward.fill", help: "Next") { monitor.send(.next) }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// The progress bar. While playing it redraws once a second, only while it's on screen.
private struct PlaybackBar: View {
    let position: TimeInterval
    let since: Date
    let playing: Bool
    let duration: TimeInterval

    var body: some View {
        if playing {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                bar(at: timeline.date)
            }
        } else {
            bar(at: since)
        }
    }

    private func bar(at date: Date) -> some View {
        let elapsed = Spotify.elapsed(position: position, since: since, playing: playing, duration: duration, at: date)
        return VStack(spacing: 3) {
            HUDMeter(elapsed / duration, tint: Palette.good)
            HStack {
                Text(Self.clock(elapsed))
                Spacer(minLength: 6)
                Text("-" + Self.clock(duration - elapsed))
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.tertiary)
            .monospacedDigit()
        }
    }

    /// 75 → "1:15", 3725 → "1:02:05".
    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

private struct CoverArt: View {
    let image: NSImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        ZStack {
            shape.fill(Color.primary.opacity(0.08))
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note").foregroundStyle(.tertiary)
            }
        }
        .frame(width: 46, height: 46)
        .clipShape(shape)
    }
}

private struct ControlButton: View {
    let symbol: String
    var size: CGFloat = 14
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Extra settings in Halcyon › Widgets: permission to control Spotify.
private struct SpotifyWidgetSettings: View {
    private var monitor: SpotifyMonitor { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The track comes from Spotify's own announcements and needs no permission. Playback controls, and the track when the widget opens mid-song, need permission to control Spotify, which macOS asks for once.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                switch monitor.controlAccess {
                case .allowed:
                    Label("Halcyon can control Spotify", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.good)
                case .denied:
                    Label("Control is turned off", systemImage: "xmark.circle.fill").foregroundStyle(Palette.warning)
                    Button("Open Automation Settings") { monitor.openPrivacySettings() }
                case .notAsked, .unknown:
                    Button("Allow Control") { monitor.requestControl() }.disabled(!monitor.isRunning)
                    if !monitor.isRunning {
                        Text("Open Spotify first.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            Text("Album art is downloaded from Spotify when the track changes, and only while the widget is on screen.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { await monitor.demand() }
    }
}
