import SwiftUI
import UniformTypeIdentifiers

struct QueueView: View {
    private struct QueueRowItem: Identifiable {
        let index: Int
        let track: Track

        var id: String { track.id }
    }

    @EnvironmentObject private var player: PlayerStore
    @State private var draggingTrackID: String?
    var onClose: (() -> Void)?

    init(onClose: (() -> Void)? = nil) {
        self.onClose = onClose
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.innerTubeBackground.ignoresSafeArea()

                VStack(spacing: 0) {
                    queueTitle

                    if player.displayedQueueTracks.isEmpty {
                        ContentUnavailableView(
                            "Queue is empty",
                            systemImage: "music.note.list",
                            description: Text("Play a song or use the queue button beside any song.")
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        queueList
                    }
                }
            }
            .toolbar {
                if let onClose {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            onClose()
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("Close queue")
                    }
                }
            }
        }
    }

    private var queueTitle: some View {
        Text("Queue")
            .font(.largeTitle.bold())
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 8)
    }

    private var queueStatus: some View {
        HStack(spacing: 10) {
            Image(systemName: "music.note.list")
                .foregroundStyle(Color.innerTubeAccent)
            Text(songCountLabel)

            Spacer(minLength: 0)

            Button {
                AppHaptics.mediumImpact()
                player.shuffleUpcomingQueueTracks()
            } label: {
                Label("Shuffle", systemImage: "shuffle")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(
                        player.canShuffleUpcomingQueueTracks ? Color.innerTubeAccent : .secondary
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.055), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!player.canShuffleUpcomingQueueTracks)
            .accessibilityHint("Shuffles upcoming songs without changing the current song or Automix")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var queueList: some View {
        List {
            queueStatus
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            ForEach(standardQueueRows) { row in
                reorderableQueueRow(row.track, at: row.index)
                    .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if !automixQueueRows.isEmpty {
                Section {
                    ForEach(automixQueueRows) { row in
                        queueRow(row.track, at: row.index)
                            .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                } header: {
                    automixDivider
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
    }

    private func queueRow(_ track: Track, at index: Int) -> some View {
        let isCurrent = track.id == player.currentTrack?.id

        return HStack(spacing: 6) {
            Button {
                AppHaptics.mediumImpact()
                play(track, at: index)
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(url: track.artwork, cornerRadius: 9)
                        .frame(width: 52, height: 52)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .allowsTightening(true)
                            .truncationMode(.tail)

                        Text(track.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .allowsTightening(true)
                            .truncationMode(.tail)
                    }
                    .layoutPriority(1)

                    Spacer(minLength: 8)

                    Image(systemName: isCurrent && player.isPlaying ? "speaker.wave.2.fill" : "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isCurrent ? Color.innerTubeAccent : .white)
                        .frame(width: 36, height: 44)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isCurrent ? "Play current song, \(track.title)" : "Play \(track.title) next")

            Button(role: .destructive) {
                AppHaptics.warning()
                remove(track, at: index)
            } label: {
                Image(systemName: "trash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red.opacity(0.9))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(track.title) from queue")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            isCurrent ? Color.innerTubeAccent.opacity(0.1) : .white.opacity(0.045),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isCurrent ? Color.innerTubeAccent.opacity(0.35) : .clear, lineWidth: 1)
        }
    }

    @ViewBuilder
    private func reorderableQueueRow(_ track: Track, at index: Int) -> some View {
        if player.canReorderDisplayedQueueTrack(at: index) {
            queueRow(track, at: index)
                .onDrag {
                    draggingTrackID = track.id
                    AppHaptics.dragStarted()
                    return NSItemProvider(object: track.id as NSString)
                }
                .onDrop(
                    of: [UTType.plainText.identifier],
                    isTargeted: nil
                ) { _ in
                    guard let draggingTrackID else { return false }
                    self.draggingTrackID = nil
                    let didReorder = player.reorderDisplayedQueueTrack(
                        draggingTrackID,
                        over: track.id
                    )
                    if didReorder {
                        AppHaptics.lightImpact()
                    }
                    return didReorder
                }
                .accessibilityHint("Touch and hold, then drag to reorder this song")
        } else {
            queueRow(track, at: index)
        }
    }

    private var songCountLabel: String {
        let count = player.nonAutomixQueueTrackCount
        return "\(count) \(count == 1 ? "song" : "songs")"
    }

    private var queueRows: [QueueRowItem] {
        player.displayedQueueTracks.enumerated().map {
            QueueRowItem(index: $0.offset, track: $0.element)
        }
    }

    private var automixStartIndex: Int {
        guard let currentTrackID = player.currentTrack?.id,
              let currentIndex = player.displayedQueueTracks.firstIndex(where: {
                  $0.id == currentTrackID
              }) else {
            return player.displayedQueueTracks.endIndex
        }

        return player.displayedQueueTracks.indices.first(where: { index in
            index > currentIndex && player.automixTrackIDs.contains(player.displayedQueueTracks[index].id)
        }) ?? player.displayedQueueTracks.endIndex
    }

    private var standardQueueRows: [QueueRowItem] {
        queueRows.filter { $0.index < automixStartIndex }
    }

    private var automixQueueRows: [QueueRowItem] {
        queueRows.filter { $0.index >= automixStartIndex }
    }

    private var automixDivider: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(.white.opacity(0.14))
                .frame(height: 1)

            Label("Automix", systemImage: "wand.and.stars")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            Rectangle()
                .fill(.white.opacity(0.14))
                .frame(height: 1)
        }
        .padding(.vertical, 6)
        .textCase(nil)
    }

    private func play(_ track: Track, at index: Int) {
        guard player.displayedQueueTracks.indices.contains(index),
              player.displayedQueueTracks[index].id == track.id else { return }
        player.playDisplayedQueueTrack(at: index)
    }

    private func remove(_ track: Track, at index: Int) {
        guard player.displayedQueueTracks.indices.contains(index),
              player.displayedQueueTracks[index].id == track.id else { return }
        player.removeDisplayedQueueTracks(at: IndexSet(integer: index))
    }
}

struct QueueDrawer: View {
    @EnvironmentObject private var player: PlayerStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isPresented: Bool
    @AppStorage("queueEdgeButtonVerticalPosition")
    private var edgeButtonVerticalPosition: Double = 0.5
    @State private var suppressEdgeButtonAction = false
    @State private var edgeButtonDragIsArmed = false
    @State private var edgeButtonHapticStep: Int?
    @GestureState private var edgeButtonDragTranslation: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let drawerWidth = max(0, geometry.size.width * 0.75)
            let buttonHeight: CGFloat = 76
            let topLimit = geometry.safeAreaInsets.top + buttonHeight / 2 + 12
            let bottomReserved = max(geometry.safeAreaInsets.bottom, 70)
            let bottomLimit = max(
                topLimit,
                geometry.size.height - bottomReserved - buttonHeight / 2 - 12
            )
            let verticalRange = bottomLimit - topLimit
            let normalizedButtonPosition = CGFloat(
                min(max(edgeButtonVerticalPosition, 0), 1)
            )
            let restingButtonY = topLimit + verticalRange * normalizedButtonPosition
            let buttonY = clamped(
                restingButtonY + edgeButtonDragTranslation,
                minimum: topLimit,
                maximum: bottomLimit
            )

            ZStack(alignment: .trailing) {
                if isPresented {
                    Color.black.opacity(0.4)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { setPresented(false) }
                        .transition(.opacity)

                    drawer(width: drawerWidth)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else if player.nonAutomixQueueTrackCount > 0 {
                    edgeButton
                        .offset(y: buttonY - geometry.size.height / 2)
                        .simultaneousGesture(
                            edgeButtonDragGesture(
                                restingY: restingButtonY,
                                minimumY: topLimit,
                                maximumY: bottomLimit,
                                verticalRange: verticalRange
                            )
                        )
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
    }

    private var edgeButton: some View {
        Button {
            guard !suppressEdgeButtonAction else { return }
            setPresented(true)
        } label: {
            VStack(spacing: 5) {
                Image(systemName: "text.line.first.and.arrowtriangle.forward")
                    .font(.headline.weight(.semibold))
                Text("\(player.nonAutomixQueueTrackCount)")
                    .font(.caption2.bold().monospacedDigit())
            }
            .foregroundStyle(.white)
            .frame(width: 52, height: 76)
            .background(.ultraThinMaterial)
            .background(Color.innerTubeAccent.opacity(0.24))
            .clipShape(edgeShape)
            .overlay {
                edgeShape.stroke(.white.opacity(0.12), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.3), radius: 14, x: -4, y: 5)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open queue")
        .accessibilityValue(
            "\(player.nonAutomixQueueTrackCount) "
                + (player.nonAutomixQueueTrackCount == 1 ? "song" : "songs")
        )
        .accessibilityHint("Press and hold, then drag up or down to move the queue button.")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                edgeButtonVerticalPosition = min(edgeButtonVerticalPosition + 0.1, 1)
                AppHaptics.selection()
            case .decrement:
                edgeButtonVerticalPosition = max(edgeButtonVerticalPosition - 0.1, 0)
                AppHaptics.selection()
            @unknown default:
                break
            }
        }
    }

    private func drawer(width: CGFloat) -> some View {
        QueueView(onClose: { setPresented(false) })
            .frame(width: width)
            .background(Color.innerTubeBackground)
            .clipShape(edgeShape)
            .overlay {
                edgeShape.stroke(.white.opacity(0.1), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.45), radius: 24, x: -8)
            .padding(.vertical, 12)
    }

    private func edgeButtonDragGesture(
        restingY: CGFloat,
        minimumY: CGFloat,
        maximumY: CGFloat,
        verticalRange: CGFloat
    ) -> some Gesture {
        LongPressGesture(minimumDuration: 0.35)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                guard case .second(true, let drag) = value else { return }
                if !edgeButtonDragIsArmed {
                    edgeButtonDragIsArmed = true
                    AppHaptics.dragStarted()
                }
                guard let drag else { return }
                let distance = hypot(drag.translation.width, drag.translation.height)
                if distance > 3 {
                    suppressEdgeButtonAction = true
                    let currentY = clamped(
                        restingY + drag.translation.height,
                        minimum: minimumY,
                        maximum: maximumY
                    )
                    let normalizedPosition = verticalRange > 0 ?
                        (currentY - minimumY) / verticalRange : 0.5
                    let hapticStep = Int((normalizedPosition * 10).rounded())
                    if edgeButtonHapticStep != hapticStep {
                        if edgeButtonHapticStep != nil {
                            AppHaptics.selection()
                        }
                        edgeButtonHapticStep = hapticStep
                    }
                }
            }
            .updating($edgeButtonDragTranslation) { value, translation, _ in
                if case .second(true, let drag?) = value {
                    translation = drag.translation.height
                }
            }
            .onEnded { value in
                defer {
                    edgeButtonDragIsArmed = false
                    edgeButtonHapticStep = nil
                }
                guard case .second(true, let drag?) = value else { return }
                let finalY = clamped(
                    restingY + drag.translation.height,
                    minimum: minimumY,
                    maximum: maximumY
                )
                edgeButtonVerticalPosition = Double(
                    verticalRange > 0 ?
                        (finalY - minimumY) / verticalRange : 0.5
                )
                AppHaptics.lightImpact()
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    suppressEdgeButtonAction = false
                }
            }
    }

    private var edgeShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            cornerRadii: RectangleCornerRadii(
                topLeading: 24,
                bottomLeading: 24
            ),
            style: .continuous
        )
    }

    private func setPresented(_ presented: Bool) {
        guard isPresented != presented else { return }
        if presented {
            AppHaptics.mediumImpact()
        } else {
            AppHaptics.lightImpact()
        }
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.28)) {
            isPresented = presented
        }
    }

    private func clamped(
        _ width: CGFloat,
        minimum: CGFloat,
        maximum: CGFloat
    ) -> CGFloat {
        min(max(width, minimum), maximum)
    }
}
