import AppIntents

struct PlayShazamSongIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Shazam Song"
    static var description = IntentDescription(
        "Play a song identified by Shazam in InnerTube Music. Pass a Shazam link, or the Title and Artist from Recognize Music. If an exact match isn't available, choose a result in the app."
    )
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Song or Shazam Link", inputConnectionBehavior: .connectToPreviousIntentResult)
    var song: String

    @Parameter(title: "Artist")
    var artist: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$song) in InnerTube Music") { \.$artist }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let request = try ShazamRequest(input: song, artist: artist)
        let services = AppServices.shared
        guard services.player.canAcceptCompanionPlaybackCommands else {
            throw ShazamImportError.playbackUnavailable
        }
        let revision = services.player.reservePlaybackIntent(disarmingPendingStartup: true)
        do {
            let identified = try await ShazamSongResolver.resolve(request)
            let results = try await ShazamSongResolver.search(identified, youtube: services.youtube)
            try Task.checkCancellation()
            guard services.player.isPlaybackIntentCurrent(revision) else { throw CancellationError() }
            services.searchHistory.record(identified.query)
            if let track = identified.exactMatch(in: results.tracks) {
                services.player.play(track)
                return .result(dialog: "Playing \(track.title) by \(track.artist).")
            }
            ShazamRouter.shared.show(request)
            return .result(dialog: "Choose the song to play in InnerTube Music.")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard services.player.isPlaybackIntentCurrent(revision) else { throw CancellationError() }
            ShazamRouter.shared.show(request)
            return .result(dialog: "Open InnerTube Music to finish finding this song.")
        }
    }
}
