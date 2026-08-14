import ImageIO
import SwiftUI
import UIKit
import WidgetKit

private struct LyricsWidgetEntry: TimelineEntry {
    let date: Date
    let presentation: LyricsWidgetPresentation
    let artwork: UIImage?
}

private enum LyricsWidgetArtworkLoader {
    private static let maximumArtworkBytes = 8 * 1_024 * 1_024
    private static let maximumArtworkPixelSize = 192

    private static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 12
        cache.totalCostLimit = 12 * maximumArtworkPixelSize * maximumArtworkPixelSize * 4
        return cache
    }()

    static func load(
        from urlString: String?,
        completion: @escaping (UIImage?) -> Void
    ) {
        guard let urlString,
              let url = URL(string: urlString),
              url.scheme?.lowercased() == "https" else {
            completion(nil)
            return
        }

        if let cachedImage = cache.object(forKey: url as NSURL) {
            completion(cachedImage)
            return
        }

        LyricsWidgetArtworkDownload(
            url: url,
            maximumBytes: maximumArtworkBytes
        ) { image in
            if let image {
                cache.setObject(
                    image,
                    forKey: url as NSURL,
                    cost: maximumArtworkPixelSize * maximumArtworkPixelSize * 4
                )
            }
            completion(image)
        }
        .start()
    }

    static func downsampledImage(from data: Data) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(
            data as CFData,
            sourceOptions
        ) else { return nil }

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumArtworkPixelSize
        ] as CFDictionary
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            thumbnailOptions
        ) else { return nil }
        return UIImage(cgImage: thumbnail)
    }
}

private final class LyricsWidgetArtworkDownload: NSObject,
    URLSessionDownloadDelegate {
    private let url: URL
    private let maximumBytes: Int64
    private let completion: (UIImage?) -> Void
    private var session: URLSession?
    private var didFinish = false

    init(
        url: URL,
        maximumBytes: Int,
        completion: @escaping (UIImage?) -> Void
    ) {
        self.url = url
        self.maximumBytes = Int64(maximumBytes)
        self.completion = completion
    }

    func start() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = URLCache(
            memoryCapacity: 4 * 1_024 * 1_024,
            diskCapacity: 20 * 1_024 * 1_024
        )

        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpShouldHandleCookies = false
        let session = URLSession(
            configuration: configuration,
            delegate: self,
            delegateQueue: nil
        )
        self.session = session
        session.downloadTask(with: request).resume()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesWritten <= maximumBytes,
              totalBytesExpectedToWrite == NSURLSessionTransferSizeUnknown ||
                totalBytesExpectedToWrite <= maximumBytes else {
            downloadTask.cancel()
            finish(with: nil)
            return
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let response = downloadTask.response as? HTTPURLResponse,
              (200...299).contains(response.statusCode),
              response.expectedContentLength == NSURLSessionTransferSizeUnknown ||
                response.expectedContentLength <= maximumBytes,
              let fileSize = try? location.resourceValues(
                forKeys: [.fileSizeKey]
              ).fileSize,
              fileSize <= maximumBytes,
              let data = try? Data(contentsOf: location, options: .mappedIfSafe),
              let image = LyricsWidgetArtworkLoader.downsampledImage(
                from: data
              ) else {
            finish(with: nil)
            return
        }
        finish(with: image)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if error != nil {
            finish(with: nil)
        }
    }

    private func finish(with image: UIImage?) {
        guard !didFinish else { return }
        didFinish = true
        completion(image)
        session?.finishTasksAndInvalidate()
        session = nil
    }
}

private struct LyricsWidgetRow: Equatable, Identifiable {
    enum ID: Hashable {
        case cue(LyricsWidgetPresentedCue.ID)
        case empty(Int)
    }

    let cue: LyricsWidgetPresentedCue?
    let rank: Int

    var id: ID {
        if let cue {
            return .cue(cue.id)
        }
        return .empty(rank)
    }
}

private struct LyricsWidgetProvider: TimelineProvider {
    private static let artworkRetryInterval: TimeInterval = 90
    private static let maximumArtworkRedirectAttempts = 2

