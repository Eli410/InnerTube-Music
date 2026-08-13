import SwiftUI

struct TVQueueView: View {
    private enum FocusedControl: Hashable {
        case close
        case shuffle
        case track(String)
        case options(String)
    }

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var companion: TVCompanionStore
    @State private var lastFocusedTrackID: String?
    @FocusState private var focusedControl: FocusedControl?

    var body: some View {
        ZStack {
            queueBackground

            VStack(spacing: 30) {
                header

                if companion.queue.isEmpty {
                    emptyQueue
                } else {
                    queueList
                }
            }
        }
        .ignoresSafeArea()
        .defaultFocus($focusedControl, initialFocusedControl)
        .onChange(of: focusedControl) { _, control in
            rememberFocusedTrack(from: control)
        }
        .onChange(of: companion.queue.map(\.id)) { previousTrackIDs, trackIDs in
            repairFocus(previousTrackIDs: previousTrackIDs, trackIDs: trackIDs)
        }
        .onExitCommand {
            dismiss()
        }
    }

    private var queueBackground: some View {
        ZStack {
            Color(red: 0.025, green: 0.03, blue: 0.055)

            RadialGradient(
                colors: [Color.indigo.opacity(0.34), .clear],
                center: .topLeading,
                startRadius: 20,
                endRadius: 1_250
            )

            RadialGradient(
                colors: [Color.purple.opacity(0.18), .clear],
                center: .bottomTrailing,
                startRadius: 30,
                endRadius: 1_000
            )
        }
    }

