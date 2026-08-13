import DeviceDiscoveryUI
import Network
import SwiftUI

struct TVCompanionRootView: View {
    @EnvironmentObject private var companion: TVCompanionStore
    @State private var showingQueue = false

    var body: some View {
        ZStack {
            TVCompanionBackground()

            switch companion.connectionPhase {
            case .connected:
                if companion.track != nil {
                    TVNowPlayingView(showingQueue: $showingQueue)
                } else {
                    TVWaitingForPlaybackView()
                }
            case .connecting:
                TVConnectionProgressView()
            case .disconnected:
                TVPairingView()
            case .failed(let message):
                TVPairingView(errorMessage: message)
            }
        }
        .ignoresSafeArea()
        .fullScreenCover(isPresented: $showingQueue) {
            TVQueueView()
                .environmentObject(companion)
        }
        .onChange(of: companion.connectionPhase) { _, phase in
            if !phase.isConnected {
                showingQueue = false
            }
        }
        .onPlayPauseCommand {
            if companion.connectionPhase.isConnected, companion.track != nil {
                companion.togglePlayback()
            }
        }
    }
}

private struct TVCompanionBackground: View {
    var body: some View {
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
}

private struct TVPairingView: View {
    @EnvironmentObject private var companion: TVCompanionStore
    let errorMessage: String?

    init(errorMessage: String? = nil) {
        self.errorMessage = errorMessage
    }

    var body: some View {
        VStack(spacing: 30) {
            Image(systemName: "iphone.and.arrow.forward.outward")
                .font(.system(size: 88, weight: .medium))
                .foregroundStyle(.white, .indigo)

            VStack(spacing: 12) {
                Text("Connect your iPhone")
                    .font(.system(size: 48, weight: .bold, design: .rounded))

                Text("Keep InnerTube Music open or playing audio on your iPhone, then choose it below.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 760)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 800)
            }

            HStack(spacing: 22) {
                DevicePicker(
                    .applicationService(name: TVCompanionProtocol.serviceName),
                    onSelect: { companion.connect(to: $0) },
                    label: {
                        Label("Choose iPhone", systemImage: "iphone")
                            .font(.title3.weight(.semibold))
                            .frame(minWidth: 250)
                    },
                    fallback: {
                        Label("Pairing unavailable", systemImage: "wifi.slash")
                            .font(.title3.weight(.semibold))
                            .frame(minWidth: 250)
                    },
                    parameters: { .applicationService }
                )
                .buttonStyle(.borderedProminent)

                if companion.canReconnect {
                    Button {
                        companion.reconnect()
                    } label: {
                        Label("Reconnect", systemImage: "arrow.clockwise")
                            .font(.title3.weight(.semibold))
                            .frame(minWidth: 210)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
        }
        .padding(80)
    }
}

private struct TVConnectionProgressView: View {
    var body: some View {
        VStack(spacing: 24) {
            ProgressView()
                .controlSize(.large)
            Text("Connecting to iPhone…")
                .font(.title2.weight(.semibold))
        }
    }
}

private struct TVWaitingForPlaybackView: View {
    @EnvironmentObject private var companion: TVCompanionStore

    var body: some View {
        VStack(spacing: 28) {
            Image("InnerTubeLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 160, height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
                .accessibilityHidden(true)

            Text("Ready for music")
                .font(.system(size: 48, weight: .bold, design: .rounded))

            Text("Start a song in InnerTube Music on your iPhone.")
                .font(.title3)
                .foregroundStyle(.secondary)

            Button("Disconnect") {
                companion.disconnect()
            }
            .buttonStyle(.bordered)
        }
    }
}
