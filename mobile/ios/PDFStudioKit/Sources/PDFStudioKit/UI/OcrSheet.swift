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
        let rest = all.filter { c in c != "osd" && !known.contains { $0.code == c } }.map { ($0, $0) }
        // the system knows the names of languages in every language
        let language = Translations.shared.language, locale = Locale(identifier: language)
        return known.map { ($0.code, language == "en" ? $0.name : locale.localizedString(forIdentifier: $0.code == "chi_sim" ? "zh-Hans" : $0.code) ?? $0.name) }
            + rest.map { ($0.0, locale.localizedString(forLanguageCode: $0.0) ?? $0.1) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let failure {
                    ContentUnavailableView(tr("Text recognition isn't available"), systemImage: "text.viewfinder", description: Text(failure))
                } else if available == nil {
                    ProgressView()
                } else {
                    List {
                        Section {
                            Text(tr("The document is sent to the PDF Studio server. Scanned pages get text you can search and copy. Pages that already have text stay as they are."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Section(tr("Document languages")) {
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
            .navigationTitle(tr("Recognise text")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Recognise")) { dismiss(); onRun(names.map(\.code).filter(chosen.contains)) }.disabled(chosen.isEmpty)
                }
            }
        }
        .viewerLanguage()
        .task {
            do {
                let health = try await server.health()
                guard health.features.ocr == true else { failure = tr("This server has no text recognition installed."); return }
                let langs = health.ocrLanguages ?? []
                let device = Locale.current.language.languageCode?.identifier(.alpha3)
                chosen = Set(["eng", device].compactMap { $0 }.filter(langs.contains))
                available = langs
            } catch { failure = error.localizedDescription }
        }
    }
}
#endif
