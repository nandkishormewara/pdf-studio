# Product and features

**For everyone:** product owners, developers evaluating the toolkit, contributors, testers. What PDF Studio is, what it does on each platform today, and what is not built.

Status words used in this document:

| Word | Meaning |
|---|---|
| **Built** | Works today and is covered by automated tests or a recorded manual check. |
| **Partly built** | Works, with a stated limitation. |
| **Not built** | Does not exist yet. Listed so nobody assumes it does. |

## 1. What PDF Studio is

PDF Studio is an open-source PDF toolkit for viewing, annotating, filling, organising and processing PDFs on the web, iOS and Android, with an optional processing server. It can be embedded in your own apps, and it can replace Apryse / PDFTron (WebViewer, the iOS and Android SDKs, and the server features) in apps that use them today: see [Migrating from PDFTron / Apryse](migrating-from-pdftron.md). It is built only from permissively licensed open-source parts (PDF.js, pdf-lib, Apple PDFKit, PdfBox-Android, Tesseract, LibreOffice, pyHanko and others), so there is no licence fee and no licence key.

It has five parts:

| Part | Folder | What it is |
|---|---|---|
| **Web app and web SDK** | `web/` | Runs in the browser. Viewing, search, annotation, forms, measurement, pages, saving. Files stay on the user's device. |
| **Server** (optional) | `server/` | A small Python service for what browsers can't do: Office → PDF, OCR, true redaction, digital signatures, web optimisation. |
| **iOS SDK** | `mobile/ios/PDFStudioKit` | Swift package on Apple PDFKit, with a viewer and an editor (SwiftUI). |
| **Android SDK** | `mobile/android/pdfstudio` | Kotlin library on PdfBox-Android and Android's PdfRenderer, with a viewer. |
| **React viewer component** | `packages/react-viewer` | `@pdf-studio/react-viewer`: a React viewer / annotator with a WebViewer-style API (props and handle), for apps moving off `@pdftron/webviewer`. |

All parts use the same annotation data (JSON and XFDF) and the same coordinate system. So marks made on the web open correctly on iPhone and Android, and the reverse. Shared test files in `mobile/shared/` prove this on every platform.

## 2. Who uses it

| User | Typical use |
|---|---|
| **Reviewers (e.g. teachers checking answer sheets)** | Mark up documents: tick, cross, freehand, stamps, scores in text boxes, comments. Marks can be stored as XFDF in your own backend. |
| **Readers (e.g. students)** | Read material; see a reviewer's marks on a checked copy; highlight. |
| **Office staff** | Fill and sign forms, merge and reorder pages, remove private details (redaction), make scans searchable, convert Word / Excel files. |
| **Developers** | Embed the viewer in their own apps (web, iOS, Android) through the SDKs, or replace an Apryse / PDFTron integration. |

## 3. Features by platform

✅ built · ◐ partly built · — not built

