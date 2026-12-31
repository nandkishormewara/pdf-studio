package com.pdfstudio.sdk.viewer

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.pdfstudio.sdk.sharing.ShareStatus
import com.pdfstudio.sdk.sharing.SharedPerson
import com.pdfstudio.sdk.sharing.Sharing

/** Asked before joining: the user's name when the app didn't give one, and whether an unfamiliar server is fine. */
@Composable
internal fun JoinDialog(name: String, otherServer: String?, onDismiss: () -> Unit, onJoin: (String) -> Unit) {
    var value by remember { mutableStateOf(name) }
    fun join() { if (value.isNotBlank()) onJoin(value.trim().take(60)) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(tr("Open a shared document")) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedTextField(value, { value = it }, label = { Text(tr("Your name")) }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go), keyboardActions = KeyboardActions(onGo = { join() }))
                Text(tr("Others who have this document open see your name and the page you are on."), style = MaterialTheme.typography.bodySmall)
                otherServer?.let { Text(tr("This link opens a document from {origin}.", "origin" to it)) }
            }
        },
        confirmButton = { Button(enabled = value.isNotBlank(), onClick = ::join) { Text(tr("Open")) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(tr("Cancel")) } },
    )
}

/** Who else has the shared document open, above the page. A tap shows everyone. */
@Composable
internal fun SharingBar(sharing: Sharing, onOpen: () -> Unit) {
    val tr = translator()
    val names = sharing.others.map { it.name }
    val summary = when (names.size) {
        0 -> tr("Shared, nobody else is here")
        1 -> names[0]
        2 -> tr("{name} and {other}", "name" to names[0], "other" to names[1])
        else -> tr("{name} and {n} others", "name" to names[0], "n" to names.size - 1)
    }
    val connecting = sharing.status == ShareStatus.CONNECTING
    Surface(tonalElevation = 3.dp) {
        Row(
            Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(onClick = onOpen).clearAndSetSemantics {
                contentDescription = listOfNotNull(tr("Shared document"), summary, if (connecting) tr("Connecting…") else null).joinToString(". ")
                role = Role.Button
                onClick(tr("show who has it open")) { onOpen(); true }
            }.padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (names.isNotEmpty()) Row(horizontalArrangement = Arrangement.spacedBy((-6).dp)) { sharing.others.take(5).forEach { PersonBadge(it.name) } }
            Text(summary, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (connecting) {
                CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                Text(tr("Connecting…"), style = MaterialTheme.typography.bodySmall)
            } else Text(tr("People"), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
        }
    }
}

private val PERSON_COLORS = longArrayOf(0xFF1F6FEB, 0xFFB4236A, 0xFF2F7D32, 0xFF7C3AED, 0xFFB45309, 0xFF0F766E, 0xFFC02626, 0xFF4B5563)

/** the same colour for a name as in the web app */
internal fun personColor(name: String): Color = Color(PERSON_COLORS[name.codePoints().toArray().fold(7) { h, c -> (h * 31 + c) % 9973 } % PERSON_COLORS.size])
internal fun initials(name: String) = name.split(Regex("\\s+")).filter { it.isNotEmpty() }.take(2).joinToString("") { String(Character.toChars(it.codePointAt(0))) }.uppercase()

@Composable
private fun PersonBadge(name: String) {
    Box(Modifier.size(28.dp).clip(CircleShape).background(personColor(name)).border(1.5.dp, MaterialTheme.colorScheme.surface, CircleShape), contentAlignment = Alignment.Center) {
        Text(initials(name), color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.Bold, maxLines = 1)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun PeopleSheet(sharing: Sharing, onDismiss: () -> Unit, onPage: (Int) -> Unit, onLeave: () -> Unit) {
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 24.dp)) {
            Text(tr("In this document now"), style = MaterialTheme.typography.titleLarge)
            LazyColumn(Modifier.fillMaxWidth().heightIn(max = 320.dp).padding(vertical = 8.dp)) {
                items(sharing.people.size) { i ->
                    val p: SharedPerson = sharing.people[i]
                    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(onClickLabel = tr("go to this page")) { onPage(p.page) },
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Box(Modifier.clearAndSetSemantics {}) { PersonBadge(p.name) }
                        Text(if (p.id == sharing.me) tr("{name} (you)", "name" to p.name) else p.name, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(tr("page {n}", "n" to p.page + 1) + if (p.canEdit) "" else " · " + tr("view only"), style = MaterialTheme.typography.bodySmall)
                    }
                }
            }
            Text(tr("After leaving, the document stays open here as your own copy."), style = MaterialTheme.typography.bodySmall)
            Text(tr("Changing pages, editing text, text recognition and applying redactions are off while the document is shared."), Modifier.padding(top = 8.dp), style = MaterialTheme.typography.bodySmall)
            Row(Modifier.fillMaxWidth().padding(top = 8.dp)) {
                Spacer(Modifier.weight(1f))
                TextButton(onClick = onLeave) { Text(tr("Leave"), color = MaterialTheme.colorScheme.error) }
            }
        }
    }
}
