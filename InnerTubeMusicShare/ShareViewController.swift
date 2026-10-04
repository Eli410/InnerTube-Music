import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let content = ShazamShareView(context: extensionContext)
        let host = UIHostingController(rootView: content)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
    }
}

private struct ShazamShareView: View {
    let context: NSExtensionContext?
    @State private var input = ""
    @State private var isLoading = true
    @State private var isSaved = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                if isLoading {
                    ProgressView("Reading shared song…")
                } else if isSaved {
                    Section {
                        Label("Song ready", systemImage: "checkmark.circle.fill")
                        Text("Open InnerTube Music to choose and play this song.")
                        Button("Done", action: finish)
                    }
                } else {
                    Section {
                        TextField("Song title or Shazam link", text: $input, axis: .vertical)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Button("Find Song in InnerTube Music", systemImage: "magnifyingglass") {
                            do {
                                let request = try ShazamRequest(input: input)
                                try ShazamInbox.shared().save(request)
                                errorMessage = nil
                                isSaved = true
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    } footer: {
                        Text("The song will be ready when you open InnerTube Music.")
                    }
                    if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                }
            }
            .navigationTitle("InnerTube Music")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isSaved {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", action: finish)
                    }
                }
            }
            .task { await readInput() }
        }
    }

    private func finish() {
        context?.completeRequest(returningItems: nil)
    }

    private func readInput() async {
        defer { isLoading = false }
        let items = context?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        // Prefer the actual URL to Shazam's localized promotional share text.
        for type in [UTType.url.identifier, UTType.plainText.identifier] {
            for provider in providers where provider.hasItemConformingToTypeIdentifier(type) {
                guard let value = try? await load(provider, type: type) else { continue }
                if let request = try? ShazamRequest(input: value), request.url != nil {
                    input = value
                    return
                }
                if input.isEmpty { input = value }
            }
        }
        if input.isEmpty { input = items.compactMap { $0.attributedContentText?.string }.first ?? "" }
        if input.isEmpty { errorMessage = ShazamImportError.missingSong.localizedDescription }
    }

    private func load(_ provider: NSItemProvider, type: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let url = item as? URL {
                    continuation.resume(returning: url.absoluteString)
                } else if let text = item as? String {
                    continuation.resume(returning: text)
                } else if let data = item as? Data, let text = String(data: data, encoding: .utf8) {
                    continuation.resume(returning: text)
                } else {
                    continuation.resume(throwing: ShazamImportError.missingSong)
                }
            }
        }
    }
}
