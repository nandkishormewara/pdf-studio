package com.pdfstudio.sdk.viewer

import android.graphics.Bitmap
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.WindowCompat
import com.pdfstudio.sdk.CompareSide
import com.pdfstudio.sdk.PageGeometry
import com.pdfstudio.sdk.PageText
import com.pdfstudio.sdk.TextChange
import com.pdfstudio.sdk.TextCompare
import com.pdfstudio.sdk.TextComparison
import com.pdfstudio.sdk.pdf.TextExtractor
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min

/** A document to compare: an unprotected working copy without marks, and its page sizes. */
internal data class CompareDoc(val file: File, val name: String, val pages: List<PageGeometry>)

private val BEFORE = Color(0xFFD6202B)
private val AFTER = Color(0xFF1455D9)

/** Draws pages of both documents, one at a time (PdfRenderer is not thread-safe). */
private class PageDrawer {
    private val thread = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    private val open = HashMap<File, Pair<ParcelFileDescriptor, PdfRenderer>>()

    suspend fun draw(file: File, page: Int, widthPx: Int): Bitmap? = withContext(thread) {
        runCatching {
            val r = open.getOrPut(file) { ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).let { it to PdfRenderer(it) } }.second
            r.openPage(page).use { p ->
                val w = widthPx.coerceIn(64, 3000)
                Bitmap.createBitmap(w, (w.toFloat() * p.height / p.width).toInt().coerceIn(1, 8192), Bitmap.Config.ARGB_8888).also {
                    it.eraseColor(android.graphics.Color.WHITE)
                    p.render(it, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                }
            }
        }.getOrNull()
    }

    fun close() {
        thread.executor.execute { open.values.forEach { (fd, r) -> runCatching { r.close() }; runCatching { fd.close() } } }
        thread.close()
    }
}

/** [a] in red and [b] in blue on white, what both have in grey, aligned at the top left: the same colours as the web app. */
internal fun overlayPages(a: Bitmap, b: Bitmap): Pair<Bitmap, Boolean> {
    val w = max(a.width, b.width)
    val h = max(a.height, b.height)
    val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
    val ra = IntArray(w)
    val rb = IntArray(w)
    var differs = false
    fun ink(c: Int) = 255 - ((c shr 16 and 255) * 30 + (c shr 8 and 255) * 59 + (c and 255) * 11) / 100
    for (y in 0 until h) {
        ra.fill(-1); rb.fill(-1)
        if (y < a.height) a.getPixels(ra, 0, w, 0, y, a.width, 1)
        if (y < b.height) b.getPixels(rb, 0, w, 0, y, b.width, 1)
        for (x in 0 until w) {
            if (ra[x] == -1 && rb[x] == -1) continue
            val ia = ink(ra[x])
            val ib = ink(rb[x])
            val both = min(ia, ib)
            val onlyA = ia - both
            val onlyB = ib - both
            if (onlyA > 64 || onlyB > 64) differs = true
            fun mix(s: Int, p: Int, q: Int) = (255 - (both * s + onlyA * p + onlyB * q) / 100).coerceIn(0, 255)
            ra[x] = (255 shl 24) or (mix(45, 16, 92) shl 16) or (mix(45, 87, 67) shl 8) or mix(45, 83, 15)
        }
        out.setPixels(ra, 0, w, 0, y, w, 1)
    }
    return out to differs
}

