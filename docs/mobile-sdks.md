# Mobile SDKs: building, testing, adding to an app

**For mobile engineers and release engineers.** How to build and test the iOS and Android SDKs, run the demo apps, and add the SDKs to your own apps. If your app uses the PDFTron / Apryse mobile SDKs today, the call-by-call replacement is in [Migrating from PDFTron / Apryse](migrating-from-pdftron.md).

| Folder | What |
|---|---|
| `mobile/shared/` | Test files every SDK (and the web app) must pass: annotation JSON, PDF.js geometry vectors, Apryse-style XFDF and the expected results |
| `mobile/ios/PDFStudioKit` | Swift package (iOS 17+; macOS 14+ for running the tests) on Apple PDFKit |
| `mobile/ios/Demo` | Demo app, `PDFStudioDemo.xcodeproj` |
| `mobile/android/pdfstudio` | Android library (Kotlin, minSdk 24, compileSdk 36), PdfBox-Android 2.0.27 + Android `PdfRenderer` + Jetpack Compose |
| `mobile/android/demo` | Android demo app |

## 1. iOS — PDFStudioKit

### Requirements

Xcode 16 or newer (Swift 6 tools; the package compiles in Swift 5 language mode). iOS 17+ devices or simulators.

### Test and run

```bash
cd mobile/ios/PDFStudioKit
swift test                                # geometry, JSON, PDF round trips, XFDF (Apryse dialect), signed and protected files, reading order
open ../Demo/PDFStudioDemo.xcodeproj      # then Run on an iPhone or iPad simulator
```

### Add to an app

*File ▸ Add Package Dependencies…* → `https://github.com/nandkishormewara/pdf-studio`, pinned to a release tag (for example `from: "1.11.0"`). To work on the SDK itself, use *Add Local…* → `mobile/ios/PDFStudioKit`. No licence key and no initialisation call are needed.