| Feature | Web | iOS | Android | Notes |
|---|---|---|---|---|
| Open PDF, password PDFs | ✅ | ✅ | ✅ | Saved copies keep the passwords and permissions |
| Images → PDF | ✅ | — | ✅ | |
| Office files → PDF | ✅ server | ◐ server | ◐ server | Mobile apps call the server's `/convert` |
| Open large files from a link, page by page | ✅ | — | — | Byte-range loading; see §5 |
| Zoom, fit width / page, thumbnails | ✅ | ✅ | ✅ | |
| Reading modes: continuous, single, two-page, cover, right-to-left order | ✅ | ◐ | — | iOS uses PDFKit's display modes |
| Screen languages: English, Arabic (RTL), Bengali, Chinese (Simplified and Traditional), French, German, Gujarati, Hindi, Indonesian, Italian, Japanese, Korean, Malay, Marathi, Portuguese (Brazil), Russian, Spanish, Tamil, Telugu, Turkish, Urdu (RTL), Vietnamese | ✅ | ✅ | ✅ | The mobile viewers follow the device or app language, or the one the host app sets |
| Layers (optional content): show / hide, headings, radio groups, remembered, saved into downloads, print matches screen | ✅ | — | — | PDFKit and Android's PdfRenderer have no layer control; mobile shows each file's default layers |
| Search (case, whole word, regex, phrases across lines) | ✅ | ✅ | ✅ | Android: case-insensitive whole-document search |
| Highlight / underline / strikeout | ✅ | ✅ | ✅ | Android: long-press-drag selection |
| Squiggly, cloud, polygon / polyline (from Apryse XFDF) | ◐ | ◐ | ◐ | Imported and shown; the React viewer package also draws them |
| Text box, sticky note, freehand, rectangle, ellipse, line, arrow | ✅ | ✅ | ✅ | Android: tap a mark to comment on it or delete it; undo covers every change |
| Rich text in text boxes (bold, italic, underline, colour) | ✅ | ◐ | ◐ | Mobile draws styled text from files and keeps it (Android also writes and reads `/RC`, as Acrobat does); the mobile Text tools type plain text |
| Stamps (incl. Hindi स्वीकृत), signature picture | ✅ | ✅ | ◐ | |
| Comments, review status, author | ✅ | ✅ | ✅ | |
| Measurement: distance, perimeter, area, scale, calibration | ✅ | ✅ | ◐ | Same JSON on every platform. Android: no calibrate-from-a-line, and the scale isn't remembered between sessions |
| Forms: fill, JSON in / out, reset, flatten | ✅ | ◐ | ◐ | iOS: PDFKit form filling. Android: fill text, checkbox, radio and choice fields (viewer Form sheet or `PdfStudio.fillForm`), flatten from the API |
| Build a form: add, move, change and remove fields | ✅ | ✅ | ✅ | Text, checkbox, radio button, dropdown and signature fields |
| Pages: rotate, delete, reorder, insert, merge, extract | ✅ | ✅ | ✅ | Undoable on every platform; marks follow and turn with their page |
| Outline (bookmarks) | ✅ | ✅ | ✅ | Shown and followed; it can't be edited |
| Save editable (Acrobat-compatible) / flattened | ✅ | ✅ | ✅ | |
| XFDF import / export (Apryse dialect incl. add / modify / delete) | ✅ | ✅ | ✅ | |
| Print | ✅ | ✅ (system) | ✅ (system) | |
| Autosave per document | ✅ | — | — | Browser storage; apps save through the host app |
| Keyboard use and screen readers | ✅ | ◐ | ◐ | Web audited with axe-core in every panel, menu and dialog, light and dark; on phones the page text, marks and messages are read by VoiceOver and TalkBack |
| OCR (160+ languages) | ✅ server | ✅ server | ✅ server | iOS: *Recognise text…* in the share menu. Android: *Read scans…* in the search bar |
| True redaction | ✅ server | ✅ server | ✅ server | iOS and Android: draw marks, then *Apply* through a configured PDF Studio server (`StudioDocument.applyRedactions`, `PdfStudio.applyRedactions`); the result opens as a new “…-redacted.pdf” |
| Digital signatures (PAdES): sign, verify, tamper detection | ✅ server | ✅ server | ✅ server | iOS and Android: `StudioDocument.sign` and `verifySignatures`, `PdfStudioServer.sign` and `verify`; the viewers offer both when a server is set |
| Changes to a signed PDF keep the signature valid | ✅ | ✅ | ✅ | Marks and form values only, where the signature allows them |
| Optimise for web (linearize, shrink images) | ✅ server | — | — | |
| Extract text: plain, lines and words with positions and fonts (JSON), word table (CSV) | ✅ (+ server) | ✅ | ✅ | Same JSON on every platform; positions in page units |
| Reading order: columns one after another, right-to-left pages, table rows as tab-separated lines | ✅ (+ server) | ✅ | ✅ | Same rules and order on every platform; mobile finds tables without ruling lines only |
| Extract tables (with or without lines, merged cells) to Excel, CSV or JSON | ✅ (+ server) | — | — | Mobile apps can call the server's `/extract` |
| Extract embedded images (PNG / JPEG, with where each is drawn) | ✅ (+ server) | — | — | Mobile apps can call the server's `/extract` |
| Edit the text already in a PDF, one line at a time | ✅ | ✅ | ✅ | See §5c |
| Edit whole paragraphs, which wrap again; change size, font and colour | ✅ | ✅ | ✅ | See §5c |
| Edit right-to-left text (Arabic, Urdu, Hebrew) | ✅ | ✅ | ✅ | See §5c |
| Live collaboration: several people marking up one document at the same time | ✅ server | ✅ join | ✅ join | Off until the server turns it on; see §5d. The mobile SDKs open sharing links; sharing starts in the web app |
| Compare two PDFs: changed text side by side, or pages laid on top of each other | ✅ | ✅ | ✅ | Same changes found on every platform; see §5b |
| List fonts (type, embedded, subset, pages) and export embedded font files | ✅ (+ server) | — | — | Font files are usually licensed (see §6) |

