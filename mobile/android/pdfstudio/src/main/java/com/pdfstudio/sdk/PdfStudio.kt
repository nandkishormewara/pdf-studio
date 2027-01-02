package com.pdfstudio.sdk

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import com.pdfstudio.sdk.pdf.AnnotationReader
import com.pdfstudio.sdk.pdf.AnnotationWriter
import com.pdfstudio.sdk.pdf.Documents
import com.pdfstudio.sdk.pdf.Signatures
import com.pdfstudio.sdk.viewer.trKey
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.graphics.image.JPEGFactory
import java.io.File
import java.io.FileOutputStream
import kotlin.math.max
import kotlin.math.min

/**
 * Entry points that replace the PDFTron core calls used by apps:
 *
 * | PDFTron                                                            | PDF Studio                         |
 * |--------------------------------------------------------------------|------------------------------------|
 * | `PDFDoc(path).fdfMerge(FDFDoc.createFromXFDF(x)); save(out, …)`    | `PdfStudio.mergeXfdf(src, x, out)` |
 * | `PDFDoc(path).initSecurityHandler() && pageCount > 0`              | `PdfStudio.isValidPdf(file)`       |
 * | `Image.create` + `ElementBuilder.createImage` + `pageCreate(A4)`   | `PdfStudio.imagesToPdf(imgs, out)` |
 * | `DocumentActivity.openDocument(ctx, uri, ViewerConfig)`            | `PdfStudioViewer.open(ctx, uri, config)` |
 *
 * Password-protected PDFs: pass `password` (the user or the owner password). Copies keep the passwords and permissions of
 * the source. A missing or wrong password throws [PdfPasswordException]; a change the owner forbids throws
 * [PdfPermissionException].
 *
 * Signed PDFs: marks and filled-in fields are added after the signed bytes, so the signatures stay valid. Flattening,
 * page changes, and changes a certified document forbids write a new file whose signatures are no longer valid; see
 * [keepsSignatures].
 */
object PdfStudio {
    @Volatile private var initialised = false

    /** Call once (e.g. in Application.onCreate). Safe to call again. */
    fun init(context: Context) {
        if (initialised) return
        PDFBoxResourceLoader.init(context.applicationContext)
        assets = context.applicationContext.assets
        initialised = true
    }

    private var assets: android.content.res.AssetManager? = null

    /**
     * Liberation Sans (bundled with PdfBox-Android): the same letter widths as Helvetica / Arial, which Apryse
     * WebViewer, the web and iOS draw typed comments with. Android's default (Roboto) is narrower, so text would
     * end short of where teachers placed arrows and marks. Null before [init].
     */
    internal val helvetica: android.graphics.Typeface? by lazy {
        assets?.let { runCatching { android.graphics.Typeface.createFromAsset(it, "com/tom_roush/pdfbox/resources/ttf/LiberationSans-Regular.ttf") }.getOrNull() }
    }

    /** A readable, unencrypted-or-openable PDF with at least one page. */
    fun isValidPdf(file: File, password: String = ""): Boolean {
        if (!file.isFile || file.length() < 8) return false
        val header = file.inputStream().use { s -> ByteArray(1024).let { b -> val n = s.read(b); String(b, 0, max(0, n), Charsets.ISO_8859_1) } }
        if ("%PDF-" !in header) return false
        return runCatching { Documents.load(file, password).use { it.numberOfPages > 0 } }.getOrDefault(false)
    }

    /** Each page's text with a box per character, in page units (what the viewer searches and selects). */
    fun extractText(file: File, password: String = ""): List<PageText> = com.pdfstudio.sdk.pdf.TextExtractor.extract(file, password)

    /**
     * The text as plain text, with "===== Page n =====" headings (same as the web SDK and the server).
     * [readingOrder]: columns one after another (default); false keeps the order the file draws the text.
     */
    fun extractPlainText(file: File, pageMarkers: Boolean = true, readingOrder: Boolean = true): String =
        TextExport.plain(extractText(file), pageMarkers, readingOrder)

