package com.pdfstudio.sdk.pdf

import com.pdfstudio.sdk.PageEdits
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import com.tom_roush.pdfbox.multipdf.PDFMergerUtility
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDResources
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDNonTerminalField
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDTerminalField
import java.io.File
import java.io.FileOutputStream

/** Changes a document's pages (PdfBox side of page edits); annotations in the file stay on their pages. */
internal object PageWriter {
    /** Writes a copy of [source] with its pages as [pages] say. */
    fun write(source: File, output: File, pages: List<PageEdits.Page>) = edit(source, output) { apply(it, pages) }

    /** Writes a copy of the unprotected [source] changed by [change]. */
    fun edit(source: File, output: File, change: (PDDocument) -> Unit) {
        PDDocument.load(source, MemoryUsageSetting.setupTempFileOnly()).use { doc ->
            change(doc)
            output.parentFile?.mkdirs()
            FileOutputStream(output).use { doc.save(it) }
        }
    }

    fun apply(doc: PDDocument, pages: List<PageEdits.Page>) {
        val original = (0 until doc.numberOfPages).map { doc.getPage(it) }
        val unchanged = pages.size == original.size && pages.withIndex().all { (i, p) -> p.source == i && p.turns == 0 }
        if (unchanged) return
        val kept = pages.map { it.source }.toSet()
        rebuild(doc, pages.map { p -> original[p.source].also { it.rotation = ((it.rotation + 90 * p.turns) % 360 + 360) % 360 } })
        drop(doc, original.filterIndexed { i, _ -> i !in kept })
    }

    /** Keeps only the pages at [order], in that order. */
    fun keep(doc: PDDocument, order: List<Int>) {
        apply(doc, order.map { PageEdits.Page(it, 0, AnnotationWriter.geometry(doc.getPage(it))) })
    }

    /** Adds an empty page at [index], as large as the page before it looks (or the first page). */
    fun insertBlank(doc: PDDocument, index: Int) {
        val g = AnnotationWriter.geometry(doc.getPage(maxOf(0, index - 1)))
        val pages = (0 until doc.numberOfPages).map { doc.getPage(it) }.toMutableList()
        pages.add(index, PDPage(PDRectangle(g.width.toFloat(), g.height.toFloat())))
        rebuild(doc, pages)
    }

    /** Adds every page of [other] at [index], with its form fields and outline. Returns the number of pages. */
    fun insert(doc: PDDocument, other: PDDocument, index: Int): Int {
        val before = doc.numberOfPages
        val added = other.numberOfPages
        val catalog = doc.documentCatalog.cosObject
        val action = catalog.getItem(COSName.OPEN_ACTION)
        PDFMergerUtility().appendDocument(doc, other)
        // what the other file does when it is opened isn't wanted here
        if (action == null) catalog.removeItem(COSName.OPEN_ACTION) else catalog.setItem(COSName.OPEN_ACTION, action)
        val pages = (0 until before + added).map { doc.getPage(it) }
        rebuild(doc, pages.take(index) + pages.drop(before) + pages.subList(index, before))
        return added
    }

    /**
     * Puts [pages] in the document as one flat list under the root. The page objects themselves are used (not copies),
     * so form fields and links that point at them stay linked.
     */
    private fun rebuild(doc: PDDocument, pages: List<PDPage>) {
        // Values a page inherits from its parent node would be lost when it moves to the root: copy them onto the page.
        for (p in pages) {
            p.mediaBox = p.mediaBox
            p.cropBox = p.cropBox
            p.resources = p.resources ?: PDResources()
            p.rotation = p.rotation
        }
        val tree = doc.pages
        tree.cosObject.setItem(COSName.KIDS, COSArray())
        tree.cosObject.setInt(COSName.COUNT, 0)
        for (p in pages) tree.add(p)
    }

    /**
     * Empties pages that left the document. Links, the outline or the structure tree can still refer to them, which would
     * keep their content in the file. Form fields that were only on these pages go too.
     */
    private fun drop(doc: PDDocument, pages: List<PDPage>) {
        if (pages.isEmpty()) return
        val widgets = pages.flatMap { p -> (p.cosObject.getDictionaryObject(COSName.ANNOTS) as? COSArray)?.map { (it as? com.tom_roush.pdfbox.cos.COSObject)?.`object` ?: it }.orEmpty() }
        val gone = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<Any, Boolean>()).apply { addAll(widgets.filterIsInstance<COSDictionary>()) }
        doc.documentCatalog.acroForm?.let { form ->
            for (field in form.fieldTree.filterIsInstance<PDTerminalField>().toList()) {
                val left = field.widgets.filter { it.cosObject !in gone }
                if (left.size == field.widgets.size) continue
                if (left.isNotEmpty()) { field.widgets = left; continue }
                val parent: PDNonTerminalField? = field.parent
                if (parent != null) parent.children = parent.children.filter { it.cosObject !== field.cosObject }
                else form.fields = form.fields.filter { it.cosObject !== field.cosObject }
            }
        }
        for (p in pages) p.cosObject.clear()
    }
}
