import Foundation

enum LyricsPhase {
    case idle
    case loading
    case available(SyncedLyrics)
    case unavailable
    case failed(String)
}

@MainActor
final class LyricsStore: ObservableObject {
    @Published private(set) var phase: LyricsPhase = .idle

    private enum CachedResult {
        case available(SyncedLyrics)
        case unavailable
    }

    private let service: LyricsService
    private var cache: [String: CachedResult] = [:]
    private var requestID = UUID()
    private var currentTrackID: String?

    init(service: LyricsService = LyricsService()) {
        self.service = service
    }

    func load(_ track: Track, force: Bool = false) async {
        currentTrackID = track.id
        if !force, let cached = cache[track.id] {
            apply(cached)
            return
        }

        requestID = UUID()
        let activeRequest = requestID
        phase = .loading
        do {
            let lyrics = try await service.lyrics(for: track)
            try Task.checkCancellation()
            guard requestID == activeRequest, currentTrackID == track.id else { return }
            if let lyrics {
                let result = CachedResult.available(lyrics)
                cache[track.id] = result
                apply(result)
            } else {
                cache[track.id] = .unavailable
                phase = .unavailable
            }
        } catch is CancellationError {
        } catch {
            guard requestID == activeRequest, currentTrackID == track.id else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    private func apply(_ result: CachedResult) {
        switch result {
        case .available(let lyrics): phase = .available(lyrics)
        case .unavailable: phase = .unavailable
        }
    }
}
