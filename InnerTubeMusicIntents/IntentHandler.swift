import Intents
import MediaPlayer

final class IntentHandler: INExtension {
    override func handler(for intent: INIntent) -> Any {
        guard intent is INPlayMediaIntent else {
            fatalError("Unsupported intent: \(intent)")
        }
        return PlayMediaIntentHandler()
    }
}

private final class PlayMediaIntentHandler: NSObject, INPlayMediaIntentHandling {
    func confirm(
        intent: INPlayMediaIntent,
        completion: @escaping (INPlayMediaIntentResponse) -> Void
    ) {
        completion(response(code: .ready, intent: intent))
    }

    func handle(
        intent: INPlayMediaIntent,
        completion: @escaping (INPlayMediaIntentResponse) -> Void
    ) {
        completion(response(code: .handleInApp, intent: intent))
    }

    private func response(
        code: INPlayMediaIntentResponseCode,
        intent: INPlayMediaIntent
    ) -> INPlayMediaIntentResponse {
        let response = INPlayMediaIntentResponse(code: code, userActivity: nil)
        response.nowPlayingInfo = nowPlayingInfo(from: intent)
        return response
    }

    private func nowPlayingInfo(from intent: INPlayMediaIntent) -> [String: Any]? {
        let mediaItem = intent.mediaItems?.first
        let title = firstNonempty(
            mediaItem?.title,
            intent.mediaSearch?.mediaName,
            intent.mediaContainer?.title
        )
        let artist = firstNonempty(
            mediaItem?.artist,
            intent.mediaSearch?.artistName,
            intent.mediaContainer?.artist
        )
        guard title != nil || artist != nil else { return nil }

        var info: [String: Any] = [
            MPMediaItemPropertyMediaType: MPMediaType.music.rawValue
        ]
        if let title { info[MPMediaItemPropertyTitle] = title }
        if let artist { info[MPMediaItemPropertyArtist] = artist }
        return info
    }

    private func firstNonempty(_ values: String?...) -> String? {
        values.lazy.compactMap { value in
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }.first
    }
}