```swift
import PDFStudioKit

// Read-only copy with saved reviewer markup (replaces a read-only PTDocumentController)
let doc = StudioDocument(data: pdfData, name: "checked-copy.pdf")!   // nil = unreadable file: show your error view
try doc.mergeXFDF(inlineXFDF)
for layer in layers { try doc.mergeXFDF(layer) }
PDFStudioViewer(document: doc, allowsTextSelection: false)            // SwiftUI

// Editor
PDFStudioEditor(document: doc, author: currentUser.name)
PDFStudioEditor(document: doc, author: currentUser.name, server: PDFStudioServer(string: "https://pdf.example.com"))
                                                                  // with a server: an Apply action for redaction marks
let (redacted, report) = try await doc.applyRedactions(using: PDFStudioServer(string: "https://pdf.example.com")!)
let (searchable, ocr) = try await doc.recognizeText(using: server, languages: ["eng", "hin"])   // text on scanned pages
let (signed, by) = try await doc.sign(using: server, options: .init(signerName: "Jane Doe", page: 0, box: doc.signatureBox(page: 0)))
let checks = try await doc.verifySignatures(using: server)      // state, headline, signer, date
let bookmarks = doc.outline                    // title, level, page
try doc.insertBlankPage(at: 1); try doc.insertPages(from: otherPDF, at: 2)   // page changes can be undone
let part = try doc.extractPages([0, 1])
doc.keepsSignatures                            // true: saving now keeps the file's signatures valid
let editable = doc.pdfData(.editable), flat = doc.pdfData(.flattened)
let xfdf = doc.exportXFDF(), json = doc.exportJSON()

// Text extraction: lines and words with boxes and fonts (the web SDK's pdf-studio-text JSON)
let pages = doc.extractText()                  // [PageTextContent]; pages: [0, 2] for some pages only
let text = doc.extractPlainText()              // with "===== Page n =====" headings; reading order (readingOrder: false for the file's order)
let data = try doc.extractTextJSON()

// Change a line of the text already on a page; one undo step
let lines = await doc.textLines(page: 0)       // [EditableLine]: text, corners, font, size, colour; locked = why it can't be changed
let r = try await doc.replaceText(page: 0, line: lines[3], with: "The corrected line")   // "" removes the line; throws EditTextError
// or a whole paragraph, whose words wrap again, with another size, colour or font
let blocks = await doc.textBlocks(page: 0)     // [EditableBlock]: like a line, with the ids of its lines
try await doc.replaceText(page: 0, block: blocks[1], with: "The new paragraph", look: TextLook(size: 12, color: "#cc0000"))
// r.substitute: the font used for letters the PDF's font lacks; r.narrowed < 1: the line was made narrower to fit

// Build a form: rect is in page units, as displayed; each call is one undo step and throws FormBuilderError
let name = try await doc.addField(NewFormField(page: 0, rect: Box(x: 180, y: 90, w: 200, h: 22), type: .text, name: "Full name"))
try await doc.changeField(name, FormFieldChange(name: "applicant.name", isRequired: true, maxLength: 80))
try await doc.addField(NewFormField(page: 0, rect: Box(x: 180, y: 130, w: 14, h: 14), type: .radio, name: "Mode", value: "Online"))
try await doc.addField(NewFormField(page: 0, rect: Box(x: 260, y: 130, w: 14, h: 14), type: .radio, name: "Mode", value: "Classroom", group: "Mode"))
let fields = await doc.formFields()            // [FormFieldBox], page by page; also copyField(_:to:page:) and removeField(_:)

// What a field asks for, and what is calculated. The viewer checks entries and keeps totals up to date; no script of a PDF is run
try await doc.changeField(total, FormFieldChange(rules: FormRules(format: .number(decimals: 2), calculation: .init(.sum, of: ["Amount 1", "Amount 2"]))))
let problems = await doc.checkForm()           // [FormProblem]: name, page, kind (.required, .number, .date, .minimum, .maximum), message

// A document shared from the web app: everyone's marks and form entries as they are made
if let link = SharedDocumentLink(url: url) {   // https://…/#share=…; nil = not a sharing link
    PDFStudioSharedDocumentView(link: link, name: currentUser.name, server: PDFStudioServer(string: "https://pdf.example.com"))
}                                              // server: for links that don't name one; other servers are asked about first
let shared = try await StudioDocument.openShared(link, name: "Asha", server: server)   // for your own screen: shared.sharing, leaveSharing()

// Compare two documents: a screen (the editor's share menu opens it too), or only the changes
PDFStudioCompareView(first: oldDoc, second: newDoc)
let result = TextCompare.compare(oldDoc.extractText(), newDoc.extractText())   // changes, words added and removed
```

Screenshot protection, downloads and signature checks stay in the host app, as before.

### Release

The SDK has no binary of its own: it is compiled into each app. Release it by tagging the repository that holds the package, then updating the app's package reference to that tag. App Store signing and submission are unchanged.

## 2. Android — pdfstudio

### Requirements

Android Studio (its bundled JDK 21 works); Gradle wrapper 9.4.1 and Android Gradle Plugin 9.2.1 are in the project. On the command line, point `JAVA_HOME` at Android Studio's JDK:

```bash
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
```

### Test and run

```bash
cd mobile/android
./gradlew :pdfstudio:testDebugUnitTest            # JVM tests: geometry, JSON, XFDF, reading order (shared fixtures), search model
./gradlew :pdfstudio:connectedDebugAndroidTest    # on a device/emulator: PDF writing, merge, flatten, images→PDF,
                                                  # search-hit positions (0° and 90° + crop), text-markup round trip
./gradlew :demo:installDebug                      # demo app on the connected device
./gradlew :pdfstudio:assembleRelease              # → pdfstudio/build/outputs/aar/pdfstudio-release.aar
```

### Add to an app