## 4. How the main things work, in plain words

- **Annotations are real PDF annotations.** Saved files open with their marks in Acrobat, Chrome, Edge, Firefox and macOS Preview. PDF Studio also stores its own copy inside each annotation, so reopening in PDF Studio gives back exactly what was drawn.
- **Annotations already in a file become editable** when it is opened, whether they were made in Acrobat, Chrome, Preview, Apryse or PDF Studio.
- **Every script** can be typed in marks and stays searchable in the saved file. On the web, Hindi (Devanagari), Arabic and Hebrew are written as real PDF text in embedded, trimmed Noto Sans fonts (only the glyphs used, a few KB), right-to-left where needed. Chinese, Japanese, Korean, emoji and other scripts are drawn as a sharp picture with the same text written invisibly behind it, so it can be selected, searched and copied. Only the words that need it become a picture. iOS and Android write every script as real text with the system's fonts.
- **Signed PDFs:** marks and form values are added after the signed part of the file, which is left untouched, so the signature stays valid and readers list what was added. Page changes, and changes a certified document forbids, make a new version without a valid signature. The app says so.
- **Password-protected PDFs** can be marked, filled in and saved. The copy keeps the same passwords and permissions. If the owner forbids a change, the owner password is asked for.
- **Rich text** in text boxes is saved in the same format Acrobat and Apryse use (`/RC` in the PDF, `contents-richtext` in XFDF).
- **Redaction removes content.** The letters, drawings and image pixels under a mark are taken out of the file, and the rest of the page stays text. The server then draws and reads the page again to check that nothing is left. If it isn't certain, the page is rebuilt as an image with the marked area painted out. Annotations and form fields under a mark are removed. Hidden information (title, author, metadata, scripts, attachments) can also be removed. The text of a page that became an image can be recognised again.
- **Digital signatures** are PAdES (the European / Adobe standard for PDF signatures), made with the server's certificate. Until the organisation's own certificate is installed, the server uses a *development certificate*, which other readers show as "not trusted" ([server and deployment](server-and-deployment.md#7-signing-certificates)).
- **Without the server**, everything works except Office files, OCR, applying redactions, digital signatures, *Optimise for web* and live collaboration, and files never leave the device.

## 5. Large files

- Files opened **from a link** (`?file=` in the address or *Open from link…*) are fetched in 256 KB pieces as pages are needed. The first page appears before the rest has downloaded, and a percentage shows the background download. Saving, page changes and server tools wait for the full file; drawing does not.
  *Measured:* a 287 MB, 300-page file showed page 1 about 1.4 s after navigation (local dev server, same machine). Network speed changes this. No measurement over a real network has been made yet.
- Links are allowed from the app's own website and from origins listed in `VITE_PDFSTUDIO_FILE_ORIGINS` ([server and deployment](server-and-deployment.md#2-the-web-app)). Other links are refused.
- **Local files** without editable annotations are no longer parsed twice, so large local files open faster.
- The server's **Optimise for web** writes a *linearized* copy, with the first page at the front of the file. Over slow connections, page 1 then appears sooner. On the local dev server no difference was measurable.

## 5a. Extraction

*Save ▸ Extract text, tables, images and fonts…* runs in the browser. The file doesn't leave the device.

- **Text** as plain text (with page headings), as JSON with every line and word, its box, font and size, or as a word table for Excel (CSV, UTF-8, safe against spreadsheet formulas).
- **Reading order** (on by default): text comes out the way a person reads the page, not the order the file happens
  to draw it. A title first, then each column top to bottom, then a full-width note, then the next set of columns,
  with the footer last. Right-to-left pages (Arabic, Urdu, Hebrew) start from the right-hand column. A table's rows come out
  as one line each, cells separated by tabs (paste into Excel and the columns line up). Switch it off to get the
  file's own order. The web, the server, iOS and Android use the same rules and give the same order.
- **Tables** as an Excel workbook (one sheet per table, merged cells kept), as CSV files (one per table) or as JSON
  (rows, columns, each cell's text, span and box). Tables drawn with lines are read from the lines, including merged
  cells; tables without lines are found from text that lines up in columns. Two columns of running text are not taken
  for a table.
- **Images** as they are stored in the file (full resolution), PNG or JPEG, with a JSON index saying where each is drawn. The same picture on many pages (a logo) is exported once.
- **Fonts:** a list (name, type, embedded or not, subset, pages), and optionally the embedded font programs (`.ttf`, `.otf`, `.cff`, `.pfa`).
- One text file downloads as is; anything more comes as one ZIP.
- The same is available without a browser from the server (`POST /extract`, see [API testing](api-testing.md#post-extract); tables also as `format=xlsx`) and, for text, from the iOS and Android SDKs. All of them use the same JSON and coordinates.

Reading order was checked on `mobile/shared/reading-order/columns.pdf` (a newsletter drawn footer first, two columns line by line and three columns right to left): the web, the server, iPhone (PDFKit) and Android (PdfBox, on the emulator) all give lines 01 to 16 in order (3 Nov 2026). On the 300-page file the server takes 0.25 s with reading order and 0.29 s without.

Tables were checked on the server tests' `tables.pdf` (`tables_pdf()` in `server/tests/conftest.py`) (a ruled table with merged cells, one with box borders, one without lines, and two columns of prose) and on a timetable exported by LibreOffice with merged cells: the browser and the server give the same rows, columns and merged cells (3 Nov 2026).

Measured on test files (26 Oct 2026, Mac): text from the 300-page file in 0.5 s in the browser and 0.14 s on the server; a LibreOffice report gave its 2 images (640×400, 400×240) and 6 embedded fonts, identical on both.

## 5b. Comparing two PDFs

Comparing runs on the device. Neither file is uploaded.

- **Text** lists what was changed, added and removed, with the page, and marks it in both documents: red in the first,
  blue in the second. Choosing a change shows it in both.
- The words are compared in reading order, so text that only wraps differently or moved to the next page is not a change.
  Headers, footers and page numbers that both documents repeat are left out. A header with a new date or version is shown.
- A sentence that was rewritten is one change, not one per word. Curly and straight quotes, and words divided at a line
  end, count as the same. Capital letters can be ignored. Chinese and Japanese are compared character by character.
- **Overlay** lays one page on the other: what was removed is red, what was added is blue, the rest is grey. Use it for
  drawings, plans and scans. The page of each document can be chosen separately.

The same 19 cases (`mobile/shared/compare/cases.json`) are run on the web, iOS and Android.

## 5c. Editing the text of a PDF

The web app and the iOS and Android editors can correct the text that is already in a PDF. It works on the device, without
the server.

- A paragraph is changed as a whole and its words go into lines again. It keeps its alignment, indent and line
  spacing, and can grow into free space below it. Its size, font and colour can be changed. Nothing else on the page moves.
- With *Only this line*, one line is changed at a time. What comes after the change on that line moves along; nothing else on the page moves.
- The line keeps its font, size and colour. PDFs often contain only the letters they use. If a letter is missing, the whole
  word is written in Helvetica, Times or Courier, whichever is closest, or in Noto Sans for Hindi. On iOS and
  Android, letters outside those standard fonts are written in the system's own fonts. The app says so.
- A line that gets too long is made narrower, down to 80%. Beyond that the app asks for a shorter text.
- The old text is taken out of the file. This is not redaction: earlier saved copies, comments and document properties can
  still contain it.
- Changing the text of a signed PDF makes its signature invalid. The app asks first.
- Protected PDFs whose owner forbids changes need the owner password.

## 5c.1 Building a form

The web app and the iOS and Android viewers can add form fields to any PDF, and change or remove the ones it has. It works on the device, without the server.

- Fields: text (one or several lines), checkbox, radio button, dropdown and signature. Lists that are already in a PDF can be changed, but not added.
- A new field is named after the words printed next to it, and lines up with the fields around it.
- A text field can ask for a number or a date, with a smallest and largest number, and can be worked out from other fields: sum, product, average, smallest or largest value (web app). People who fill in the form see what is missing or wrong, and the app asks before it saves an unfinished form.
- These rules are stored as the standard scripts that Acrobat writes, so other readers follow them too. PDF Studio recognises these scripts and **never runs code from a PDF**. Other scripts stay in the file without effect.
- Each change makes a new version of the file, so it can be undone together with marks and page changes.
- Fields are written the way Acrobat writes them. The same cases (`mobile/shared/form-builder.json`) are run on the web, iOS and Android, so a form begun on one can be changed on another.
- Changing the form of a signed PDF makes its signature invalid. The app asks first. A field that is already signed can't be changed.
- Protected PDFs whose owner forbids changes need the owner password.

## 5d. Live collaboration

*Share* puts the open document on the PDF Studio server and gives two links. The editing link lets people add, change and delete marks and fill in the form. The viewing link only lets them look.

- **Everyone sees changes as they are made,** including a mark being dragged, and who else has the document open and on which page.
- **Undo is personal.** It takes back your own changes. If someone changed a mark after you did, undo leaves that mark alone.
- **The last change to a mark or field wins.** Changes to different marks never get in each other's way.
- **A lost connection is repaired.** Changes made meanwhile are sent when it returns. Closing the page before that loses them, and the browser asks first.
- **The document is on the server while it is shared.** It is deleted when the person who shared it stops sharing, or after 7 days in which nobody opened it (the server's setting). Anyone who has a link can open it, so treat links like the document.
- **Phones and tablets join with the same links.** The iOS and Android viewers open a link, follow the same rules and show who else is there. Sharing is started and stopped in the web app.
- **The file itself stays as it is.** Page changes, text editing, building a form, OCR, applying redactions and digital signing are off while it is shared.

## 6. Known limitations (partly built)

| Area | Limitation | Possible fix |
|---|---|---|
| Non-Latin text in saved annotations | Web: right-to-left lines are left-aligned in their box; bidi control characters are not handled; PDF.js may not find a search that crosses from Arabic into Latin on one line, and in vowelled Arabic it can show a stray space before a final mark (PDFium and Apple PDFKit read both correctly). Scripts other than Latin, Hindi, Arabic and Hebrew are a 4x picture with invisible text. Readers built on PDFium (Chrome) lose an emoji inside an Arabic or Hebrew line when the text is copied. Emoji drawn by the mobile SDKs are correct on the page but may be missing from copied text | Fonts for more scripts |
| Non-Latin form values | Drawn with embedded fonts by the web app, so these forms can be flattened. Values filled in with the mobile SDKs are drawn by the system. Scripts other than Latin, Hindi, Arabic and Hebrew are a picture with invisible text | Fonts for more scripts |
| Rules of a form | The iOS and Android viewers don't check entries or calculate yet. If a total's source is changed there, the total stays as it was until the form is changed in the web app or another reader. Renaming or removing a field there doesn't update the calculations that use it. Calculations are limited to sum, product, average, smallest and largest value. Dates are numbers only (no month names), and currency signs and thousands separators of other forms are kept in the file but not drawn. A required signature field isn't pointed out | The same rules in the mobile SDKs |
| Building a form | No buttons, and no fields that show and hide others. A field can't be moved to another page. Tab goes through the fields in the order they were added. On iOS and Android a new field gets the usual size with a tap, but there are no arrow keys to move it by a small step | A tab order editor |
| Encrypted PDFs | Can't be signed or optimised for the web. Files where only some parts are encrypted, or that use another kind of protection than a password, can be viewed but not saved | Decrypt on the server with the owner's password |
| Editing a signed PDF | Page changes, redaction and flattening break earlier signatures (the app warns). Certified documents allow only what the certificate allows | None: a signature covers the pages as signed |
| Redacted pages | Stay text where possible. A page becomes a 200 dpi image when a curved drawing, a shading or a font that can't be measured lies under a mark. An embedded font can still contain the shapes of letters that only the removed text used | Cutting curved drawings |
| Signing certificate | Development certificate until an organisation one is configured | Install an AATL / eSign certificate ([server and deployment](server-and-deployment.md#7-signing-certificates)) |
| Long-term signature validation | PAdES B-B (B-T with a timestamp server); no embedded revocation data | PAdES B-LT / LTA |
| Page operations | Extracted pages leave out the outline; form fields with the same name in two joined files are renamed | Copy the matching outline entries |
| Autosave | Browser storage only (about 5–10 MB per site) | Storage callback for host apps |
| Layers | Layers nested in Acrobat's style (a layer followed by its sub-layers, without a heading) are listed flat; layers the file leaves out of its list are still shown; locked layers can be switched; search finds text on hidden layers | Read the layer list with pdf-lib instead of pdf.js |
| Translations | Most screens in languages other than English are first versions, not yet reviewed by native speakers | Native-speaker review (contributions welcome) |
| Extraction | Reading order is worked out from positions: columns that share a row with a heading or table below them across the whole page, columns whose section breaks line up, and layouts like sidebars can still come out in an unexpected order (switch reading order off to get the file's own order). On iPhone and Android, tables drawn with lines are read column by column unless their text also lines up (PDFKit and PdfBox give no ruling lines; the server and the web read them). Word boxes inside a run are estimates in the browser (exact on the server, iOS and Android). Hindi and other Indic text from office-made PDFs depends on the file's character map: the browser can produce broken words where the server (PDFium) reads them correctly. Scanned pages need OCR first. Server images lose transparency (soft masks); browser PNGs keep it. Extracted font files are usually licensed. Tables: borderless tables need three or more rows with two or more columns; a cell whose text wraps onto a second line without lines around it becomes its own row; tables split across pages come out as one table per page; scanned tables need OCR first | Reading-order analysis; use the server for Indic text; join tables across pages |
| Editing text | Paragraphs are recognised from positions, so some lists, addresses and table cells can be taken for one. A hyphen at the end of a line stays when the word moves into the line. What is below a paragraph doesn't move up or down. Lines whose letters the PDF doesn't name and the text of scans can't be edited. Changed Arabic words are written in Noto Sans on the web and in the device's font on iOS and Android; a short line with as many Latin as Arabic or Hebrew letters can be read in the wrong direction. New characters must be in the PDF's font, Western European, Hindi, Arabic or Hebrew; iOS and Android write every script their fonts have, but no emoji. Underlines and links are drawn separately and don't follow the text. A centred or right-aligned line keeps its start, not its centre or end | |
| Live collaboration | The mobile SDKs join a shared document but can't start sharing one. On iPhone and iPad a list that allows several choices shows only the first. No accounts: names are what people type, and anyone with the editing link can change or delete every mark. Two people changing the same thing about a mark at the same moment, such as its position or its comment: the later change stays. Password-protected PDFs can't be shared. A signed PDF is shared exactly as opened, including marks that were in the file and have since been deleted on screen | Sign-in through the host's own system |
| Comparing PDFs | Only the text of the pages is compared: not annotations, form entries, pictures or formatting (a word that only became bold is not a change). Pages without text need OCR first, or *Overlay*. Text that moved to another place is shown as removed and added. Thai, Lao and Khmer are compared in runs between spaces, not word by word. *Overlay* does not line up pages that were shifted or scanned at an angle | Compare formatting; align pages before laying them on top of each other |
| Texts in English | Error messages from the PDF Studio server, stamp texts, and the default author and signing reason stay in English in the mobile viewers | Translate the server's messages |
| Accessibility | Web: automated audit clean and keyboard tested. Android: page, marks and details tried with TalkBack in the emulator. iOS: what VoiceOver gets was read in the simulator. Nobody who uses a screen reader every day has tried it yet. Shapes, notes and stamps can't be placed with the keyboard | VoiceOver, TalkBack and NVDA sessions; placing marks with the keyboard |
| iOS and Android | No reading modes from the web's *Page layout*, no layer list, no embedded image or font export. On Android a digital signature can't show a drawn signature from the viewer, only through `PdfStudioServer.sign` | Port, or call the server |

## 7. Not built

These are **not** in PDF Studio today. They are listed in no particular order; contributions are welcome. Work that is planned is in the [issues](https://github.com/nandkishormewara/pdf-studio/issues).

| Feature | What it would be | Apryse equivalent |
|---|---|---|
| **DOCX editor** | Edit Word documents directly in the browser, without converting to PDF | DOCX editor |
| **Spreadsheet editor** | Edit Excel files in the browser | Spreadsheet editor |
| **Smart data extraction** | Recognise forms, key-value pairs and tables with machine learning | IDP / smart data extraction |
| Video / audio annotation, 3D, CAD | — | Specialist add-ons |

## 8. Glossary

| Word | Meaning |
|---|---|
| **Annotation** | Anything added on top of a page: highlight, note, drawing, stamp, text box, signature picture. |
| **Editable / flattened** | Editable: annotations stay movable in any PDF reader. Flattened: they are printed into the page. |
| **XFDF** | An XML file holding only annotations and form values. Acrobat and Apryse use it; many apps store reviewers' marks this way in their own backend. |
| **Appearance stream** | The drawing of an annotation stored in the PDF, so every reader shows it the same way. |
| **OCR** | Optical character recognition: makes a scanned page's text searchable. |
| **PAdES** | The standard for digital signatures in PDF files. |
| **Linearized** | A PDF arranged so the first page can be shown before the whole file has downloaded. |
| **RTL** | Right-to-left (Arabic, Urdu). |
| **Page units** | PDF Studio's coordinates: points, top-left origin, on the page as displayed (after rotation). |