    func placeholder(in context: Context) -> LyricsWidgetEntry {
        LyricsWidgetEntry(
            date: Date(),
            presentation: LyricsWidgetPresentation(
                phase: .available,
                track: LyricsWidgetSnapshot.TrackMetadata(
                    title: "Current Song",
                    artist: "Artist Name",
                    artworkURL: nil
                ),
                currentCue: LyricsWidgetPresentedCue(
                    id: LyricsWidgetPresentedCue.ID(
                        trackID: "preview",
                        ordinal: 0,
                        startTime: 0
                    ),
                    text: "Current lyric line"
                ),
                upcomingCues: [
                    LyricsWidgetPresentedCue(
                        id: LyricsWidgetPresentedCue.ID(
                            trackID: "preview",
                            ordinal: 1,
                            startTime: 4
                        ),
                        text: "The next lyric appears here"
                    ),
                    LyricsWidgetPresentedCue(
                        id: LyricsWidgetPresentedCue.ID(
                            trackID: "preview",
                            ordinal: 2,
                            startTime: 8
                        ),
                        text: "Followed by one more line"
                    )
                ]
            ),
            artwork: nil
        )
    }

    func getSnapshot(
        in context: Context,
        completion: @escaping (LyricsWidgetEntry) -> Void
    ) {
        guard !context.isPreview else {
            completion(placeholder(in: context))
            return
        }

        prepareCurrentSnapshot { date, snapshot, artwork in
            completion(
                LyricsWidgetEntry(
                    date: date,
                    presentation: snapshot.presentation(at: date),
                    artwork: artwork
                )
            )
        }
    }

    func getTimeline(
        in context: Context,
        completion: @escaping (Timeline<LyricsWidgetEntry>) -> Void
    ) {
        prepareCurrentSnapshot { date, snapshot, artwork in
            completion(
                makeTimeline(
                    from: snapshot,
                    at: date,
                    artwork: artwork
                )
            )
        }
    }

    private func prepareCurrentSnapshot(
        attempt: Int = 0,
        completion: @escaping (Date, LyricsWidgetSnapshot, UIImage?) -> Void
    ) {
        let date = Date()
        let snapshot = freshSnapshot(at: date)
        let artworkURL = snapshot.track?.artworkURL

        LyricsWidgetArtworkLoader.load(from: artworkURL) { artwork in
            let latestDate = Date()
            let latestSnapshot = self.freshSnapshot(at: latestDate)
            let latestArtworkURL = latestSnapshot.track?.artworkURL

            guard latestArtworkURL != artworkURL else {
                completion(latestDate, latestSnapshot, artwork)
                return
            }

            guard attempt < Self.maximumArtworkRedirectAttempts else {
                completion(latestDate, latestSnapshot, nil)
                return
            }
            self.prepareCurrentSnapshot(
                attempt: attempt + 1,
                completion: completion
            )
        }
    }

    private func makeTimeline(
        from snapshot: LyricsWidgetSnapshot,
        at date: Date,
        artwork: UIImage?
    ) -> Timeline<LyricsWidgetEntry> {
        let expirationDate = snapshot.expirationDate
        var changeDates = snapshot
            .futureChangeDates(after: date, limit: 1_000)
            .filter { $0 < expirationDate }
        if snapshot.isPlaying, snapshot.duration > 0 {
            let remaining = max(snapshot.duration - snapshot.anchorElapsed, 0)
            let playbackEndDate = snapshot.anchorDate.addingTimeInterval(remaining)
            if playbackEndDate.timeIntervalSince(date) > 0.05,
               playbackEndDate < expirationDate {
                changeDates.append(playbackEndDate)
            }
        }
        changeDates.sort()
        changeDates = changeDates.reduce(into: []) { dates, candidate in
            guard let last = dates.last,
                  candidate.timeIntervalSince(last) < 0.05 else {
                dates.append(candidate)
                return
            }
        }
        var entries = ([date] + changeDates).map { entryDate in
            LyricsWidgetEntry(
                date: entryDate,
                presentation: snapshot.presentation(at: entryDate),
                artwork: artwork
            )
        }
        if expirationDate.timeIntervalSince(date) > 0.05 {
            entries.append(
                LyricsWidgetEntry(
                    date: expirationDate,
                    presentation: LyricsWidgetPresentation(phase: .idle),
                    artwork: nil
                )
            )
        }
        let policy: TimelineReloadPolicy
        if artwork == nil, snapshot.track?.artworkURL != nil {
            policy = .after(
                date.addingTimeInterval(Self.artworkRetryInterval)
            )
        } else {
            policy = .never
        }
        return Timeline(entries: entries, policy: policy)
    }

    private func freshSnapshot(at date: Date) -> LyricsWidgetSnapshot {
        guard let snapshot = LyricsWidgetSnapshotStore.load(),
              snapshot.isFresh(at: date) else { return .idle(at: date) }
        return snapshot
    }
}

