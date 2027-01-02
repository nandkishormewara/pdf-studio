# User guide

**For people using PDF Studio** (reviewers, office staff, readers) and anyone training them. The web app is described first; apps that embed the iPhone / iPad and Android SDKs are at the end.

## Opening documents

- Click **Open** and choose a PDF, or drag a file anywhere onto the window.
- **Word, Excel, PowerPoint, OpenDocument, RTF, HTML and text files** are converted to PDF on the
  PDF Studio server, and then opened. This needs the server; see *Tools* below.
- Choosing **one or more images** (JPG, PNG, WebP, GIF, BMP…) converts them into a new PDF, one image per page.
- Password-protected PDFs ask for the password when opened. Saved copies keep the same protection.
- **Try a sample document** opens a built-in four-page file with text, a floor-plan box, links and a form.
- **Open from link…** opens a PDF from a web address. Large files show their first pages within seconds while the rest
  downloads; *Downloading N%* appears next to the file name until it is complete. You can read and draw meanwhile.
  Saving, page changes and the Tools menu wait until the download is complete. Only links from your organisation's
  own sites are accepted.

If the PDF already contains annotations made in Acrobat, Chrome, Preview or PDF Studio, they are
imported and become editable. A message tells you how many were found.

Your work is saved automatically in the browser for each document. Reopening the same file restores
its annotations and form entries. Nothing is uploaded anywhere.

## Viewing

| Action | How |
|---|---|
| Zoom | **−** / **+**, the zoom menu, or Ctrl/⌘ + / − |
| Fit to window width / whole page | The fit-width and fit-page buttons |
| Go to a page | Type the number in the page box and press Enter, click a thumbnail, or use the ‹ › buttons |
| Next / previous page | Page Down / Page Up; in single and two-page layouts also → / ← |
| Page layout | **Page layout** menu: *Continuous scroll*, *Single page*, *Two pages side by side*; *First page alone (cover)*; *Right-to-left page order* (for Arabic and Urdu books). Remembered in this browser |
| Screen language | The language list in the top bar has 23 languages. The app starts in the browser's language when it has it. Arabic and Urdu mirror the screen; pages are never mirrored |
| Show or hide thumbnails | ☰ button at the top left |
| Light / dark theme | Sun / moon button at the top right |
| Outline (bookmarks) | When a document has an outline, a list button appears next to the comments button. Click an entry to jump to it |
| Follow a link | Click it (Select tool). Internal links jump to their page; web links open in a new tab |

## Layers

Some PDFs (drawings, maps, worksheets with an answer key) have **layers**: parts of the page that can be shown or hidden. When a
document has layers, a stack button appears next to the comments button.

- Tick or untick a layer to show or hide it on the pages and thumbnails. Headings (such as *Dimensions*) group layers.
- Layers marked *one of a group* work like radio buttons: switching one on switches the others in its group off.
- **Show all**, **Hide all**, and **Reset** (back to how the document opens).
- Your choices are remembered for that document in this browser.
- **Printing** always prints the layers you see.
- Tick **Save these choices in downloaded PDFs** to make your choice the downloaded file's default, so Acrobat and other
  readers open it the same way. Without it, downloads keep the document's own defaults.
- Search still finds words on hidden layers.

Try it: open the sample document; page 1 has a floor plan with Walls, Furniture, Electrical and Metric / Imperial
dimension layers.

## Searching

Press **Ctrl/⌘ F** or click the magnifier. Options:

- **Match case** — `PDF` won't match `pdf`.
- **Whole word** — `form` won't match `format`.
- **Regex** — regular expressions, e.g. `\d{10}` for 10-digit numbers.

Phrases are found even when they wrap onto the next line. Enter / Shift+Enter step through results;
clicking a result jumps to it.

## Annotating

Pick a tool from the second toolbar row (or press its shortcut), then work on the page.

