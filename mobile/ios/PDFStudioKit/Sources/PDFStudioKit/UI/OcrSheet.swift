#if os(iOS)
import SwiftUI

/// Asks for the document's languages before its scanned pages are sent to the server for text recognition.
struct OcrSheet: View {
    let server: PDFStudioServer
    let onRun: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var available: [String]?
    @State private var chosen: Set<String> = []
    @State private var failure: String?

    private var names: [(code: String, name: String)] {
        let all = available ?? []
        let known = PDFStudioServer.languageNames.filter { all.contains($0.code) }
        return known + all.filter { c in c != "osd" && !known.contains { $0.code == c } }.map { ($0, Locale.current.localizedString(forLanguageCode: $0) ?? $0) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let failure {
                    ContentUnavailableView("Text recognition isn't available", systemImage: "text.viewfinder", description: Text(failure))
                } else if available == nil {
                    ProgressView()
                } else {
                    List {
                        Section {
                            Text("The document is sent to the PDF Studio server. Scanned pages get text you can search and copy. Pages that already have text stay as they are.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Section("Document languages") {
                            ForEach(names, id: \.code) { l in
                                Button {
                                    if !chosen.insert(l.code).inserted { chosen.remove(l.code) }
                                } label: {
                                    HStack { Text(l.name).foregroundStyle(Color.primary); Spacer(); if chosen.contains(l.code) { Image(systemName: "checkmark") } }
                                }
                                .accessibilityAddTraits(chosen.contains(l.code) ? .isSelected : [])
                            }
                        }
                    }
                }
            }
            .navigationTitle("Recognise text").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Recognise") { dismiss(); onRun(names.map(\.code).filter(chosen.contains)) }.disabled(chosen.isEmpty)
                }
            }
        }
        .task {
            do {
                let health = try await server.health()
                guard health.features.ocr == true else { failure = "This server has no text recognition installed."; return }
                let langs = health.ocrLanguages ?? []
                let device = Locale.current.language.languageCode?.identifier(.alpha3)
                chosen = Set(["eng", device].compactMap { $0 }.filter(langs.contains))
                available = langs
            } catch { failure = error.localizedDescription }
        }
    }
}
#endif