    /** The text as lines and words with boxes and fonts, in the web SDK's `pdf-studio-text` JSON. */
    fun extractTextJson(file: File, fileName: String = file.name, readingOrder: Boolean = true): String =
        TextExport.json(extractText(file), fileName, readingOrder)

    /** Case-insensitive search over the whole document; each hit carries one rect per line, in page units. */
    fun search(file: File, query: String): List<SearchHit> = TextSearch.find(extractText(file), query)

    /**
     * Merges XFDF (e.g. reviewer markup from Apryse WebViewer or the web SDK) into a copy of the PDF.
     *
     * @param flatten false (default) writes real, editable PDF annotations — like PDFTron's fdfMerge;
     *                true draws them into the page content (permanent, shows in any viewer).
     * @return the number of annotations written. On a malformed XFDF this throws; callers that
     *         previously fell back to the plain PDF on failure can keep doing so.
     */
    fun mergeXfdf(source: File, xfdf: String, output: File, flatten: Boolean = false, password: String = ""): Int {
        Documents.load(source, password).use { doc ->
            Documents.require(doc, if (flatten) PdfPermission.MODIFY else PdfPermission.ANNOTATE)
            val geometries = (0 until doc.numberOfPages).map { AnnotationWriter.geometry(doc.getPage(it)) }
            val imp = Xfdf.parse(xfdf) { geometries.getOrNull(it) }
            if (!flatten && Signatures.state(source, doc).run { signed && annotate }) {
                val inFile = AnnotationReader.extract(doc, remove = false)
                val merged = Xfdf.merge(inFile, imp)
                Signatures.append(doc, Signatures.revise(doc, inFile, merged), output)
                return merged.size
            }
            // Annotations already in the file that the XFDF modifies or deletes are replaced.
            val existing = AnnotationReader.extract(doc, remove = true)
            val merged = Xfdf.merge(existing, imp)
            AnnotationWriter.write(doc, merged, if (flatten) AnnotationWriter.Mode.FLATTEN else AnnotationWriter.Mode.EDITABLE)
            Documents.save(doc, output)
            return merged.size
        }
    }

    /** What the owner of a protected PDF allows. An unprotected file, or the owner password, allows everything. */
    fun permissions(file: File, password: String = ""): Set<PdfPermission> = Documents.load(file, password).use { Documents.permissions(it) }

    /**
     * True when [file] is signed and adding marks ([annotations]) and filling in its form ([formValues]) would leave the
     * signatures valid. False for a file without a signature.
     */
    fun keepsSignatures(file: File, annotations: Boolean = true, formValues: Boolean = false): Boolean =
        Documents.load(file).use { doc -> Signatures.state(file, doc).run { signed && (!annotations || annotate) && (!formValues || fillForms) } }

    /** Annotations in a PDF (ours and other apps'), without modifying the file. */
    fun readAnnotations(file: File, password: String = ""): List<Annotation> =
        Documents.load(file, password).use { AnnotationReader.extract(it, remove = false) }

    /** Writes a copy of `source` with `annotations` added (editable or flattened). */
    fun writeAnnotations(source: File, annotations: List<Annotation>, output: File, flatten: Boolean = false, password: String = "") {
        Documents.load(source, password).use { doc ->
            Documents.require(doc, if (flatten) PdfPermission.MODIFY else PdfPermission.ANNOTATE)
            if (!flatten && Signatures.state(source, doc).run { signed && annotate }) {
                AnnotationWriter.write(doc, annotations, AnnotationWriter.Mode.EDITABLE)
                val pages = annotations.map { it.page }.filter { it in 0 until doc.numberOfPages }.map { doc.getPage(it).cosObject }.toSet()
                Signatures.append(doc, pages, output)
                return
            }
            AnnotationWriter.write(doc, annotations, if (flatten) AnnotationWriter.Mode.FLATTEN else AnnotationWriter.Mode.EDITABLE)
            Documents.save(doc, output)
        }
    }

