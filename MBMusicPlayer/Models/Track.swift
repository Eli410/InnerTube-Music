import Foundation

struct Track: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let artist: String
    let artworkURL: String
    let duration: Double

    var artwork: URL? { URL(string: artworkURL) }

    var formattedDuration: String {
        guard duration.isFinite, duration > 0 else { return "" }
        return Self.format(time: duration)
    }

    static func format(time: Double) -> String {
        guard time.isFinite, time >= 0 else { return "0:00" }
        let total = Int(time)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct AudioStream: Decodable {
    enum Delivery: String, Decodable {
        case hls
        case progressive
    }

    let url: String
    let mimeType: String
    let bitrate: Int
    let delivery: Delivery
    let client: String
    let userAgent: String
}
