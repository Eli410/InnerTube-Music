import SwiftUI
import AppKit

struct MacSettingsView: View {
    @EnvironmentObject private var settings: AppSettingsStore
    @EnvironmentObject private var errorLog: ErrorLogStore
    @EnvironmentObject private var playbackLog: PlaybackLogStore
    @EnvironmentObject private var equalizer: EqualizerStore
    @State private var showingPlaybackLog = false
    @State private var showingEqualizer = false
    @State private var showingCachedSongs = false
    @StateObject private var cachedSongs = CachedSongsStore()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                MacSectionHeading(
                    title: "Settings",
                    subtitle: "Playback preferences for this Mac"
                )

                MacPanel {
                    VStack(alignment: .leading, spacing: 18) {
                        settingHeading("Playback", systemImage: "speaker.wave.2.fill")

                        LabeledContent("Audio quality") {
                            Picker("Audio quality", selection: $settings.audioQuality) {
                                ForEach(AudioQualityPreference.allCases) { quality in
                                    Text(quality.title).tag(quality)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 190)
                        }

                        Text(settings.audioQuality.description)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Divider().opacity(0.5)

                        Toggle(isOn: $settings.volumeNormalizationEnabled) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Normalize volume")
                                Text("Lower louder songs for more consistent listening without boosting quieter songs.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)

                        Divider().opacity(0.5)

                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 3) {
                                Label("Equalizer", systemImage: "slider.horizontal.3")
                                Text(equalizer.activeOutput?.name ?? "No audio output connected")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Adjust…") {
                                showingEqualizer = true
                            }
                            .accessibilityLabel("Adjust equalizer")
                        }

                        Divider().opacity(0.5)

                        Toggle(isOn: $settings.automixEnabled) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Automix")
                                Text("Keep playback moving with related songs when the queue ends.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)
                    }
                }

                MacPanel {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            settingHeading("Storage", systemImage: "internaldrive")
                            Spacer()
                            Button("Manage…") { showingCachedSongs = true }
                        }
                        Toggle("Cache Songs", isOn: $settings.songCachingEnabled)
                            .toggleStyle(.switch)
                        Text("Saves played songs on this Mac. Turning this off stops saving new audio. Existing cached songs remain available to play or remove.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Divider().opacity(0.5)
                        Text(cachedSongs.storageText)
                            .font(.title2.weight(.semibold))
                        Text("Saved audio on this Mac. View songs and remove downloads to free up space.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                MacPanel {
                    VStack(alignment: .leading, spacing: 16) {
                        settingHeading("Library and history", systemImage: "externaldrive.fill")
                        Text("Favorites, listening history, and recommendations are stored locally for the Mac app. They do not yet synchronize with the iPhone app.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                MacPanel {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            settingHeading("Playback log", systemImage: "waveform.path.ecg")
                            Spacer()
                            Button("View Log") {
                                showingPlaybackLog = true
                            }
                        }

                        if let latest = playbackLog.entries.first {
                            Text("\(playbackLog.entries.count) recorded startup \(playbackLog.entries.count == 1 ? "attempt" : "attempts")")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(latest.title)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Text("Preloaded: \(latest.preload.state.title)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(Self.milliseconds(latest.totalMilliseconds))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(latest.outcome == .playing ? Color.green : Color.orange)
                            }
                            .padding(10)
                            .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                        } else {
                            Text("Per-song preload and startup timings will appear here.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                MacPanel {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            settingHeading("Error log", systemImage: "exclamationmark.triangle")
                            Spacer()
                            if !errorLog.entries.isEmpty {
                                Button("Clear", role: .destructive) {
                                    errorLog.clear()
                                }
                            }
                        }

                        if errorLog.entries.isEmpty {
                            Text("No errors have been recorded.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("\(errorLog.entries.count) recorded \(errorLog.entries.count == 1 ? "error" : "errors")")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            ForEach(errorLog.entries.prefix(3)) { entry in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.source)
                                        .font(.caption.weight(.semibold))
                                    Text(entry.message)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    Image("InnerTubeLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .accessibilityHidden(true)
                    Text("InnerTube Music for Mac")
                        .font(.subheadline.weight(.medium))
                    Text("Version \(versionText)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: 720)
            .padding(30)
            .frame(maxWidth: .infinity)
        }
        .background(Color.innerTubeBackground)
        .task { await cachedSongs.refresh() }
        .sheet(isPresented: $showingCachedSongs) {
            NavigationStack {
                CachedSongsView(store: cachedSongs)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingCachedSongs = false }
                        }
                    }
            }
            .preferredColorScheme(.dark)
            .frame(minWidth: 580, minHeight: 540)
        }
        .sheet(isPresented: $showingEqualizer) {
            EqualizerView()
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showingPlaybackLog) {
            MacPlaybackLogView()
                .environmentObject(playbackLog)
                .preferredColorScheme(.dark)
                .frame(minWidth: 720, minHeight: 600)
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(version) (\($0))" } ?? version
    }

    private func settingHeading(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.headline)
            .foregroundStyle(.primary)
    }

    private static func milliseconds(_ value: Double) -> String {
        String(format: "%.1f ms", value)
    }
}

private struct MacPlaybackLogView: View {
    @EnvironmentObject private var playbackLog: PlaybackLogStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if playbackLog.entries.isEmpty {
                    ContentUnavailableView(
                        "No Playback Timings",
                        systemImage: "waveform.path.ecg",
                        description: Text("Each song's startup stages will appear here.")
                    )
                } else {
                    List(playbackLog.entries) { entry in
                        NavigationLink {
                            MacPlaybackLogDetailView(entry: entry)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(entry.title)
                                        .font(.headline)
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
                    }
                }
            }
            .navigationTitle("Playback Log")
            .toolbar {
                ToolbarItemGroup {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            playbackLog.exportText,
                            forType: .string
                        )
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                    .disabled(playbackLog.entries.isEmpty)

                    ShareLink(item: playbackLog.exportText) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .disabled(playbackLog.entries.isEmpty)

                    Button("Clear", role: .destructive) {
                        playbackLog.clear()
                    }
                    .disabled(playbackLog.entries.isEmpty)

                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }

    fileprivate static func milliseconds(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f ms", value)
    }
}

private struct MacPlaybackLogDetailView: View {
    let entry: PlaybackLogEntry

    var body: some View {
        List {
            Section("Song") {
                LabeledContent("Title", value: entry.title)
                LabeledContent("Artist", value: entry.artist)
                LabeledContent("Track ID", value: entry.trackID)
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
                        value: MacPlaybackLogView.milliseconds(estimatedAudible)
                    )
                    if let initialEstimatedAudible = entry.initialEstimatedAudibleMilliseconds {
                        LabeledContent(
                            "Initial-route estimate",
                            value: MacPlaybackLogView.milliseconds(initialEstimatedAudible)
                        )
                    }
                    LabeledContent(
                        "Observed player start",
                        value: MacPlaybackLogView.milliseconds(
                            entry.observedPlayerStartMilliseconds
                        )
                    )
                    LabeledContent(
                        "First media advance",
                        value: MacPlaybackLogView.milliseconds(
                            entry.firstMediaAdvanceMilliseconds
                        )
                    )
                    LabeledContent(
                        "Audible estimate base",
                        value: MacPlaybackLogView.milliseconds(
                            entry.audibleEstimateBaseMilliseconds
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
                        value: MacPlaybackLogView.milliseconds(entry.totalMilliseconds)
                    )
                }
            }

            Section("Queue Preload") {
                LabeledContent("Preloaded", value: entry.preload.state.title)
                LabeledContent(
                    "Session preparation",
                    value: MacPlaybackLogView.milliseconds(
                        entry.preload.sessionPreparationMilliseconds
                    )
                )
                LabeledContent(
                    "Stream lookup",
                    value: MacPlaybackLogView.milliseconds(
                        entry.preload.streamLookupMilliseconds
                    )
                )
                LabeledContent(
                    "Stream validation",
                    value: MacPlaybackLogView.milliseconds(
                        entry.preload.streamValidationMilliseconds
                    )
                )
                LabeledContent(
                    "Source resolution",
                    value: MacPlaybackLogView.milliseconds(
                        entry.preload.sourceResolutionMilliseconds
                    )
                )
                LabeledContent(
                    "Prefix download",
                    value: MacPlaybackLogView.milliseconds(
                        entry.preload.prefixFetchMilliseconds
                    )
                )
                LabeledContent(
                    "Preload total",
                    value: MacPlaybackLogView.milliseconds(entry.preload.totalMilliseconds)
                )
                LabeledContent("Prefix bytes", value: entry.preload.prefixByteCount.formatted())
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
                            value: MacPlaybackLogView.milliseconds(resolutionAgeMilliseconds)
                        )
                    }
                    if let clientPreparationMilliseconds = entry.clientPreparationMilliseconds {
                        LabeledContent(
                            "Client preparation",
                            value: MacPlaybackLogView.milliseconds(clientPreparationMilliseconds)
                        )
                    }
                    if let firstCandidateReadyMilliseconds = entry.firstCandidateReadyMilliseconds {
                        LabeledContent(
                            "First candidate ready",
                            value: MacPlaybackLogView.milliseconds(firstCandidateReadyMilliseconds)
                        )
                    }
                    if let selectedPlayerCompletedMilliseconds = entry.selectedPlayerCompletedMilliseconds {
                        LabeledContent(
                            "Selected player ready",
                            value: MacPlaybackLogView.milliseconds(selectedPlayerCompletedMilliseconds)
                        )
                    }
                    if let selectedCandidateReadyMilliseconds = entry.selectedCandidateReadyMilliseconds {
                        LabeledContent(
                            "Selected candidate ready",
                            value: MacPlaybackLogView.milliseconds(selectedCandidateReadyMilliseconds)
                        )
                    }
                    if let allPlayerRequestsSettledMilliseconds = entry.allPlayerRequestsSettledMilliseconds {
                        LabeledContent(
                            "All players settled",
                            value: MacPlaybackLogView.milliseconds(allPlayerRequestsSettledMilliseconds)
                        )
                    }
                    if let bridgeCompletedMilliseconds = entry.bridgeCompletedMilliseconds {
                        LabeledContent(
                            "Bridge completed",
                            value: MacPlaybackLogView.milliseconds(bridgeCompletedMilliseconds)
                        )
                    }
                    if let blocked = entry.blockedAfterSelectedCandidateMilliseconds {
                        LabeledContent(
                            "Blocked after selection",
                            value: MacPlaybackLogView.milliseconds(blocked)
                        )
                    }
                    if let blocked = entry.blockedAfterSelectedPlayerMilliseconds {
                        LabeledContent(
                            "Blocked after player",
                            value: MacPlaybackLogView.milliseconds(blocked)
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
                                Text(MacPlaybackLogView.milliseconds(player.durationMilliseconds))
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
                                    "start \(MacPlaybackLogView.milliseconds($0))"
                                },
                                player.poTokenMilliseconds.map {
                                    "PO \(MacPlaybackLogView.milliseconds($0))"
                                },
                                player.infoDurationMilliseconds.map {
                                    "info \(MacPlaybackLogView.milliseconds($0))"
                                },
                                player.completionOffsetMilliseconds.map {
                                    "completed \(MacPlaybackLogView.milliseconds($0))"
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
                        .padding(.vertical, 3)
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
                                    "start \(MacPlaybackLogView.milliseconds($0))"
                                },
                                event.durationMilliseconds.map {
                                    "took \(MacPlaybackLogView.milliseconds($0))"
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
                        .padding(.vertical, 3)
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
                                Text("Ready at \(MacPlaybackLogView.milliseconds(readyOffsetMilliseconds))")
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
                        .padding(.vertical, 3)
                    }
                }
            }

            Section("Startup Stages") {
                ForEach(entry.stages) { stage in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(stage.name)
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text("+\(MacPlaybackLogView.milliseconds(stage.elapsedMilliseconds))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if let duration = stage.durationMilliseconds {
                            Text("Stage duration: \(MacPlaybackLogView.milliseconds(duration))")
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
                    .padding(.vertical, 3)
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
        .navigationTitle(entry.title)
    }
}
