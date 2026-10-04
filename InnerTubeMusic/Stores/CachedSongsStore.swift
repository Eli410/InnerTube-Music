import Combine
import Foundation

@MainActor
final class CachedSongsStore: ObservableObject {
    @Published private(set) var snapshot = PlaybackMediaCache.Snapshot()
    @Published private(set) var hasLoaded = false
    @Published private(set) var isRemoving = false
    @Published var errorMessage: String?
    private var refreshID = UUID()
    private let cache: PlaybackMediaCache
    private var changes: AnyCancellable?

    init(cache: PlaybackMediaCache = .shared) {
        self.cache = cache
        changes = NotificationCenter.default.publisher(for: PlaybackMediaCache.didChange)
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in await self?.refresh() }
            }
    }

    var storageText: String {
        hasLoaded ? Self.formatBytes(snapshot.totalByteCount) : "Calculating…"
    }

    static func formatBytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    func refresh() async {
        let id = UUID()
        refreshID = id
        let cache = cache
        do {
            let snapshot = try await Task.detached(priority: .utility) { try cache.snapshot() }.value
            guard id == refreshID, !Task.isCancelled else { return }
            self.snapshot = snapshot
            hasLoaded = true
        } catch {
            guard id == refreshID, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    func remove(trackIDs: Set<String>? = nil, player: PlayerStore) async {
        guard !isRemoving else { return }
        isRemoving = true
        defer { isRemoving = false }
        do {
            try await player.removeCachedSongs(trackIDs: trackIDs)
        } catch {
            errorMessage = "Some cached audio could not be removed. \(error.localizedDescription)"
        }
        await refresh()
    }
}
