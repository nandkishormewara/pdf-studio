package com.pdfstudio.sdk.pdf

import com.pdfstudio.sdk.Annotation
import com.pdfstudio.sdk.viewer.trKey
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.pdmodel.PDDocument
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream

/**
 * Saving a signed PDF. A signature covers the bytes of the file as it was signed, so writing the file again breaks it.
 * Marks and form entries are appended after those bytes instead (an incremental update), which leaves it valid.
 */
internal object Signatures {
    /** Which changes leave a file's signatures valid. Certified documents can forbid marks, or any change. */
    data class State(val signed: Boolean, val annotate: Boolean, val fillForms: Boolean)

    private val UNSIGNED = State(signed = false, annotate = true, fillForms = true)
    private val BYTE_RANGE = Regex("""/ByteRange\s*\[\s*0\s+(\d+)\s+(\d+)\s+(\d+)\s*]""")

    fun state(file: File, doc: PDDocument): State {
        if (doc.isEncrypted || doc.signatureDictionaries.isEmpty() || !coversItself(file)) return UNSIGNED
        val certification = doc.documentCatalog.cosObject.getCOSDictionary(COSName.getPDFName("Perms"))?.getCOSDictionary(COSName.getPDFName("DocMDP"))
            ?: return State(signed = true, annotate = true, fillForms = true)
        val level = (certification.getDictionaryObject(COSName.getPDFName("Reference")) as? COSArray)
            ?.mapNotNull { r -> ((r as? com.tom_roush.pdfbox.cos.COSObject)?.`object` ?: r) as? COSDictionary }
            ?.firstNotNullOfOrNull { it.getCOSDictionary(COSName.getPDFName("TransformParams")) }?.getInt(COSName.P, 2) ?: 2
        return State(signed = true, annotate = level >= 3, fillForms = level >= 2)
    }

    /** A /ByteRange whose gap is exactly a signature's hex string. After a rewrite the offsets no longer fit. */
    private fun coversItself(file: File): Boolean {
        val bytes = file.readBytes()
        return BYTE_RANGE.findAll(String(bytes, Charsets.ISO_8859_1)).any { m ->
            val (gap, next, rest) = m.destructured.toList().map { it.toLongOrNull() ?: Long.MAX_VALUE / 4 }
            next + rest <= bytes.size && next > gap && bytes[gap.toInt()] == '<'.code.toByte() && bytes[next.toInt() - 1] == '>'.code.toByte()
        }
    }

    /** Writes the file [doc] was loaded from, followed by [changed] and the new objects they refer to. */
    fun append(doc: PDDocument, changed: Set<COSDictionary>, output: File) {
        output.parentFile?.mkdirs()
        val before = (doc.document.xrefTable.keys.maxOfOrNull { it.number } ?: 0L) + 1
        val bytes = ByteArrayOutputStream().also { doc.saveIncremental(it, changed) }.toByteArray()
        // PdfBox counts only the objects of this update in the trailer's /Size, and readers may ignore objects past it.
        // The trailer comes after everything the file's offsets point at, so its length may change.
        val tail = maxOf(0, bytes.size - 4096)
        val size = Regex("""/Size (\d+)""").findAll(String(bytes, tail, bytes.size - tail, Charsets.ISO_8859_1)).lastOrNull()
        FileOutputStream(output).use { out ->
            if (size == null || size.groupValues[1].toLong() >= before) return@use out.write(bytes)
            val at = tail + size.range.first
            out.write(bytes, 0, at)
            out.write("/Size $before".toByteArray())
            out.write(bytes, tail + size.range.last + 1, bytes.size - tail - size.range.last - 1)
        }
    }

    /**
     * Brings the annotations in [doc] in line with [wanted], touching only what differs from [inFile] (the document's
     * annotations as read before, in the same order). Returns what has to be written.
     */
    fun revise(doc: PDDocument, inFile: List<Annotation>, wanted: List<Annotation>): Set<COSDictionary> {
        val entries = AnnotationReader.entries(doc)
        check(entries.size == inFile.size) { trKey("The annotations of this file could not be matched.") }
        val byId = wanted.associateBy { it.id }
        val kept = mutableSetOf<String>()
        val changed = linkedSetOf<COSDictionary>()
        for ((i, entry) in entries.withIndex()) {
            val was = inFile[i]
            if (byId[was.id] == was) { kept += was.id; continue }
            entry.remove(doc)
            changed += doc.getPage(entry.annotation.page).cosObject
        }
        val fresh = wanted.filter { it.id !in kept }
        AnnotationWriter.write(doc, fresh, AnnotationWriter.Mode.EDITABLE)
        fresh.filter { it.page in 0 until doc.numberOfPages }.forEach { changed += doc.getPage(it.page).cosObject }
        return changed
    }
}
