import PhotosUI
import SwiftUI

struct PodcastOverridesView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let podcast: Podcast
    @State private var title: String
    @State private var publisher: String
    @State private var selection: PhotosPickerItem?
    @State private var artwork = PodcastArtworkChange.unchanged
    @State private var saving = false
    @State private var errorMessage: String?

    init(podcast: Podcast) {
        self.podcast = podcast
        _title = State(initialValue: podcast.titleOverride ?? "")
        _publisher = State(initialValue: podcast.publisherOverride ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    nameField("Podcast Name", text: $title, original: podcast.title)
                    nameField("Publisher Name", text: $publisher, original: podcast.publisher)
                } footer: {
                    Text("Leave a name blank to use the latest name from the feed.")
                }
                Section {
                    HStack(spacing: 16) {
                        preview
                        VStack(alignment: .leading, spacing: 12) {
                            PhotosPicker(selection: $selection, matching: .images) {
                                Label("Choose Photo", systemImage: "photo")
                            }
                            if hasCustomCover {
                                Button("Use Feed Artwork") { artwork = .useFeed }
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                    .disabled(selection != nil)
                } header: {
                    Text("Podcast Artwork")
                } footer: {
                    Text("Photos are cropped to a square. Episode artwork stays the same.")
                }
            }
            .disabled(saving)
            .navigationTitle("Customize Podcast")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(saving || selection != nil)
                }
            }
            .task(id: selection) {
                guard let selection else { return }
                do {
                    guard let data = try await selection.loadTransferable(type: Data.self) else {
                        throw AppFailure.message(String(localized: "Could not load the selected photo."))
                    }
                    let jpeg = try await PodcastCover.prepare(data)
                    try Task.checkCancellation()
                    artwork = .replace(jpeg)
                } catch {
                    if !Task.isCancelled { errorMessage = error.localizedDescription }
                }
                self.selection = nil
            }
            .alert("Couldn’t Customize Podcast", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorMessage ?? "") }
        }
        .interactiveDismissDisabled(saving)
    }

    private func nameField(_ label: LocalizedStringKey, text: Binding<String>, original: String) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField(label, text: text, prompt: Text(original), axis: .vertical)
                    .autocorrectionDisabled()
                if !text.wrappedValue.isEmpty {
                    Button { text.wrappedValue = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Clear")
                    .accessibilityHint(Text(label))
                }
            }
        }
    }

    private var hasCustomCover: Bool {
        switch artwork {
        case .unchanged: podcast.artworkOverrideID != nil
        case .replace: true
        case .useFeed: false
        }
    }

    @ViewBuilder private var preview: some View {
        if selection != nil {
            ProgressView().frame(width: 88, height: 88)
        } else if case .replace(let data) = artwork, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().frame(width: 88, height: 88)
                .clipShape(.rect(cornerRadius: 7))
        } else {
            PodcastArtwork(url: hasCustomCover ? podcast.displayArtworkURL : podcast.artworkURL, size: 88)
        }
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await store.setPodcastOverrides(for: podcast, title: title, publisher: publisher, artwork: artwork)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
