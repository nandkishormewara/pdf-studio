# Changelog

All notable changes are listed here. The project follows [semantic versioning](https://semver.org/).

## 1.11.1 (2027-01-02)

Only the iOS SDK has changes. The Android library is the same as in 1.11.0, and so are the web app, the npm packages and the server.

### iOS SDK
- Forms that were filled in are saved as complete PDF files. Before, the saved file left out the length of some small fonts,
  which most readers put right by themselves.
- A form that was filled in, saved and opened again can be changed with **Build a form** and **Edit text**. Before, this failed
  for some files. It works for files that were saved with an older version too.
- In dark mode, the line that leads to empty or wrong fields is easier to read.

## 1.11.0 (2027-01-02)

The server is the same as in 1.10.1.

### Web app and React package 2.1.0
- **Forms that check and calculate.** In **Build a form**, a text field can ask for a number or a date, have a smallest and
  largest number, and be worked out from other fields: sum, product, average, smallest or largest value.
- While a form is filled in, wrong entries are marked, totals follow every change, and a line above the page leads to the
  fields that are empty or wrong. Saving an unfinished form asks first.
- Rules in existing forms work too, when they use Acrobat's standard number, date, range and calculation scripts. PDF Studio
  recognises these scripts by their text and never runs code from a PDF. Other scripts stay in the file.
- Calculations follow a field that gets a new name, and forget one that is deleted.
- Screen readers say the description of a field. Before, they said its name.
- Rules that another program saved on only one box of a repeated field hold for all its boxes, and very small numbers are
  calculated correctly.
- React package: `getFormProblems()` of `PdfEditor` lists what is missing or wrong.

### PDF tools for AI assistants 0.2.0
- `read_form` tells what a field asks for. `fill_form` refuses entries that don't fit, works out the calculated fields and
  lists required fields that are still empty.

### iOS and Android SDKs
- **Forms that check and calculate**, with the same rules as the web app. Totals follow while a form is filled in, wrong entries
  are marked, and a line leads to the fields that are empty or wrong. Saving or sharing an unfinished form asks first.
- **Field settings** of a text field have the new *What can be entered* and *Calculation*.
- From code: `rules` of a field and of `FormFieldChange`. `checkForm()` lists what is missing or wrong, and `fillForm` on Android
  works out the calculated fields.
- Android: the **Form** list opens in full and stays above the keyboard. Before, the keyboard hid the lower fields and **Apply**.
- iOS: moving, adding or deleting pages no longer removes the number formats and calculations of a form.

## 1.10.1 (2027-01-01)

The web app, the React package, the PDF tools for AI assistants and the server are the same as in 1.10.0.

### iOS and Android SDKs
- iOS: two fingers zoom and move the page while a drawing tool or **Build a form** is on. Before, a pinch left a small line or
  field on the page and didn't zoom. A hand resting beside a pencil, or beside a line you are drawing, changes nothing.
- Android 14 and older: the pages show form fields and what is filled in. Those versions of Android leave them out, so
  filled-in values were saved but not shown.

## 1.10.0 (2026-12-31)

The web app, the React package, the PDF tools for AI assistants and the server are the same as in 1.9.0.

### iOS and Android SDKs
- **Build a form on a phone or tablet.** The new **Build a form** tool adds text fields, checkboxes, radio buttons, dropdowns and
  signature fields to any PDF, and moves, resizes, changes, copies and removes the ones it has. The web app, iOS and
  Android write the same fields. On Android, `ViewerConfig(formBuildingEnabled = false)` hides the tool.
- The same from code: `formFields`, `addField`, `changeField`, `copyField` and `removeField` of a `StudioDocument` on iOS, and
  `PdfStudio.readFormBoxes`, `addFormField`, `changeFormField`, `copyFormField` and `removeFormField` on Android. See
  [the mobile SDK guide](docs/mobile-sdks.md).
- iOS: after pages with form fields were removed, the saved file no longer lists those fields.
- iOS 26: saved copies keep the texts of radio buttons that the form only numbers, and list the boxes on the pages
  as the fields of the form.
- iOS: a touch right after an undo of a text or form change is no longer taken for one on a page that is gone.
- The Android library is on Maven Central from version 1.9.0: `io.github.nandkishormewara:pdfstudio`.

## 1.9.0 (2026-12-31)

The React package and the server are the same as in 1.8.0.

### iOS and Android SDKs
- **The viewers speak 23 languages**, the same ones as the web app. They follow the app's or the device's language, or the
  one you set with `PDFStudioSettings.language` on iOS and `ViewerConfig(language = "de")` on Android. Arabic and
  Urdu mirror the screen; pages are never mirrored. See [Languages](docs/mobile-sdks.md#languages) for what an app has to set.
- iOS: an app that lists more languages than English now shows the viewer in them. To keep it in English, set
  `PDFStudioSettings.language = "en"`. On Android, use `ViewerConfig(language = "en")`.
- Android: the page buttons in **Pages** wrap to a new line instead of running off the screen, and the colours scroll when
  the buttons beside them need more room.
- Some English texts changed slightly, such as the password questions on iOS.

### PDF tools for AI assistants 0.1.1 (2026-12-31)
- Listed in the official MCP Registry, so AI apps and directories that read it can find the package.

### Web app
- The start page links to the project on GitHub, and the page has a description for search engines and shared links.

## 1.8.0 (2026-12-31)

The iOS and Android SDKs and the server are the same as in 1.7.0.

### PDF tools for AI assistants 0.1.0 (2026-12-31)
- **New package `@pdf-studio/mcp`.** With it, AI apps that support MCP, such as Claude, can work with the PDFs in folders you
  choose: read and search them, fill in forms, edit text, comment, and arrange and merge pages. It runs on your computer. Every
  change is a new file, and the original stays as it is. With a PDF Studio server it can also sign, redact, recognise
  text in scans and convert Office files. See its [README](packages/mcp/README.md).

### React package 2.0.1
- `PdfEditor`: answers saved in a form are no longer shown twice when the file is opened again (see *Web app*).

### React package 2.0.0 (2026-12-30)
- **The whole editor as a React component.** `PdfEditor`, from `@pdf-studio/react-viewer/editor`, does what the web app
  does: edit text, fill in and build forms, sign, comment, measure, change pages and compare, in 23 languages. Your app
  gives it a document and receives the edited PDF in `onSave`. Parts can be turned off, and it can be read only.
- It has its own styles, keyboard shortcuts and settings. It leaves the rest of the page alone, and there can be more than
  one on a page.
- Works with Vite, webpack 5 and Next.js. The PDF.js worker no longer needs a setting in webpack and Next.js.
- `PdfWebViewer` and the rest of 1.x are unchanged.

### Web app
- Search marks fit the words more closely, also when they are used to mark text for redaction.
- The narrow layout follows the width of the editor instead of the window.
- Answers saved in a form are shown once when the file is opened again. Before, the page and the field both drew them, which
  looked bold, or put Arabic text in two places. The saved files were correct.
- Fields keep their own border, fill and text colours while they are filled in.

## 1.7.0 (2026-12-30)

### Web app
- **Build a form.** The new *Build a form* tool (F) adds text fields, checkboxes, radio buttons, dropdowns and signature
  fields to any PDF. Drag on the page to draw one. It takes its name from the words printed next to it. Drag a field to
  move it, drag its corner to resize it, and set its name, options and other details in the side panel. Fields that are
  already in a PDF can be changed too. Every step can be undone. The result can be filled in with PDF Studio on the web,
  iOS and Android, and in other PDF readers. It runs in the browser, without the server.
- The sample document explains text editing and forms, and the opening screen mentions text editing.
- **Start with a blank page** on the opening screen makes an empty A4 document.
- **Edit whole paragraphs.** *Edit the text of the PDF* now opens a paragraph as a whole, and its words go into lines again
  after a change. Alignment, indent and line spacing stay. The size, colour and font can be changed too. *Only this line*
  changes a single line as before. In dark mode, pointing at a line no longer hides its text.
- **Edit Arabic, Urdu and Hebrew text.** Paragraphs and lines that read from right to left can be edited, also with numbers and
  Latin words in them, and wrap from their right edge. Arabic and Hebrew words can be typed into any other line.
- Brackets around Latin words in Arabic, Urdu and Hebrew text, as in "Adobe Reader (PDF)", now stand where other programs put
  them. This also applies to marks and form values.
- Hebrew text no longer becomes a picture when it is the first non-Latin text of a session. The font could fail to load.
- **19 more screen languages:** Bengali, Chinese (Simplified and Traditional), French, German, Gujarati, Indonesian, Italian,
  Japanese, Korean, Marathi, Portuguese (Brazil), Russian, Spanish, Tamil, Telugu, Turkish, Urdu and Vietnamese. They are
  first versions. Corrections are welcome: each language is one file in `web/src/i18n/`.
- Only the chosen language is downloaded, so the app starts with less to load.
- Menus stay inside the window when the toolbar takes two lines.
- All translations were read a second time and about 330 texts corrected, most of them in Hindi, Arabic and Malay. This was
  done with AI help. Reviews by native speakers are still welcome.
- **Screen readers and keyboard.** Dialogs take the keyboard focus, keep it and give it back. Search results and comments can
  be opened with the keyboard. Colours have names. The page number, the number of search results and the start and end of
  long tasks are announced. Text that is already selected is marked when *Highlight*, *Underline* or *Strikeout* is chosen.
- *Tools ▸ Server address* opens a small dialog.
- Page ranges can be typed with Arabic, Urdu, Indian and full-width digits.
- Filling in a field no longer changes its font, and text that fits itself to the box keeps doing so when it is changed later.
- Forms filled in with Hindi, Arabic, Hebrew or other text can be flattened. The text is drawn in the field with an embedded
  font, so it looks the same in every reader. Values that an older copy left to the reader are drawn when flattening.
- Arabic: clearer words for redaction, signatures and timestamps. Thanks to @zeyadsleem.
- For code: `addField`, `changeField`, `copyField` and `removeField` in the web app's source (`web/src/sdk/formBuilder.ts`).

### Server
- **Redaction keeps the page.** Only the letters, drawings and image pixels under a mark are removed. The rest of the page
  stays sharp and searchable, and the file stays small. The server checks each page afterwards. When it isn't certain that
  nothing is left under a mark, the page becomes an image, as before.
- The server is version 0.8.0. Update it for this and for merged changes in shared documents. No settings change.

### Live collaboration (server, web app, iOS and Android)
- When two people change the same mark, both changes are kept: one can move it while the other writes a comment. For the
  same property, the later change stays. Update the server as well; with an older server the later change replaces the mark.

### iOS and Android
- **Edit whole paragraphs.** *Edit text* opens a paragraph as a whole, and its words go into lines again after a change. The
  size, colour and font can be changed too. *Only this line* changes a single line as before.
- **Edit Arabic, Urdu and Hebrew text.** Paragraphs and lines that read from right to left can be edited and wrap from their
  right edge. Arabic and Hebrew words can be typed into any other line.
- A paragraph with a word in Hindi, Japanese or another script can be edited again as a whole. On iOS 26 such words stay
  readable after further edits.
- **Android with TalkBack.** The text of the page is read paragraph by paragraph, each page is a heading, and marks can be
  opened. Before, only the buttons around the page were read.
- **iPhone and iPad with VoiceOver.** Marks on the page are read and can be selected. Messages, the state of long tasks and the
  number of search results are announced. The line width has a name.
- iPhone and iPad: the current page's thumbnail and the ring round the chosen colour are no longer cut off.
- **Digital signatures.** With a PDF Studio server, the viewers can sign a document (*Sign digitally…*) and check the
  signatures in it (*Check signatures…*). Sign in a field of the document, in a box at the bottom right of the page, or
  invisibly. The viewer then shows the signed copy. Marks added afterwards keep the signature valid.
- For code: `StudioDocument.sign(using:options:)` and `verifySignatures(using:)` on iOS, `PdfStudioServer.sign` and
  `verify` on Android.
- For code: `textBlocks(page:)` and `replaceText(page:block:with:look:)` on iOS, `readTextBlocks` and `replaceTextBlock` on Android.
- For code: lines and blocks have `isRightToLeft` on iOS and `rtl` on Android. `EditableLine.Lock.rightToLeft` is no longer used
  on iOS. On Android `Lock.RIGHT_TO_LEFT` now stands for scripts that can't be edited yet, such as Syriac.

### iOS
- Checkboxes and radio buttons filled in with the viewer are saved the way other readers expect. Before, a ticked box looked
  empty in many of them.
- **Sharp marks.** Pen lines, shapes and other new marks are drawn at the full resolution of the screen, at every zoom level.
  Before, their edges had visible steps.
- A document opens at the top of its first page. In portrait on an iPad, the title could be hidden above the screen.
- The black colour button is visible in dark mode.

### Android
- The black colour button is easier to see in dark mode.
- **Redaction.** Choose **Redact** in the viewer, drag over what has to go, then **Apply**. A PDF Studio server removes the
  content for good and cleans hidden information, and the viewer opens the redacted copy. The original file is not
  changed, and a password-protected file stays protected. Apply is shown when `ViewerConfig.conversionServer` is set.
- For code: `PdfStudio.applyRedactions(source, output, server)`, or `PdfStudioServer.redact` with your own areas.
- The hint shown for a tool no longer blocks the part of the page under it, and long titles end with "…".

The React viewer (1.1.0 on npm) has no changes in this release.

## 1.6.0 (2026-12-24)

### iOS and Android
- **Live collaboration.** The viewers open a sharing link from the web app. An editing link lets you mark up the document
  and fill in the form together with the others, a viewing link only shows it. A bar above the page shows who else is
  there. Tap it to see everyone, go to the page someone is on, or leave. Undo takes back only your own changes. Work done
  while the connection is down is sent when it returns. Starting to share is still done in the web app.
- While a document is shared, tools that change the file itself are off, as on the web. A link to an unfamiliar server
  asks before it opens the document.
- iOS, for code: `PDFStudioSharedDocumentView(link:name:server:)`, or `StudioDocument.openShared(_:name:server:)` with
  `sharing`, `leaveSharing()` and `hasUnsharedChanges`. Links are read with `SharedDocumentLink`.
- Android, for code: `PdfStudioViewer.openShared(context, link, name, server)` with `SharedDocumentLink.parse(text)`.
- Android: the clock and icons in the status bar can be read on the viewer's light screen.
- **Android apps that use the AAR need one more dependency:** `com.squareup.okhttp3:okhttp:4.12.0`. Apps that include the
  module from source get it by themselves.

### Server
- The nginx site file in `deploy/ubuntu` is now tested on a real nginx with a shared document in every CI run.
  `server/tests/check_proxy.py` runs the same check on your own deployment.

The web app, the React viewer (1.1.0 on npm) and the server program (0.7.0) have no changes in this release.

## 1.5.0 (2026-12-24)

### Web and server
- **Live collaboration.** *Share* uploads the open document to your PDF Studio server and gives two links: one for
  editing, one for viewing only. Everyone who opens a link sees the others' marks, comments and form entries as they are
  made, who else is there and which page they are on. Undo takes back only your own changes. Work done while the
  connection is down is sent when it returns. *Stop sharing* deletes the document from the server.
- Sharing is **off by default**, because it is the one feature that keeps documents on the server. Turn it on with
  `PDFSTUDIO_SHARING=1` (server 0.7.0). Behind nginx or another proxy, WebSocket upgrades must be passed on: see
  [Server and deployment](docs/server-and-deployment.md#8a-shared-documents).
- While a document is shared, tools that change the file itself are off: pages, text editing, OCR, applying redactions
  and digital signing. Password-protected PDFs can't be shared.

The iOS and Android SDKs and the React viewer (1.1.0 on npm) have no changes in this release. The server is now 0.7.0.

## 1.4.0 (2026-12-24)

### iOS and Android
- **Edit the text of a PDF.** The editor has an *Edit text* tool. It outlines every line of a page. Tap one, correct it
  and save, or delete the line. It works as on the web and writes the same page content. Letters the PDF's font lacks are
  written with the phone's own fonts in every left-to-right script, for example Hindi, Tamil, Thai, Chinese and Japanese.
  Right-to-left text, emoji and the text of scans can't be edited. Undo brings the old text back. A signed document
  loses its valid signature, and the app asks first.
- iOS, for code: `textLines(page:)` and `replaceText(page:line:with:)` on `StudioDocument`. `StudioTool` has a new case,
  `editText`: a `switch` over all tools in your app needs it.
- Android, for code: `PdfStudio.readTextLines` and `PdfStudio.replaceText`. `ViewerConfig(textEditingEnabled = false)`
  hides the tool. It is on by default where editing is allowed (`readOnly = false`).

### Web
- Editing a line with Hindi in it no longer locks the line when the change comes before the Hindi word.
- Curly quotes, dashes and the euro sign can be typed into a line whose font lacks them.
- Lines written with a negative font size can be edited.
- A bold line in Apple's system font keeps its bold look in words the PDF's font can't write.

The React viewer (1.1.0 on npm) and the server (0.6.0) have no changes in this release and keep their versions.

## 1.3.0 (2026-12-23)

### Web
- **Edit the text of a PDF.** The new *Edit the text of the PDF* tool (E) outlines every line of a page. Click one, correct
  it and save. The rest of the page stays where it is, the line keeps its font, size and colour, and undo brings the old
  text back. When the PDF's font lacks a letter, the word is written in a standard font of the same kind and the app says
  so. The old text is removed from the file. Text does not wrap to the next line, and right-to-left lines and the text
  of scans can't be edited. For code: `TextEditSession` in the web app's source (`web/src/sdk/editText.ts`).

The iOS and Android SDKs, the React viewer (1.1.0 on npm) and the server (0.6.0) have no changes in this release.
The React viewer and the server keep their versions.

## 1.2.0 (2026-12-22)

### All platforms
- **Compare two PDFs.** *Text* lists every changed, added and removed passage and marks it in both documents. Text that
  only moved to another line or page is not a change, and neither are repeated headers and page numbers. *Overlay* lays
  one page on the other, for drawings and scans. Everything runs on the device. Web: *Tools ▸ Compare with another PDF…*.
  iOS: the editor's share menu, or `PDFStudioCompareView`. Android: the *Pages* sheet
  (`ViewerConfig(compareEnabled = false)` hides it). For code: `compareText` in the web app's source
  (`web/src/sdk/compare.ts`), `TextCompare.compare` on iOS and Android.

### Web
- Word boxes in extracted text are closer to the words when a line mixes wide and narrow letters.

The React viewer (1.1.0 on npm) and the server (0.6.0) have no changes in this release and keep their versions.

## 1.1.0 (2026-12-22)

### Web
- Hindi (Devanagari), Arabic and Hebrew in saved marks are real PDF text instead of a picture: shaped with HarfBuzz,
  laid out right-to-left where needed, and written in embedded Noto Sans fonts with a ToUnicode map, so they can be
  selected, searched and copied, and flattened copies are searchable. Fonts load per script on first use and are
  trimmed to the glyphs used (a short Hindi note adds about 5 KB). The SDK's `setTextShaper` lets host apps plug in the
  same shaper.
- Chinese, Japanese, Korean, emoji and all other scripts are saved as a sharp picture with their text written invisibly
  behind it, so they can be selected, searched and copied too. Only the words that need it become a picture.
- Password-protected PDFs can be saved. The copy keeps the passwords and permissions, and the owner password is asked
  for when the owner forbids a change.
- Marks and form values in a signed PDF are added after the signature, which stays valid. The app says when a change
  can't keep it.
- Outline (bookmarks) panel.
- Undo and redo cover page changes. Boxes, ovals and callouts turn with their page.

### React viewer
- `exportAnnotatedPdf()` keeps the passwords and permissions of a password-protected PDF. When the owner doesn't allow
  the marks or form changes, it rejects with an error that asks for the owner password.
- Text in Hindi, Arabic, Chinese, Japanese, Korean, emoji and all other non-Latin scripts is saved as a sharp picture
  with its text written invisibly behind it, so it can be selected, searched and copied.

### iOS
- Create distance, perimeter and area measurements in the viewer, with a scale setting and calibration.
- Apply redactions through a PDF Studio server: `PDFStudioServer`, `StudioDocument.applyRedactions(using:)` and an
  *Apply* action in the editor when a server is configured.
- Marks drawn by PDF Studio stay upright on rotated and cropped pages in page thumbnails too.
- Flattened saves now contain stamps, signatures and measurements (PDFKit's burn-in dropped them) and keep the
  styling of rich text boxes; the marks are drawn into the page as vector graphics and real text.
- Outline (bookmarks): *Outline…* in the share menu and `StudioDocument.outline`.
- Page tools with undo: rotate, delete, move, insert blank pages or another PDF, and extract pages.
- Password-protected PDFs: open them, and save copies that keep the passwords and permissions.
- Marks and form values in a signed PDF are added after the signature, which stays valid (`StudioDocument.isSigned`,
  `keepsSignatures`).
- Text recognition on scanned pages through a PDF Studio server: *Recognise text…* in the share menu and
  `StudioDocument.recognizeText(using:languages:)`.
- Toolbar buttons and colours have names for VoiceOver. On narrow iPhones the overflow menu shows them, and *Pages* is
  no longer missing there.

### Android
- Viewer tools: oval, line, arrow, text box and sticky note next to pen, highlighter and box, with a colour row.
- Tap a mark to see its author and date, comment on it, set its review status or delete it; Undo covers every change.
- Forms: `PdfStudio.readFormFields` / `PdfStudio.fillForm` (text, checkbox, radio, dropdown, list) and a Form sheet in
  the viewer whose values show on the page right away and are kept on save.
- Page tools: rotate, delete and move pages in the Pages sheet (undoable, marks follow their page) and
  `PdfStudio.editPages(source, output, ops)`.
- Create distance, perimeter and area measurements in the viewer, with a scale setting.
- Rich text in text boxes is written to and read from `/RC` (compatible with Acrobat, Apryse and the web), and saved
  appearances are styled.
- Outline (bookmarks) in the Pages sheet and `PdfStudio.readOutline`.
- Insert blank pages or another PDF, extract pages and join files: in the Pages sheet, and `insertBlankPage`,
  `insertPages`, `extractPages` and `mergePdfs`.
- Handles to adjust a text selection.
- Text in marks is saved as real text in every script, and long lines wrap in the saved file as they do on screen.
- Password-protected PDFs: open them, and save copies that keep the passwords and permissions.
- Marks and form values in a signed PDF are added after the signature, which stays valid (`PdfStudio.keepsSignatures`).
- Text recognition on scanned pages through a PDF Studio server: *Read scans…* in the search bar and
  `PdfStudioServer.recognizeText`.
- Colours and icon buttons have names for TalkBack.

### Server
- `/verify` counts added comments and drawings as an allowed change (`modification_level: ANNOTATIONS`), unless the
  document is certified against them.
- The version is 0.6.0. The endpoints are the same as in 0.5.0.
- The Docker image works with a data volume, uses a newer LibreOffice, and keeps headings when converting HTML.

## 1.0.0 (2026-11-24)

First public release.

### Web
- Web app and framework-free web SDK on PDF.js and pdf-lib: view, search, annotate, measure, fill forms,
  organise pages, and export as an editable or flattened PDF, XFDF or JSON.
- Live demo on GitHub Pages: https://nandkishormewara.github.io/pdf-studio/

### React viewer
- `@pdf-studio/react-viewer` on npm: a React component with a WebViewer-style API (`PdfWebViewer`).

### iOS
- `PDFStudioKit` Swift package (iOS 17+) on Apple PDFKit, with a SwiftUI viewer.
- Install by repository URL with Swift Package Manager.
- Annotation ids (`/NM`) are kept on iOS and macOS 26, whose PDFKit doesn't write or read them.

### Android
- `pdfstudio` library (minSdk 24) on PdfBox-Android, with a Compose viewer. The AAR is attached to the release.

### Server (optional)
- FastAPI server for Office → PDF (LibreOffice), OCR (Tesseract), true redaction and PAdES signatures.

### Compatibility
- Reads and writes XFDF the way Acrobat and Apryse WebViewer do, including `<add>/<modify>/<delete>` commands,
  so annotations saved by an existing PDFTron app keep opening.