| Tool | Key | How to use |
|---|---|---|
| Select | V | Click an annotation to select it; drag to move; drag the corner handle to resize boxes |
| Highlight / Underline / Strikeout | H / U / K | Select text on the page with the mouse |
| Text box | T | Click (or drag a box), type, click outside or **Done** to finish. Double-click later to edit |
| Sticky note | N | Click to drop a note; the comment box opens on the right |
| Freehand | P | Draw |
| Rectangle / Ellipse / Line / Arrow | R / O / L / A | Drag |
| Stamp | S | Pick a label (APPROVED, REJECTED, DRAFT, स्वीकृत…) then click or drag |
| Signature | G | First time: draw or type your signature. Then click or drag to place it |

**Styling:** choose a colour, opacity and line width before drawing, or select an existing annotation
and change them. Text boxes also have a font size; stamps can switch label.

### Bold, italic, underline and colour in a text box

While typing in a text box (or after double-clicking one), a small bar appears above it. Select some words and click
**B**, **I** or **U**, or one of the colour swatches, or press Ctrl/⌘ B, I or U. Click **Done** or press Esc to finish.
The styling is saved in the PDF in the format Acrobat and Apryse use, and in XFDF exports.

**Delete:** select and press Delete/Backspace, or use the bin button. **Undo/Redo:** Ctrl/⌘ Z and
Ctrl/⌘ Shift Z.

**Author name:** set it in the *Author* box on the right of the toolbar; it is stored with each annotation.

### Comments and review

Click the speech-bubble button to open the annotations panel. For each annotation you can:

- add or edit a comment,
- set a review status — *Accepted*, *Rejected* or *Completed* (shown as a coloured edge),
- jump to it on the page, or delete it.

## Measuring

Measurement tools sit at the right end of the tool row.

| Tool | Key | How to use |
|---|---|---|
| Distance | M | Drag from one point to another |
| Perimeter | — | Click each corner; **double-click** to finish; Esc cancels |
| Area | — | Click each corner; **double-click** to close the shape |

**Setting the scale.** When a measurement tool or measurement is selected, a scale bar appears:
`1 in = 10 ft` means one inch on paper equals ten feet in reality. Choose paper units (in, cm, mm, pt),
real units (in, ft, yd, mi, mm, cm, m, km) and decimal places. Changing the scale while a measurement
is selected updates that measurement.

**Calibrating from a drawing.** If the drawing shows a known length (e.g. a 5 m wall):

1. Measure that wall with **Distance**.
2. With it selected, click **Calibrate…** and type `5` (the real length in the current real unit).
3. The scale is set so later measurements are correct.

## Filling forms

Form fields in a PDF appear as light-blue boxes. Use the **Select** tool and simply type, tick or choose.

- Text fields (single and multi-line), checkboxes, radio buttons, dropdowns and list boxes are supported.
- Hindi and other scripts can be typed.
- Some forms ask for a number or a date, or calculate totals. Totals follow what you enter and can't be typed over. An entry that doesn't fit turns red: point at it to read why.
- Once you have begun, a line above the page says how many fields are still empty or wrong. **Show field** takes you to the first one. You can save an unfinished form; the app asks first.
- **Save ▸ Fill from JSON…** fills fields from a file such as `{"applicant.name": "Priya"}`.
- **Save ▸ Export form data (JSON)** saves all current values.
- **Save ▸ Reset edited fields** returns fields to the document's original values.
- Tick **Save ▸ Flatten form fields** before downloading if the result should no longer be editable.

## Organising pages

Hover a thumbnail to reveal its page buttons:

| Button | Action |
|---|---|
| ↺ / ↻ | Rotate the page left or right (annotations rotate with it) |
| + | Insert a blank page after this one |
| ⤓ | Download this single page as a PDF (with its annotations) |
| 🗑 | Delete the page (asks for confirmation; its annotations are deleted too) |

**Reorder** by dragging a thumbnail up or down; a blue line shows where it will land.

The **Insert** menu adds a blank page, all pages of another PDF, or images as new pages, after the
page you are currently viewing.

Page changes can be undone and redone like any other change (Ctrl/⌘ Z).

## Saving, printing and sharing

Everything is under **Save**:

