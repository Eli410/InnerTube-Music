import SwiftUI

extension Color {
    static let innerTubeAccent = Color(red: 0.68, green: 0.44, blue: 1.0)
    static let innerTubeBackground = Color(red: 0.045, green: 0.047, blue: 0.07)
    static let innerTubeRaisedBackground = Color(red: 0.075, green: 0.078, blue: 0.112)
    static let innerTubeSidebar = Color(red: 0.055, green: 0.057, blue: 0.083)
}

struct MacPanel<Content: View>: View {
    var padding: CGFloat = 20
    let content: Content

    init(padding: CGFloat = 20, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .background(Color.white.opacity(0.052), in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .stroke(Color.white.opacity(0.075), lineWidth: 1)
            }
    }
}

struct MacSectionHeading: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title2.bold())
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Track {
    var macAccessibilityDescription: String {
        formattedDuration.isEmpty
            ? "\(title), by \(artist)"
            : "\(title), by \(artist), \(formattedDuration)"
    }
}