private struct LyricsWidgetEntryView: View {
    @Environment(\.showsWidgetContainerBackground) private var showsContainerBackground
    @Environment(\.widgetFamily) private var widgetFamily
    @Environment(\.widgetContentMargins) private var widgetContentMargins

    let entry: LyricsWidgetEntry

    var body: some View {
        content
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: .topLeading
            )
            .padding(contentMargins)
            .clipped()
            .containerBackground(for: .widget) {
                LinearGradient(
                    colors: [
                        Color.indigo.opacity(0.5),
                        Color.black.opacity(0.92)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            .widgetURL(NowPlayingDeepLink.url)
    }

    private var contentMargins: EdgeInsets {
        let margins = showsContainerBackground
            ? widgetContentMargins
            : EdgeInsets(top: 5, leading: 6, bottom: 5, trailing: 6)

        guard entry.presentation.phase == .available ||
                entry.presentation.track != nil else { return margins }
        return EdgeInsets(
            top: 6,
            leading: margins.leading,
            bottom: 6,
            trailing: margins.trailing
        )
    }

    @ViewBuilder
    private var content: some View {
        if let track = entry.presentation.track {
            VStack(alignment: .leading, spacing: trackHeaderSpacing) {
                trackHeader(track)
                phaseContent
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: .topLeading
                    )
            }
        } else {
            phaseContent
        }
    }

    @ViewBuilder
    private var phaseContent: some View {
        switch entry.presentation.phase {
        case .available:
            lyricContent
        case .loading:
            statusContent("Finding lyrics…", symbol: "ellipsis.bubble")
        case .unavailable, .failed:
            statusContent("Lyrics unavailable", symbol: "quote.bubble")
        case .idle:
            statusContent("Play music for lyrics", symbol: "music.note")
        }
    }

    private func trackHeader(
        _ track: LyricsWidgetSnapshot.TrackMetadata
    ) -> some View {
        HStack(spacing: trackArtworkSpacing) {
            trackArtwork

            VStack(alignment: .leading, spacing: 1) {
                Text(track.title.isEmpty ? "Unknown Title" : track.title)
                    .font(trackTitleFont)
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .allowsTightening(true)
                    .shadow(color: .black.opacity(0.75), radius: 1.5)

                if !track.artist.isEmpty {
                    Text(track.artist)
                        .font(trackArtistFont)
                        .foregroundStyle(Color.white.opacity(0.68))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .allowsTightening(true)
                        .shadow(color: .black.opacity(0.75), radius: 1.5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(trackAccessibilityLabel(for: track))
    }

    private var trackArtwork: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color.indigo.opacity(0.95),
                    Color.black.opacity(0.9)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let artwork = entry.artwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: trackArtworkSize * 0.4, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.78))
            }
        }
        .frame(width: trackArtworkSize, height: trackArtworkSize)
        .clipShape(
            RoundedRectangle(
                cornerRadius: trackArtworkCornerRadius,
                style: .continuous
            )
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: trackArtworkCornerRadius,
                style: .continuous
            )
            .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }

    private var trackArtworkSize: CGFloat {
        switch widgetFamily {
        case .systemLarge:
            return 48
        case .systemMedium:
            return 34
        default:
            return 32
        }
    }

    private var trackArtworkCornerRadius: CGFloat {
        switch widgetFamily {
        case .systemLarge:
            return 9
        default:
            return 7
        }
    }

    private var trackArtworkSpacing: CGFloat {
        widgetFamily == .systemLarge ? 10 : 7
    }

    private var trackHeaderSpacing: CGFloat {
        widgetFamily == .systemLarge ? 10 : 6
    }

    private var trackTitleFont: Font {
        switch widgetFamily {
        case .systemLarge:
            return .headline
        case .systemMedium:
            return .subheadline
        default:
            return .caption
        }
    }

    private var trackArtistFont: Font {
        switch widgetFamily {
        case .systemLarge:
            return .subheadline
        case .systemMedium:
            return .caption
        default:
            return .caption2
        }
    }

    private func trackAccessibilityLabel(
        for track: LyricsWidgetSnapshot.TrackMetadata
    ) -> Text {
        let title = track.title.isEmpty ? "Unknown Title" : track.title
        guard !track.artist.isEmpty else { return Text(title) }
        return Text("\(title), by \(track.artist)")
    }