| Item | Result |
|---|---|
| Download with editable annotations | A PDF whose annotations can still be edited in Acrobat, Chrome, Preview or PDF Studio |
| Download flattened | Annotations are burned into the page and can no longer be changed |
| Print | Prints the document with annotations |
| Export XFDF | Annotations (and form data) in the standard exchange format used by Acrobat, Apryse and Foxit |
| Export JSON | PDF Studio's own lossless annotation format |
| Import XFDF or JSON… | Adds annotations (and XFDF form values) from a file |

## Working on a document together

Needs a PDF Studio server with sharing turned on. The **Share** button in the top bar appears when it is.

1. Open the document and choose **Share**. Enter your name, as others should see it, and choose **Upload and share**.
   The PDF, its marks and form entries are uploaded to the server.
2. Copy a link and send it. The **editing link** lets people mark up the document and fill in the form. The **viewing
   link** only lets them look. Anyone who has a link can open the document.
3. Whoever opens the link enters a name and sees the document. Marks, comments and form entries appear for everyone as
   they are made. The coloured circles show who else is there. Click one to go to the page that person is on.

**Undo** takes back your own changes, not other people's. If two people change the same mark, both changes are kept, for example when one moves it and the other writes a comment. If they change the same thing about it, the later change stays.

If the connection drops, **Connecting…** shows next to the button. You can keep working. Your changes are sent when the
connection returns, so leave the page open until then.

To end it, choose **Shared**, then:

- **Leave** to stop taking part. The others can carry on, and you can come back with the link.
- **Stop sharing** (only for the person who shared it, in the same browser) to delete the document from the server. The links stop
  working. Everyone can still save what is on their screen.

