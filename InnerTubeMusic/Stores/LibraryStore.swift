import Foundation

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var favorites: [Track] = []
    private let key = "com.eli.innertubemusic.favoriteTracks"

    init() {
        guard let data = UserDefaults.standard.data(forKey: key) else { return }
        do {
            favorites = try JSONDecoder().decode([Track].self, from: data)
        } catch {
            AppErrorReporter.record(error, source: "Library", message: "Unable to load favorites.")
        }
    }

    func contains(_ track: Track) -> Bool { favorites.contains { $0.id == track.id } }

    func toggle(_ track: Track) {
        if let index = favorites.firstIndex(where: { $0.id == track.id }) {
            favorites.remove(at: index)
        } else {
            favorites.insert(track, at: 0)
        }
        do {
            let data = try JSONEncoder().encode(favorites)
            UserDefaults.standard.set(data, forKey: key)
        } catch {
            AppErrorReporter.record(error, source: "Library", message: "Unable to save favorites.")
        }
    }
}
