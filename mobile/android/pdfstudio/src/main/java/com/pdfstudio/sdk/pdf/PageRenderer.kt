package com.pdfstudio.sdk.pdf

import android.graphics.pdf.PdfRenderer
import android.os.Build
import android.os.ParcelFileDescriptor
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDTerminalField
import java.io.File

/**
 * Opens a PDF to draw its pages. Before Android 15 the system leaves out form fields, so there a copy is drawn in which
 * they are part of the page: the pages show what is filled in on every version.
 */
internal object PageRenderer {
    fun open(file: File, formsAreDrawn: Boolean = Build.VERSION.SDK_INT >= 35): PdfRenderer {
        val copy = if (formsAreDrawn) null else runCatching { withFieldsAsContent(file) }.getOrNull()
        // the file can go once it is open
        return try { renderer(copy ?: file) } finally { copy?.delete() }
    }

    private fun renderer(file: File): PdfRenderer {
        val fd = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        return try { PdfRenderer(fd) } catch (e: Throwable) { runCatching { fd.close() }; throw e }
    }

    /** A copy to look at, never to save, or null when [file] has no fields to show. */
    private fun withFieldsAsContent(file: File): File? = Documents.load(file).use { doc ->
        val form = doc.documentCatalog.acroForm?.takeIf { it.fields.isNotEmpty() } ?: return null
        // a value that was filled in without a look gets one here
        val bare = form.fieldTree.filterIsInstance<PDTerminalField>().filter { f -> f.widgets.any { it.appearance == null } }
        for (f in bare) runCatching { form.refreshAppearances(listOf(f)) }
        form.needAppearances = false
        form.flatten()
        File.createTempFile("pages", ".pdf", file.absoluteFile.parentFile).also { Documents.saveOpen(doc, it) }
    }
}
