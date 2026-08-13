import SwiftUI
import WidgetKit

private struct LyricsWidgetEntry: TimelineEntry {
    let date: Date
    let presentation: LyricsWidgetPresentation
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
    func placeholder(in context: Context) -> LyricsWidgetEntry {
        LyricsWidgetEntry(
            date: Date(),
            presentation: LyricsWidgetPresentation(
                phase: .available,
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
            )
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

        let date = Date()
        let snapshot = freshSnapshot(at: date)
        completion(
            LyricsWidgetEntry(
                date: date,
                presentation: snapshot.presentation(at: date)
            )
        )
    }

    func getTimeline(
        in context: Context,
        completion: @escaping (Timeline<LyricsWidgetEntry>) -> Void
    ) {
        let date = Date()
        let snapshot = freshSnapshot(at: date)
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
                presentation: snapshot.presentation(at: entryDate)
            )
        }
        if expirationDate.timeIntervalSince(date) > 0.05 {
            entries.append(
                LyricsWidgetEntry(
                    date: expirationDate,
                    presentation: LyricsWidgetPresentation(phase: .idle)
                )
            )
        }
        completion(Timeline(entries: entries, policy: .never))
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

        guard entry.presentation.phase == .available else { return margins }
        return EdgeInsets(
            top: 6,
            leading: margins.leading,
            bottom: 6,
            trailing: margins.trailing
        )
    }

    @ViewBuilder
    private var content: some View {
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