    /**
     * Writes a copy of `source` with its pages rotated, deleted and moved by [ops] (applied in order; see [PageOp]),
     * and returns the document's annotations as they now stand. The annotations PDF Studio can edit (its own and other
     * apps' markup) are read from the file, re-mapped to the new page order and orientation, and written back editable;
     * pass [annotations] to write those instead (for example marks kept outside the file). Links and form fields stay
     * on their pages. The model side alone is [PageEdits.apply].
     *
     * @throws IllegalArgumentException for a page number out of range, or deleting every page.
     */
    fun editPages(source: File, output: File, ops: List<PageOp>, annotations: List<Annotation>? = null, password: String = ""): List<Annotation> {
        Documents.load(source, password).use { doc ->
            Documents.require(doc, PdfPermission.ASSEMBLE)
            val geometries = (0 until doc.numberOfPages).map { AnnotationWriter.geometry(doc.getPage(it)) }
            val inFile = AnnotationReader.extract(doc, remove = true)
            val result = PageEdits.apply(geometries, annotations ?: inFile, ops)
            com.pdfstudio.sdk.pdf.PageWriter.apply(doc, result.pages)
            AnnotationWriter.write(doc, result.annotations, AnnotationWriter.Mode.EDITABLE)
            Documents.save(doc, output)
            return result.annotations
        }
    }

    /**
     * Removes the content under the redaction marks of `source` for good: sends the document, with its other annotations and its
     * form entries, to a PDF Studio [server] and writes the redacted copy to [output], protected like `source`. `source` is left
     * unchanged. The marks are those in the file; pass [annotations] to use those instead (for example marks kept outside
     * the file). See [PdfStudioServer.redact] for [sanitize] and [ocrLanguages]. Blocks: use a background thread.
     *
     * @throws IllegalArgumentException when there are no redaction marks.
     * @throws PdfStudioServerException when the server can't be reached or refuses the file.
     */
    fun applyRedactions(
        source: File, output: File, server: PdfStudioServer, sanitize: Boolean = true, ocrLanguages: List<String> = emptyList(),
        annotations: List<Annotation>? = null, password: String = "",
    ): PdfStudioServer.RedactReport {
        val folder = output.absoluteFile.parentFile!!.also { it.mkdirs() }
        val upload = File.createTempFile("redact", ".pdf", folder)
        val plain = File.createTempFile("redacted", ".pdf", folder)
        try {
            val regions = Documents.load(source, password).use { doc ->
                Documents.require(doc, PdfPermission.MODIFY)
                val inFile = AnnotationReader.extract(doc, remove = true)
                val all = annotations ?: inFile
                val geometries = (0 until doc.numberOfPages).map { AnnotationWriter.geometry(doc.getPage(it)) }
                val regions = redactionRegions(all, geometries)
                require(regions.isNotEmpty()) { trKey("There are no redaction marks to apply.") }
                AnnotationWriter.write(doc, all.filter { it.kind != AnnotationKind.REDACT }, AnnotationWriter.Mode.EDITABLE)
                Documents.saveOpen(doc, upload)
                regions
            }
            val report = server.redact(upload, plain, regions, sanitize, ocrLanguages)
            Documents.protectLike(source, password, plain, output)
            return report
        } finally { upload.delete(); plain.delete() }
    }

    /**
     * The redaction marks as the server's regions, same as the web and iOS: one entry per page (in order of first mark),
     * and a mark's text (from a search on the web) as words to remove near its rectangle.
     */
    internal fun redactionRegions(annotations: List<Annotation>, geometries: List<PageGeometry>): List<PdfStudioServer.RedactRegion> =
        annotations.filter { it.kind == AnnotationKind.REDACT && it.rect != null && it.page in geometries.indices }.groupBy { it.page }.map { (page, marks) ->
            val boxes = marks.map { m -> geometries[page].toPdf(m.rect!!).let { listOf(it.left, it.bottom, it.right, it.top) } }
            PdfStudioServer.RedactRegion(page, boxes, marks.zip(boxes).mapNotNull { (m, box) -> m.text?.takeIf { it.isNotEmpty() }?.let { PdfStudioServer.RedactText(it, box) } })
        }

    /** Writes a copy of `source` with an empty page added at [index] (0-based), the size of the page before it. */
    fun insertBlankPage(source: File, output: File, index: Int, password: String = "") = insert(source, output, index, password) { doc, _ ->
        com.pdfstudio.sdk.pdf.PageWriter.insertBlank(doc, index); emptyList<Annotation>() to 1
    }