/** Full-screen comparison of the open document with another PDF. */
@Composable
internal fun CompareScreen(first: CompareDoc, second: CompareDoc, onClose: () -> Unit) {
    Dialog(onClose, DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        // dark status bar icons on a light screen: a dialog has its own window
        val view = LocalView.current
        val light = !isSystemInDarkTheme()
        SideEffect {
            (view.parent as? DialogWindowProvider)?.window?.let {
                WindowCompat.getInsetsController(it, view).run { isAppearanceLightStatusBars = light; isAppearanceLightNavigationBars = light }
            }
        }
        Surface(Modifier.fillMaxSize()) {
            val drawer = remember { PageDrawer() }
            DisposableEffect(Unit) { onDispose { drawer.close() } }
            var overlay by remember { mutableStateOf(false) }
            var swapped by remember { mutableStateOf(false) }
            var ignoreCase by remember { mutableStateOf(false) }
            var menu by remember { mutableStateOf(false) }
            val before = if (swapped) second else first
            val after = if (swapped) first else second

            Column(Modifier.fillMaxSize().safeDrawingPadding()) {
                Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(tr("Compare PDFs"), Modifier.weight(1f), style = MaterialTheme.typography.titleLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Box {
                        TextButton(onClick = { menu = true }) { Text(tr("Options"), maxLines = 1) }
                        DropdownMenu(menu, onDismissRequest = { menu = false }) {
                            DropdownMenuItem({ Text(tr("Swap before and after")) }, onClick = { swapped = !swapped; menu = false })
                            DropdownMenuItem({ Text(if (ignoreCase) tr("Compare capital letters") else tr("Ignore capital letters")) }, onClick = { ignoreCase = !ignoreCase; menu = false })
                        }
                    }
                    TextButton(onClick = onClose) { Text(tr("Close"), maxLines = 1) }
                }
                Row(Modifier.padding(horizontal = 16.dp)) {
                    FilterChip(!overlay, { overlay = false }, { Text(tr("Text")) }, Modifier.padding(end = 8.dp))
                    FilterChip(overlay, { overlay = true }, { Text(tr("Overlay")) })
                }
                if (overlay) OverlayMode(before, after, drawer) else TextMode(first, second, swapped, ignoreCase, drawer)
            }
        }
    }
}

@Composable
private fun Tag(isAfter: Boolean) = Text(if (isAfter) tr("After") else tr("Before"),
    Modifier.background(if (isAfter) AFTER else BEFORE, RoundedCornerShape(50)).padding(horizontal = 10.dp, vertical = 2.dp), color = Color.White, style = MaterialTheme.typography.labelMedium)

