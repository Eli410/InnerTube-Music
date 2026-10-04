import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var errorLog: ErrorLogStore
    @EnvironmentObject private var playbackLog: PlaybackLogStore
    @EnvironmentObject private var discordPresence: DiscordPresenceStore
    @EnvironmentObject private var equalizer: EqualizerStore
    @State private var showingEqualizer = false
    @StateObject private var cachedSongs = CachedSongsStore()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Audio Quality", selection: $settings.audioQuality) {
                        ForEach(AudioQualityPreference.allCases) { quality in
                            Text(quality.title).tag(quality)
                        }
                    }

                    Toggle(
                        "Normalize Volume",
                        isOn: $settings.volumeNormalizationEnabled
                    )

                    Toggle("Automix", isOn: $settings.automixEnabled)

                    Button {
                        showingEqualizer = true
                    } label: {
                        HStack {
                            Label("Equalizer", systemImage: "slider.horizontal.3")
                            Spacer()
                            Text(equalizer.activeOutput?.name ?? "No output")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .foregroundStyle(.primary)
                    }
                } header: {
                    Text("Playback")
                } footer: {
                    Text(
                        "\(settings.audioQuality.description) Quality changes apply to the next song. Volume normalization lowers louder songs for more consistent listening without boosting quieter songs. Automix adds related songs when your queue ends."
                    )
                }

                Section {
                    Toggle("Cache Songs", isOn: $settings.songCachingEnabled)

                    NavigationLink {
                        CachedSongsView(store: cachedSongs)
                    } label: {
                        HStack {
                            Label("Cached Songs", systemImage: "internaldrive")
                            Spacer()
                            Text(cachedSongs.storageText)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Storage")
                } footer: {
                    Text("Saves played songs on this device. Turning this off stops saving new audio. Existing cached songs remain available to play or remove.")
                }

                Section {
                    Toggle("Haptic Feedback", isOn: $settings.hapticsEnabled)
                } header: {
                    Text("Experience")
                } footer: {
                    Text("Controls taps and playback success or error feedback.")
                }

                Section {
                    NavigationLink {
                        ShazamSetupView()
                    } label: {
                        Label("Play songs from Shazam", systemImage: "waveform")
                    }
                } header: {
                    Text("Integrations")
                }

                Section {
                    LabeledContent("Status", value: discordPresence.statusText)

                    if discordPresence.isLinked {
                        Toggle(
                            "Share Listening Activity",
                            isOn: $settings.discordPresenceEnabled
                        )

                        if discordPresence.isReady {
                            Button {
                                discordPresence.openConnectedGamesSettings()
                            } label: {
                                Label(
                                    "Discord Social Experience",
                                    systemImage: "arrow.up.right.square"
                                )
                            }
                        }

                        Button("Disconnect Discord", role: .destructive) {
                            discordPresence.disconnect()
                        }
                        .disabled(discordPresence.isBusy)
                    } else {
                        Button {
                            discordPresence.connect()
                        } label: {
                            if discordPresence.isBusy {
                                HStack(spacing: 10) {
                                    ProgressView()
                                    Text(
                                        discordPresence.phase == .disconnecting
                                            ? "Disconnecting…"
                                            : "Connecting…"
                                    )
                                }
                            } else {
                                Label("Connect Discord", systemImage: "link")
                            }
                        }
                        .disabled(discordPresence.isBusy)
                    }

                    if let errorMessage = discordPresence.errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Discord")
                } footer: {
                    Text(
                        "When enabled, your current song, artists, cover art, playback time, and active synced lyric line are shared publicly through Discord activity."
                    )
                }

                Section {
                    NavigationLink {
                        PlaybackLogView()
                    } label: {
                        HStack {
                            Label("Playback Log", systemImage: "waveform.path.ecg")
                            Spacer()
                            if !playbackLog.entries.isEmpty {
                                Text(playbackLog.entries.count, format: .number)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    NavigationLink {
                        ErrorLogView()
                    } label: {
                        HStack {
                            Label("Error Log", systemImage: "exclamationmark.triangle")
                            Spacer()
                            if !errorLog.entries.isEmpty {
                                Text(errorLog.entries.count, format: .number)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Diagnostics")
                } footer: {
                    Text(
                        "Per-song startup timings and handled app errors are stored only on this device. URL query values and common tokens are redacted."
                    )
                }

                Section("About") {
                    HStack(spacing: 12) {
                        Image("InnerTubeLogo")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("InnerTube Music")
                                .font(.headline)
                            Text("Version \(versionText)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.innerTubeBackground)
            .navigationTitle("Settings")
            .task { await cachedSongs.refresh() }
            .sheet(isPresented: $showingEqualizer) {
                EqualizerView()
            }
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(version) (\($0))" } ?? version
    }
}

private struct PlaybackLogView: View {
    @EnvironmentObject private var playbackLog: PlaybackLogStore
    @State private var showingClearConfirmation = false

    var body: some View {
        Group {
            if playbackLog.entries.isEmpty {
                ContentUnavailableView(
                    "No Playback Timings",
                    systemImage: "waveform.path.ecg",
                    description: Text("Each song's next-play startup stages will appear here.")
                )
            } else {
                List(playbackLog.entries) { entry in
                    NavigationLink {
                        PlaybackLogDetailView(entry: entry)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(entry.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Text(Self.milliseconds(
                                    entry.estimatedAudibleMilliseconds
                                        ?? entry.totalMilliseconds
                                ))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(entry.outcome == .playing ? Color.green : Color.orange)
                            }
                            HStack {
                                Text(entry.artist)
                                    .lineLimit(1)
                                Spacer()
                                Text(entry.timestamp, format: .dateTime.month(.abbreviated).day().hour().minute())
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            Text("Preloaded: \(entry.preload.state.title)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color.innerTubeBackground)
        .navigationTitle("Playback Log")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        UIPasteboard.general.string = playbackLog.exportText
                        AppHaptics.success()
                    } label: {
                        Label("Copy Playback Log", systemImage: "doc.on.doc")
                    }

                    ShareLink(item: playbackLog.exportText) {
                        Label("Share Playback Log", systemImage: "square.and.arrow.up")
                    }

                    Divider()

                    Button(role: .destructive) {
                        showingClearConfirmation = true
                    } label: {
                        Label("Clear Log", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .disabled(playbackLog.entries.isEmpty)
            }
        }
        .confirmationDialog(
            "Clear the playback log?",
            isPresented: $showingClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Log", role: .destructive) {
                playbackLog.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all saved playback timing entries from this device.")
        }
    }

    fileprivate static func milliseconds(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f ms", value)
    }
}

private struct PlaybackLogDetailView: View {
    let entry: PlaybackLogEntry

    var body: some View {
        List {
            Section("Song") {
                LabeledContent("Title", value: entry.title)
                LabeledContent("Artist", value: entry.artist)
                LabeledContent("Track ID", value: entry.trackID)
                LabeledContent {
                    Text(entry.timestamp, format: .dateTime.year().month().day().hour().minute().second())
                } label: {
                    Text("Requested")
                }
                LabeledContent("Result", value: entry.outcome.title)
                if let estimatedAudible = entry.estimatedAudibleMilliseconds {
                    let estimateChanged = entry.initialEstimatedAudibleMilliseconds.map {
                        abs($0 - estimatedAudible) > 0.1
                    } ?? false
                    let hasFinalRouteEstimate = estimateChanged ||
                        entry.initialOutputRoute != entry.outputRoute
                    LabeledContent(
                        hasFinalRouteEstimate
                            ? "Estimated final-route audible"
                            : "Estimated audible",
                        value: PlaybackLogView.milliseconds(estimatedAudible)
                    )
                    if let initialEstimatedAudible = entry.initialEstimatedAudibleMilliseconds {
                        LabeledContent(
                            "Initial-route estimate",
                            value: PlaybackLogView.milliseconds(initialEstimatedAudible)
                        )
                    }
                    LabeledContent(
                        "Observed player start",
                        value: PlaybackLogView.milliseconds(
                            entry.observedPlayerStartMilliseconds
                        )
                    )
                    LabeledContent(
                        "First media advance",
                        value: PlaybackLogView.milliseconds(
                            entry.firstMediaAdvanceMilliseconds
                        )
                    )
                    LabeledContent(
                        "Audible estimate base",
                        value: PlaybackLogView.milliseconds(
                            entry.audibleEstimateBaseMilliseconds
                        )
                    )
                    LabeledContent(
                        "Route output latency",
                        value: PlaybackLogView.milliseconds(
                            entry.routeOutputLatencyMilliseconds
                        )
                    )
                    LabeledContent(
                        "Route I/O buffer",
                        value: PlaybackLogView.milliseconds(
                            entry.routeIOBufferMilliseconds
                        )
                    )
                    if let outputRoute = entry.outputRoute {
                        LabeledContent("Final output route", value: outputRoute)
                    }
                    if let initialOutputRoute = entry.initialOutputRoute {
                        LabeledContent("Initial output route", value: initialOutputRoute)
                    }
                } else {
                    LabeledContent(
                        "Attempt total",
                        value: PlaybackLogView.milliseconds(entry.totalMilliseconds)
                    )
                }
            }

            Section("Queue Preload") {
                LabeledContent("Preloaded", value: entry.preload.state.title)
                LabeledContent(
                    "Session preparation",
                    value: PlaybackLogView.milliseconds(
                        entry.preload.sessionPreparationMilliseconds
                    )
                )
                LabeledContent(
                    "Stream lookup",
                    value: PlaybackLogView.milliseconds(
                        entry.preload.streamLookupMilliseconds
                    )
                )
                LabeledContent(
                    "Stream validation",
                    value: PlaybackLogView.milliseconds(
                        entry.preload.streamValidationMilliseconds
                    )
                )
                LabeledContent(
                    "Source resolution",
                    value: PlaybackLogView.milliseconds(
                        entry.preload.sourceResolutionMilliseconds
                    )
                )
                LabeledContent(
                    "Prefix download",
                    value: PlaybackLogView.milliseconds(
                        entry.preload.prefixFetchMilliseconds
                    )
                )
                LabeledContent(
                    "Full-media download",
                    value: PlaybackLogView.milliseconds(
                        entry.preload.mediaFetchMilliseconds
                    )
                )
                LabeledContent(
                    "Preload total",
                    value: PlaybackLogView.milliseconds(entry.preload.totalMilliseconds)
                )
                LabeledContent(
                    "Prefix bytes",
                    value: entry.preload.prefixByteCount.formatted()
                )
                LabeledContent(
                    "Full-media bytes",
                    value: (entry.preload.mediaByteCount ?? 0).formatted()
                )
                if let details = entry.preload.details, !details.isEmpty {
                    Text(details)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

            if entry.sourceClient != nil || entry.sourceCandidateIndex != nil ||
                entry.streamGeneration != nil || entry.delivery != nil || entry.bitrate != nil ||
                entry.cachedPrefixByteCount > 0 {
                Section("Playback Source") {
                    if let sourceClient = entry.sourceClient {
                        LabeledContent("Player", value: sourceClient)
                    }
                    if let sourceCandidateIndex = entry.sourceCandidateIndex {
                        LabeledContent("Candidate", value: "#\(sourceCandidateIndex)")
                    }
                    if let streamGeneration = entry.streamGeneration {
                        LabeledContent("Bridge generation", value: streamGeneration.formatted())
                    }
                    if let delivery = entry.delivery {
                        LabeledContent("Delivery", value: delivery)
                    }
                    if let bitrate = entry.bitrate {
                        LabeledContent("Bitrate", value: "\(bitrate.formatted()) bps")
                    }
                    LabeledContent(
                        "Cached bytes used",
                        value: entry.cachedPrefixByteCount.formatted()
                    )
                }
            }

            if entry.resolutionContext != nil || entry.bridgeCompletedMilliseconds != nil ||
                entry.firstCandidateReadyMilliseconds != nil {
                Section("Bridge Critical Path") {
                    if let resolutionContext = entry.resolutionContext {
                        LabeledContent("Origin", value: resolutionContext)
                    }
                    if let resolutionAgeMilliseconds = entry.resolutionAgeMilliseconds {
                        LabeledContent(
                            "Age at selection",
                            value: PlaybackLogView.milliseconds(resolutionAgeMilliseconds)
                        )
                    }
                    if let clientPreparationMilliseconds = entry.clientPreparationMilliseconds {
                        LabeledContent(
                            "Client preparation",
                            value: PlaybackLogView.milliseconds(clientPreparationMilliseconds)
                        )
                    }
                    if let firstCandidateReadyMilliseconds = entry.firstCandidateReadyMilliseconds {
                        LabeledContent(
                            "First candidate ready",
                            value: PlaybackLogView.milliseconds(firstCandidateReadyMilliseconds)
                        )
                    }
                    if let selectedPlayerCompletedMilliseconds = entry.selectedPlayerCompletedMilliseconds {
                        LabeledContent(
                            "Selected player ready",
                            value: PlaybackLogView.milliseconds(selectedPlayerCompletedMilliseconds)
                        )
                    }
                    if let selectedCandidateReadyMilliseconds = entry.selectedCandidateReadyMilliseconds {
                        LabeledContent(
                            "Selected candidate ready",
                            value: PlaybackLogView.milliseconds(selectedCandidateReadyMilliseconds)
                        )
                    }
                    if let allPlayerRequestsSettledMilliseconds = entry.allPlayerRequestsSettledMilliseconds {
                        LabeledContent(
                            "All players settled",
                            value: PlaybackLogView.milliseconds(allPlayerRequestsSettledMilliseconds)
                        )
                    }
                    if let bridgeCompletedMilliseconds = entry.bridgeCompletedMilliseconds {
                        LabeledContent(
                            "Bridge completed",
                            value: PlaybackLogView.milliseconds(bridgeCompletedMilliseconds)
                        )
                    }
                    if let blocked = entry.blockedAfterSelectedCandidateMilliseconds {
                        LabeledContent(
                            "Blocked after selection",
                            value: PlaybackLogView.milliseconds(blocked)
                        )
                    }
                    if let blocked = entry.blockedAfterSelectedPlayerMilliseconds {
                        LabeledContent(
                            "Blocked after player",
                            value: PlaybackLogView.milliseconds(blocked)
                        )
                    }
                }
            }

            if entry.initialNetworkPath != nil || entry.finalNetworkPath != nil {
                Section("Network Path") {
                    if let initialNetworkPath = entry.initialNetworkPath {
                        LabeledContent("At request", value: initialNetworkPath)
                    }
                    if let finalNetworkPath = entry.finalNetworkPath {
                        LabeledContent("At completion", value: finalNetworkPath)
                    }
                }
            }

            if let playerFetches = entry.playerFetches, !playerFetches.isEmpty {
                Section("Player Requests") {
                    ForEach(playerFetches.sorted { $0.requestIndex < $1.requestIndex }) { player in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("#\(player.requestIndex) \(player.client)")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text(PlaybackLogView.milliseconds(player.durationMilliseconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Text(player.status.capitalized)
                                .font(.caption)
                                .foregroundStyle(
                                    player.status == "succeeded" ? Color.secondary : Color.red
                                )
                            Text([
                                player.startOffsetMilliseconds.map {
                                    "start \(PlaybackLogView.milliseconds($0))"
                                },
                                player.poTokenMilliseconds.map {
                                    "PO \(PlaybackLogView.milliseconds($0))"
                                },
                                player.infoDurationMilliseconds.map {
                                    "info \(PlaybackLogView.milliseconds($0))"
                                },
                                player.completionOffsetMilliseconds.map {
                                    "completed \(PlaybackLogView.milliseconds($0))"
                                }
                            ].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let error = player.error, !error.isEmpty {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if let poEvents = entry.poEvents, !poEvents.isEmpty {
                Section("PO and Session Preparation") {
                    ForEach(poEvents) { event in
                        VStack(alignment: .leading, spacing: 4) {
                            Text([event.stage, event.binding, event.client].compactMap { $0 }
                                .joined(separator: " · "))
                                .font(.subheadline.weight(.medium))
                            Text([
                                event.status,
                                event.startOffsetMilliseconds.map {
                                    "start \(PlaybackLogView.milliseconds($0))"
                                },
                                event.durationMilliseconds.map {
                                    "took \(PlaybackLogView.milliseconds($0))"
                                }
                            ].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let detail = event.detail, !detail.isEmpty {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            if let streamCandidates = entry.streamCandidates, !streamCandidates.isEmpty {
                Section("Stream Candidates") {
                    ForEach(streamCandidates) { candidate in
                        let isSelected = entry.sourceCandidateIndex.map {
                            candidate.candidateIndex == $0
                        } ?? false
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(candidate.candidateIndex.map { "Candidate #\($0)" } ?? "No candidate")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                if isSelected {
                                    Label("Selected", systemImage: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.green)
                                }
                            }
                            Text([
                                candidate.client,
                                candidate.delivery.uppercased(),
                                candidate.tokenBinding.map { "binding \($0)" },
                                candidate.status
                            ].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let readyOffsetMilliseconds = candidate.readyOffsetMilliseconds {
                                Text("Ready at \(PlaybackLogView.milliseconds(readyOffsetMilliseconds))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let detail = candidate.detail, !detail.isEmpty {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section("Startup Stages") {
                ForEach(entry.stages) { stage in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(stage.name)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text("+\(PlaybackLogView.milliseconds(stage.elapsedMilliseconds))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if let duration = stage.durationMilliseconds {
                            Text("Stage duration: \(PlaybackLogView.milliseconds(duration))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if let details = stage.details, !details.isEmpty {
                            Text(details)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if let failure = entry.failure, !failure.isEmpty {
                Section("Failure") {
                    Text(failure)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.innerTubeBackground)
        .navigationTitle("Playback Timing")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ErrorLogView: View {
    @EnvironmentObject private var errorLog: ErrorLogStore
    @State private var showingClearConfirmation = false

    var body: some View {
        Group {
            if errorLog.entries.isEmpty {
                ContentUnavailableView(
                    "No Errors Logged",
                    systemImage: "checkmark.circle",
                    description: Text("Handled errors will appear here for future debugging.")
                )
            } else {
                List(errorLog.entries) { entry in
                    NavigationLink {
                        ErrorLogDetailView(entry: entry)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(entry.source)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text(entry.timestamp, format: .dateTime.month(.abbreviated).day().hour().minute())
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(entry.message)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color.innerTubeBackground)
        .navigationTitle("Error Log")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        UIPasteboard.general.string = errorLog.exportText
                        AppHaptics.success()
                    } label: {
                        Label("Copy Diagnostics", systemImage: "doc.on.doc")
                    }

                    ShareLink(item: errorLog.exportText) {
                        Label("Share Diagnostics", systemImage: "square.and.arrow.up")
                    }

                    Divider()

                    Button(role: .destructive) {
                        showingClearConfirmation = true
                    } label: {
                        Label("Clear Log", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .disabled(errorLog.entries.isEmpty)
            }
        }
        .confirmationDialog(
            "Clear the error log?",
            isPresented: $showingClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Log", role: .destructive) {
                errorLog.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all saved diagnostic entries from this device.")
        }
    }
}

private struct ErrorLogDetailView: View {
    let entry: ErrorLogEntry

    var body: some View {
        List {
            Section("Summary") {
                LabeledContent("Source", value: entry.source)
                LabeledContent {
                    Text(entry.timestamp, format: .dateTime.year().month().day().hour().minute().second())
                } label: {
                    Text("Time")
                }
            }

            Section("Message") {
                Text(entry.message)
                    .textSelection(.enabled)
            }

            if let errorDomain = entry.errorDomain, let errorCode = entry.errorCode {
                Section("Error") {
                    LabeledContent("Domain", value: errorDomain)
                    LabeledContent("Code", value: String(errorCode))
                }
            }

            if let details = entry.details, !details.isEmpty {
                Section("Details") {
                    Text(details)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.innerTubeBackground)
        .navigationTitle("Error Details")
        .navigationBarTitleDisplayMode(.inline)
    }
}