On a phone or tablet, open the link in an app that uses PDF Studio's viewer and supports shared documents. See
[iPhone and iPad](#iphone-and-ipad-apps-using-pdfstudiokit) and [Android](#android-apps-using-the-pdfstudio-library).

Save a copy with **Save ▸ Download** when you need one: the server deletes a shared document that nobody has opened for
7 days (your server may use another time).

Changing pages, editing text, building a form, OCR, applying redactions and digital signing are off while a document is shared.

## Extracting text, tables, images and fonts

*Save ▸ Extract text, tables, images and fonts…* opens a dialog:

1. **Pages:** all, the current page, or a range such as `1-3, 7`.
2. **Text:** *Plain text (.txt)* (with or without page headings), *Text with positions and fonts (.json)* for
   developers, or *Word list for Excel (.csv)*, one row per word with its page, line and position. *Reading order*
   (ticked by default) puts the text in the order you would read it: columns one after another, and each table row
   on one line with its cells separated by tabs. Untick it to get the order the file stores the text in.
3. **Tables:** finds the tables on the chosen pages and gives them as an *Excel workbook* (one sheet per table, merged
   cells kept), as *CSV* (one file per table) or as *JSON* for developers. It works for tables with lines and for
   tables whose columns are only lined up. Check the result: a cell whose text wraps onto two lines in a table without
   lines comes out as two rows.
4. **Images:** every picture in the file at its own resolution, as PNG (exact, keeps transparency) or JPEG (smaller).
   Tiny images such as bullets are skipped (the size limit can be changed).
5. **Fonts:** a list of the fonts used and, if ticked, the embedded font files. Fonts are usually licensed: reuse them
   only as their licence allows.
6. Click **Extract**. A single text or table file downloads directly; anything else comes as one ZIP file. **Stop** cancels.

Everything happens in your browser. If a page has no text, it is probably a scan: run *Tools ▸ Recognise text (OCR)*
first, then extract again. For Hindi and other Indian scripts in PDFs made by office programs, the text can come out
with broken words. The server's extraction reads those better (ask your administrator; see [API testing](api-testing.md#post-extract)).

## Correcting the text of a PDF

1. Choose **Edit the text of the PDF** (E) in the tool bar. Every paragraph, and every line that stands alone, gets a blue outline.
2. Click one, or reach it with Tab and press Enter. Correct the text and choose **Save text** (Ctrl/⌘+Enter, for a single line also Enter). **Cancel** (Esc) leaves it as it was.
3. Set another **Size**, **Colour** or **Font**, or bold and italic, for the whole paragraph if you like.
4. Clear the text and choose **Delete paragraph** or **Delete line** to remove it.
5. **Undo** brings the earlier text back.

The words of a paragraph go into lines again from your change on. Enter starts a new line. A paragraph can grow into the free space
below it, but never over other text or drawings. When there is too little room it is made a little narrower, and beyond that you have
to shorten it. What is below the paragraph stays where it is. To change one line and leave the others alone, choose **Only this line**.

Arabic, Urdu and Hebrew text is edited the same way. It keeps its right edge, and numbers and Latin words inside it stay in their place.
Words you change are written in Noto Sans, so in Arabic they can look a little different from the words next to them.

If the PDF's font lacks a letter, that word is written in a similar standard font. Lines with a dashed outline can't be changed; point at one to see why.

A scanned page is a picture, so it has no lines to edit. To hide something for good, use redaction instead.

## Building a form

Turn any PDF into a form that people can fill in. To begin from nothing, choose **Start with a blank page** on the opening screen.

1. Choose **Build a form** (F) in the tool bar.
2. Pick a kind of field: **Text field**, **Checkbox**, **Radio button**, **Dropdown** or **Signature field**.
3. Drag on the page to draw it, or click to place one of the usual size. It is named after the words printed next to it.
4. Set the details on the right: the name, a description for screen readers, *Required*, *Read only*, the border, the options of a dropdown, the text size and so on.
5. Choose **Fill in the form** to try it, then **Save ▸ Download with editable annotations**.

- **Move** a field by dragging it, or with the arrow keys (Shift: 10 times as far). **Resize** it with the handle at its corner, or with Alt and the arrow keys. Edges snap to those of other fields. Hold Alt while dragging to turn that off.
- **Radio buttons** drawn one after the other form a group, in which only one can be chosen. **Start a new group** begins the next question.
- **Duplicate** makes a copy just below. **Delete field** or the Delete key removes a field. **Undo** covers all of it.
- **Numbers and dates:** under *What can be entered*, choose **Number** or **Date**. A number can have a smallest and a largest value. A date is rewritten in the form's own format, so 2/1/27 becomes 02/01/2027.
- **Totals:** under *Calculation*, choose **Sum**, **Product**, **Average**, **Smallest value** or **Largest value**, then tick the fields to use. For an order form, make each amount the product of quantity and price, and the total the sum of the amounts. A product stays empty until all its fields are filled in; the others leave empty fields out.
- A dot in a name makes a group: `address.city` and `address.country` belong together in exported form data.
- Fields that were already in the PDF can be changed in the same way.

## Comparing two PDFs

1. Open the first (older) PDF, then choose *Tools ▸ Compare with another PDF…* and pick the second one. Both stay on your device.
2. **Text** lists the changes. Choose one, or use **Previous** and **Next**, to see it in both documents. Red was removed, blue was added.
   You can also click a mark on the page.
3. **Overlay** lays the two pages on top of each other. Use it for drawings and scans. Choose the page of each document at the top.
4. **Swap before and after** if you opened them the wrong way round. **Ignore capital letters** leaves out changes from "Fee" to "fee".

Annotations, form entries and pictures are not compared. If a page is a scan, the list says so: use **Overlay**, or make the text
readable first with *Tools ▸ Recognise text (OCR)*.

## Tools (needs the PDF Studio server)

The **Tools** menu shows a green dot when the server is connected. If it says *not reachable*,
start the server (see [Server and deployment](server-and-deployment.md)) or enter its address under *Tools ▸ Server address*.

### Optimise for the web

*Tools ▸ Optimise for web (fast first page)* downloads a copy arranged so its first page shows sooner when opened
from a link (a *linearized* PDF). *Optimise and shrink images (150 dpi)* also makes large scans much smaller.
Digitally signed documents are refused, because rewriting them would break the signature.

### Make scanned documents searchable (OCR)

*Tools ▸ Recognise text (OCR)…* adds an invisible text layer to scanned pages, so search, text
selection, highlighting and copying work there. Pick the languages used in the document. English
and Hindi are pre-selected; *Show all languages* lists 160+. Pages that already contain text are
skipped unless you tick *Also process pages that already contain text*. The page images are not
changed.

### Redaction (permanently removing content)

1. Choose the **Redact** tool (X), or *Tools ▸ Mark areas for redaction*, and
   drag over what must be removed. Marks appear as red hatched boxes, and you can still move,
   resize or delete them.
2. To remove every occurrence of a word or number, search for it and click **Mark all N for redaction**
   in the search panel. These marks are matched to the exact letters, so the whole word is always
   covered.
3. Choose *Tools ▸ Apply redactions…*, review the options and click **Permanently redact**.

What happens:

- The content under each mark is **deleted from the file**. It is not just covered with a box, so it
  can't be copied, searched or recovered.
- The rest of the page stays as it is: text, links and pictures. Lines and boxes are cut at the mark, and in a
  picture the marked part is painted over.
- Where that can't be done with certainty, the page becomes an image. This happens for example when a curved drawing or
  an unusual font lies under a mark. With *Make pages that become an image searchable* on, their remaining text is
  recognised again.
- A mark shows how much space the removed text took. Make the mark longer if the length alone could give it away.
- Annotations and form fields touching a mark are removed.
- *Also remove hidden information* clears the title, author and other properties, metadata,
  scripts and attachments.

The redacted document opens in place as *name-redacted.pdf*. Use **Save** to download it. Keep the
original if you may need it, because redaction can't be undone.

### Digital signatures

*Tools ▸ Sign digitally…* creates a tamper-evident signature using the server's certificate:

- **Name, reason, location** are recorded in the signature.
- **Placement:** in an empty signature field of the form, as a visible box at the bottom-right of the
  current page, or invisible (listed only in the reader's signature panel).
- **Show my handwritten signature:** puts the signature you drew with the Signature tool into the box.
- **Certify:** locks the document; only form filling stays allowed.

The signed file is downloaded as *name-signed.pdf* and opened. A green banner shows that the document
is signed.

*Tools ▸ Verify signatures* (or the banner's button) checks every signature:

| Result | Meaning |
|---|---|
| Valid and trusted | Unchanged since signing, by a certificate the server trusts |
| Valid, but not trusted | Unchanged, but the certificate isn't from a trusted authority (e.g. the development certificate) |
| Valid; changed after this signature | Something was added later, e.g. another signature or form filling. The details say what kind |
| Altered after signing | **The signed content was modified.** Don't rely on this document |

> **Editing a signed document:** comments, drawings and form entries are added after the signature, which stays valid.
> *Verify signatures* then shows "changed after this signature" and says what was added. Page changes, redaction and a
> flattened copy can't keep the signature; the app tells you when a saved copy no longer has a valid one. A certified
> document allows only what its certificate allows, usually filling in the form.

> While the server uses its **development certificate**, Acrobat and other readers will show
> signatures as "not trusted". See [Server and deployment](server-and-deployment.md#7-signing-certificates).

## Keyboard shortcuts

Reading, searching, filling in forms, marking text, comments, pages and saving work without a mouse. Drawing a shape and
placing a stamp, note or measurement need a mouse, pen or finger. Press **Tab** once on a new page to see *Skip to document*.

To highlight, underline or strike out text with the keyboard, select it first (most browsers: F7 turns on the text cursor,
then Shift with the arrow keys), then press H, U or K. Screen readers announce the page you are on, the number of search
results, and when a long task starts or ends.

| Keys | Action |
|---|---|
| Tab / Shift Tab | Move between controls and, with the Select tool, between annotations on the page |
| ← → ↑ ↓ (annotation focused) | Move it by one step; with Shift by ten |
| Enter (annotation focused) | Edit a text box, or open its comment |
| Enter / ↓ on a menu button, then ↑ ↓ Home End | Open a menu and move through it; Esc closes it |
| V H U K T N P R O L A S G M X E F | Select tools (see tables above; X = redact, E = edit the text of the PDF, F = build a form) |
| Esc | Back to Select / cancel a shape in progress |
| Delete, Backspace | Delete selected annotation |
| Ctrl/⌘ Z, Ctrl/⌘ Shift Z (or Ctrl Y) | Undo, redo |
| Ctrl/⌘ F | Search |
| Ctrl/⌘ +, Ctrl/⌘ − | Zoom |
| Page Down, Page Up | Next / previous page |
| Ctrl/⌘ B, I, U (editing a text box) | Bold, italic, underline |

## Troubleshooting

| Problem | What to do |
|---|---|
| The whole screen is mirrored or in another language | Choose the language in the top bar's language list |
| Only one page shows at a time | *Page layout ▸ Continuous scroll* |
| You are asked for the owner password | The PDF's owner doesn't allow this change. Enter the owner password, or ask the owner for a copy that allows it |
| "Password-protected PDFs can't be signed yet." | Remove the password first, with the owner's permission |
| A warning says that form fields contain characters that couldn't be drawn | The value is saved; PDF viewers draw it themselves. Flattening is skipped for that document |
| Annotations disappeared after clearing browser data | Autosave lives in the browser. Export JSON/XFDF or download the PDF to keep a copy |
| There is no Share button | The server isn't reachable, or sharing isn't turned on there (`PDFSTUDIO_SHARING`) |
| A shared document stays on "Connecting…" | Check the network. If it never connects, the server's proxy may not pass on WebSockets: see [Server and deployment](server-and-deployment.md#8a-shared-documents) |
| "This shared document doesn't exist any more, or the link is incomplete." | Sharing was stopped or the time ran out, or part of the link was cut off. Ask for the link again |
| Text can't be highlighted | The page is a scanned image without a text layer. Run *Tools ▸ Recognise text (OCR)* first |
| Tools menu items are greyed out | The server isn't running or reachable. Check *Tools ▸ Server address* |
| "Couldn't convert" when opening a Word file | The file may be password-protected or damaged. Try opening and re-saving it in Word or LibreOffice |

## iPhone and iPad (apps using PDFStudioKit)

Apps that embed PDF Studio's iOS SDK use its viewer. It looks like the system's PDF viewer: scroll, pinch to zoom, rotate the device.
It has the same 23 languages as the web app and uses the app's language, as far as the app offers it.

- **Read-only copies** show saved marks (for example a reviewer's marks on an answer sheet) on top of the document.
- In apps that allow editing, the tool bar offers highlight, underline, strikeout (select text first), text, note, pen,
  rectangle, ellipse, line, arrow, stamp, signature and redaction marks, with colour, undo and redo. Tap an annotation
  with *Select* to move it, comment on it, set its review status or delete it.
- **Edit text**: every paragraph, and every line that stands alone, gets a blue outline. Tap one, correct it and tap
  **Save text**. You can also set its size, colour and font, delete it, or change **Only this line**. The words wrap as in
  [the web app](#correcting-the-text-of-a-pdf). Arabic, Urdu and Hebrew text
  is edited the same way.
- **Build a form** (after *Edit text*): pick a kind of field, then drag on the page to draw it, or tap for the usual size. Tap a field to select
  it. Drag it to move it, or drag the dot at its corner to change its size. The bar above the tools has **Field settings**,
  **Duplicate** and **Delete field**, and for radio buttons **Start a new group**. Tap the chosen kind again to scroll the
  page and select fields without drawing. The rest works as in [the web app](#building-a-form).
- **Forms**: tap a field and type. Totals follow what you enter. Once you have begun, a line says how many fields are still empty
  or wrong: **Show field** goes to the first, **Next field** to the one after. You can share an unfinished form; the app asks first.
- Distance, perimeter and area can be measured, with a scale setting and calibration.
- **Outline…** (share menu, when the document has one): tap an entry to jump to it.
- **Compare with another PDF…** (share menu): lists the changed text and marks it in both, or lays the pages on top of each other.
- **Edit pages…** (share menu): rotate, move, delete, extract and insert pages. Every step can be undone.
- **Recognise text…** (share menu, when the app uses a PDF Studio server): makes scanned pages searchable.
- **Sign digitally…** and **Check signatures…** (share menu, when the app uses a PDF Studio server): the same as
  [on the web](#digital-signatures). After signing you work on the signed copy: share it to keep it.
- **Shared documents** (when the app opens sharing links): a bar above the page shows who else is there. Tap it to see
  everyone, go to the page someone is on, or **Leave**. Your marks and form entries appear for the others as you make
  them, and undo takes back only your own. **Connecting…** means the connection is down: keep working and leave the
  document open, your changes are sent when it returns. With a viewing link you can only look.
- **Share** gives an editable or flattened PDF, XFDF or JSON. The menu says whether a signed document stays valid.

## Android (apps using the pdfstudio library)

Apps that embed PDF Studio's Android SDK use its viewer. It has the same 23 languages as the web app and uses the device's
language, unless the app sets another.

- **Search** in the top bar: type, then ‹ › to step through results; the count shows how many.
- **Pages** opens thumbnails and, when the file has one, its **Outline**; tap to jump. Where editing is allowed, pages
  can be rotated, moved, deleted, inserted and extracted there. **Compare with another PDF…** at the top of the sheet
  lists the changed text and marks it in both, or lays the pages on top of each other.
- Where editing is allowed: long-press and drag over text, adjust the selection with its two handles, then highlight,
  underline or strike it out. The toolbar has
  pen, highlighter, box, oval, line and arrow (drag on the page), text and note (tap where it goes, then type), and a
  colour row. **Undo** steps back over any change; **Save** keeps a copy.
- **Select**, then tap a mark to see who made it and when, add a comment, set its status (accepted, rejected,
  completed) or delete it.
- **Edit text**: every paragraph, and every line that stands alone, gets a blue outline. Tap one, correct it and tap
  **Save text**. You can also set its size, colour and font, delete it, or change **Only this line**. The words wrap as in
  [the web app](#correcting-the-text-of-a-pdf). Arabic, Urdu and Hebrew text
  is edited the same way.
- **Build a form**: pick a kind of field, then drag on the page to draw it, or tap for the usual size. Tap a field to select
  it. Drag it to move it, or drag the dot at its corner to change its size. The bar above the tools has **Field settings**,
  **Duplicate** and **Delete field**, and for radio buttons **Start a new group**. Tap the chosen kind again to scroll the
  page and select fields without drawing. The rest works as in [the web app](#building-a-form).
- **Redact**: drag over what has to go. Nothing is removed yet, and **Undo** takes a mark back. When the app uses a PDF Studio
  server, tap **Apply … redactions**, read the summary and confirm. The document is sent to the server and comes back
  without the marked content, as [described for the web](#redaction-permanently-removing-content). You then work on the
  redacted copy: tap **Save** to keep it. The original file stays as it was.
- **Sign digitally…** and **Check signatures…** (in **Pages**, when the app uses a PDF Studio server): the same as
  [on the web](#digital-signatures). After signing you work on the signed copy: tap **Save** to keep it.
- **Form** (shown when the file has form fields): fill text boxes, tick boxes and pick options, then **Apply**; the
  values appear on the page and are saved with the copy. Totals follow while you type, and the reason is shown under an entry that
  doesn't fit. After that, a line above the tools says how many fields are still empty or wrong, and **Show field** opens the form
  at the first one. You can save an unfinished form; the app asks first.
- **Shared documents** (when the app opens sharing links): a bar above the page shows who else is there. Tap it to see
  everyone, go to the page someone is on, or **Leave**. Your marks appear for the others as you make them, form entries
  when you tap **Apply**, and **Undo** takes back only your own marks. **Connecting…** means the connection is down: keep
  working and leave the document open, your changes are sent when it returns. With a viewing link you can only look.
- Scanned pages: when the app uses a PDF Studio server, **Read scans…** in the search bar makes them searchable.
  Otherwise do it on the web (*Tools ▸ Recognise text (OCR)*).
