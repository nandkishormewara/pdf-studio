package com.pdfstudio.sdk.viewer

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import com.pdfstudio.sdk.Annotation
import com.pdfstudio.sdk.AnnotationKind
import com.pdfstudio.sdk.Measure
import com.pdfstudio.sdk.PageText

/**
 * What TalkBack reads on a page: its text, paragraph by paragraph, and its marks. The page itself is a picture.
 * Nothing is drawn here and touches go through. [px]: pixels per page unit.
 */
@Composable
internal fun SpokenPage(text: PageText?, marks: List<Annotation>, selectedId: String?, px: Double, onSelect: (String) -> Unit) {
    val blocks = remember(text) { text?.blocks().orEmpty() }
    for ((words, box) in blocks) Box(Modifier.over(box, px).semantics { contentDescription = words })
    for (mark in marks) Box(
        Modifier.over(mark.bounds, px).semantics {
            contentDescription = spoken(mark)
            role = Role.Button
            selected = mark.id == selectedId
            onClick { onSelect(mark.id); true }
        },
    )
}

/** For example "Note by Asha. Please check". */
internal fun spoken(a: Annotation): String {
    val name = when (a.kind) {
        AnnotationKind.RECT -> "Box"
        AnnotationKind.ELLIPSE -> "Oval"
        AnnotationKind.INK -> "Drawing"
        AnnotationKind.FREETEXT -> "Text"
        AnnotationKind.REDACT -> "Redaction mark"
        else -> a.kind.name.lowercase().replaceFirstChar { it.uppercase() }
    }
    val measured = if (a.kind.isMeasurement) Measure.label(a) else null
    val more = listOfNotNull(measured, a.text, a.comment).map { it.trim() }.filter { it.isNotEmpty() }
    return (listOf(if (a.author.isBlank()) name else "$name by ${a.author}") + more).joinToString(". ")
}

/** Placed over [box] of the page; thin marks get a size a finger can find. */
@Composable
private fun Modifier.over(box: com.pdfstudio.sdk.Box, px: Double): Modifier = with(LocalDensity.current) {
    val least = 16.0 * density
    val w = maxOf(box.w * px, least); val h = maxOf(box.h * px, least)
    offset { IntOffset((box.x * px - (w - box.w * px) / 2).toInt(), (box.y * px - (h - box.h * px) / 2).toInt()) }.size(w.toFloat().toDp(), h.toFloat().toDp())
}