    /**
     * Writes a copy of `source` with every page of [other] added at [index] (0-based; the page count adds them at the end),
     * with their marks, form fields and outline. Returns the number of pages added. Form fields whose name is already used
     * are renamed.
     */
    fun insertPages(source: File, other: File, output: File, index: Int, password: String = "", otherPassword: String = ""): Int =
        Documents.load(other, otherPassword).use { from ->
            insert(source, output, index, password) { doc, used ->
                val marks = AnnotationReader.extract(from, remove = true)
                PageEdits.shifted(marks, index, used) to com.pdfstudio.sdk.pdf.PageWriter.insert(doc, from, index)
            }
        }

    private fun insert(source: File, output: File, index: Int, password: String, add: (PDDocument, Set<String>) -> Pair<List<Annotation>, Int>): Int =
        Documents.load(source, password).use { doc ->
            Documents.require(doc, PdfPermission.ASSEMBLE)
            require(index in 0..doc.numberOfPages) { "No page ${index + 1}" }
            val marks = AnnotationReader.extract(doc, remove = true)
            val (added, count) = add(doc, marks.map { it.id }.toSet())
            AnnotationWriter.write(doc, marks.map { if (it.page >= index) it.copy(page = it.page + count) else it } + added, AnnotationWriter.Mode.EDITABLE)
            Documents.save(doc, output)
            count
        }

    /** Joins [files] into one PDF, in order, with their marks, form fields and outlines. */
    fun mergePdfs(files: List<File>, output: File): File {
        require(files.isNotEmpty()) { "No files" }
        val part = File(output.absoluteFile.parentFile, "${output.name}.part")
        output.absoluteFile.parentFile?.mkdirs()
        files.first().copyTo(output, overwrite = true)
        try {
            for (f in files.drop(1)) {
                insertPages(output, f, part, Documents.load(output).use { it.numberOfPages })
                part.copyTo(output, overwrite = true)
            }
        } finally { part.delete() }
        return output
    }

    /**
     * Writes a new PDF with only [pages] of `source` (0-based, in the given order) and their marks. It keeps the passwords
     * and permissions of `source`. The outline is left out.
     */
    fun extractPages(source: File, pages: List<Int>, output: File, password: String = "") {
        Documents.load(source, password).use { doc ->
            Documents.require(doc, PdfPermission.ASSEMBLE)
            val order = pages.distinct()
            require(order.isNotEmpty()) { "A document needs at least one page." }
            order.forEach { require(it in 0 until doc.numberOfPages) { "No page ${it + 1}" } }
            val marks = AnnotationReader.extract(doc, remove = true).filter { it.page in order }.map { it.copy(page = order.indexOf(it.page)) }
            com.pdfstudio.sdk.pdf.PageWriter.keep(doc, order)
            com.pdfstudio.sdk.pdf.Outlines.remove(doc)
            AnnotationWriter.write(doc, marks, AnnotationWriter.Mode.EDITABLE)
            Documents.save(doc, output)
        }
    }

    /** The document's outline (bookmarks) in order, with nesting levels. Empty when it has none. */
    fun readOutline(file: File, password: String = ""): List<OutlineEntry> = Documents.load(file, password).use { com.pdfstudio.sdk.pdf.Outlines.read(it) }

    /** The PDF's fillable form fields (text, checkbox, radio, dropdown, list) with their current values. */
    fun readFormFields(file: File, password: String = ""): List<FormField> = com.pdfstudio.sdk.pdf.FormFields.read(file, password)

    /**
     * Writes a copy of `source` with form `values` (field name → value) filled in; see [FormField] for the value of each
     * kind. Read-only and unknown fields are skipped. Calculated fields follow the entries they depend on. Returns how many
     * fields changed, with those. With `flatten`, the filled fields become page content and can no longer be edited.
     */
    fun fillForm(source: File, values: Map<String, String>, output: File, flatten: Boolean = false, password: String = ""): Int =
        com.pdfstudio.sdk.pdf.FormFields.fill(source, values, output, flatten, password)

