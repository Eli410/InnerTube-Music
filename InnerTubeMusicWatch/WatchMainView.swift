import SwiftUI
import UIKit

struct WatchMainView: View {
    @EnvironmentObject private var companion: WatchCompanionStore

    var body: some View {
        NavigationStack {
            List {
                connectionSection

                if let track = companion.state.track {
                    Section("Now Playing") {
                        NowPlayingCard(
                            track: track,
                            artworkData: companion.state.artworkData,
                            playback: companion.state.playback
                        )
                    }
                } else {
                    Section("Now Playing") {
                        Label("Choose music below", systemImage: "music.note")
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Find Music") {
                    NavigationLink {
                        WatchSearchView()
                    } label: {
                        Label("Search on iPhone", systemImage: "magnifyingglass")
                    }
                }

                Section("Made For You") {
                    if companion.state.mixes.isEmpty {
                        Text("Listen or save songs on iPhone to build your mixes.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(companion.state.mixes) { mix in
                            NavigationLink {
                                WatchMixView(mixKind: mix.kind)
                            } label: {
                                WatchMixRow(mix: mix)
                            }
                        }
                    }
                }

                Section("Siri") {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Play music hands-free", systemImage: "waveform")
                            .font(.headline)
                        Text("Try “Play Nightcall on InnerTube Music.”")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .navigationTitle("InnerTube Music")
            .task {
                await companion.refresh()
            }
            .companionNoticeAlert()
        }
    }

    @ViewBuilder
    private var connectionSection: some View {
        switch companion.phase {
        case .connected:
            if !companion.state.canControlPlayback {
                Section {
                    Label(
                        "Playback is moving between devices…",
                        systemImage: "arrow.left.arrow.right"
                    )
                    .foregroundStyle(.secondary)
                }
            }
        case .connecting:
            Section {
                Label("Connecting to iPhone…", systemImage: "iphone.radiowaves.left.and.right")
                    .foregroundStyle(.secondary)
            }
        case .phoneUnavailable:
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Label("iPhone unavailable", systemImage: "iphone.slash")
                        .font(.headline)
                    Text("Unlock your iPhone and open InnerTube Music to use controls or search.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        case .failed(let message):
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Can’t connect", systemImage: "exclamationmark.triangle")
                        .font(.headline)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct NowPlayingCard: View {
    @EnvironmentObject private var companion: WatchCompanionStore
    let track: WatchCompanionTrack
    let artworkData: Data?
    let playback: WatchCompanionPlayback

    private var isPlaybackRequested: Bool {
        playback.status == .playing || playback.status == .loading
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                artwork
                    .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.headline)
                        .lineLimit(2)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = playback.elapsed(at: context.date)
                VStack(spacing: 3) {
                    passiveProgress(elapsed: elapsed)
                    HStack {
                        Text(format(elapsed))
                        Spacer()
                        Text(format(playback.duration))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            HStack {
                controlButton("backward.fill", label: "Previous") {
                    try await companion.previous()
                }
                Spacer()
                controlButton(
                    isPlaybackRequested ? "pause.fill" : "play.fill",
                    label: isPlaybackRequested ? "Pause" : "Play"
                ) {
                    try await companion.setPlaying(!isPlaybackRequested)
                }
                .font(.title3)
                Spacer()
                controlButton("forward.fill", label: "Next") {
                    try await companion.next()
                }
            }
            .disabled(!companion.canSendCommands)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var artwork: some View {
        if let artworkData, let image = UIImage(data: artworkData) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityLabel("Cover art for \(track.title)")
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [.purple, .blue],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay {
                    Image(systemName: "music.note")
                        .font(.title2.weight(.semibold))
                }
                .accessibilityHidden(true)
        }
    }

    private func passiveProgress(elapsed: Double) -> some View {
        let duration = max(playback.duration, 1)
        let fraction = min(max(elapsed / duration, 0), 1)
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.22))
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: proxy.size.width * fraction)
            }
        }
        .frame(height: 4)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Playback progress")
        .accessibilityValue("\(format(elapsed)) of \(format(playback.duration))")
    }

    private func controlButton(
        _ symbol: String,
        label: String,
        operation: @escaping @MainActor () async throws -> WatchCompanionResponse
    ) -> some View {
        Button {
            Task { @MainActor in
                do {
                    let response = try await operation()
                    if let message = response.message {
                        companion.notice = message
                    }
                } catch {
                    companion.notice = error.localizedDescription
                }
            }
        } label: {
            Image(systemName: symbol)
                .frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func format(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "0:00" }
        let total = Int(value)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct WatchMixRow: View {
    let mix: WatchCompanionMix

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: mix.kind.symbolName)
                .foregroundStyle(.purple)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(mix.kind.title)
                    .lineLimit(1)
                Text("\(mix.totalTrackCount) songs")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct WatchMixView: View {
    @EnvironmentObject private var companion: WatchCompanionStore
    let mixKind: WatchCompanionMixKind

    private var mix: WatchCompanionMix? {
        companion.state.mixes.first { $0.kind == mixKind }
    }

    var body: some View {
        List {
            if let mix {
                Button {
                    perform { try await companion.play(mix) }
                } label: {
                    Label("Play Mix", systemImage: "play.fill")
                }
                .disabled(!companion.canSendCommands)

                Section("In This Mix") {
                    ForEach(mix.tracks) { track in
                        Button {
                            perform { try await companion.play(track, from: mix) }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .lineLimit(2)
                                Text(track.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .disabled(!companion.canSendCommands)
                    }
                }
            } else {
                Text("This mix changed on iPhone. Return Home to refresh it.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(mixKind.title)
        .companionNoticeAlert()
    }

    private func perform(
        _ operation: @escaping @MainActor () async throws -> WatchCompanionResponse
    ) {
        Task { @MainActor in
            do {
                let response = try await operation()
                companion.notice = response.message
            } catch {
                companion.notice = error.localizedDescription
            }
        }
    }
}

private struct WatchSearchView: View {
    @EnvironmentObject private var companion: WatchCompanionStore
    @State private var query = ""
    @State private var isSearching = false

    var body: some View {
        List {
            Section {
                TextField("Song, artist, or mood", text: $query)
                    .textContentType(.none)
            }

            Button {
                search()
            } label: {
                if isSearching {
                    HStack {
                        ProgressView()
                        Text("Searching on iPhone…")
                    }
                } else {
                    Label("Play First Result", systemImage: "play.fill")
                }
            }
            .disabled(
                isSearching ||
                !companion.canSendCommands ||
                WatchCompanionProtocol.normalizedSearchQuery(query) == nil
            )

            Text("Search and playback happen on your iPhone. Dictation is available from the text field.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .navigationTitle("Search")
        .companionNoticeAlert()
    }

    private func search() {
        isSearching = true
        Task { @MainActor in
            defer { isSearching = false }
            do {
                let response = try await companion.searchAndPlay(query)
                companion.notice = response.message
            } catch {
                companion.notice = error.localizedDescription
            }
        }
    }
}

private extension View {
    func companionNoticeAlert() -> some View {
        modifier(CompanionNoticeAlertModifier())
    }
}

private struct CompanionNoticeAlertModifier: ViewModifier {
    @EnvironmentObject private var companion: WatchCompanionStore

    func body(content: Content) -> some View {
        content.alert(
            "InnerTube Music",
            isPresented: Binding(
                get: { companion.notice != nil },
                set: { isPresented in
                    if !isPresented { companion.notice = nil }
                }
            )
        ) {
            Button("OK", role: .cancel) {
                companion.notice = nil
            }
        } message: {
            Text(companion.notice ?? "")
        }
    }
}
