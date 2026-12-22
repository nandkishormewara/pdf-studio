package com.pdfstudio.sdk.pdf

import com.pdfstudio.sdk.OutlineEntry
import com.pdfstudio.sdk.PdfPoint
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.interactive.action.PDActionGoTo
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDNamedDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageXYZDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineItem

/** Reads a document's outline (bookmarks). */
internal object Outlines {
    private const val LIMIT = 5000

    fun read(doc: PDDocument): List<OutlineEntry> {
        val out = ArrayList<OutlineEntry>()
        // damaged files can link items in a circle
        val seen = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<Any, Boolean>())
        val pages = (0 until doc.numberOfPages).associateBy { doc.getPage(it).cosObject }
        fun walk(first: PDOutlineItem?, level: Int) {
            var item = first
            while (item != null && out.size < LIMIT && level < 32 && seen.add(item.cosObject)) {
                val target = runCatching { destination(doc, item!!) }.getOrNull()
                val page = target?.page?.cosObject?.let { pages[it] } ?: target?.pageNumber?.takeIf { it in 0 until doc.numberOfPages }
                val top = (target as? PDPageXYZDestination)?.takeIf { page != null && it.top >= 0 && it.cosObject.size() > 3 }
                    ?.let { AnnotationWriter.geometry(doc.getPage(page!!)).toPage(PdfPoint(maxOf(0, it.left).toDouble(), it.top.toDouble())).y }
                val title = item.title?.trim().orEmpty()
                if (title.isNotEmpty()) out += OutlineEntry(title, level, page, top?.coerceAtLeast(0.0))
                walk(item.firstChild, level + 1)
                item = item.nextSibling
            }
        }
        walk(doc.documentCatalog.documentOutline?.firstChild, 0)
        return out
    }

    private fun destination(doc: PDDocument, item: PDOutlineItem): PDPageDestination? =
        when (val d = item.destination ?: (item.action as? PDActionGoTo)?.destination) {
            is PDNamedDestination -> doc.documentCatalog.findNamedDestinationPage(d)
            is PDPageDestination -> d
            else -> null
        }

    /** Takes the outline out, for a file with only some of the pages. */
    fun remove(doc: PDDocument) = doc.documentCatalog.cosObject.removeItem(COSName.OUTLINES)
}
