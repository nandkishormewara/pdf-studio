import XCTest
@testable import PDFStudioKit

final class TranslationsTests: XCTestCase {
    override func tearDown() { PDFStudioSettings.language = nil }

    func testMatchesTheLanguage() {
        for (wanted, expected) in ["pt-PT": "pt-BR", "pt": "pt-BR", "pt_BR": "pt-BR", "zh-TW": "zh-Hant", "zh-Hant-HK": "zh-Hant", "zh-CN": "zh-Hans",
                                   "zh-Hans-HK": "zh-Hans", "zh": "zh-Hans", "de-AT": "de", "AR": "ar", "en-GB": "en", "he": "en", "xx": "en", "": "en"] {
            XCTAssertEqual(Translations.match(wanted), expected, wanted)
        }
    }

    func testFillsTheHoles() {
        PDFStudioSettings.language = "en"
        XCTAssertEqual(tr("Page {n} of {total}", ["n": 2, "total": 9]), "Page 2 of 9")
        XCTAssertEqual(tr("{name}, page {n}", ["name": "a{n}.pdf", "n": 3]), "a{n}.pdf, page 3", "a brace in a value stays")
        XCTAssertEqual(tr("{a} { {b}", ["b": 1]), "{a} { {b}")
    }

    /// The texts and their translations come from the web app's file.
    func testTranslates() throws {
        let web = Fixtures.shared.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("web/src/i18n/de.json")
        let german = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: web))
        PDFStudioSettings.language = "de-AT"
        XCTAssertEqual(PDFStudioSettings.language, "de-AT")
        XCTAssertNotEqual(german["Highlight"], "Highlight")
        XCTAssertEqual(tr("Highlight"), german["Highlight"])
        XCTAssertEqual(AnnotationKind.highlight.title, german["Highlight"])
        XCTAssertEqual(tr("Go to page {n}", ["n": 7]), german["Go to page {n}"]?.replacingOccurrences(of: "{n}", with: "7"))
        XCTAssertEqual(AnnotationKind.highlight.rawValue, "highlight", "names that are stored stay as they are")
    }

    func testFallsBackToEnglish() {
        for language in ["de", "he"] {
            PDFStudioSettings.language = language
            XCTAssertEqual(tr("Not translated: {n}", ["n": 1]), "Not translated: 1")
        }
        XCTAssertEqual(tr("Cancel"), "Cancel")
        XCTAssertEqual(Translations.shared.chosenLocale?.identifier, "en", "English texts read left to right")
    }

    func testEveryLanguageIsFound() {
        XCTAssertEqual(Translations.available.count, 23)
        for language in Translations.available where language != "en" {
            PDFStudioSettings.language = language
            XCTAssertNotEqual(tr("Cancel"), "Cancel", language)
        }
    }
}