@Composable
private fun TextMode(first: CompareDoc, second: CompareDoc, swapped: Boolean, ignoreCase: Boolean, drawer: PageDrawer) {
    var failed by remember { mutableStateOf(false) }
    val texts by produceState<Pair<List<PageText>, List<PageText>>?>(null, first, second) {
        value = withContext(Dispatchers.IO) { runCatching { TextExtractor.extract(first.file) to TextExtractor.extract(second.file) }.getOrNull() }
        failed = value == null
    }
    var active by remember { mutableStateOf(0) }
    var showsAfter by remember { mutableStateOf(true) }
    val result by produceState<TextComparison?>(null, texts, swapped, ignoreCase) {
        val (a, b) = texts ?: return@produceState
        value = withContext(Dispatchers.Default) { if (swapped) TextCompare.compare(b, a, ignoreCase) else TextCompare.compare(a, b, ignoreCase) }
    }
    val changes = result?.changes.orEmpty()
    fun choose(i: Int) { active = i; changes.getOrNull(i)?.let { showsAfter = it.after.marks.isNotEmpty() } }
    LaunchedEffect(result) { choose(0) }
    val before = if (swapped) second else first
    val after = if (swapped) first else second

    if (failed) return Text(tr("The text of these PDFs could not be read. Use Overlay instead."), Modifier.padding(16.dp))
    val r = result ?: return Column(Modifier.padding(24.dp)) { Text(tr("Comparing…"), Modifier.padding(bottom = 12.dp)); LinearProgressIndicator(Modifier.fillMaxWidth()) }

    BoxWithConstraints(Modifier.fillMaxSize()) {
        if (maxWidth >= 720.dp) Row(Modifier.fillMaxSize()) {
            ChangeList(r, before, after, active, ::choose, Modifier.width(300.dp).fillMaxHeight())
            for (isAfter in listOf(false, true)) Column(Modifier.weight(1f)) {
                Row(Modifier.padding(8.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) { Tag(isAfter); DocName(if (isAfter) after else before) }
                MarkedPages(if (isAfter) after else before, isAfter, changes, active, drawer, ::choose)
            }
        } else Column(Modifier.fillMaxSize()) {
            ChangeList(r, before, after, active, ::choose, Modifier.fillMaxWidth().height(this@BoxWithConstraints.maxHeight * 0.4f))
            HorizontalDivider()
            Row(Modifier.padding(horizontal = 16.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                FilterChip(!showsAfter, { showsAfter = false }, { Text(tr("Before")) })
                FilterChip(showsAfter, { showsAfter = true }, { Text(tr("After")) })
                DocName(if (showsAfter) after else before)
            }
            androidx.compose.runtime.key(showsAfter) { MarkedPages(if (showsAfter) after else before, showsAfter, changes, active, drawer, ::choose) }
        }
    }
}

@Composable
private fun DocName(doc: CompareDoc) = Text(doc.name, style = MaterialTheme.typography.bodySmall, maxLines = 1, overflow = TextOverflow.Ellipsis)

@Composable
private fun ChangeList(r: TextComparison, before: CompareDoc, after: CompareDoc, active: Int, onPick: (Int) -> Unit, modifier: Modifier) {
    val tr = translator()
    val list = rememberLazyListState()
    val n = r.changes.size
    LaunchedEffect(active, r) { if (n > 0 && list.layoutInfo.visibleItemsInfo.none { it.index == active && it.offset >= 0 && it.offset + it.size <= list.layoutInfo.viewportEndOffset }) list.animateScrollToItem(active) }
    Column(modifier) {
        Row(Modifier.padding(start = 16.dp, end = 4.dp).heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f).semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }) {
                Text(if (n == 0) tr("No changes in the text") else if (n == 1) tr("1 change") else tr("{n} changes", "n" to n), style = MaterialTheme.typography.titleMedium)
                if (n > 0) Text(tr("{added} words added, {removed} removed", "added" to r.added, "removed" to r.removed), style = MaterialTheme.typography.bodySmall)
            }
            if (n > 1) {
                TextButton(onClick = { onPick((active + n - 1) % n) }) { Text("▲", Modifier.semantics { contentDescription = tr("Previous change") }) }
                TextButton(onClick = { onPick((active + 1) % n) }) { Text("▼", Modifier.semantics { contentDescription = tr("Next change") }) }
            }
        }
        LazyColumn(Modifier.fillMaxSize(), list) {
            itemsIndexed(r.changes) { i, c ->
                Column(Modifier.fillMaxWidth().background(if (i == active) MaterialTheme.colorScheme.secondaryContainer else Color.Transparent)
                    .clickable { onPick(i) }.semantics(mergeDescendants = true) { selected = i == active }.padding(horizontal = 16.dp, vertical = 8.dp)) {
                    Row {
                        Text(when (c.kind) { TextChange.Kind.ADDED -> tr("Added"); TextChange.Kind.REMOVED -> tr("Removed"); TextChange.Kind.CHANGED -> tr("Changed") }, Modifier.weight(1f), style = MaterialTheme.typography.labelLarge)
                        Text(tr("Page {n}", "n" to (if (c.after.marks.isEmpty()) c.before else c.after).page + 1), style = MaterialTheme.typography.labelMedium)
                    }
                    if (c.before.text.isNotEmpty()) ChangedText(c.before.text, isAfter = false)
                    if (c.after.text.isNotEmpty()) ChangedText(c.after.text, isAfter = true)
                }
                HorizontalDivider()
            }
            items(listOf(before.name to r.noTextBefore, after.name to r.noTextAfter).filter { it.second.isNotEmpty() }) { (name, pages) ->
                val shown = pages.take(8).joinToString(", ") { "${it + 1}" } + if (pages.size > 8) "…" else ""
                Text(tr("\"{name}\" has no text on page(s) {pages}, so they were not compared. Use Overlay, or recognise their text first.", "name" to name, "pages" to shown),
                    Modifier.padding(horizontal = 16.dp, vertical = 8.dp), style = MaterialTheme.typography.bodySmall)
            }
            item {
                Text(tr("Compares the text of the pages. Annotations, form entries and pictures are not compared."), Modifier.padding(16.dp),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun ChangedText(text: String, isAfter: Boolean) = Row(Modifier.padding(top = 4.dp).height(IntrinsicSize.Min)) {
    val spoken = if (isAfter) tr("After: {text}", "text" to text) else tr("Before: {text}", "text" to text)
    Box(Modifier.width(3.dp).fillMaxHeight().background(if (isAfter) AFTER else BEFORE))
    Text(text, Modifier.padding(start = 8.dp).semantics { contentDescription = spoken }, maxLines = 6, overflow = TextOverflow.Ellipsis,
        style = MaterialTheme.typography.bodyMedium, textDecoration = if (isAfter) null else TextDecoration.LineThrough)
}

/** The pages under each other with their changes marked. Pinch to zoom. */
@Composable
private fun MarkedPages(doc: CompareDoc, isAfter: Boolean, changes: List<TextChange>, active: Int, drawer: PageDrawer, onPick: (Int) -> Unit) {
    val tr = translator()
    fun side(c: TextChange): CompareSide = if (isAfter) c.after else c.before
    val marks = remember(changes, isAfter) { changes.flatMapIndexed { i, c -> side(c).marks.map { i to it } }.groupBy { it.second.page } }
    val list = rememberLazyListState()
    val across = rememberScrollState()
    val density = LocalDensity.current
    var zoom by remember { mutableStateOf(1f) }
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    val pinch = rememberTransformableState { by, pan, _ ->
        zoom = (zoom * by).coerceIn(1f, 4f)
        scope.launch { across.scrollTo((across.value - pan.x).toInt()) }
    }
    LeftToRight { BoxWithConstraints(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surfaceVariant).transformable(pinch, canPan = { false })) {
        val width = (maxWidth - 24.dp) * zoom
        val viewport = with(density) { maxHeight.toPx() }
        // the chosen change goes into the upper third
        LaunchedEffect(active, changes, doc) {
            val at = changes.getOrNull(active)?.let(::side) ?: return@LaunchedEffect
            val size = doc.pages.getOrNull(at.page) ?: return@LaunchedEffect
            val scale = with(density) { width.toPx() } / size.width.toFloat()
            list.scrollToItem(at.page, (at.y * scale - viewport / 3).toInt())
            at.marks.firstOrNull()?.let { across.scrollTo((it.box.x * scale - 24).toInt().coerceAtLeast(0)) }
        }
        LazyColumn(Modifier.fillMaxHeight().horizontalScroll(across), list, contentPadding = PaddingValues(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            items(doc.pages.size) { i ->
                val size = doc.pages[i]
                val scale = width / size.width.toFloat()
                val px = with(density) { width.roundToPx() }
                val picture by produceState<Bitmap?>(null, doc, i, px) {
                    if (value != null) kotlinx.coroutines.delay(200) // while pinching
                    drawer.draw(doc.file, i, px)?.let { value = it }
                }
                Box(Modifier.width(width).aspectRatio((size.width / size.height).toFloat()).background(Color.White)
                    .semantics { contentDescription = tr("Page {n}", "n" to i + 1) }
                    .pointerInput(marks, scale) {
                        detectTapGestures { p ->
                            val x = p.x / scale.toPx()
                            val y = p.y / scale.toPx()
                            marks[i]?.firstOrNull { (_, m) -> x in m.box.x - 4..m.box.maxX + 4 && y in m.box.y - 4..m.box.maxY + 4 }?.let { onPick(it.first) }
                        }
                    }) {
                    picture?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.FillBounds) }
                    marks[i]?.forEach { (change, m) ->
                        Box(Modifier.offset(scale * m.box.x.toFloat() - 1.dp, scale * m.box.y.toFloat() - 1.dp).size(scale * m.box.w.toFloat() + 2.dp, scale * m.box.h.toFloat() + 2.dp)
                            .background((if (isAfter) AFTER else BEFORE).copy(alpha = 0.25f))
                            .then(if (change == active) Modifier.border(1.5.dp, Color.Black) else Modifier))
                    }
                }
            }
        }
    } }
}

/** One page on top of another: what was removed in red, what was added in blue, the rest in grey. */
@Composable
private fun OverlayMode(before: CompareDoc, after: CompareDoc, drawer: PageDrawer) {
    val tr = translator()
    var pages by remember(before, after) { mutableStateOf(0 to 0) }
    val shown by produceState<Pair<Bitmap, Boolean>?>(null, before, after, pages) {
        value = null
        val a = drawer.draw(before.file, pages.first, 1600) ?: return@produceState
        val b = drawer.draw(after.file, pages.second, 1600) ?: return@produceState
        value = withContext(Dispatchers.Default) { overlayPages(a, b) }
    }
    val lastA = before.pages.size - 1
    val lastB = after.pages.size - 1
    fun step(d: Int) { pages = (pages.first + d).coerceIn(0, lastA) to (pages.second + d).coerceIn(0, lastB) }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
            TextButton(enabled = pages != 0 to 0, onClick = { step(-1) }) { Text("‹", Modifier.semantics { contentDescription = tr("Previous page") }, style = MaterialTheme.typography.titleLarge) }
            PagePicker(false, pages.first, lastA) { pages = it to pages.second }
            PagePicker(true, pages.second, lastB) { pages = pages.first to it }
            TextButton(enabled = pages != lastA to lastB, onClick = { step(1) }) { Text("›", Modifier.semantics { contentDescription = tr("Next page") }, style = MaterialTheme.typography.titleLarge) }
        }
        Text(shown?.let { if (it.second) tr("Red was removed, blue was added.") else tr("These two pages look the same.") } ?: tr("Comparing…"),
            Modifier.padding(horizontal = 16.dp, vertical = 4.dp).semantics { liveRegion = LiveRegionMode.Polite }, style = MaterialTheme.typography.bodySmall)
        var zoom by remember { mutableStateOf(1f) }
        val across = rememberScrollState()
        val down = rememberScrollState()
        val scope = androidx.compose.runtime.rememberCoroutineScope()
        val pinch = rememberTransformableState { by, pan, _ ->
            zoom = (zoom * by).coerceIn(1f, 5f)
            scope.launch { across.scrollTo((across.value - pan.x).toInt()) }
            scope.launch { down.scrollTo((down.value - pan.y).toInt()) }
        }
        LeftToRight { BoxWithConstraints(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surfaceVariant).transformable(pinch, canPan = { false })) {
            val width = maxWidth * zoom
            shown?.first?.let {
                Box(Modifier.fillMaxSize().verticalScroll(down).horizontalScroll(across)) {
                    Image(it.asImageBitmap(), tr("Both pages on top of each other"), Modifier.width(width).aspectRatio(it.width.toFloat() / it.height), contentScale = ContentScale.FillBounds)
                }
            }
        } }
    }
}

@Composable
private fun PagePicker(isAfter: Boolean, page: Int, last: Int, onPick: (Int) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Tag(isAfter)
        Box {
            TextButton(onClick = { open = true }) { Text(tr("Page {n}", "n" to page + 1), maxLines = 1) }
            // a long document's menu is built lazily
            DropdownMenu(open, onDismissRequest = { open = false }) {
                LazyColumn(Modifier.size(140.dp, min(48 * (last + 1), 320).dp), rememberLazyListState(page)) {
                    items(last + 1) { i -> DropdownMenuItem({ Text(tr("Page {n}", "n" to i + 1)) }, onClick = { open = false; onPick(i) }) }
                }
            }
        }
    }
}