    /**
     * What is missing or wrong in the form, in the order of its fields: required fields that are empty, and entries that
     * don't follow the [FormRules] of their field. [fillForm] writes such entries all the same.
     */
    fun checkForm(file: File, password: String = ""): List<FormProblem> = com.pdfstudio.sdk.pdf.FormFields.problems(file, password)

    /** Every box of the PDF's form fields, page by page, with its settings. The field functions below take one of these. */
    fun readFormBoxes(file: File, password: String = ""): List<FormFieldBox> = Documents.load(file, password).use { com.pdfstudio.sdk.pdf.FormEditor(it).boxes() }

    /**
     * Writes a copy of `source` with a new form field and returns its box. Any change of the form's fields makes the
     * document's signatures invalid.
     *
     * @throws FormBuilderException when the field can't be added like this, for example a dropdown without options.
     */
    fun addFormField(source: File, output: File, field: NewFormField, password: String = ""): FormFieldBox =
        editForm(source, output, password) { it.add(field) }!!

    /**
     * Writes a copy of `source` with the field of [box], one of those [readFormBoxes] found in it, changed. A name, a
     * label, options and switches belong to the whole field; the place, the border and a radio button's value to the box.
     * What is filled in stays, except for a choice that is no longer among the options.
     *
     * @throws FormBuilderException when the change isn't possible, for example because the name is taken.
     */
    fun changeFormField(source: File, output: File, box: FormFieldBox, change: FormFieldChange, password: String = ""): FormFieldBox =
        editForm(source, output, password, box, { doc, now -> // a new calculation shows its result at once
            if (change.rules?.calculation != null && change.rules != box.rules) com.pdfstudio.sdk.pdf.FormFields.calculate(doc, emptyList(), setOf(now.name))
        }) { it.change(box.id, change); box.id }!!

    /** Writes a copy of `source` with an empty copy of the field of [box] at [rect]. A radio button's copy joins its group. */
    fun copyFormField(source: File, output: File, box: FormFieldBox, rect: Box, page: Int = box.page, password: String = ""): FormFieldBox =
        editForm(source, output, password, box) { it.copy(box.id, page, rect) }!!

    /** Writes a copy of `source` without [box]. A field whose last box is removed is gone from the form. */
    fun removeFormField(source: File, output: File, box: FormFieldBox, password: String = "") {
        editForm(source, output, password, box) { it.remove(box.id); null }
    }

    private fun editForm(source: File, output: File, password: String, box: FormFieldBox? = null,
                         after: (com.tom_roush.pdfbox.pdmodel.PDDocument, FormFieldBox) -> Unit = { _, _ -> }, edit: (com.pdfstudio.sdk.pdf.FormEditor) -> String?): FormFieldBox? =
        Documents.load(source, password).use { doc ->
            Documents.require(doc, PdfPermission.MODIFY)
            val editor = com.pdfstudio.sdk.pdf.FormEditor(doc)
            if (box != null && editor.boxes().none { it.id == box.id && it.name == box.name && it.type == box.type }) throw FormBuilderException(FormBuilderException.Reason.CHANGED)
            val made = edit(editor)?.let { id -> editor.boxes().first { it.id == id } }
            made?.let { after(doc, it) }
            Documents.save(doc, output)
            made
        }

    /**
     * The lines of text on [page] (0-based) that [replaceText] can change, in the order the file draws them. Empty for a scan:
     * its text is part of the picture.
     */
    fun readTextLines(file: File, page: Int, password: String = ""): List<EditableLine> =
        Documents.load(file, password).use { doc ->
            require(page in 0 until doc.numberOfPages) { "No page ${page + 1}" }
            com.pdfstudio.sdk.pdf.text.TextEditSession(doc, null).lines(page)
        }

    /**
     * Writes a copy of `source` with [text] in place of [line], one of the lines [readTextLines] found on [page]. An empty text
     * removes the line. The old text is gone from the copy. Marks, links and form fields stay as they are; signatures are no
     * longer valid.
     *
     * @throws EditTextException when the text can't be written, for example because it is too long for the line.
     */
    fun replaceText(source: File, output: File, page: Int, line: EditableLine, text: String, password: String = ""): TextEditResult =
        Documents.load(source, password).use { doc ->
            Documents.require(doc, PdfPermission.MODIFY)
            require(page in 0 until doc.numberOfPages) { "No page ${page + 1}" }
            com.pdfstudio.sdk.pdf.text.TextEdits.replace(doc, page, line, text).also { Documents.save(doc, output) }
        }

