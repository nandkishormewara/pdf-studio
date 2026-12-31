# PDF Studio

[![Tests](https://github.com/nandkishormewara/pdf-studio/actions/workflows/tests.yml/badge.svg)](https://github.com/nandkishormewara/pdf-studio/actions/workflows/tests.yml)
[![Live demo](https://github.com/nandkishormewara/pdf-studio/actions/workflows/pages.yml/badge.svg)](https://nandkishormewara.github.io/pdf-studio/)
[![npm: React viewer](https://img.shields.io/npm/v/@pdf-studio/react-viewer.svg?label=react-viewer)](https://www.npmjs.com/package/@pdf-studio/react-viewer)
[![npm: MCP server](https://img.shields.io/npm/v/@pdf-studio/mcp.svg?label=mcp)](https://www.npmjs.com/package/@pdf-studio/mcp)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platforms: web, iOS, Android](https://img.shields.io/badge/platforms-web%20%7C%20iOS%20%7C%20Android-lightgrey)

An open-source PDF viewer and editor you can embed in your own apps on **web, iOS and Android**, plus an
optional server for Office files, OCR, redaction and digital signatures.

It is a free, licence-key-free alternative to commercial SDKs such as Apryse / PDFTron, built only from
permissively licensed parts: [PDF.js](https://github.com/mozilla/pdf.js) (Apache-2.0),
[pdf-lib](https://github.com/Hopding/pdf-lib) (MIT), Apple PDFKit and
[PdfBox-Android](https://github.com/TomRoush/PdfBox-Android) (Apache-2.0). It reads and writes XFDF the way
Acrobat and Apryse WebViewer do, so annotations saved by an existing PDFTron app keep opening.

**[Try the live demo →](https://nandkishormewara.github.io/pdf-studio/)** It runs in your browser, and your files never leave your device.

![PDF Studio web app: highlighting a sentence, adding words to a paragraph of the PDF, drawing a form field and opening the comments panel](docs/images/demo.gif)

Things to try with the sample document: highlight a sentence, change a paragraph, draw a form field, compare two PDFs, measure a
distance, or switch to one of 23 languages in the top bar. Office files, OCR, redaction, digital signatures and live sharing need
the server, so they are off in the demo.

## What it does

- **View and search:** continuous scroll, zoom, thumbnails, outline, dark mode, links, regex / whole-word search.
- **Edit text:** correct the text already in a PDF, whole paragraphs or single lines. The words wrap again, and the size, font
  and colour can be changed. Hindi, Arabic, Urdu and Hebrew text too.
- **Annotate:** highlight, underline, strikeout, squiggly, text boxes, notes, ink, shapes, arrows, clouds,
  stamps and signatures, with comments, replies and review status. Text in any script stays searchable in saved files.
- **Forms:** build a form in any PDF, fill all common field types, import/export JSON, flatten.
- **Pages:** rotate, delete, reorder by drag, insert blank, merge PDFs, images to pages, extract pages.
- **Compare:** two versions of a PDF, by their text or laid on top of each other.
- **Extract:** text, tables (to Excel or CSV), images and fonts.
- **Measure:** distance, perimeter and area, with scale and calibration.
- **Save and exchange:** PDF with **editable** annotations (Acrobat- and Chrome-compatible) or flattened,
  print, XFDF (incl. Apryse `<add>/<modify>/<delete>` commands) and JSON.
- **Protected and signed PDFs:** copies keep their passwords. Comments and form entries keep a signature valid.
- **Work together:** several people can mark up one document at the same time.
- **Accessibility and languages:** the web app passes an automated accessibility audit, and the mobile viewers
  give page text and marks to VoiceOver and TalkBack. The web app and the mobile viewers (from 1.9.0) are
  available in 23 languages. The translations still need a check by [native speakers](https://github.com/nandkishormewara/pdf-studio/issues/14).
- **AI assistants:** apps such as Claude can fill in, edit and comment on PDFs through a local [MCP server](packages/mcp/README.md).
- **Server (optional):** open Word / Excel / PowerPoint, OCR in 160+ languages, true redaction, PAdES sign and verify.

### On each platform

| | Web | iOS | Android |
|---|---|---|---|
| View, search, annotate, organise pages | ✅ | ✅ | ✅ |
| Edit text, also right-to-left | ✅ | ✅ | ✅ |
| Fill in forms | ✅ | ✅ | ✅ |
| Build forms | ✅ | — | — |
| Compare two PDFs | ✅ | ✅ | ✅ |
| Extract text | ✅ | ✅ | ✅ |
| Extract tables, images and fonts | ✅ | — | — |
| OCR, redaction, digital signatures | server | server | server |
| Live collaboration | server | server, join only | server, join only |

The full list, with limits, is in [docs/product-and-features.md](docs/product-and-features.md).

## Repository layout

| Folder | What it is |
|---|---|
| [`web/`](web) | Full web app plus the framework-free web SDK (`web/src/sdk`) |
| [`packages/react-viewer/`](packages/react-viewer) | `@pdf-studio/react-viewer`: the editor as a React component, and a viewer with a WebViewer-style API |
| [`packages/mcp/`](packages/mcp) | `@pdf-studio/mcp`: PDF tools for AI assistants such as Claude (MCP server) |
| [`mobile/ios/PDFStudioKit/`](mobile/ios) | Swift package (iOS 17+) on Apple PDFKit, with a SwiftUI viewer and a demo app |
| [`mobile/android/pdfstudio/`](mobile/android) | Android library (Kotlin, minSdk 24) with a Compose viewer and a demo app |
| [`server/`](server) | Optional FastAPI server: Office → PDF, OCR, redaction, signatures |
| [`deploy/`](deploy), [`scripts/`](scripts) | Ubuntu deployment, local start script, licence-notice generator |
| [`docs/`](docs/README.md) | Product, user, developer, server, mobile and migration guides |

## Quick start

### Web app

```bash
cd web
npm install
npm run dev
```

Open the URL Vite prints, then click **Try a sample document** or drop in a PDF or images.

### React component

```bash
npm install @pdf-studio/react-viewer
```

With Vite, also add `optimizeDeps: { exclude: ['@pdf-studio/react-viewer'], include: ['pdf-lib', 'pdfjs-dist'] }`
to `vite.config.ts`. For Next.js and all options see the [package README](packages/react-viewer/README.md).

The whole editor (new in 2.0):

```tsx
import { PdfEditor } from '@pdf-studio/react-viewer/editor';

<PdfEditor
  document="/files/report.pdf"      // a URL or a file
  onSave={(pdf, name) => upload(pdf, name)}
/>
```

A smaller viewer and annotator with a WebViewer-style API:

```tsx
import { PdfWebViewer } from '@pdf-studio/react-viewer';

<PdfWebViewer
  documentUrl="/files/report.pdf"
  mode="edit"                       // or "view"
  initialXfdf={savedXfdf}           // optional: previously saved annotations
  onReady={(handle) => { /* handle.exportXfdf(), handle.exportAnnotatedPdf(), … */ }}
/>
```

### AI assistants (MCP)

`packages/mcp` lets AI apps such as Claude read, fill in, edit and comment on the PDFs in folders you choose. It runs on your
own computer, and originals are never changed. For Claude Code:

```bash
claude mcp add pdf-studio -- npx -y @pdf-studio/mcp ~/Documents/pdfs
```

It is also in the [MCP Registry](https://registry.modelcontextprotocol.io) as `io.github.nandkishormewara/pdf-studio`.
Other apps, the list of tools and what happens to your files: [package README](packages/mcp/README.md).

### iOS (Swift Package Manager)

In Xcode choose **File → Add Package Dependencies…** and enter
`https://github.com/nandkishormewara/pdf-studio`, or in `Package.swift`:

```swift
.package(url: "https://github.com/nandkishormewara/pdf-studio", from: "1.8.0")
// target dependency: .product(name: "PDFStudioKit", package: "pdf-studio")
```

Then:

```swift
import PDFStudioKit

let doc = StudioDocument(data: pdfData, name: "document.pdf")!
try doc.mergeXFDF(savedXfdf)
PDFStudioViewer(document: doc)      // SwiftUI
```

### Android

Download `pdfstudio-release.aar` from the [latest release](https://github.com/nandkishormewara/pdf-studio/releases/latest),
put it in your app's `libs/` folder and add it with its dependencies (an AAR doesn't carry them):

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

Or include the `mobile/android/pdfstudio` module from source. Then:

```kotlin
PdfStudioViewer.open(context, uri, ViewerConfig(title = "Document", xfdfLayers = listOf(savedXfdf)))
```

More in [mobile/README.md](mobile/README.md).

### Server (optional)

```bash
brew install tesseract tesseract-lang && brew install --cask libreoffice   # macOS
cd server && ./run.sh                                                       # http://127.0.0.1:8787
```

Docker, configuration and certificates: [docs/server-and-deployment.md](docs/server-and-deployment.md).
`scripts/start-local.sh` runs the web app and the server together.

## Coming from Apryse / PDFTron?

[docs/migrating-from-pdftron.md](docs/migrating-from-pdftron.md) maps WebViewer, the PDFTron iOS and Android
SDK calls and the server features to their PDF Studio equivalents, and explains how existing XFDF keeps working.

## Tests

| Part | Command |
|---|---|
| Web app | `cd web && npm run lint && npm run build` |
| React component + shared web SDK checks | `cd packages/react-viewer && npm test` |
| MCP server for AI assistants | `cd packages/mcp && npm test` |
| iOS | `cd mobile/ios/PDFStudioKit && swift test` |
| Android | `cd mobile/android && ./gradlew :pdfstudio:testDebugUnitTest` |
| Server | `cd server && python -m pytest` |

All of them run on every push and pull request ([Tests workflow](.github/workflows/tests.yml)).

## Contributing

Bug reports, fixes and features are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). Report security problems
privately as described in [SECURITY.md](SECURITY.md). Release notes are in [CHANGELOG.md](CHANGELOG.md).

## Licence

PDF Studio is released under the [MIT licence](LICENSE). Third-party components keep their own licences;
see the `THIRD-PARTY-NOTICES.txt` files in `web/public`, `server`, and the mobile SDKs.

PDF Studio is not affiliated with Apryse, PDFTron or Adobe. Those names are used only to describe compatibility.