```kotlin
implementation("io.github.nandkishormewara:pdfstudio:1.11.0")   // from Maven Central
```

If you are replacing PDFTron, remove `com.pdftron:pdftron` and `com.pdftron:tools`.

Without Maven Central, include the module from source (`include(":pdfstudio")` with `project(":pdfstudio").projectDir = …`), or
download `pdfstudio-release.aar` from the [latest release](https://github.com/nandkishormewara/pdf-studio/releases/latest) into your
app's `libs/` folder. An AAR doesn't carry its dependencies, so add them too:

```kotlin
dependencies {
    implementation(files("libs/pdfstudio-release.aar"))
    implementation("com.tom-roush:pdfbox-android:2.0.27.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")   // from 1.6.0: shared documents
    implementation(platform("androidx.compose:compose-bom:2025.12.00"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.11.0")
}
```

```kotlin
PdfStudio.init(context)                                              // once, e.g. Application.onCreate
PdfStudioViewer.open(context, uri, ViewerConfig(title = "Reviewed copy", xfdfLayers = listOf(xfdf)))
PdfStudio.mergeXfdf(srcPdf, xfdf, outPdf)                            // ≈ PDFDoc.fdfMerge(FDFDoc.createFromXFDF(...))
PdfStudio.isValidPdf(file)
PdfStudio.imagesToPdf(photos, outPdf)                                // A4, 20 pt margin, centred, JPEG
PdfStudio.search(pdf, "photosynthesis")                              // hits with one rect per line, in page units
PdfStudio.extractText(pdf).map { it.lines() }                        // lines and words with boxes, font and size
PdfStudio.extractPlainText(pdf)                                      // "===== Page n =====" headings, reading order, like web and server
PdfStudio.extractTextJson(pdf)                                       // the web SDK's pdf-studio-text JSON
TextCompare.compare(PdfStudio.extractText(old), PdfStudio.extractText(new))   // changed, added and removed text with boxes
val line = PdfStudio.readTextLines(pdf, page = 0)[3]                 // text, corners, font, size, colour; locked = why it can't be changed
PdfStudio.replaceText(pdf, outPdf, page = 0, line = line, text = "The corrected line")   // "" removes the line; throws EditTextException
val block = PdfStudio.readTextBlocks(pdf, page = 0)[1]               // a whole paragraph, whose words wrap again
PdfStudio.replaceTextBlock(pdf, outPdf, page = 0, block = block, text = "The new paragraph", look = TextLook(size = 12.0, color = "#cc0000"))
PdfStudio.readFormFields(pdf)                                        // text, checkbox, radio, dropdown and list fields with values
PdfStudio.fillForm(pdf, mapOf("name" to "Jane Doe", "agree" to "true"), outPdf)   // flatten = true to burn them in
PdfStudio.checkForm(outPdf)                                          // List<FormProblem>: required fields that are empty, entries that break a rule
val box = PdfStudio.addFormField(pdf, outPdf, NewFormField(page = 0, rect = Box(180.0, 90.0, 200.0, 22.0), type = FormFieldType.TEXT, name = "Full name"))   // rect in page units, as displayed; throws FormBuilderException
PdfStudio.changeFormField(outPdf, outPdf2, box, FormFieldChange(name = "applicant.name", required = true, maxLength = 80))
PdfStudio.readFormBoxes(outPdf2)                                     // every box of the form; also copyFormField and removeFormField
PdfStudio.insertPages(pdf, other, outPdf, index = 1)                 // also insertBlankPage, extractPages, mergePdfs
PdfStudio.readOutline(pdf)                                           // bookmarks: title, page, level
PdfStudio.keepsSignatures(pdf)                                       // true: marks can be added without breaking a signature
PdfStudioServer("https://pdf.example.com").recognizeText(scan, outPdf, listOf("eng", "hin"))   // text on scanned pages; call off the main thread
PdfStudio.applyRedactions(pdf, outPdf, PdfStudioServer("https://pdf.example.com"))   // removes what is under the redaction marks; call off the main thread
PdfStudioServer("https://pdf.example.com").sign(pdf, outPdf, PdfStudioServer.SignOptions(signerName = "Jane Doe", box = listOf(376.0, 32.0, 576.0, 96.0)))   // digital signature; verify(pdf) checks them
SharedDocumentLink.parse(text)?.let { PdfStudioViewer.openShared(context, it, name = user.name, server = "https://pdf.example.com") }   // a document shared from the web app; null = not a sharing link
PdfStudio.editPages(pdf, outPdf, listOf(PageOp.Rotate(0), PageOp.Move(from = 2, to = 0), PageOp.Delete(3)))  // marks follow their page
```

With `readOnly = false` the viewer offers select, pen, highlighter, box, oval, line, arrow, text and note tools with a
colour row, Undo and Save. Tapping a mark opens its details: author, date, comment, review status and Delete (read-only
viewers show the comment). A **Form** button appears when the file has fillable fields; filled values show on the pages
at once and are kept in the saved copy. Entries are checked and totals follow while typing, and **Save** asks first when the form isn't complete. `ViewerConfig(formsEnabled = false)` hides it. The **Pages** sheet has
**Compare with another PDF…**; `ViewerConfig(compareEnabled = false)` hides it. The **Edit text**
tool changes the text already on the page; `ViewerConfig(textEditingEnabled = false)` hides it. The **Build a form**
tool adds form fields and changes the ones there are; `ViewerConfig(formBuildingEnabled = false)` hides it. The **Redact** tool marks
areas to remove. With `ViewerConfig.conversionServer`, **Apply** has the server remove them and the viewer goes on with the
redacted copy, which **Save** returns like any other. Without a server the marks are saved in the file, for example
to be applied on the web. With a server the **Pages** sheet also has **Sign digitally…** and **Check signatures…**.

`ViewerConfig(searchEnabled = false, thumbnailsEnabled = false, textMarkupEnabled = false, formsEnabled = false, compareEnabled = false, textEditingEnabled = false, formBuildingEnabled = false, readOnly = true)` turns features off. Office files, text recognition, digital signatures and applying redaction marks need `ViewerConfig.conversionServer` (the PDF Studio server, see [server and deployment](server-and-deployment.md)).

The library's consumer ProGuard rules (`consumer-rules.pro`) keep the PdfBox classes it loads by reflection. No extra rules are needed in the app.

Other `ViewerConfig` options: `secure = true` blocks screenshots and screen recording (FLAG_SECURE); `headers` adds HTTP headers such as `Authorization` for http(s) links; `maxDownloadBytes` (default 50 MB) limits downloads; `extensionHint` helps when a link has no file extension.

### Release to Maven Central

The library's Maven name is `io.github.nandkishormewara:pdfstudio`. The first version there is 1.9.0.

1. Set `pdfstudio.version` in `mobile/android/gradle.properties` to the version of the release.
2. Try the package: `./gradlew :pdfstudio:publishToMavenLocal`, then use it from an app with `mavenLocal()`.
3. After the release tag exists, run the *Maven Central* workflow for that tag. It tests, signs and uploads the library. The
   secrets it needs are listed in `.github/workflows/maven-central.yml`.
   The public half of the signing key must be on `keyserver.ubuntu.com` or `keys.openpgp.org`, or the upload fails there.
4. Check the upload on [central.sonatype.com](https://central.sonatype.com/publishing/deployments) and press *Publish*. A
   published version can't be changed or removed.

## 3. What both SDKs guarantee (tested)

- The same annotation JSON and coordinate system as the web SDK (`shared/annotations.sample.json`, `shared/geometry-vectors.json`, which were produced from PDF.js).
- Saved PDFs contain standard annotations, which Acrobat, Chrome and PDF.js show, plus PDF Studio's own `/PDFStudio` key. So the web and mobile SDKs reopen each other's files without loss, and annotations from other apps are imported too.
- XFDF from Apryse WebViewer, including `<add>/<modify>/<delete>`, `TextColor`, squiggly, image stamps and hidden flags, gives the same result on every platform (`shared/xfdf/expected.json`).
- A shared document ends up the same for everyone, on the web, iOS and Android (`shared/shared-marks.json`, and the random three-person check in each test suite).
- Changing a line of existing text writes the same page content as the web app, byte for byte (`shared/edit-text.json`). Words that need a system font are drawn differently on each platform but stay real, searchable text.

### Languages

The viewers come in 23 languages: the same ones as the web app. They follow the language of the app or the device, and
use English when there is no translation. In Arabic and Urdu the screen is mirrored; pages never are.

| | iOS | Android |
|---|---|---|
| Set the language yourself | `PDFStudioSettings.language = "de"` | `ViewerConfig(language = "de")` |
| Follow the device | iOS only offers languages the app lists. If your app has no translations of its own, add the languages you want to `CFBundleLocalizations` in its Info.plist (see `mobile/ios/Demo/Info.plist`) | Nothing to do. For mirrored screens in Arabic and Urdu, the app needs `android:supportsRtl="true"` |
| Good to know | Apple's own menus follow the app's language, not `PDFStudioSettings.language` | An App Bundle delivers only the device's languages. If you set `language`, add `bundle { language { enableSplit = false } }` to the app's Gradle file |

To correct or add a translation, see [CONTRIBUTING](../CONTRIBUTING.md).

## 4. Known gaps

| Platform | Gap |
|---|---|
| iOS | Redaction marks, text recognition, digital signatures and Office files need a PDF Studio server (Office: convert with `/convert`, or keep using QuickLook). |
| Android | Applying redaction marks, text recognition, digital signatures and Office files need a PDF Studio server (`ViewerConfig.conversionServer`). |
| Both | No signing on the device; signed files keep their signature when marks or form values are added. Emoji are drawn correctly in saved marks but may be missing from copied text. |
| Both | Rules of a form: only Acrobat's standard number, date, range and calculation scripts are applied. Other scripts stay in the file and are never run. |
| Both | Shared documents can be joined, not started: sharing starts in the web app. The app decides how a link reaches it (paste, QR code, its own link handling). |
| Both | Emoji and the text of scans can't be edited. On Android neither can right-to-left scripts other than Arabic and Hebrew, such as Syriac. |
| Both | Extraction is text only: images and fonts come from the web app or the server's `/extract`. |
| Both | Server error messages, stamp texts, and the default author and signing reason are in English. Most translations haven't been read by a native speaker yet. |

## 5. Release checklist (SDK change)

- [ ] `swift test` passes; the demo app runs on an iPhone and an iPad simulator.
- [ ] `./gradlew :pdfstudio:testDebugUnitTest :pdfstudio:connectedDebugAndroidTest` passes on at least one Android 7–9 device and one Android 14+ device.
- [ ] The app build that includes the change passes a manual check on both platforms: open, search, thumbnails, markup, save.
- [ ] Saved markup (XFDF) from your own backend's test environment opens correctly on both platforms.
- [ ] The tag or AAR version is recorded in the app's release notes.
- [ ] Android: the app's open-source licences screen shows `assets/pdfstudio/THIRD-PARTY-NOTICES.txt` (PdfBox-Android, Liberation Sans, kotlinx.serialization, OkHttp, AndroidX). iOS adds no notices. The notices file is regenerated with `scripts/gen_third_party_notices.py` after a dependency change.

Rolling back an SDK means shipping an app update with the previous SDK version. Installed apps can't be downgraded remotely, so if you are replacing another PDF SDK, keep the switch behind a remote feature flag (add one if the app has none) until it has been stable for a while ([migrating from PDFTron](migrating-from-pdftron.md#rolling-out-safely)).