    private var header: some View {
        HStack(spacing: 30) {
            Button {
                dismiss()
            } label: {
                Label("Now Playing", systemImage: "chevron.backward")
                    .font(.title3.weight(.semibold))
                    .frame(minWidth: 190, minHeight: 54)
            }
            .buttonStyle(.bordered)
            .focused($focusedControl, equals: .close)

            VStack(alignment: .leading, spacing: 5) {
                Text("Queue")
                    .font(.system(size: 52, weight: .bold, design: .rounded))

                Text(queueSummary)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.white.opacity(0.66))
            }

            Spacer(minLength: 40)

            Button {
                companion.shuffleQueue()
            } label: {
                Label("Shuffle", systemImage: "shuffle")
                    .font(.title3.weight(.semibold))
                    .frame(minWidth: 170, minHeight: 54)
            }
            .buttonStyle(.bordered)
            .disabled(companion.state?.canShuffleQueue != true)
            .focused($focusedControl, equals: .shuffle)
        }
        .controlSize(.large)
        .padding(.horizontal, 86)
        .padding(.top, 58)
    }

    private var queueList: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 34) {
                if let currentItem {
                    queueSection(
                        title: "Now Playing",
                        systemImage: "speaker.wave.2.fill",
                        items: [currentItem],
                        showsCount: false
                    )
                }

                if !upNextItems.isEmpty {
                    queueSection(
                        title: "Up Next",
                        systemImage: "list.number",
                        items: upNextItems
                    )
                }

                if !automixItems.isEmpty {
                    queueSection(
                        title: "Automix",
                        systemImage: "wand.and.stars",
                        items: automixItems
                    )
                }
            }
            .padding(36)
            .background(
                .ultraThinMaterial,
                in: RoundedRectangle(cornerRadius: 30, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .stroke(.white.opacity(0.1), lineWidth: 1)
            }
            .padding(.horizontal, 86)
            .padding(.bottom, 70)
        }
        .scrollIndicators(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyQueue: some View {
        VStack(spacing: 22) {
            Image(systemName: "text.badge.plus")
                .font(.system(size: 76, weight: .medium))
                .foregroundStyle(.white.opacity(0.72), Color.indigo)

            Text("Queue is empty")
                .font(.system(size: 40, weight: .bold, design: .rounded))

            Text("Add music from InnerTube Music on your iPhone.")
                .font(.title2.weight(.medium))
                .foregroundStyle(.white.opacity(0.62))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 100)
    }

    private func queueSection(
        title: String,
        systemImage: String,
        items: [TVCompanionQueueItem],
        showsCount: Bool = true
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Label(title, systemImage: systemImage)
                    .font(.system(size: 24, weight: .bold, design: .rounded))

                if showsCount {
                    Text("\(items.count)")
                        .font(.headline.monospacedDigit().weight(.bold))
                        .foregroundStyle(.white.opacity(0.68))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.08), in: Capsule())
                }
            }
            .padding(.horizontal, 12)

            LazyVStack(spacing: 12) {
                ForEach(items) { item in
                    queueRow(item)
                        .id(item.id)
                }
            }
        }
    }

    private func queueRow(_ item: TVCompanionQueueItem) -> some View {
        let trackFocus = FocusedControl.track(item.id)
        let optionsFocus = FocusedControl.options(item.id)
        let isTrackFocused = focusedControl == trackFocus
        let isRowActive = isTrackFocused || focusedControl == optionsFocus
        let canMoveEarlier = canMoveEarlier(item)
        let canMoveLater = canMoveLater(item)

        return HStack(spacing: 18) {
            Button {
                companion.play(item)
            } label: {
                HStack(spacing: 24) {
                    queueArtwork(item)

                    VStack(alignment: .leading, spacing: 7) {
                        Text(item.track.title)
                            .font(.system(
                                size: 32,
                                weight: item.isCurrent ? .bold : .semibold,
                                design: .rounded
                            ))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)

                        HStack(spacing: 10) {
                            Text(item.track.artist)

                            if let album = item.track.album, !album.isEmpty {
                                Text("•")
                                    .foregroundStyle(.white.opacity(0.36))
                                Text(album)
                            }
                        }
                        .font(.system(size: 23, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                    }

                    Spacer(minLength: 30)

                    Image(systemName: item.isCurrent ? "speaker.wave.2.fill" : "play.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(
                            item.isCurrent
                                ? Color.indigo
                                : Color.white.opacity(0.58)
                        )
                        .frame(width: 44)

                    Text(formatTime(item.track.duration))
                        .font(.system(size: 24, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(minWidth: 82, alignment: .trailing)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
                .contentShape(Rectangle())
                .background {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(rowBackground(item, isFocused: isRowActive))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(
                            rowBorder(item, isFocused: isRowActive),
                            lineWidth: isRowActive ? 3 : 1
                        )
                }
                .shadow(
                    color: isRowActive ? .black.opacity(0.35) : .clear,
                    radius: 18,
                    y: 8
                )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .focused($focusedControl, equals: trackFocus)
            .accessibilityLabel(
                item.isCurrent
                    ? "Now playing, \(item.track.title), by \(item.track.artist)"
                    : "\(item.track.title), by \(item.track.artist)"
            )
            .accessibilityHint(item.isCurrent ? "Current song" : "Play this song")

            if canMoveEarlier || canMoveLater {
                Menu {
                    if canMoveEarlier {
                        Button {
                            companion.moveEarlier(item)
                        } label: {
                            Label("Move Earlier", systemImage: "arrow.up")
                        }
                    }

                    if canMoveLater {
                        Button {
                            companion.moveLater(item)
                        } label: {
                            Label("Move Later", systemImage: "arrow.down")
                        }
                    }

                    Divider()

                    Button(role: .destructive) {
                        companion.remove(item)
                    } label: {
                        Label("Remove from Queue", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.title2.weight(.bold))
                        .frame(width: 54, height: 70)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .focused($focusedControl, equals: optionsFocus)
                .accessibilityLabel("Options for \(item.track.title)")
            } else {
                Button(role: .destructive) {
                    companion.remove(item)
                } label: {
                    Image(systemName: "trash")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.red.opacity(0.9))
                        .frame(width: 54, height: 70)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .focused($focusedControl, equals: optionsFocus)
                .accessibilityLabel("Remove \(item.track.title) from queue")
            }
        }
        .padding(.horizontal, 10)
    }

    private func queueArtwork(_ item: TVCompanionQueueItem) -> some View {
        Group {
            if let artwork = companion.artwork(for: item) {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
            } else {
                AsyncImage(url: item.track.artwork) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .scaledToFill()
                    } else {
                        artworkPlaceholder
                    }
                }
            }
        }
        .frame(width: 84, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(.white.opacity(0.12), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.28), radius: 9, y: 5)
        .accessibilityHidden(true)
    }

    private var artworkPlaceholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color.indigo.opacity(0.72), Color.blue.opacity(0.48)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Image(systemName: "music.note")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.82))
        }
    }

    private var currentItem: TVCompanionQueueItem? {
        companion.queue.first(where: \.isCurrent)
    }

    private var upNextItems: [TVCompanionQueueItem] {
        companion.queue.filter { !$0.isCurrent && !$0.isAutomix }
    }

    private var automixItems: [TVCompanionQueueItem] {
        companion.queue.filter { !$0.isCurrent && $0.isAutomix }
    }

    private var queueSummary: String {
        let count = companion.queue.filter { !$0.isCurrent }.count
        guard count > 0 else { return "Nothing up next" }
        return "\(count) \(count == 1 ? "song" : "songs") up next"
    }

    private var focusedTrackID: String? {
        switch focusedControl {
        case .track(let id), .options(let id):
            return id
        case .close, .shuffle, .none:
            return nil
        }
    }

    private var initialFocusedControl: FocusedControl? {
        guard let item = currentItem ?? companion.queue.first else { return .close }
        return .track(item.id)
    }

    private func canMoveEarlier(_ item: TVCompanionQueueItem) -> Bool {
        guard let index = companion.queue.firstIndex(where: { $0.id == item.id }),
              index > 0 else { return false }
        return companion.queue[index].canReorder && companion.queue[index - 1].canReorder
    }

    private func canMoveLater(_ item: TVCompanionQueueItem) -> Bool {
        guard let index = companion.queue.firstIndex(where: { $0.id == item.id }),
              companion.queue.indices.contains(index + 1) else { return false }
        return companion.queue[index].canReorder && companion.queue[index + 1].canReorder
    }

    private func rowBackground(
        _ item: TVCompanionQueueItem,
        isFocused: Bool
    ) -> Color {
        if isFocused {
            return item.isCurrent ? Color.indigo.opacity(0.38) : .white.opacity(0.18)
        }
        return item.isCurrent ? Color.indigo.opacity(0.18) : .white.opacity(0.045)
    }

    private func rowBorder(
        _ item: TVCompanionQueueItem,
        isFocused: Bool
    ) -> Color {
        if isFocused {
            return .white.opacity(0.82)
        }
        return item.isCurrent ? Color.indigo.opacity(0.55) : .white.opacity(0.08)
    }

    private func repairFocus(
        previousTrackIDs: [String],
        trackIDs: [String]
    ) {
        guard let focusedTrackID = focusedTrackID ?? lastFocusedTrackID,
              !trackIDs.contains(focusedTrackID) else { return }
        guard !trackIDs.isEmpty else {
            focusedControl = .close
            return
        }

        let previousIndex = previousTrackIDs.firstIndex(of: focusedTrackID) ?? 0
        focusTrack(trackIDs[min(previousIndex, trackIDs.count - 1)])
    }

    private func rememberFocusedTrack(from control: FocusedControl?) {
        switch control {
        case .track(let id), .options(let id):
            lastFocusedTrackID = id
        case .close, .shuffle:
            lastFocusedTrackID = nil
        case .none:
            break
        }
    }

    private func focusTrack(_ trackID: String) {
        Task { @MainActor in
            await Task.yield()
            focusedControl = .track(trackID)
        }
    }

    private func formatTime(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "" }
        let seconds = Int(value)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