    @ViewBuilder
    private var lyricContent: some View {
        let rows = entry.presentation.visibleCueSlots.enumerated().map {
            LyricsWidgetRow(cue: $0.element, rank: $0.offset)
        }
        if rows.allSatisfy({ $0.cue == nil }) {
            statusContent("♪", symbol: nil)
        } else {
            GeometryReader { geometry in
                let rowHeight = geometry.size.height / CGFloat(rows.count)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        lyricRow(row)
                            .frame(
                                width: geometry.size.width,
                                height: rowHeight,
                                alignment: lyricAlignment(for: row.rank)
                            )
                            .clipped()
                            .transition(.push(from: .bottom))
                    }
                }
                .animation(
                    .easeInOut(duration: 0.32),
                    value: rows
                )
            }
        }
    }

    private func lyricAlignment(for rank: Int) -> Alignment {
        switch rank {
        case 0:
            return .topLeading
        case 1:
            return .leading
        default:
            return .bottomLeading
        }
    }

    @ViewBuilder
    private func lyricRow(_ row: LyricsWidgetRow) -> some View {
        if let cue = row.cue {
            lyricRow(cue, rank: row.rank)
        } else {
            Text(verbatim: "\u{00a0}")
                .font(lyricFont(for: row.rank))
                .fontWeight(row.rank == 1 ? .semibold : .medium)
                .lineSpacing(-1)
                .hidden()
                .accessibilityHidden(true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func lyricRow(
        _ cue: LyricsWidgetPresentedCue,
        rank: Int
    ) -> some View {
        Text(cue.text)
            .font(lyricFont(for: rank))
            .fontWeight(rank == 1 ? .semibold : .medium)
            .foregroundStyle(lyricColor(for: rank))
            .shadow(color: .black.opacity(0.85), radius: 2)
            .lineSpacing(-1)
            .lineLimit(lyricLineLimit(for: rank))
            .truncationMode(.tail)
            .allowsTightening(true)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(rank == 1 ? 3 : 2)
            .contentTransition(.identity)
    }

    private func lyricFont(for rank: Int) -> Font {
        let sizes: (current: CGFloat, next: CGFloat, later: CGFloat)
        switch widgetFamily {
        case .systemMedium:
            sizes = (18, 15, 13)
        case .systemLarge:
            sizes = (28, 22, 18)
        default:
            sizes = (13, 11, 10)
        }

        switch rank {
        case 1:
            return .system(size: sizes.current)
        case 2:
            return .system(size: sizes.next)
        default:
            return .system(size: sizes.later)
        }
    }

    private func lyricColor(for rank: Int) -> Color {
        switch rank {
        case 1:
            return .white
        case 2:
            return Color.white.opacity(0.7)
        default:
            return Color.white.opacity(0.46)
        }
    }

    private func lyricLineLimit(for rank: Int) -> Int {
        if widgetFamily == .systemLarge {
            return 3
        }

        if widgetFamily == .systemMedium {
            return 2
        }

        switch rank {
        case 1:
            return 3
        case 2:
            return 3
        default:
            return 2
        }
    }

    private func statusContent(_ message: String, symbol: String?) -> some View {
        VStack(alignment: .leading, spacing: statusSpacing) {
            if let symbol {
                Image(systemName: symbol)
                    .font(statusSymbolFont)
                    .foregroundStyle(Color.white.opacity(0.72))
                    .shadow(color: .black.opacity(0.85), radius: 2)
            }
            Text(message)
                .font(statusTextFont)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.85), radius: 2)
                .lineLimit(3)
        }
    }

    private var statusSpacing: CGFloat {
        switch widgetFamily {
        case .systemLarge:
            return 14
        default:
            return 8
        }
    }

    private var statusSymbolFont: Font {
        switch widgetFamily {
        case .systemMedium:
            return .title.weight(.semibold)
        case .systemLarge:
            return .largeTitle.weight(.semibold)
        default:
            return .title2.weight(.semibold)
        }
    }

    private var statusTextFont: Font {
        switch widgetFamily {
        case .systemMedium:
            return .title3.weight(.semibold)
        case .systemLarge:
            return .title.weight(.semibold)
        default:
            return .headline
        }
    }
}

struct LyricsWidget: Widget {
    let kind = LyricsWidgetSnapshot.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: LyricsWidgetProvider()) { entry in
            LyricsWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Synced Lyrics")
        .description("Shows a rolling window of synced lyric lines.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}
