import Intents

final class IntentHandler: INExtension {
    override func handler(for intent: INIntent) -> Any {
        guard intent is INPlayMediaIntent else {
            fatalError("Unsupported intent: \(intent)")
        }
        return PlayMediaIntentHandler()
    }
}

private final class PlayMediaIntentHandler: NSObject, INPlayMediaIntentHandling {
    func handle(
        intent: INPlayMediaIntent,
        completion: @escaping (INPlayMediaIntentResponse) -> Void
    ) {
        completion(INPlayMediaIntentResponse(code: .handleInApp, userActivity: nil))
    }
}