    /** The paragraphs on [page] (0-based) that [replaceTextBlock] can change, and the lines that belong to none. Empty for a scan. */
    fun readTextBlocks(file: File, page: Int, password: String = ""): List<EditableBlock> =
        Documents.load(file, password).use { doc ->
            require(page in 0 until doc.numberOfPages) { "No page ${page + 1}" }
            com.pdfstudio.sdk.pdf.text.TextEditSession(doc, null).blocks(page)
        }

    /**
     * Writes a copy of `source` with [text] in place of [block], one of the paragraphs [readTextBlocks] found on [page], with
     * another [look], or both (pass `block.text` to change only the look). The words go into lines again from the change on; a
     * line break in [text] stays one. The paragraph may grow into free space below it. Like [replaceText] otherwise.
     *
     * @throws EditTextException when the text can't be written, for example because there is no room for it.
     */
    fun replaceTextBlock(source: File, output: File, page: Int, block: EditableBlock, text: String, look: TextLook = TextLook(), password: String = ""): TextEditResult =
        Documents.load(source, password).use { doc ->
            Documents.require(doc, PdfPermission.MODIFY)
            require(page in 0 until doc.numberOfPages) { "No page ${page + 1}" }
            com.pdfstudio.sdk.pdf.text.TextEdits.replace(doc, page, block, text, look).also { Documents.save(doc, output) }
        }

    /** Exports a PDF's annotations as XFDF. */
    fun exportXfdf(file: File, password: String = ""): String = Documents.load(file, password).use { doc ->
        val geometries = (0 until doc.numberOfPages).map { AnnotationWriter.geometry(doc.getPage(it)) }
        Xfdf.export(AnnotationReader.extract(doc, remove = false), { geometries.getOrNull(it) })
    }

    data class PageSpec(val width: Float = PDRectangle.A4.width, val height: Float = PDRectangle.A4.height, val margin: Float = 20f)

    /**
     * One page per image, image centred inside the margin keeping its aspect ratio.
     * Images are downsampled to `maxEdgePx` and stored as JPEG (`quality` 0–1) to keep uploads small.
     * Defaults match the homework upload flow (A4, 20 pt margin, 2048 px, q≈0.84).
     */
    fun imagesToPdf(images: List<File>, output: File, page: PageSpec = PageSpec(), maxEdgePx: Int = 2048, quality: Float = 0.84f): File {
        require(images.isNotEmpty()) { "No images" }
        PDDocument().use { doc ->
            for (file in images) {
                val bmp = decodeDownsampled(file, maxEdgePx) ?: error("Can't read image ${file.name}")
                val img = JPEGFactory.createFromImage(doc, bmp, quality)
                bmp.recycle()
                val p = PDPage(PDRectangle(page.width, page.height))
                doc.addPage(p)
                val boxW = page.width - 2 * page.margin; val boxH = page.height - 2 * page.margin
                val scale = min(boxW / img.width, boxH / img.height)
                val w = img.width * scale; val h = img.height * scale
                PDPageContentStream(doc, p).use { it.drawImage(img, (page.width - w) / 2, (page.height - h) / 2, w, h) }
            }
            output.parentFile?.mkdirs()
            FileOutputStream(output).use { doc.save(it) }
        }
        return output
    }

    private fun decodeDownsampled(file: File, maxEdge: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        if (bounds.outWidth <= 0) return null
        var sample = 1
        while (max(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxEdge) sample *= 2
        val bmp = BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
        val longest = max(bmp.width, bmp.height)
        if (longest <= maxEdge) return bmp
        val f = maxEdge.toFloat() / longest
        return Bitmap.createScaledBitmap(bmp, (bmp.width * f).toInt(), (bmp.height * f).toInt(), true).also { if (it !== bmp) bmp.recycle() }
    }
}
