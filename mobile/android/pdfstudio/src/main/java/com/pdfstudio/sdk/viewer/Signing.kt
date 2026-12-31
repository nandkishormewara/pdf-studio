package com.pdfstudio.sdk.viewer

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.pdfstudio.sdk.Annotation
import com.pdfstudio.sdk.PdfStudioServer
import com.pdfstudio.sdk.SignatureCheck
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** The words the viewer uses for digital signatures. */
internal object Signing {
    fun fileName(title: String) = (if (title.endsWith(".pdf", ignoreCase = true)) title.dropLast(4) else title) + "-signed.pdf"

    fun describe(r: PdfStudioServer.SignReport, tr: Translator) =
        if (r.development) tr("Signed by {signer} (development certificate). Tap Save to keep the signed copy.", "signer" to r.signer)
        else tr("Signed by {signer}. Tap Save to keep the signed copy.", "signer" to r.signer)

    /** The rows under a signature's headline. */
    fun details(c: SignatureCheck, tr: Translator): List<Pair<String, String>> = listOfNotNull(
        c.signer?.let { tr("Signed by") to it },
        c.signedAt?.let { s -> tr("Time") to time(s, tr).let { if (c.timestamped) tr("{time} (timestamped)", "time" to it) else it } },
        c.reason?.ifBlank { null }?.let { tr("Reason") to it },
        c.location?.ifBlank { null }?.let { tr("Location") to it },
        c.laterChanges?.let { tr("Later changes") to tr(it) },
        tr("Field") to c.field,
        c.error?.let { tr("Error") to it },
    )

    private fun time(iso: String, tr: Translator) = Annotation.parseIso(iso)?.let(tr::date) ?: iso
}

/** Asks for the details of a digital signature, and stays open while the server works; [onSign] throws what went wrong. */
@Composable
internal fun SignDialog(server: String, author: String, page: Int, fields: List<String>, breaksSignature: Boolean, box: List<Double>, onDismiss: () -> Unit, onSign: suspend (PdfStudioServer.SignOptions) -> Unit) {
    val tr = translator()
    val scope = rememberCoroutineScope()
    var job by remember { mutableStateOf<Job?>(null) }
    var ready by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    var name by remember { mutableStateOf(author) }
    var reason by remember { mutableStateOf("I approve this document") }
    var location by remember { mutableStateOf("") }
    // a field's name, VISIBLE or INVISIBLE
    var place by remember { mutableStateOf<Any>(fields.firstOrNull() ?: Place.VISIBLE) }
    var certify by remember { mutableStateOf(false) }
    LaunchedEffect(server) {
        withContext(Dispatchers.IO) { runCatching { PdfStudioServer(server).health() } }
            .onSuccess { if (it.sign) ready = true else problem = tr("This server can't sign documents.") }
            .onFailure { problem = tr.error(it) }
    }
    AlertDialog(
        // a tap beside the dialog must not stop the server's work; Cancel does
        onDismissRequest = { if (job == null) onDismiss() },
        title = { Text(tr("Sign digitally")) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text(tr("The document is sent to the PDF Studio server and signed with the server's certificate. Any later change to the file is detected. You then get a signed copy. The original file is not changed."))
                if (breaksSignature) Text(tr("This document already has a digital signature and has been changed in a way that breaks it."), Modifier.padding(top = 12.dp))
                if (ready) {
                    OutlinedTextField(name, { name = it }, Modifier.fillMaxWidth().padding(top = 12.dp), label = { Text(tr("Name")) }, singleLine = true)
                    OutlinedTextField(reason, { reason = it }, Modifier.fillMaxWidth().padding(top = 8.dp), label = { Text(tr("Reason (optional)")) }, singleLine = true)
                    OutlinedTextField(location, { location = it }, Modifier.fillMaxWidth().padding(top = 8.dp), label = { Text(tr("Location (optional)")) }, singleLine = true)
                    Text(tr("Placement"), Modifier.padding(top = 16.dp), style = MaterialTheme.typography.labelLarge)
                    (fields.map { it to tr("Field \"{name}\"", "name" to it) } + listOf(Place.VISIBLE to tr("Bottom right of page {n}", "n" to page + 1), Place.INVISIBLE to tr("Invisible"))).forEach { (value, label) ->
                        Row(Modifier.fillMaxWidth().selectable(place == value, role = Role.RadioButton) { place = value }.padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                            RadioButton(place == value, null); Text(label, Modifier.padding(start = 12.dp))
                        }
                    }
                    Row(Modifier.fillMaxWidth().toggleable(certify, role = Role.Checkbox) { certify = it }.padding(vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(certify, null); Text(tr("Lock the document: only form filling stays allowed"), Modifier.padding(start = 12.dp))
                    }
                } else if (problem == null) CircularProgressIndicator(Modifier.padding(12.dp))
                if (job != null) Row(Modifier.padding(top = 16.dp).semantics { liveRegion = LiveRegionMode.Polite }, verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(24.dp)); Text(tr("Signing…"), Modifier.padding(start = 12.dp))
                }
                problem?.let { Text(it, Modifier.padding(top = 12.dp).semantics { liveRegion = LiveRegionMode.Polite }, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = {
            if (ready) Button(enabled = job == null, onClick = {
                problem = null
                val options = PdfStudioServer.SignOptions(name, reason, location, fieldName = place as? String, page = page, box = box.takeIf { place == Place.VISIBLE }, certify = certify)
                job = scope.launch {
                    try { onSign(options) } catch (e: CancellationException) { throw e } catch (e: Exception) { problem = tr.error(e) ?: tr("The document could not be signed.") }
                    job = null
                }
            }) { Text(tr("Sign")) }
        },
        dismissButton = { TextButton(onClick = { job?.cancel(); onDismiss() }) { Text(if (ready || problem == null) tr("Cancel") else tr("Close")) } },
    )
}

private enum class Place { VISIBLE, INVISIBLE }

/** What the server found out about the document's signatures. */
@Composable
internal fun SignaturesDialog(load: suspend () -> List<SignatureCheck>, onDismiss: () -> Unit) {
    val tr = translator()
    var checks by remember { mutableStateOf<List<SignatureCheck>?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) {
        try { checks = load() } catch (e: CancellationException) { throw e } catch (e: Exception) { problem = tr.error(e) ?: tr("The signatures could not be checked.") }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(tr("Signatures")) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()).semantics { liveRegion = LiveRegionMode.Polite }) {
                val found = checks
                if (problem != null) Text(problem!!, color = MaterialTheme.colorScheme.error)
                else if (found == null) Row(verticalAlignment = Alignment.CenterVertically) { CircularProgressIndicator(Modifier.size(24.dp)); Text(tr("Checking signatures…"), Modifier.padding(start = 12.dp)) }
                else if (found.isEmpty()) Text(tr("This document has no digital signatures."))
                else found.forEachIndexed { i, c ->
                    if (i > 0) HorizontalDivider(Modifier.padding(vertical = 12.dp))
                    Text(tr(c.headline), style = MaterialTheme.typography.titleMedium,
                        color = if (c.state == SignatureCheck.State.BAD) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface)
                    Signing.details(c, tr).forEach { (k, v) -> Text("$k: $v", Modifier.padding(top = 4.dp)) }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text(tr("Close")) } },
    )
}
