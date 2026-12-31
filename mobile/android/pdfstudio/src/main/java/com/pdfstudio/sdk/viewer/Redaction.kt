package com.pdfstudio.sdk.viewer

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.pdfstudio.sdk.PdfStudioServer
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** The words the viewer uses for redaction. */
internal object Redaction {
    fun hint(shared: Boolean, tr: Translator) = tr("Drag over content to remove.") + " " +
        if (shared) tr("Marks can be applied once the document is no longer shared.") else tr("Nothing is removed until the marks are applied.")

    fun fileName(title: String) = (if (title.endsWith(".pdf", ignoreCase = true)) title.dropLast(4) else title) + "-redacted.pdf"

    /** What was done, from the server's report. */
    fun describe(r: PdfStudioServer.RedactReport, tr: Translator = ENGLISH): String = listOfNotNull(
        when {
            r.regions == 0 -> tr("The marks were applied.")
            r.regions == 1 -> tr("Redacted 1 area on 1 page.")
            r.pages.size == 1 -> tr("Redacted {n} areas on 1 page.", "n" to r.regions)
            else -> tr("Redacted {n} areas on {pages} pages.", "n" to r.regions, "pages" to r.pages.size)
        },
        when (r.annotationsRemoved) {
            0 -> null
            1 -> tr("1 overlapping mark or form field removed.")
            else -> tr("{n} overlapping marks and form fields removed.", "n" to r.annotationsRemoved)
        },
        if (r.sanitized.isNotEmpty()) tr("Hidden information cleaned: {cleaned}.", "cleaned" to r.sanitized.joinToString(", ") { tr(it) }) else null,
        tr("Tap Save to keep the redacted copy."),
    ).joinToString(" ")

    /** What the server says it cleaned (server/app/redact.py). */
    val CLEANED = listOf(trKey("document info"), trKey("XMP metadata"), trKey("open action"), trKey("document actions"), trKey("embedded files"))
}

/** Asks before the marks are applied, and stays open while the server works; [onApply] throws what went wrong. */
@Composable
internal fun RedactDialog(count: Int, signed: Boolean, onDismiss: () -> Unit, onApply: suspend () -> Unit) {
    val tr = translator()
    val scope = rememberCoroutineScope()
    var job by remember { mutableStateOf<Job?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    fun close() { job?.cancel(); onDismiss() }
    AlertDialog(
        // a tap beside the dialog must not stop the server's work; Cancel does
        onDismissRequest = { if (job == null) onDismiss() },
        title = { Text(if (count == 1) tr("Apply 1 redaction?") else tr("Apply {n} redactions?", "n" to count)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text(tr("The document is sent to the PDF Studio server, which permanently removes the text, images and drawings under the marks and cleans hidden information. The rest of a marked page stays as it is. Where that isn't possible, the page becomes a picture. You then get a redacted copy. The original file is not changed."))
                if (signed) Text(tr("This document is digitally signed. The redacted copy has no valid signature."), Modifier.padding(top = 12.dp))
                if (job != null) Row(Modifier.padding(top = 16.dp).semantics { liveRegion = LiveRegionMode.Polite }, verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(24.dp)); Text(tr("Redacting…"), Modifier.padding(start = 12.dp))
                }
                problem?.let { Text(it, Modifier.padding(top = 12.dp).semantics { liveRegion = LiveRegionMode.Polite }, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = {
            Button(enabled = job == null, onClick = {
                problem = null
                job = scope.launch {
                    try { onApply() } catch (e: CancellationException) { throw e } catch (e: Exception) {
                        problem = tr.error(e) ?: tr("The marks could not be applied.")
                    }
                    job = null
                }
            }) { Text(tr("Apply redactions")) }
        },
        dismissButton = { TextButton(onClick = { close() }) { Text(tr("Cancel")) } },
    )
}
