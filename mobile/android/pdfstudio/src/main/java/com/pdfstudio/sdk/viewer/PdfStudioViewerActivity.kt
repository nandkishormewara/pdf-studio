package com.pdfstudio.sdk.viewer

import android.app.Activity
import android.content.Intent
import android.content.res.Resources
import android.graphics.Bitmap
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.view.View
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import com.pdfstudio.sdk.Annotation
import com.pdfstudio.sdk.AnnotationKind
import com.pdfstudio.sdk.Box
import com.pdfstudio.sdk.PdfStudio
import com.pdfstudio.sdk.Pt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import android.util.LruCache
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.input.ImeAction
import com.pdfstudio.sdk.PageText
import com.pdfstudio.sdk.SearchHit
import com.pdfstudio.sdk.TextSearch
import com.pdfstudio.sdk.pdf.TextExtractor
import kotlinx.coroutines.delay
import java.io.File
import java.util.concurrent.Executors
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.OutlinedTextField
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.ui.graphics.PathEffect
import com.pdfstudio.sdk.FormField
import com.pdfstudio.sdk.pdf.FormFields
import com.pdfstudio.sdk.sharing.FormValue
import com.pdfstudio.sdk.sharing.MainClock
import com.pdfstudio.sdk.sharing.ShareRole
import com.pdfstudio.sdk.sharing.ShareStatus
import com.pdfstudio.sdk.sharing.SharedDocumentLink
import com.pdfstudio.sdk.sharing.SharedEditor
import com.pdfstudio.sdk.sharing.SharedSession
import com.pdfstudio.sdk.sharing.Sharing
import com.pdfstudio.sdk.sharing.WebSocketConnection
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import com.pdfstudio.sdk.FormDrawing
import com.pdfstudio.sdk.FormFieldBox
import com.pdfstudio.sdk.FormFieldChange
import com.pdfstudio.sdk.FormFieldKind
import com.pdfstudio.sdk.lines
import androidx.compose.runtime.snapshotFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import com.pdfstudio.sdk.ReviewStatus
import com.pdfstudio.sdk.Measure
import com.pdfstudio.sdk.PageEdits
import com.pdfstudio.sdk.PageGeometry
import com.pdfstudio.sdk.PageOp
import com.pdfstudio.sdk.OutlineEntry
import com.pdfstudio.sdk.pdf.AnnotationReader
import com.pdfstudio.sdk.pdf.AnnotationWriter
import com.pdfstudio.sdk.pdf.Documents
import com.pdfstudio.sdk.pdf.Outlines
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.isTraversalGroup
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.platform.LocalViewConfiguration
import androidx.compose.ui.platform.ViewConfiguration
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import com.pdfstudio.sdk.ScaleSetting
import com.pdfstudio.sdk.pdf.PageWriter
import com.pdfstudio.sdk.EditTextException
import com.pdfstudio.sdk.EditableBlock
import com.pdfstudio.sdk.EditableLine
import com.pdfstudio.sdk.FontFamilyKind
import com.pdfstudio.sdk.TextLook
import com.pdfstudio.sdk.pdf.text.TextOfPage
import com.pdfstudio.sdk.pdf.text.TextReader
import com.pdfstudio.sdk.pdf.text.TextEdits
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.saveable.rememberSaveable
import com.pdfstudio.sdk.PdfPasswordException
import com.pdfstudio.sdk.PdfPermission
import com.pdfstudio.sdk.PdfStudioServer
import com.pdfstudio.sdk.PdfStudioServerException
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.text.input.KeyboardType
import androidx.core.view.WindowCompat

/** Full-screen document viewer — the PDF Studio counterpart of PDFTron's `DocumentActivity`. */
class PdfStudioViewerActivity : ComponentActivity() {
    private var renderer: PdfRenderer? = null
    private var descriptor: ParcelFileDescriptor? = null
    /** PdfRenderer is not thread-safe: all rendering goes through one thread. */
    private val renderThread = Executors.newSingleThreadExecutor().asCoroutineDispatcher()

    /** Working copies, deleted when the viewer closes (for a protected PDF they are not encrypted). */
    private val workDir by lazy { File(cacheDir, "pdfstudio/open-${java.util.UUID.randomUUID()}") }
    private var fetched: File? = null

    /** The app's resources in [ViewerConfig.language]. Dialogs and sheets get theirs from here too. */
    private var translated: Resources? = null
    override fun getResources(): Resources = translated ?: super.getResources()

    override fun onCreate(savedInstanceState: Bundle?) {
        translated = resourcesIn(baseContext, intentConfig().language)
        super.onCreate(savedInstanceState)
        val link = intentLink()
        val appServer = intent.getStringExtra(PdfStudioViewer.EXTRA_SERVER)
        val server = link?.let { it.server ?: appServer }
        // the file of a shared document is fetched with its key, so this address is only for telling documents apart
        val uri = if (link != null) Uri.parse("$server/shared/${link.room}/file") else intentUri() ?: return finish()
        val given = intentConfig().let { if (it.title.isNullOrBlank() && link == null) it.copy(title = DocumentTitle.of(this, uri)) else it }
        if (given.secure) window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)

        setContent {
            val dark = isSystemInDarkTheme()
            // dark status bar icons on a light screen
            SideEffect {
                WindowCompat.getInsetsController(window, window.decorView).run { isAppearanceLightStatusBars = !dark; isAppearanceLightNavigationBars = !dark }
            }
            val direction = if (translated == null) LocalLayoutDirection.current
                else if (resources.configuration.layoutDirection == View.LAYOUT_DIRECTION_RTL) LayoutDirection.Rtl else LayoutDirection.Ltr
            CompositionLocalProvider(LocalLayoutDirection provides direction) { MaterialTheme(colorScheme = if (dark) darkColorScheme() else lightColorScheme()) {
                val names = remember { getSharedPreferences("pdfstudio", MODE_PRIVATE) }
                val otherServer = link?.server?.takeIf { !SharedDocumentLink.sameServer(it, appServer) }?.let { SharedDocumentLink.host(it) }
                var name by rememberSaveable { mutableStateOf(intent.getStringExtra(PdfStudioViewer.EXTRA_NAME)?.trim()?.ifEmpty { null }) }
                var joined by rememberSaveable { mutableStateOf(link == null || (name != null && otherServer == null)) }
                if (!joined) {
                    JoinDialog(name ?: names.getString("shareName", "").orEmpty(), otherServer, onDismiss = { finish() }) {
                        if (it != name) names.edit().putString("shareName", it).apply()
                        name = it; joined = true
                    }
                    return@MaterialTheme
                }
                var title by remember { mutableStateOf(given.title) }
                val config = given.copy(title = title, author = if (link != null) name ?: given.author else given.author)
                var password by remember { mutableStateOf(config.password.orEmpty()) }
                var attempt by remember { mutableStateOf(0) }
                val state by produceState<LoadState>(LoadState.Loading, uri, password, attempt) {
                    val before = (value as? LoadState.Ready)?.doc
                    value = withContext(Dispatchers.IO) {
                        runCatching {
                            val pdf = fetched ?: (if (link != null) fetchShared(link, server) { title = given.title ?: it }
                                else DocumentLoader.fetch(this@PdfStudioViewerActivity, uri, config, workDir)).also { fetched = it }
                            LoadState.Ready(DocumentLoader.open(pdf, config, workDir, password))
                        }.getOrElse {
                            when {
                                // a wrong owner password leaves the document open as it was
                                it is PdfPasswordException && before != null -> LoadState.Ready(before, wrongOwnerPassword = attempt)
                                it is PdfPasswordException -> LoadState.NeedsPassword(it.wrong)
                                else -> LoadState.Failed(Translator(this@PdfStudioViewerActivity).error(it) ?: tr(this@PdfStudioViewerActivity, "The document could not be opened."))
                            }
                        }
                    }
                }
                // A redacted copy takes the place of the document, with nothing left to undo to. It is the user's own copy, so a shared
                // document is left; the app's XFDF layers are in it already, and would bring back marks that were removed.
                var redacted by remember { mutableStateOf<RedactedCopy?>(null) }
                key(redacted) { ViewerScreen(redacted?.let { LoadState.Ready(it.doc) } ?: state, onPassword = { password = it; attempt++ },
                    redacted?.let { config.copy(title = it.title) } ?: config, redacted, onRedact = { doc, file, anns, page ->
                        val name = redacted?.title ?: config.title ?: tr(this@PdfStudioViewerActivity, "Document")
                        redacted = withContext(Dispatchers.IO) { redact(doc, file, anns, config, name, page) }
                    }, onSign = { doc, file, anns, pagesEdited, options, page ->
                        val name = redacted?.title ?: config.title ?: tr(this@PdfStudioViewerActivity, "Document")
                        redacted = withContext(Dispatchers.IO) { sign(doc, file, anns, pagesEdited, options, config, name, page) }
                    }, onBack = { finish() }, onRetry = { recreate() }, openRenderer = ::openRenderer,
                    render = ::render, onSave = { doc, file, anns, pagesEdited -> save(doc, file, anns, pagesEdited) }, workDir = workDir,
                    session = if (link == null || server == null || redacted != null) null else ({ SharedSession(link.key, config.author, MainClock) { WebSocketConnection(PdfStudioServer(server).liveUrl(link.room)) } })) }
            } }
        }
    }

    @Suppress("DEPRECATION")
    private fun intentUri(): Uri? = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(PdfStudioViewer.EXTRA_URI, Uri::class.java) else intent.getParcelableExtra(PdfStudioViewer.EXTRA_URI)

    @Suppress("DEPRECATION")
    private fun intentLink(): SharedDocumentLink? =
        if (Build.VERSION.SDK_INT >= 33) intent.getSerializableExtra(PdfStudioViewer.EXTRA_LINK, SharedDocumentLink::class.java)
        else intent.getSerializableExtra(PdfStudioViewer.EXTRA_LINK) as? SharedDocumentLink

    private suspend fun fetchShared(link: SharedDocumentLink, server: String?, onName: (String) -> Unit): File {
        PdfStudio.init(this)
        val file = File(workDir.also { it.mkdirs() }, "shared-${java.util.UUID.randomUUID()}.pdf")
        val name = PdfStudioServer(server ?: throw DocumentLoadException(trKey("This link doesn't say which server the document is on."))).sharedFile(link, file)
        withContext(Dispatchers.Main) { onName(name) }
        return file
    }

    @Suppress("DEPRECATION")
    private fun intentConfig(): ViewerConfig =
        (if (Build.VERSION.SDK_INT >= 33) intent.getSerializableExtra(PdfStudioViewer.EXTRA_CONFIG, ViewerConfig::class.java)
        else intent.getSerializableExtra(PdfStudioViewer.EXTRA_CONFIG) as? ViewerConfig) ?: ViewerConfig()

    private suspend fun openRenderer(file: File): Int = withContext(renderThread) {
        renderer?.close(); descriptor?.close()
        descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        renderer = PdfRenderer(descriptor!!)
        renderer!!.pageCount
    }

    /** Renders [page] [widthPx] wide. PdfRenderer applies the page's `/Rotate` itself. */
    private suspend fun render(page: Int, widthPx: Int): Bitmap? = withContext(renderThread) {
        val r = renderer ?: return@withContext null
        r.openPage(page).use { p ->
            val w = widthPx.coerceIn(64, 4096)
            val h = (w.toFloat() * p.height / p.width).toInt().coerceAtLeast(1)
            Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).also {
                it.eraseColor(android.graphics.Color.WHITE)
                p.render(it, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            }
        }
    }

    /**
     * Writes [annotations] onto [base] (the loaded file, or its form-filled copy), protected like the file that was opened.
     * Returns true when that file was signed and the copy's signatures are still valid.
     */
    private suspend fun save(doc: LoadedDocument, base: File, annotations: List<Annotation>, pagesEdited: Boolean): Boolean = withContext(Dispatchers.IO) {
        val out = File(cacheDir, "pdfstudio/annotated-${System.currentTimeMillis()}.pdf").also { it.parentFile?.mkdirs() }
        val signed = DocumentLoader.save(doc, base, annotations, out, pagesEdited, workDir)
        setResult(Activity.RESULT_OK, Intent().putExtra(PdfStudioViewer.RESULT_SAVED_URI, Uri.fromFile(out)))
        signed
    }

    /** Has the server remove what is under the redaction marks of [base] with [annotations], and opens the result. */
    private fun redact(doc: LoadedDocument, base: File, annotations: List<Annotation>, config: ViewerConfig, title: String, page: Int): RedactedCopy {
        val server = PdfStudioServer(config.conversionServer ?: throw PdfStudioServerException(trKey("No PDF Studio server is set.")))
        val id = java.util.UUID.randomUUID()
        val plain = File(workDir, "redacted-$id.pdf"); val done = File(workDir, "redacted-$id-done.pdf")
        val report = PdfStudio.applyRedactions(base, plain, server, annotations = annotations)
        // the working copy is open, so the protection comes from the file it was made from
        Documents.protectLike(doc.original, doc.password, plain, done)
        plain.delete()
        return RedactedCopy(DocumentLoader.open(done, config.copy(xfdfLayers = emptyList()), workDir, doc.password), Redaction.fileName(title), Redaction.describe(report, Translator(this)), page)
    }

    /** Has the server sign [base] with [annotations], as it would be saved, and opens the signed copy. */
    private fun sign(doc: LoadedDocument, base: File, annotations: List<Annotation>, pagesEdited: Boolean, options: PdfStudioServer.SignOptions, config: ViewerConfig, title: String, page: Int): RedactedCopy {
        val server = PdfStudioServer(config.conversionServer ?: throw PdfStudioServerException(trKey("No PDF Studio server is set.")))
        val id = java.util.UUID.randomUUID()
        val upload = File(workDir, "sign-$id.pdf"); val done = File(workDir, "signed-$id.pdf")
        try {
            DocumentLoader.save(doc, base, annotations, upload, pagesEdited, workDir)
            val report = server.sign(upload, done, options)
            return RedactedCopy(DocumentLoader.open(done, config.copy(xfdfLayers = emptyList()), workDir, ""), Signing.fileName(title), Signing.describe(report, Translator(this)), page)
        } finally { upload.delete() }
    }

    override fun onDestroy() {
        super.onDestroy()
        renderer?.close(); descriptor?.close(); renderThread.close()
        workDir.deleteRecursively()
    }
}

/** The document after its redaction marks were applied, or after it was signed. */
private class RedactedCopy(val doc: LoadedDocument, val title: String, val message: String, /** shown when that was done */ val page: Int)

/** The document, its working file, the marks, whether pages were changed, how to sign, and the page on screen. */
private typealias SignAction = suspend (LoadedDocument, File, List<Annotation>, Boolean, PdfStudioServer.SignOptions, Int) -> Unit

internal sealed interface LoadState {
    data object Loading : LoadState
    data class Ready(val doc: LoadedDocument, 
        /** which try at the owner password was wrong; 0 = none */
        val wrongOwnerPassword: Int = 0) : LoadState
    data class NeedsPassword(val wrong: Boolean) : LoadState
    data class Failed(val message: String) : LoadState
}


/** Search / thumbnails / text / form state shared by the top bar and the page list. */
private class ViewerUi {
    /** null while the background text index is being built. */
    var pageText by mutableStateOf<List<PageText>?>(null)
    var searchOpen by mutableStateOf(false)
    var query by mutableStateOf("")
    var hits by mutableStateOf<List<SearchHit>>(emptyList())
    var current by mutableStateOf(0)
    /** Bumped to make the page list scroll to `hits[current]`. */
    var jump by mutableStateOf(0)
    var thumbsOpen by mutableStateOf(false)
    /** Search offers text recognition: there is a server, and pages without text. */
    var canRecognize by mutableStateOf(false)
    var recognizeOpen by mutableStateOf(false)
    var outline by mutableStateOf<List<OutlineEntry>>(emptyList())
    /** The file's form fields; empty when it has none (or forms are off). */
    var formFields by mutableStateOf<List<FormField>>(emptyList())
    var formOpen by mutableStateOf(false)
    /** The edited copy (form filled, pages turned, moved or deleted) shown and saved instead of the loaded file. */
    var filled by mutableStateOf<File?>(null)
    /** The pages of [filled] after page edits; null while they are the loaded document's. */
    var geometries by mutableStateOf<List<PageGeometry>?>(null)
    /** Set while the document is one that several people have open. */
    var sharing by mutableStateOf<Sharing?>(null)
    val isShared get() = sharing != null
    /** For copies that differ from another file only in their form's fields: that file. Their pages look nearly the same and have the same text. */
    val sameText = HashMap<File, File>()
    /** The file [pageText] is of. */
    var textOf: File? = null

    fun looksLike(a: File?, b: File?) = a != null && b != null && (sameText[a] ?: a) == (sameText[b] ?: b)

    fun step(d: Int) {
        if (hits.isEmpty()) return
        current = (current + d + hits.size) % hits.size; jump++
    }
}

/** A text selection on one page: characters `start until end`, grown from the long-pressed word. */
private data class TextSel(val page: Int, val anchorStart: Int, val anchorEnd: Int, val start: Int, val end: Int)

/** What Undo goes back to: the marks, and the edited copy of the file with its pages. */
internal data class Snapshot(val annotations: List<Annotation>, val file: File?, val geometries: List<PageGeometry>?)

/** A paragraph of the page's own text that was tapped on [page], with its lines and the one that was tapped; [only]: just that line is edited. */
private data class TextEdit(val page: Int, val block: EditableBlock, val lines: List<EditableLine>, val at: EditableLine, val only: Boolean = false)

/** Waiting for the text of a text box or note tapped onto [page] at [at]. */
private data class TextPrompt(val tool: Tool, val page: Int, val at: Pt)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ViewerScreen(
    state: LoadState, onPassword: (String) -> Unit, config: ViewerConfig, redacted: RedactedCopy?, onRedact: suspend (LoadedDocument, File, List<Annotation>, Int) -> Unit, onSign: SignAction, onBack: () -> Unit, onRetry: () -> Unit,
    openRenderer: suspend (File) -> Int, render: suspend (Int, Int) -> Bitmap?, onSave: suspend (LoadedDocument, File, List<Annotation>, Boolean) -> Boolean,
    workDir: File, session: (() -> SharedSession)?,
) {
    val ui = remember { ViewerUi() }
    val doc = (state as? LoadState.Ready)?.doc
    val asked = config
    // What the owner of a protected PDF forbids is off until the owner password is given.
    @Suppress("NAME_SHADOWING")
    val config = if (doc == null || PdfPermission.FILL_FORMS in doc.permissions) asked else asked.copy(readOnly = true)
    var askOwner by remember(state) { mutableStateOf(((state as? LoadState.Ready)?.wrongOwnerPassword ?: 0) > 0) }
    val spokenContext = LocalContext.current
    // a new form field is named after the words next to it
    val wantsText = config.searchEnabled || (!config.readOnly && (config.textMarkupEnabled || config.formBuildingEnabled)) ||
        remember { spokenContext.getSystemService(android.view.accessibility.AccessibilityManager::class.java)?.isEnabled == true } // TalkBack reads it
    // Read again after page edits (page numbers and text boxes move with the pages) and form fills. In a shared document
    // only form entries change, from anyone at any time, and they are not part of the page's text.
    LaunchedEffect(doc, ui.filled.takeIf { !ui.isShared }) {
        val f = ui.filled ?: doc?.file
        if (doc != null && wantsText && f != null && !(ui.pageText != null && ui.looksLike(f, ui.textOf))) {
            ui.pageText = null; ui.textOf = f
            ui.pageText = withContext(Dispatchers.IO) { runCatching { TextExtractor.extract(f) }.getOrDefault(emptyList()) }
        }
    }
    LaunchedEffect(doc, ui.filled) {
        val f = ui.filled ?: doc?.file
        if (doc != null && !config.readOnly && config.formsEnabled && f != null)
            ui.formFields = withContext(Dispatchers.IO) { runCatching { PdfStudio.readFormFields(f) }.getOrDefault(emptyList()) }
    }
    LaunchedEffect(doc, ui.filled) {
        val f = ui.filled ?: doc?.file
        if (doc != null && config.thumbnailsEnabled && f != null)
            ui.outline = withContext(Dispatchers.IO) { runCatching { Documents.load(f).use { Outlines.read(it) } }.getOrDefault(emptyList()) }
    }
    LaunchedEffect(ui.query, ui.pageText) {
        val pages = ui.pageText ?: return@LaunchedEffect
        delay(250)
        ui.hits = withContext(Dispatchers.Default) { TextSearch.find(pages, ui.query) }
        ui.current = 0
        if (ui.hits.isNotEmpty()) ui.jump++
    }

    Scaffold(topBar = {
        if (ui.searchOpen) SearchBar(ui) else TopAppBar(
            title = { Text(config.title ?: tr("Document"), maxLines = 1, overflow = TextOverflow.Ellipsis) },
            navigationIcon = { TextButton(onClick = onBack) { Text("‹ ${tr("Back")}") } },
            actions = {
                if (doc != null && !asked.readOnly && PdfPermission.ANNOTATE !in doc.permissions) TextButton(onClick = { askOwner = true }) { Text(tr("Edit"), maxLines = 1) }
                if (doc != null && ui.formFields.any { !it.readOnly } && ui.sharing?.isViewOnly != true) TextButton(onClick = { ui.formOpen = true }) { Text(tr("Form"), maxLines = 1) }
                if (doc != null && config.searchEnabled) TextButton(onClick = { ui.searchOpen = true }) { Text(tr("Search"), maxLines = 1) }
                if (doc != null && config.thumbnailsEnabled) TextButton(onClick = { ui.thumbsOpen = true }) { Text(tr("Pages"), maxLines = 1) }
            },
        )
    }) { padding ->
        Box(Modifier.fillMaxSize().padding(padding).background(MaterialTheme.colorScheme.surfaceVariant)) {
            when (state) {
                LoadState.Loading -> Column(Modifier.align(Alignment.Center), horizontalAlignment = Alignment.CenterHorizontally) {
                    CircularProgressIndicator(); Spacer(Modifier.size(8.dp)); Text(tr("Loading document…"))
                }
                is LoadState.Failed -> Column(Modifier.align(Alignment.Center).padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Text(tr("Couldn't load this document"), style = MaterialTheme.typography.titleMedium)
                    Text(state.message, style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(8.dp))
                    Button(onClick = onRetry) { Text(tr("Retry")) }
                }
                is LoadState.NeedsPassword -> PasswordDialog(tr("This PDF is password-protected"), state.wrong, onDismiss = onBack, onDone = onPassword)
                is LoadState.Ready -> DocumentPages(state.doc, config, ui, openRenderer, render, onSave, workDir, session, redacted, onRedact, onSign, onAskOwner = { askOwner = true })
            }
            if (askOwner) PasswordDialog(tr("The owner of this PDF doesn't allow changes. Enter the owner password to edit it."),
                ((state as? LoadState.Ready)?.wrongOwnerPassword ?: 0) > 0, onDismiss = { askOwner = false }) { askOwner = false; onPassword(it) }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DocumentPages(
    doc: LoadedDocument, config: ViewerConfig, ui: ViewerUi, openRenderer: suspend (File) -> Int,
    render: suspend (Int, Int) -> Bitmap?, onSave: suspend (LoadedDocument, File, List<Annotation>, Boolean) -> Boolean, workDir: File,
    session: (() -> SharedSession)?, redacted: RedactedCopy?, onRedact: suspend (LoadedDocument, File, List<Annotation>, Int) -> Unit, onSign: SignAction, onAskOwner: () -> Unit,
) {
    val tr = translator()
    val file = ui.filled ?: doc.file
    val geometries = ui.geometries ?: doc.geometries
    var rendererPages by remember { mutableStateOf(0) }
    /** The file the renderer has open: pages are drawn only once it is the shown file (after a page edit, say). */
    var opened by remember { mutableStateOf<File?>(null) }
    LaunchedEffect(doc, file) { rendererPages = openRenderer(file); opened = file }
    val pageCount = minOf(rendererPages, geometries.size)
    val annotations = remember(doc) { mutableStateListOf<Annotation>().apply { addAll(doc.annotations) } }
    val history = remember(doc) { EditHistory<Snapshot>() }
    var undoCount by remember { mutableStateOf(0) }
    var tool by remember { mutableStateOf(Tool.VIEW) }
    var color by remember { mutableStateOf(MARK_COLORS.first()) }
    var saved by remember { mutableStateOf(false) }
    var zoom by remember { mutableStateOf(1f) }
    var pan by remember { mutableStateOf(androidx.compose.ui.geometry.Offset.Zero) }
    var widthPx by remember { mutableStateOf(0) }
    var heightPx by remember { mutableStateOf(0) }
    var selection by remember { mutableStateOf<TextSel?>(null) }
    var selectedId by remember { mutableStateOf<String?>(null) }
    var prompt by remember { mutableStateOf<TextPrompt?>(null) }
    var scaleSetting by remember { mutableStateOf(ScaleSetting()) }
    var scaleOpen by remember { mutableStateOf(false) }
    /** Perimeter / area points tapped so far: the page and the points. */
    var poly by remember { mutableStateOf<Pair<Int, List<Pt>>?>(null) }
    var pageBusy by remember { mutableStateOf(false) }
    /** A short message over the page, gone after a few seconds. */
    var note by remember { mutableStateOf(redacted?.message) }
    LaunchedEffect(note) { note?.let { delay(maxOf(5000L, it.length * 70L)); note = null } }
    var redactOpen by remember { mutableStateOf(false) }
    /** the page a visible signature goes on, and the empty signature fields */
    var signing by remember { mutableStateOf<Pair<Int, List<String>>?>(null) }
    var checkingSignatures by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf<String?>(null) }
    /** A protected PDF picked to insert, waiting for its password: the file, where to insert it, and whether a try was wrong. */
    var locked by remember { mutableStateOf<Triple<File, Int, Boolean>?>(null) }
    var insertAt by remember { mutableStateOf(0) }
    var extracting by remember { mutableStateOf<List<Int>>(emptyList()) }
    var askPages by remember { mutableStateOf<Int?>(null) }
    val context = LocalContext.current
    val listState = rememberLazyListState()
    LaunchedEffect(pageCount > 0) { if (pageCount > 0 && redacted != null) listState.scrollToItem(redacted.page.coerceIn(0, pageCount - 1)) }
    val scope = rememberCoroutineScope()
    val painter = remember { AnnotationPainter() }
    val density = LocalDensity.current
    val clipboard = LocalClipboardManager.current
    val hitsByPage = remember(ui.hits) { ui.hits.withIndex().groupBy { it.value.page } }
    /** false when the owner of a protected PDF allows filling in the form but no marks */
    val canMark = !config.readOnly && PdfPermission.ANNOTATE in doc.permissions && ui.sharing?.isViewOnly != true
    val canSelect = canMark && config.textMarkupEnabled
    val transform = rememberTransformableState { z, p, _ ->
        zoom = (zoom * z).coerceIn(1f, 5f)
        pan = if (zoom == 1f) androidx.compose.ui.geometry.Offset.Zero else pan + p
    }

    fun snapshot() = Snapshot(annotations.toList(), ui.filled, ui.geometries)

    var peopleOpen by remember { mutableStateOf(false) }
    val shared = remember(doc) {
        session?.let { SharedEditor(it(), annotations, history, { s: Snapshot -> s.annotations }, { s: Snapshot, m: List<Annotation> -> s.copy(annotations = m) }) }
    }

    /** From here on the document is the user's own copy. */
    fun endSharing() {
        ui.sharing = null; peopleOpen = false
        // the form isn't part of Undo in a shared document, so going back must not lose entries
        history.replace(history.states.map { it.copy(file = ui.filled) })
    }
    if (shared != null) {
        var entries by remember(doc) { mutableStateOf<Map<String, FormValue>>(emptyMap()) }
        DisposableEffect(shared) {
            ui.filled = null; ui.geometries = null
            ui.sharing = shared.info
            shared.onInfo = {
                if (it.isActive) {
                    ui.sharing = it
                    if (tool.changesFile || it.isViewOnly) tool = Tool.VIEW
                } else if (ui.isShared) {
                    endSharing()
                    note = if (it.status == ShareStatus.FULL) tr("Too many people have this document open. Try again later.")
                        else tr("This document is no longer shared. What is on your screen stays until you close it.")
                }
            }
            shared.onMarks = { undoCount = history.states.size; saved = false }
            shared.onFields = { entries = shared.fields; saved = false }
            shared.onRefused = { note = tr("A change could not be shared and was undone: {msg}", "msg" to tr(it)) }
            val lifecycle = (context as? ComponentActivity)?.lifecycle
            val back = LifecycleEventObserver { _, e -> if (e == Lifecycle.Event.ON_START) shared.reconnect() }
            shared.start()
            lifecycle?.addObserver(back)
            onDispose { lifecycle?.removeObserver(back); shared.leave() }
        }
        // every entry onto the file as it was shared, so one that is taken back shows the file's own value again
        LaunchedEffect(shared, entries) {
            if (entries.isEmpty() && ui.filled == null) return@LaunchedEffect
            delay(400)
            val out = File(workDir, "filled-${System.currentTimeMillis()}.pdf")
            val old = ui.filled
            if (withContext(Dispatchers.IO) { runCatching { FormFields.fillShared(doc.file, entries, out) }.isSuccess } && (ui.isShared || old == ui.filled)) {
                ui.filled = out
                if (!ui.isShared) history.replace(history.states.map { it.copy(file = out) })
            }
        }
        val at by remember { derivedStateOf { listState.firstVisibleItemIndex } }
        LaunchedEffect(shared, at) { shared.here(at) }
    }

    /** Every edit goes through here, so Undo can step back over it. */
    fun change(edit: MutableList<Annotation>.() -> Unit) {
        if (ui.sharing?.isViewOnly == true) return
        history.record(snapshot()); undoCount++
        annotations.edit(); saved = false
        shared?.changed()
    }

    /** Turns, deletes or moves a page: a new copy of the file, the marks moved with their pages; undoable. */
    fun editPages(op: PageOp) {
        if (pageBusy) return
        val result = runCatching { PageEdits.apply(geometries, annotations.toList(), listOf(op)) }.getOrNull() ?: return
        pageBusy = true
        scope.launch {
            val out = File(workDir, "pages-${System.currentTimeMillis()}.pdf")
            val ok = withContext(Dispatchers.IO) { runCatching { PageWriter.write(file, out, result.pages) }.isSuccess }
            if (ok) {
                history.record(snapshot()); undoCount++
                ui.filled = out; ui.geometries = result.geometries
                annotations.clear(); annotations.addAll(result.annotations)
                saved = false; selectedId = null; selection = null; poly = null
            }
            pageBusy = false
        }
    }

    var textEdit by remember { mutableStateOf<TextEdit?>(null) }
    /** the same, waiting for "continue" because the document is signed */
    var signedEdit by remember { mutableStateOf<TextEdit?>(null) }
    var textProblem by remember { mutableStateOf<String?>(null) }
    /** for touch handlers, which stay while the file changes */
    val currentFile by androidx.compose.runtime.rememberUpdatedState(file)
    val textReader = remember(file) { TextReader(file) }
    DisposableEffect(textReader) { onDispose { Thread { textReader.close() }.start() } }
    /** the pages read so far, and whether they have text */
    val pagesWithText = remember(file) { mutableStateMapOf<Int, Boolean>() }

    /** Opens a paragraph; [tapped] is where on the page. */
    fun openText(page: Int, block: EditableBlock, all: List<EditableLine>, tapped: Pt? = null) {
        when (block.locked) {
            EditableLine.Lock.RIGHT_TO_LEFT -> note = tr("Text in this script can't be edited yet.")
            EditableLine.Lock.UNREADABLE -> note = tr("This text can't be edited, because the PDF doesn't say which letters it shows.")
            null -> {
                note = null; textProblem = null
                val lines = block.lines.map { all[it] }
                val edit = TextEdit(page, block, lines, tapped?.let { Editing.nearest(lines, geometries[page], it, Double.MAX_VALUE) { l -> l.quad } } ?: lines.first())
                if (doc.signatures.signed && ui.geometries == null) signedEdit = edit else textEdit = edit
            }
        }
    }

    /** Changes or removes a paragraph or line of the page's own text: a new copy of the file; undoable. */
    fun replaceText(edit: TextEdit, text: String, look: TextLook) {
        if (pageBusy) return
        pageBusy = true; textProblem = null
        scope.launch {
            val out = File(workDir, "text-${System.currentTimeMillis()}.pdf")
            withContext(Dispatchers.IO) {
                runCatching {
                    Documents.load(file).use { d ->
                        (if (edit.only) TextEdits.replace(d, edit.page, edit.at, text) else TextEdits.replace(d, edit.page, edit.block, text, look)).also { Documents.save(d, out) }
                    }
                }
            }.onSuccess { r ->
                history.record(snapshot()); undoCount++
                ui.filled = out; ui.geometries = geometries
                saved = false; selectedId = null; selection = null; textEdit = null
                note = Editing.editNote(r, look, tr)
            }.onFailure { textProblem = (it as? EditTextException)?.let(tr::error) ?: tr("This text can't be edited.") }
            pageBusy = false
        }
    }

    val form = remember(doc) { FormBuilding() }
    LaunchedEffect(form, file, tool == Tool.BUILD_FORM) {
        if (tool == Tool.BUILD_FORM && form.file != file) withContext(Dispatchers.IO) { runCatching { PdfStudio.readFormBoxes(file) } }
            .onSuccess { form.show(file, it) }.onFailure { note = tr("That file could not be read.") }
    }
    var fieldSettings by remember(form) { mutableStateOf<FormFieldBox?>(null) }
    var fieldProblem by remember { mutableStateOf<String?>(null) }
    /** a change of the form, waiting for "continue" because the document is signed */
    var signedForm by remember(form) { mutableStateOf<(() -> Unit)?>(null) }
    val formQueue = remember(form) { Mutex() }

    /**
     * Changes the form after the changes that are still running, each on what the one before left; undoable. [edit] returns the
     * field to select. [move] shows a moved field in its new place and returns what ends that.
     */
    fun changeForm(inSettings: Boolean = false, move: (() -> (() -> Unit))? = null, edit: suspend (File, File) -> FormFieldBox?) {
        val run = {
            val after = move?.invoke() ?: {}
            scope.launch {
                formQueue.withLock {
                    // something else is changing the file
                    if (pageBusy) { after(); form.file?.let { f -> withContext(Dispatchers.IO) { runCatching { PdfStudio.readFormBoxes(f) } }.onSuccess { form.show(f, it) } }; return@withLock }
                    pageBusy = true
                    val from = ui.filled ?: doc.file
                    val out = File(workDir, "form-${java.util.UUID.randomUUID()}.pdf")
                    withContext(Dispatchers.IO) { runCatching { val made = edit(from, out); made to PdfStudio.readFormBoxes(out) } }.also { after() }.onSuccess { (made, fields) ->
                        history.record(snapshot()); undoCount++
                        ui.sameText[out] = ui.sameText[from] ?: from; ui.filled = out; ui.geometries = geometries
                        form.show(out, fields)
                        // something else may be selected by the time a move is written
                        if (move == null) form.selectedId = made?.id
                        saved = false; selectedId = null; selection = null
                        if (inSettings) fieldSettings = null
                    }.onFailure {
                        val message = tr.error(it) ?: tr("This field can't be changed.")
                        if (inSettings) fieldProblem = message else note = message
                        // a field that was shown in its new place goes back
                        withContext(Dispatchers.IO) { runCatching { PdfStudio.readFormBoxes(from) } }.onSuccess { fields -> form.show(from, fields) }
                    }
                    pageBusy = false
                }
            }
            Unit
        }
        if (doc.signatures.signed && ui.geometries == null) signedForm = run else run()
    }

    fun addField(page: Int, rect: Box) {
        val kind = form.kind ?: return
        val group = form.selected
        changeForm { from, out ->
            val text = withTimeoutOrNull(5000) { snapshotFlow { ui.pageText }.first { it != null } }?.getOrNull(page)
            PdfStudio.addFormField(from, out, FormBuilding.new(kind, page, rect, text?.lines().orEmpty().flatMap { it.words }, group, tr))
        }
    }

    fun placeField(f: FormFieldBox, rect: Box) = changeForm(move = { form.moved(f, rect) }) { from, out -> PdfStudio.changeFormField(from, out, f, FormFieldChange(rect = rect)) }

    fun openField(f: FormFieldBox) { fieldProblem = null; fieldSettings = f }

    /** Adds pages at [index]: a new copy of the file made by [write], which returns the added marks and how many pages; undoable. */
    fun addPages(index: Int, write: (File) -> Pair<List<Annotation>, Int>) {
        if (pageBusy) return
        pageBusy = true
        scope.launch {
            val out = File(workDir, "pages-${System.currentTimeMillis()}.pdf")
            val before = annotations.toList()
            runCatching {
                withContext(Dispatchers.IO) {
                    val added = write(out)
                    added to Documents.load(out).use { d -> (0 until d.numberOfPages).map { AnnotationWriter.geometry(d.getPage(it)) } }
                }
            }.onSuccess { (added, sizes) ->
                history.record(snapshot()); undoCount++
                ui.filled = out; ui.geometries = sizes
                annotations.clear()
                annotations.addAll(before.map { if (it.page >= index) it.copy(page = it.page + added.second) else it } + added.first)
                saved = false; selectedId = null; selection = null; poly = null
            }.onFailure { note = tr("The pages could not be added.") }
            pageBusy = false
        }
    }

    /** Inserts all pages of [pdf] at [index]; asks for its password when it needs one. */
    fun insertFile(pdf: File, index: Int, password: String = "") {
        scope.launch {
            val problem = withContext(Dispatchers.IO) { runCatching { Documents.load(pdf, password).close() }.exceptionOrNull() }
            when {
                problem is PdfPasswordException -> locked = Triple(pdf, index, problem.wrong)
                problem != null -> note = tr("That file could not be read.")
                else -> addPages(index) { out ->
                    val used = annotations.map { it.id }.toSet()
                    Documents.load(pdf, password).use { other ->
                        val marks = PageEdits.shifted(AnnotationReader.extract(other, remove = true), index, used)
                        var count = 0
                        PageWriter.edit(file, out) { count = PageWriter.insert(it, other, index) }
                        marks to count
                    }
                }
            }
        }
    }

    var comparing by remember { mutableStateOf<CompareDoc?>(null) }
    var compareLocked by remember { mutableStateOf<Triple<File, String, Boolean>?>(null) }
    val pickFile = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) scope.launch {
            val at = insertAt
            withContext(Dispatchers.IO) { runCatching { DocumentLoader.fetch(context, uri, ViewerConfig(maxDownloadBytes = config.maxDownloadBytes), workDir) } }
                .onSuccess { insertFile(it, at) }.onFailure { note = tr.error(it) ?: tr("That file could not be read.") }
        }
    }
    /** Opens [pdf] beside the document; asks for its password when it needs one. */
    fun compareWith(pdf: File, name: String, password: String = "") {
        scope.launch {
            withContext(Dispatchers.IO) { runCatching { DocumentLoader.open(pdf, ViewerConfig(), workDir, password) } }
                .onSuccess { comparing = CompareDoc(it.file, name, it.geometries) }
                .onFailure { if (it is PdfPasswordException) compareLocked = Triple(pdf, name, it.wrong) else note = tr.error(it) ?: tr("That file could not be read.") }
        }
    }
    val pickCompare = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) scope.launch {
            withContext(Dispatchers.IO) { runCatching { DocumentLoader.fetch(context, uri, ViewerConfig(maxDownloadBytes = config.maxDownloadBytes), workDir) to DocumentTitle.of(context, uri) } }
                .onSuccess { (pdf, name) -> compareWith(pdf, name ?: tr("Second document")) }.onFailure { note = tr.error(it) ?: tr("That file could not be read.") }
        }
    }
    val savePages = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/pdf")) { uri ->
        val pages = extracting
        val marks = annotations.toList()
        if (uri != null && pages.isNotEmpty()) scope.launch {
            val ok = withContext(Dispatchers.IO) {
                runCatching {
                    val part = File(workDir, "part-${System.currentTimeMillis()}.pdf"); val done = File(workDir, "extract-${System.currentTimeMillis()}.pdf")
                    PageWriter.edit(file, part) { d ->
                        PageWriter.keep(d, pages); Outlines.remove(d)
                        AnnotationWriter.write(d, marks.filter { it.page in pages }.map { it.copy(page = pages.indexOf(it.page)) }, AnnotationWriter.Mode.EDITABLE)
                    }
                    Documents.protectLike(doc.original, doc.password, part, done)
                    context.contentResolver.openOutputStream(uri, "wt")!!.use { o -> done.inputStream().use { it.copyTo(o) } }
                    part.delete(); done.delete()
                }.isSuccess
            }
            note = if (!ok) tr("The pages could not be saved.") else if (pages.size == 1) tr("1 page saved as a new PDF.") else tr("{n} pages saved as a new PDF.", "n" to pages.size)
        }
    }

    fun finishPoly() {
        val (page, pts) = poly ?: return
        Editing.polygon(tool, page, pts, color, config.author, scaleSetting.toMeasureScale())?.let { a -> change { add(a) } }
        poly = null
    }

    // Scroll so the current search hit sits in the upper third of the viewport.
    LaunchedEffect(ui.jump, pageCount) {
        val hit = ui.hits.getOrNull(ui.current) ?: return@LaunchedEffect
        if (hit.page >= pageCount) return@LaunchedEffect
        zoom = 1f; pan = androidx.compose.ui.geometry.Offset.Zero
        val pagePx = widthPx - with(density) { 24.dp.toPx() }
        val y = hit.rects.first().y * pagePx / geometries[hit.page].width
        listState.animateScrollToItem(hit.page, (y - heightPx / 3.0).toInt().coerceAtLeast(0))
    }

    if (peopleOpen) ui.sharing?.let { s ->
        PeopleSheet(s, onDismiss = { peopleOpen = false }, onPage = { page ->
            peopleOpen = false
            if (page < pageCount) scope.launch { zoom = 1f; pan = androidx.compose.ui.geometry.Offset.Zero; listState.scrollToItem(page) }
        }, onLeave = { shared?.leave(); endSharing() })
    }
    Column(Modifier.fillMaxSize()) {
    ui.sharing?.let { SharingBar(it) { peopleOpen = true } }
    Box(Modifier.weight(1f).fillMaxWidth().onSizeChanged { widthPx = it.width; heightPx = it.height }) {
        LeftToRight { LazyColumn(
            state = listState,
            userScrollEnabled = !tool.drag,
            contentPadding = PaddingValues(start = 12.dp, top = 12.dp, end = 12.dp, bottom = if (config.readOnly) 12.dp else if (tool == Tool.BUILD_FORM) 196.dp else 120.dp),
            modifier = Modifier.fillMaxSize()
                .then(if (tool == Tool.VIEW || tool.changesFile) Modifier.transformable(transform) else Modifier)
                .graphicsLayer { scaleX = zoom; scaleY = zoom; translationX = pan.x; translationY = pan.y },
        ) {
            items(pageCount) { index ->
                val g = geometries[index]
                val text = ui.pageText?.getOrNull(index)
                val bitmap by produceState<Bitmap?>(null, index, widthPx, pageCount, opened) {
                    if (widthPx > 0 && pageCount > 0 && opened == file) value = render(index, (widthPx * 1.5f).toInt())
                }
                var current by remember { mutableStateOf<List<Pt>>(emptyList()) }
                fun toPage(o: androidx.compose.ui.geometry.Offset, w: Int) = Pt(o.x * g.width / w, o.y * g.width / w)
                val pageText by produceState(TextOfPage(), textReader, index, tool == Tool.EDIT_TEXT) {
                    value = TextOfPage()
                    if (tool == Tool.EDIT_TEXT) {
                        value = withContext(Dispatchers.IO) { runCatching { textReader.page(index) }.getOrDefault(TextOfPage()) }
                        pagesWithText[index] = value.blocks.isNotEmpty()
                    }
                }
                val gestures = when {
                    tool.drag && canMark -> Modifier.pointerInput(tool, color, index) {
                        detectDragGestures(
                            onDragStart = { o -> current = listOf(toPage(o, size.width)) },
                            onDrag = { ch, _ -> current = current + toPage(ch.position, size.width) },
                            onDragEnd = {
                                Editing.shape(tool, index, current, color, config.author, scaleSetting.toMeasureScale())?.let { a -> change { add(a) } }
                                current = emptyList()
                            },
                            onDragCancel = { current = emptyList() },
                        )
                    }
                    tool.asksForText && canMark -> Modifier.pointerInput(tool, index) {
                        detectTapGestures(onTap = { o -> prompt = TextPrompt(tool, index, toPage(o, size.width)) })
                    }
                    // perimeter / area: each tap adds a point; tapping the first point again finishes
                    tool.placesPoints && canMark -> Modifier.pointerInput(tool, index, color, scaleSetting) {
                        detectTapGestures(onTap = { o ->
                            val p = toPage(o, size.width)
                            val pts = poly?.takeIf { it.first == index }?.second ?: emptyList()
                            if (Editing.closesPolygon(pts, p, slop = 12.0 * g.width / size.width * density.density)) finishPoly()
                            else poly = index to pts + p
                        })
                    }
                    tool == Tool.EDIT_TEXT -> Modifier.pointerInput(pageText, index) {
                        detectTapGestures(onTap = { o ->
                            val p = toPage(o, size.width)
                            Editing.nearest(pageText.blocks, g, p, slop = 20.0 * g.width / size.width * density.density) { it.quad }?.let { openText(index, it, pageText.lines, p) }
                        })
                    }
                    tool == Tool.BUILD_FORM -> Modifier.buildForm(form, index, g, { zoom }, { form.file == currentFile }, { addField(index, it) }, { f, to -> placeField(f, to) }, { openField(it) })
                    else -> Modifier
                        // tap a mark to see its details (read-only viewers can read comments too)
                        .pointerInput(index) {
                            detectTapGestures(onTap = { o ->
                                selectedId = Editing.hit(annotations, index, toPage(o, size.width), slop = 8.0 * g.width / size.width * density.density)?.id
                                selection = null
                            })
                        }
                        .then(if (canSelect && text != null) Modifier.pointerInput(text) {
                            fun at(o: androidx.compose.ui.geometry.Offset) = text.charAt(toPage(o, size.width))
                            detectDragGesturesAfterLongPress(
                                onDragStart = { o ->
                                    val i = at(o)
                                    selection = if (i < 0) null else wordAround(text.text, i).let { (s, e) -> TextSel(index, s, e, s, e) }
                                },
                                onDrag = { ch, _ ->
                                    val sel = selection?.takeIf { it.page == index } ?: return@detectDragGesturesAfterLongPress
                                    ch.consume()
                                    val i = at(ch.position)
                                    if (i >= 0) selection = if (i < sel.anchorStart) sel.copy(start = i, end = sel.anchorEnd)
                                        else sel.copy(start = sel.anchorStart, end = maxOf(sel.anchorEnd, i + 1))
                                },
                            )
                        } else Modifier)
                }
                Box(Modifier.fillMaxWidth().padding(bottom = 12.dp).aspectRatio((g.width / g.height).toFloat()).background(Color.White)
                    .semantics { isTraversalGroup = true }) {
                    Canvas(Modifier.fillMaxSize().then(gestures)) {
                        val scale = size.width / g.width.toFloat()
                        // The page is drawn on the same canvas as the marks, so highlights can multiply with the text under them.
                        // (until the renderer has a page-edited file open, the old page would show stretched)
                        // (a form entry in a shared document, or another field, leaves the page as it is, so the old one stays until then)
                        bitmap?.takeIf { opened == file || ui.isShared || ui.looksLike(opened, file) }?.let { drawImage(it.asImageBitmap(), dstSize = androidx.compose.ui.unit.IntSize(size.width.toInt(), size.height.toInt())) }
                        fun rect(b: com.pdfstudio.sdk.Box) = Pair(
                            androidx.compose.ui.geometry.Offset((b.x * scale).toFloat(), (b.y * scale).toFloat()),
                            androidx.compose.ui.geometry.Size((b.w * scale).toFloat(), (b.h * scale).toFloat()),
                        )
                        val canvas = drawContext.canvas.nativeCanvas
                        annotations.filter { it.page == index }.forEach { painter.draw(canvas, it, scale) }
                        if (current.size > 1) Editing.shape(tool, index, current, color, config.author, scaleSetting.toMeasureScale())?.let { painter.draw(canvas, it, scale) }
                        poly?.takeIf { it.first == index }?.second?.let { pts ->
                            val m = scaleSetting.toMeasureScale()
                            (Editing.polygon(tool, index, pts, color, config.author, m) ?: Editing.polygon(Tool.PERIMETER, index, pts, color, config.author, m))
                                ?.let { painter.draw(canvas, it, scale) }
                            pts.forEachIndexed { i, p ->
                                val c = androidx.compose.ui.geometry.Offset((p.x * scale).toFloat(), (p.y * scale).toFloat())
                                drawCircle(Color.White, (if (i == 0) 6f else 4f) * density.density, c)
                                drawCircle(Color(android.graphics.Color.parseColor(color)), (if (i == 0) 6f else 4f) * density.density, c, style = Stroke(2f * density.density))
                            }
                        }
                        annotations.firstOrNull { it.id == selectedId && it.page == index }?.let { sel ->
                            val (o, s) = rect(sel.bounds.inset(-4.0))
                            drawRect(Color(0xFF1F6FEB), o, s, style = Stroke(1.5f * density.density, pathEffect = PathEffect.dashPathEffect(floatArrayOf(6f * density.density, 4f * density.density))))
                        }
                        hitsByPage[index]?.forEach { (i, hit) ->
                            hit.rects.forEach { b ->
                                val (o, s) = rect(b.inset(-1.0))
                                drawRect(if (i == ui.current) Color(0x88FF8A00) else Color(0x44FFB300), o, s)
                                if (i == ui.current) drawRect(Color(0xFFE56A00), o, s, style = Stroke(1.5f * density.density))
                            }
                        }
                        selection?.takeIf { it.page == index && text != null }?.let { sel ->
                            text!!.lineRects(sel.start, sel.end).forEach { b -> val (o, s) = rect(b); drawRect(Color(0x553B82F6), o, s) }
                        }
                    }
                    // its own heading: TalkBack skips what is inside an element that has a name
                    Box(Modifier.fillMaxWidth().height(12.dp).semantics { heading(); contentDescription = tr("Page {n} of {total}", "n" to index + 1, "total" to pageCount) })
                    if (!tool.changesFile) SpokenPage(
                        text, annotations.filter { it.page == index }, selectedId, (widthPx - with(density) { 24.dp.toPx() }) / g.width,
                    ) { id -> selectedId = id; selection = null }
                    if (tool == Tool.EDIT_TEXT) {
                        val px = (widthPx - with(density) { 24.dp.toPx() }) / g.width
                        CompositionLocalProvider(LocalViewConfiguration provides ExactTargets(LocalViewConfiguration.current)) {
                            for (block in pageText.blocks) TextOutline(block, g, px) { openText(index, block, pageText.lines) }
                        }
                    }
                    if (tool == Tool.BUILD_FORM) CompositionLocalProvider(LocalViewConfiguration provides ExactTargets(LocalViewConfiguration.current)) {
                        FieldOutlines(form, index, (widthPx - with(density) { 24.dp.toPx() }) / g.width, zoom) { openField(it) }
                    }
                    if (canSelect && text != null) selection?.takeIf { it.page == index }?.let { sel ->
                        val px = (widthPx - with(density) { 24.dp.toPx() }) / g.width
                        for (first in listOf(true, false)) SelectionHandle(text, sel.start, sel.end, first, px) { p ->
                            val now = selection?.takeIf { it.page == index } ?: return@SelectionHandle
                            val i = text.charAt(p)
                            if (i >= 0) selection = text.withEdge(now.start, now.end, first, i).let { (a, b) -> TextSel(index, a, b, a, b) }
                        }
                    }
                }
            }
        } }

        if (config.showPageIndicator && pageCount > 0) {
            val page by remember { derivedStateOf { listState.firstVisibleItemIndex + 1 } }
            Surface(Modifier.align(Alignment.BottomCenter).padding(bottom = if (config.readOnly) 16.dp else if (tool == Tool.BUILD_FORM) 200.dp else 124.dp), shape = RoundedCornerShape(50), tonalElevation = 3.dp, shadowElevation = 3.dp) {
                Text("$page / $pageCount", Modifier.padding(horizontal = 14.dp, vertical = 6.dp).semantics { contentDescription = tr("Page {n} of {total}", "n" to page, "total" to pageCount) }, style = MaterialTheme.typography.labelLarge)
            }
        }

        selection?.let { sel ->
            val text = ui.pageText?.getOrNull(sel.page)
            Surface(Modifier.align(Alignment.TopCenter).padding(8.dp), shape = RoundedCornerShape(50), tonalElevation = 3.dp, shadowElevation = 6.dp) {
                Row(Modifier.padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    for (kind in listOf(AnnotationKind.HIGHLIGHT, AnnotationKind.UNDERLINE, AnnotationKind.STRIKEOUT)) {
                        TextButton(onClick = {
                            text?.let { textMarkup(kind, sel.page, it.lineRects(sel.start, sel.end), config.author, color) }?.let { a -> change { add(a) } }
                            selection = null
                        }) { Text(when (kind) { AnnotationKind.HIGHLIGHT -> tr("Highlight"); AnnotationKind.UNDERLINE -> tr("Underline"); else -> tr("Strike") }, maxLines = 1) }
                    }
                    if (!config.secure && text != null) TextButton(onClick = {
                        clipboard.setText(AnnotatedString(text.text.substring(sel.start, sel.end))); selection = null
                    }) { Text(tr("Copy"), maxLines = 1) }
                    TextButton(onClick = { selection = null }) { Text("✕", Modifier.semantics { contentDescription = tr("Close") }) }
                }
            }
        }

        if (canMark && tool.measures && selection == null) {
            Surface(Modifier.align(Alignment.TopCenter).padding(8.dp), shape = RoundedCornerShape(50), tonalElevation = 3.dp, shadowElevation = 6.dp) {
                Row(Modifier.padding(start = 14.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    val pts = poly?.second.orEmpty()
                    Text(when {
                        tool == Tool.DISTANCE -> tr("Drag to measure")
                        pts.isEmpty() -> tr("Tap points")
                        pts.size == 1 -> tr("1 point")
                        else -> tr("{n} points", "n" to pts.size)
                    }, style = MaterialTheme.typography.labelLarge, maxLines = 1)
                    TextButton(onClick = { scaleOpen = true }) { Text(scaleSetting.describe(), maxLines = 1) }
                    if (poly != null) {
                        TextButton(enabled = pts.size >= (if (tool == Tool.AREA) 3 else 2), onClick = { finishPoly() }) { Text(tr("Done"), maxLines = 1) }
                        TextButton(onClick = { poly = null }) { Text("✕", Modifier.semantics { contentDescription = tr("Close") }) }
                    }
                }
            }
        }

        // the hint goes after a few seconds, as it can cover the first line of the page
        var hint by remember { mutableStateOf(false) }
        LaunchedEffect(tool) { hint = tool == Tool.EDIT_TEXT || tool == Tool.REDACT; delay(5000); hint = false }
        val firstPage by remember { derivedStateOf { listState.firstVisibleItemIndex } }
        if (note == null && (tool == Tool.EDIT_TEXT && (hint || pagesWithText[firstPage] == false) || tool == Tool.REDACT && hint)) {
            // not a Surface, which would keep a drag from starting on the page under it
            Text(if (tool == Tool.REDACT) Redaction.hint(ui.isShared, tr) else if (pagesWithText[firstPage] == false) tr("There is no text to edit on this page. The text of a scan is part of the picture.") else tr("Tap a paragraph to change its text."),
                Modifier.align(Alignment.TopCenter).padding(8.dp).shadow(6.dp, RoundedCornerShape(20.dp)).background(MaterialTheme.colorScheme.surfaceContainerHigh)
                    .padding(horizontal = 16.dp, vertical = 10.dp), color = MaterialTheme.colorScheme.onSurface, style = MaterialTheme.typography.labelLarge)
        }

        note?.let {
            Surface(Modifier.align(Alignment.TopCenter).padding(horizontal = 16.dp, vertical = 64.dp).semantics { liveRegion = LiveRegionMode.Polite },
                shape = RoundedCornerShape(12.dp), color = MaterialTheme.colorScheme.inverseSurface, shadowElevation = 6.dp) {
                Text(it, Modifier.padding(horizontal = 16.dp, vertical = 10.dp), color = MaterialTheme.colorScheme.inverseOnSurface, style = MaterialTheme.typography.bodyMedium)
            }
        }

        locked?.let { (pdf, index, wrong) ->
            PasswordDialog(tr("The PDF you are inserting is password-protected."), wrong, onDismiss = { locked = null }) { locked = null; insertFile(pdf, index, it) }
        }

        compareLocked?.let { (pdf, name, wrong) ->
            PasswordDialog(tr("The PDF you are comparing with is password-protected."), wrong, onDismiss = { compareLocked = null }) { compareLocked = null; compareWith(pdf, name, it) }
        }
        comparing?.let { CompareScreen(CompareDoc(file, config.title ?: tr("Document"), geometries), it) { comparing = null } }

        ui.canRecognize = !ui.isShared && config.conversionServer != null && PdfPermission.MODIFY in doc.permissions && ui.pageText?.any { it.text.isBlank() } == true
        if (ui.recognizeOpen && config.conversionServer != null) RecognizeDialog(config.conversionServer, onDismiss = { ui.recognizeOpen = false }) { languages ->
            ui.recognizeOpen = false
            if (!pageBusy) {
                pageBusy = true; working = tr("Reading the scanned pages…")
                scope.launch {
                    val out = File(workDir, "text-${System.currentTimeMillis()}.pdf")
                    withContext(Dispatchers.IO) { runCatching { PdfStudioServer(config.conversionServer).recognizeText(file, out, languages) } }.onSuccess { report ->
                        if (report.ocrPages.isNotEmpty()) {
                            history.record(snapshot()); undoCount++
                            ui.filled = out; ui.geometries = geometries; saved = false; selection = null
                        }
                        note = if (report.ocrPages.isEmpty()) tr("Every page already has text.")
                            else if (report.ocrPages.size == 1) tr("Text recognised on 1 page. You can search it now.")
                            else tr("Text recognised on {n} pages. You can search it now.", "n" to report.ocrPages.size)
                    }.onFailure { note = tr.error(it) ?: tr("The text could not be recognised.") }
                    pageBusy = false; working = null
                }
            }
        }
        working?.let {
            Surface(Modifier.align(Alignment.Center).semantics { liveRegion = LiveRegionMode.Polite }, shape = RoundedCornerShape(12.dp), tonalElevation = 6.dp, shadowElevation = 6.dp) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) { CircularProgressIndicator(Modifier.size(24.dp)); Text(it, Modifier.padding(start = 12.dp)) }
            }
        }

        askPages?.let { page ->
            ExtractDialog(page, pageCount, onDismiss = { askPages = null }) { pages ->
                askPages = null; extracting = pages
                savePages.launch((config.title ?: tr("Document")).removeSuffix(".pdf").replace('/', '-') + "-pages.pdf")
            }
        }

        val redactions = annotations.count { it.kind == AnnotationKind.REDACT }
        if (redactOpen) RedactDialog(redactions, doc.signatures.signed, onDismiss = { redactOpen = false }) { onRedact(doc, file, annotations.toList(), listState.firstVisibleItemIndex) }

        signing?.let { (page, fields) ->
            val g = geometries[page]
            val at = g.toPdf(Box(maxOf(0.0, g.width - 236), maxOf(0.0, g.height - 96), 200.0, 64.0))
            val breaks = doc.signatures.run { signed && (ui.geometries != null || !annotate && annotations.toList() != doc.inFile || !fillForms && file != doc.file) }
            SignDialog(config.conversionServer!!, config.author, page, fields, breaks, listOf(at.left, at.bottom, at.right, at.top), onDismiss = { signing = null }) {
                onSign(doc, file, annotations.toList(), ui.geometries != null, it, page)
            }
        }
        if (checkingSignatures) SignaturesDialog({ withContext(Dispatchers.IO) { PdfStudioServer(config.conversionServer!!).verify(doc.original) } }) { checkingSignatures = false }

        if (scaleOpen) ScaleDialog(scaleSetting, onDismiss = { scaleOpen = false }) { scaleSetting = it; scaleOpen = false }

        if (!config.readOnly) {
            Surface(Modifier.align(Alignment.BottomCenter).fillMaxWidth(), tonalElevation = 3.dp, shadowElevation = 6.dp) {
                Column(Modifier.padding(horizontal = 8.dp, vertical = 6.dp)) {
                    if (ui.sharing?.isViewOnly == true) Text(
                        if (ui.sharing?.role == ShareRole.VIEW) tr("You can look at this shared document. Changing it needs an editing link.") else tr("Getting the marks…"),
                        Modifier.padding(8.dp), style = MaterialTheme.typography.bodyMedium)
                    if (canMark && tool == Tool.BUILD_FORM) FormFieldBar(form, onSettings = { openField(it) },
                        onDuplicate = { f -> changeForm { from, out -> PdfStudio.copyFormField(from, out, f, FormDrawing.placeForCopy(f.rect, geometries[f.page])) } },
                        onDelete = { f -> changeForm { from, out -> PdfStudio.removeFormField(from, out, f); null } })
                    if (canMark) Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())) {
                        Tool.entries.filter { !it.changesFile || !ui.isShared && (if (it == Tool.EDIT_TEXT) config.textEditingEnabled else config.formBuildingEnabled) }.forEach { t ->
                            FilterChip(selected = tool == t, onClick = {
                                if (t.changesFile && PdfPermission.MODIFY !in doc.permissions) {
                                    // the document is opened again with the owner password, without changes made until then
                                    if (undoCount == 0) onAskOwner() else note = tr("The owner of this PDF doesn't allow changes. The owner password is needed.")
                                } else { tool = t; selectedId = null }
                            }, label = { Text(tr(t.label), maxLines = 1) }, modifier = Modifier.padding(horizontal = 3.dp))
                        }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), verticalAlignment = Alignment.CenterVertically) {
                            // redaction marks have one colour, so their Apply button takes that place
                            if (canMark && tool == Tool.REDACT) {
                                if (redactions > 0 && config.conversionServer != null && !ui.isShared) TextButton(onClick = {
                                    if (PdfPermission.MODIFY in doc.permissions) redactOpen = true
                                    else note = tr("The owner of this PDF doesn't allow changes. The owner password is needed.")
                                }) { Text(if (redactions == 1) tr("Apply 1 redaction…") else tr("Apply {n} redactions…", "n" to redactions), maxLines = 1) }
                            } else if (canMark && tool == Tool.BUILD_FORM) FormKinds(form) { kind ->
                                form.kind = kind
                                val page = listState.firstVisibleItemIndex.coerceAtMost(pageCount - 1)
                                geometries.getOrNull(page)?.let { g ->
                                    val (w, h) = FormDrawing.defaultSize(kind)
                                    addField(page, FormDrawing.inside(Box((g.width - w) / 2, (g.height - h) / 2, w, h), g))
                                }
                            } else if (canMark) MARK_COLORS.forEach { c ->
                                val on = c == color
                                Box(Modifier.padding(horizontal = 4.dp).size(if (on) 30.dp else 26.dp).clip(CircleShape)
                                    .background(Color(android.graphics.Color.parseColor(c)))
                                    .border(if (on) 3.dp else 1.dp, if (on) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline, CircleShape)
                                    .clickable(role = Role.RadioButton) { color = c }
                                    .semantics { contentDescription = MARK_COLOR_NAMES[c]?.let { tr(it) } ?: c; selected = on })
                            }
                        }
                        if (ui.sharing?.isViewOnly != true) TextButton(enabled = undoCount > 0 && history.canUndo && !pageBusy, onClick = {
                            history.undo()?.let { before ->
                                annotations.clear(); annotations.addAll(before.annotations)
                                if (!ui.isShared) { ui.filled = before.file; ui.geometries = before.geometries }
                                undoCount--; saved = false; selectedId = null; poly = null
                                shared?.changed()
                            }
                        }) { Text(tr("Undo"), maxLines = 1) }
                        Button(onClick = {
                            scope.launch {
                                val valid = onSave(doc, file, annotations.toList(), ui.geometries != null)
                                saved = true
                                if (doc.signatures.signed) note = if (valid) tr("Saved. The signature is still valid.") else tr("Saved. This copy no longer has a valid signature.")
                            }
                        }) { Text(if (saved) tr("Saved") else tr("Save"), maxLines = 1) }
                    }
                }
            }
        }

        annotations.firstOrNull { it.id == selectedId }?.let { a ->
            ModalBottomSheet(onDismissRequest = { selectedId = null }) {
                MarkDetails(a, editable = canMark,
                    onDone = { comment, status ->
                        val updated = Editing.annotate(a, comment, status)
                        if (updated !== a) change { set(indexOfFirst { it.id == a.id }, updated) }
                        selectedId = null
                    },
                    onDelete = { change { removeAll { it.id == a.id } }; selectedId = null })
            }
        }

        prompt?.let { p ->
            TextPromptDialog(p.tool, onDismiss = { prompt = null }) { value ->
                val g = geometries[p.page]
                val a = if (p.tool == Tool.NOTE) Editing.note(p.page, p.at, value, config.author, g.width, g.height)
                    else Editing.textBox(p.page, p.at, value, color, config.author, g.width, g.height)
                a?.let { change { add(it) } }
                prompt = null
            }
        }

        signedEdit?.let { edit ->
            AlertDialog(
                onDismissRequest = { signedEdit = null },
                title = { Text(tr("Change signed document?")) },
                text = { Text(tr("This document is digitally signed. Changing its text makes the signature invalid.")) },
                confirmButton = { Button(onClick = { signedEdit = null; textEdit = edit }) { Text(tr("Continue")) } },
                dismissButton = { TextButton(onClick = { signedEdit = null }) { Text(tr("Cancel")) } },
            )
        }
        textEdit?.let { edit ->
            key(edit) {
                TextDialog(edit, pageBusy, textProblem, onDismiss = { if (!pageBusy) textEdit = null }, onChange = { textProblem = null },
                    onOnlyLine = { textProblem = null; textEdit = edit.copy(only = true) }) { text, look -> replaceText(edit, text, look) }
            }
        }

        signedForm?.let { go ->
            AlertDialog(
                onDismissRequest = { signedForm = null },
                title = { Text(tr("Change signed document?")) },
                text = { Text(tr("This document is digitally signed. Changing its form makes the signature invalid. Continue?")) },
                confirmButton = { Button(onClick = { signedForm = null; go() }) { Text(tr("Continue")) } },
                dismissButton = { TextButton(onClick = { signedForm = null }) { Text(tr("Cancel")) } },
            )
        }
        fieldSettings?.let { f ->
            key(f) {
                FieldDialog(f, pageBusy, fieldProblem, onDismiss = { if (!pageBusy) fieldSettings = null }, onChange = { fieldProblem = null }) { change ->
                    changeForm(inSettings = true) { from, out -> PdfStudio.changeFormField(from, out, f, change) }
                }
            }
        }

        if (ui.formOpen) {
            ModalBottomSheet(onDismissRequest = { ui.formOpen = false }) {
                // as they were when the sheet opened: someone else's entries must not wipe what is being typed
                val fields = remember { ui.formFields }
                FormSheet(fields, onCancel = { ui.formOpen = false }) { values ->
                    if (ui.isShared) scope.launch {
                        val several = withContext(Dispatchers.IO) { runCatching { FormFields.multiSelect(doc.file) }.getOrDefault(emptySet()) }
                        shared?.fill(values.mapValues { (name, v) ->
                            when {
                                fields.any { it.name == name && it.kind == FormFieldKind.CHECKBOX } -> FormValue.Checked(v == "true")
                                name in several -> FormValue.Choices(listOf(v).filter { it.isNotEmpty() })
                                else -> FormValue.Text(v)
                            }
                        })
                        ui.formOpen = false
                    } else scope.launch {
                        val out = File(workDir, "filled-${System.currentTimeMillis()}.pdf").also { it.parentFile?.mkdirs() }
                        val fields = withContext(Dispatchers.IO) {
                            PdfStudio.fillForm(file, values, out)
                            PdfStudio.readFormFields(out)
                        }
                        history.record(snapshot()); undoCount++
                        ui.filled = out; ui.formFields = fields; saved = false
                        ui.formOpen = false
                    }
                }
            }
        }

        if (ui.thumbsOpen && pageCount > 0) {
            ModalBottomSheet(onDismissRequest = { ui.thumbsOpen = false }) {
                var showOutline by remember { mutableStateOf(false) }
                fun go(page: Int, y: Double = 0.0) {
                    ui.thumbsOpen = false
                    val px = (y * (widthPx - with(density) { 24.dp.toPx() }) / geometries[page].width).toInt()
                    scope.launch { zoom = 1f; pan = androidx.compose.ui.geometry.Offset.Zero; listState.scrollToItem(page, px) }
                }
                if (ui.outline.isNotEmpty()) Row(Modifier.padding(horizontal = 16.dp)) {
                    FilterChip(!showOutline, { showOutline = false }, { Text(tr("Pages")) }, Modifier.padding(end = 8.dp))
                    FilterChip(showOutline, { showOutline = true }, { Text(tr("Outline")) })
                }
                if (!config.readOnly && config.compareEnabled) TextButton(onClick = { ui.thumbsOpen = false; pickCompare.launch(arrayOf("application/pdf")) }, Modifier.padding(horizontal = 8.dp)) {
                    Text(tr("Compare with another PDF…"))
                }
                if (config.conversionServer != null) Row(Modifier.padding(horizontal = 8.dp).horizontalScroll(rememberScrollState())) {
                    if (!config.readOnly && !ui.isShared) TextButton(onClick = {
                        ui.thumbsOpen = false
                        scope.launch {
                            val page = listState.firstVisibleItemIndex
                            // null: protected
                            val fields = withContext(Dispatchers.IO) { runCatching { if (Documents.isProtected(doc.original, doc.password)) null else FormFields.emptySignatures(file) }.getOrDefault(emptyList()) }
                            if (fields == null) note = tr("A password-protected PDF can't be signed.") else signing = page to fields
                        }
                    }) { Text(tr("Sign digitally…")) }
                    TextButton(onClick = { ui.thumbsOpen = false; checkingSignatures = true }) { Text(tr("Check signatures…")) }
                }
                if (showOutline && ui.outline.isNotEmpty()) OutlineList(ui.outline) { go(it.page!!, it.y ?: 0.0) }
                else Thumbnails(geometries, opened?.takeIf { it == file }, pageCount, listState.firstVisibleItemIndex, render,
                    editable = !config.readOnly && !ui.isShared && PdfPermission.ASSEMBLE in doc.permissions, busy = pageBusy, onEdit = { editPages(it) },
                    onBlank = { after -> addPages(after + 1) { out -> PageWriter.edit(file, out) { PageWriter.insertBlank(it, after + 1) }; emptyList<Annotation>() to 1 } },
                    onInsert = { after -> insertAt = after + 1; pickFile.launch(arrayOf("application/pdf", "image/*")) },
                    onExtract = if (config.secure) null else { page -> askPages = page }) { go(it) }
            }
        }
        LaunchedEffect(tool) { poly = null; form.selectedId = null; if (tool.changesFile) selection = null else if (tool != Tool.VIEW) { zoom = 1f; pan = androidx.compose.ui.geometry.Offset.Zero; selection = null } }
    }
    }
}

/** A mark's author, date, comment and review status; Delete and Done when the viewer is editable. */
@Composable
private fun MarkDetails(a: Annotation, editable: Boolean, onDone: (String?, ReviewStatus) -> Unit, onDelete: () -> Unit) {
    val tr = translator()
    var comment by remember(a.id) { mutableStateOf(a.comment.orEmpty()) }
    var status by remember(a.id) { mutableStateOf(a.status) }
    val date = remember(a.modifiedAt) { Annotation.parseIso(a.modifiedAt)?.let(tr::date).orEmpty() }
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 24.dp)) {
        Text(Editing.title(a, tr), style = MaterialTheme.typography.titleLarge)
        Text(listOf(a.author, date).filter { it.isNotBlank() }.joinToString(" · "), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (a.kind == AnnotationKind.FREETEXT && !a.text.isNullOrBlank())
            Text(a.text, style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(top = 12.dp))
        if (a.kind.isMeasurement && a.measure != null)
            Text(Measure.label(a), style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(top = 12.dp))
        Spacer(Modifier.size(12.dp))
        if (editable) {
            OutlinedTextField(value = comment, onValueChange = { comment = it }, label = { Text(tr("Comment")) }, modifier = Modifier.fillMaxWidth(), minLines = 2)
            Text(tr("Status"), style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 12.dp, bottom = 4.dp))
            Row(Modifier.horizontalScroll(rememberScrollState())) {
                ReviewStatus.entries.forEach { s ->
                    FilterChip(selected = status == s, onClick = { status = s },
                        label = { Text(tr(Editing.statusName(s))) }, modifier = Modifier.padding(end = 6.dp))
                }
            }
            Row(Modifier.fillMaxWidth().padding(top = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = onDelete) { Text(tr("Delete"), color = MaterialTheme.colorScheme.error) }
                Spacer(Modifier.weight(1f))
                Button(onClick = { onDone(comment, status) }) { Text(tr("Done")) }
            }
        } else {
            Text(a.comment?.takeIf { it.isNotBlank() } ?: tr("No comment"), style = MaterialTheme.typography.bodyLarge)
            if (a.status != ReviewStatus.NONE) Text("${tr("Status")}: ${tr(Editing.statusName(a.status))}", style = MaterialTheme.typography.bodySmall, modifier = Modifier.padding(top = 8.dp))
        }
    }
}

@Composable
private fun PasswordDialog(message: String, wrong: Boolean, onDismiss: () -> Unit, onDone: (String) -> Unit) {
    var value by remember { mutableStateOf("") }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(tr("Password")) },
        text = {
            Column {
                Text(message)
                OutlinedTextField(value = value, onValueChange = { value = it }, singleLine = true, isError = wrong,
                    label = { Text(tr("Password")) }, supportingText = { if (wrong) Text(tr("That password is not correct.")) },
                    visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
                    keyboardActions = KeyboardActions(onDone = { if (value.isNotEmpty()) onDone(value) }),
                    modifier = Modifier.fillMaxWidth().padding(top = 12.dp).focusRequester(focus))
            }
        },
        confirmButton = { Button(enabled = value.isNotEmpty(), onClick = { onDone(value) }) { Text(tr("Open")) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(tr("Cancel")) } },
    )
}

@Composable
private fun TextPromptDialog(tool: Tool, onDismiss: () -> Unit, onDone: (String) -> Unit) {
    var value by remember { mutableStateOf("") }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(if (tool == Tool.NOTE) tr("Note") else tr("Text")) },
        text = {
            OutlinedTextField(value = value, onValueChange = { value = it }, minLines = 2,
                placeholder = { Text(if (tool == Tool.NOTE) tr("Comment") else tr("Text on the page")) },
                modifier = Modifier.fillMaxWidth().focusRequester(focus))
        },
        confirmButton = { Button(enabled = value.isNotBlank(), onClick = { onDone(value) }) { Text(tr("Add")) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(tr("Cancel")) } },
    )
}

/** Without the usual growth of small targets to 48 dp, which would make the lines of a page overlap. */
private class ExactTargets(base: ViewConfiguration) : ViewConfiguration by base {
    override val minimumTouchTargetSize get() = androidx.compose.ui.unit.DpSize.Zero
}

/** An outline around a paragraph of the page's own text; a button for TalkBack, taps are taken by the page. [px]: pixels per page unit. */
@Composable
private fun TextOutline(block: EditableBlock, g: PageGeometry, px: Double, onClick: () -> Unit) {
    val tr = translator()
    val b = Editing.bounds(block.quad, g)
    val free = block.locked == null
    with(LocalDensity.current) {
        Box(Modifier.offset { IntOffset((b.x * px).toInt(), (b.y * px).toInt()) }.size((b.w * px).toFloat().toDp(), (b.h * px).toFloat().toDp())
            .background(if (free) Color(0x141F6FEB) else Color.Transparent)
            .border(1.dp, if (free) Color(0xFF1F6FEB) else Color(0x66808080))
            .semantics { contentDescription = Editing.outlineLabel(block, tr); role = Role.Button; onClick { onClick(); true } })
    }
}

/** The text of a paragraph with its size, colour and font, or of one line. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TextDialog(edit: TextEdit, saving: Boolean, problem: String?, onDismiss: () -> Unit, onChange: () -> Unit, onOnlyLine: () -> Unit, onDone: (String, TextLook) -> Unit) {
    val tr = translator()
    val block = edit.block
    val many = !edit.only && edit.lines.size > 1
    val was = if (edit.only) edit.at.text else block.text; val rtl = if (edit.only) edit.at.rtl else block.rtl
    var value by remember { mutableStateOf(androidx.compose.ui.text.input.TextFieldValue(was, androidx.compose.ui.text.TextRange(was.length))) }
    var draft by remember { mutableStateOf(LookDraft(block)) }
    fun set(d: LookDraft) { draft = d; onChange() }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    val changed = value.text != was || draft.look != TextLook()
    fun save() { if (!draft.sizeValid || saving) return; if (changed) onDone(value.text, draft.look) else onDismiss() }
    AlertDialog(
        onDismissRequest = onDismiss,
        // the buttons stay above the keyboard
        modifier = Modifier.imePadding(), properties = DialogProperties(decorFitsSystemWindows = false),
        title = { Text(tr("Edit text")) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                OutlinedTextField(value = value, onValueChange = { if (it.text != value.text) onChange(); value = it }, singleLine = !many, maxLines = if (many) 8 else 1, enabled = !saving, isError = problem != null,
                    label = { Text(if (many) tr("Text of the paragraph") else tr("Text of the line")) },
                    supportingText = { if (problem != null) Text(problem, Modifier.semantics { liveRegion = LiveRegionMode.Polite }) else if (saving) Text(tr("Saving…")) },
                    keyboardOptions = if (many) KeyboardOptions.Default else KeyboardOptions(imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { save() }),
                    // the text goes the way it goes on the page, whatever its first word is; without this, the way of the app
                    textStyle = LocalTextStyle.current.copy(textDirection = if (rtl) TextDirection.Rtl else TextDirection.Ltr),
                    modifier = Modifier.fillMaxWidth().focusRequester(focus))
                FlowRow {
                    TextButton(enabled = !saving, onClick = { onDone("", TextLook()) }) { Text(if (many) tr("Delete paragraph") else tr("Delete line"), color = MaterialTheme.colorScheme.error) }
                    if (many) TextButton(enabled = !saving, onClick = onOnlyLine) { Text(tr("Only this line")) }
                }
                if (!edit.only) {
                    FlowRow(itemVerticalAlignment = Alignment.CenterVertically) {
                        OutlinedTextField(value = draft.size, onValueChange = { set(draft.copy(size = it)) }, singleLine = true, enabled = !saving, isError = !draft.sizeValid, label = { Text(tr("Size")) },
                            supportingText = if (draft.sizeValid) null else ({ Text(tr("2 to 200")) }),
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal, imeAction = ImeAction.Done), modifier = Modifier.padding(end = 8.dp).width(96.dp))
                        FilterChip(selected = draft.bold, enabled = !saving, onClick = { set(draft.copy(bold = !draft.bold)) }, label = { Text(tr("Bold")) }, modifier = Modifier.padding(end = 6.dp))
                        FilterChip(selected = draft.italic, enabled = !saving, onClick = { set(draft.copy(italic = !draft.italic)) }, label = { Text(tr("Italic")) })
                    }
                    Text(tr("Font"), Modifier.padding(top = 8.dp), style = MaterialTheme.typography.labelLarge)
                    FlowRow {
                        for ((family, name) in LookDraft.FAMILIES) FilterChip(selected = draft.family == family, enabled = !saving, onClick = { set(draft.copy(family = family)) }, label = { Text(tr(name)) },
                            modifier = Modifier.padding(end = 6.dp).semantics { contentDescription = tr("Font: {name}", "name" to tr(name)) })
                    }
                    Text(tr("Colour"), Modifier.padding(top = 8.dp, bottom = 4.dp), style = MaterialTheme.typography.labelLarge)
                    FlowRow {
                        for ((hex, name) in draft.colors) {
                            val on = hex == draft.color
                            Box(Modifier.size(44.dp).clickable(enabled = !saving, role = Role.RadioButton) { set(draft.copy(color = hex)) }.semantics { contentDescription = tr("Colour: {name}", "name" to tr(name)); selected = on },
                                contentAlignment = Alignment.Center) {
                                Box(Modifier.size(if (on) 32.dp else 26.dp).clip(CircleShape).background(Color(android.graphics.Color.parseColor(hex)))
                                    .border(if (on) 3.dp else 1.dp, if (on) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outline, CircleShape))
                            }
                        }
                    }
                }
            }
        },
        confirmButton = { Button(enabled = !saving && changed && draft.sizeValid, onClick = { save() }) { Text(tr("Save text")) } },
        dismissButton = { TextButton(enabled = !saving, onClick = onDismiss) { Text(tr("Cancel")) } },
    )
}

/** Every fillable field with an editor for its kind; Apply fills them all at once. */
@Composable
private fun FormSheet(fields: List<FormField>, onCancel: () -> Unit, onApply: (Map<String, String>) -> Unit) {
    val values = remember(fields) { mutableStateMapOf<String, String>().apply { fields.forEach { put(it.name, it.value) } } }
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 24.dp)) {
        Text(tr("Form"), style = MaterialTheme.typography.titleLarge)
        LazyColumn(Modifier.fillMaxWidth().heightIn(max = 460.dp).padding(vertical = 8.dp)) {
            items(fields.size) { i ->
                val f = fields[i]
                val label = f.name.substringAfterLast('.') + if (f.required) " *" else ""
                Column(Modifier.fillMaxWidth().padding(vertical = 6.dp)) {
                    when (f.kind) {
                        FormFieldKind.TEXT -> OutlinedTextField(
                            value = values[f.name].orEmpty(), enabled = !f.readOnly, label = { Text(label) },
                            onValueChange = { v -> values[f.name] = f.maxLength?.let { v.take(it) } ?: v },
                            singleLine = !f.multiline, modifier = Modifier.fillMaxWidth(),
                        )
                        FormFieldKind.CHECKBOX -> Row(verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(checked = values[f.name] == "true", enabled = !f.readOnly, onCheckedChange = { values[f.name] = it.toString() })
                            Text(label)
                        }
                        FormFieldKind.RADIO, FormFieldKind.DROPDOWN, FormFieldKind.LIST -> {
                            Text(label, style = MaterialTheme.typography.labelLarge)
                            Row(Modifier.horizontalScroll(rememberScrollState()).padding(top = 4.dp)) {
                                f.options.forEachIndexed { j, opt ->
                                    FilterChip(selected = values[f.name] == opt, enabled = !f.readOnly,
                                        onClick = { values[f.name] = if (values[f.name] == opt && f.kind != FormFieldKind.DROPDOWN) "" else opt },
                                        label = { Text(f.optionLabels.getOrElse(j) { opt }) }, modifier = Modifier.padding(end = 6.dp))
                                }
                            }
                        }
                    }
                }
            }
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Spacer(Modifier.weight(1f))
            TextButton(onClick = onCancel) { Text(tr("Cancel")) }
            Button(onClick = { onApply(fields.filter { !it.readOnly && values[it.name] != it.value }.associate { it.name to values[it.name].orEmpty() }) }) { Text(tr("Apply")) }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SearchBar(ui: ViewerUi) {
    val tr = translator()
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    TopAppBar(
        navigationIcon = { TextButton(onClick = { ui.searchOpen = false; ui.query = "" }) { Text("✕", Modifier.semantics { contentDescription = tr("Close") }) } },
        title = {
            TextField(
                value = ui.query, onValueChange = { ui.query = it }, singleLine = true,
                placeholder = { Text(tr("Search document")) },
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { ui.step(1) }),
                colors = TextFieldDefaults.colors(
                    focusedContainerColor = Color.Transparent, unfocusedContainerColor = Color.Transparent,
                    focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent,
                ),
                modifier = Modifier.fillMaxWidth().focusRequester(focus),
            )
        },
        actions = {
            val label = when {
                ui.pageText == null -> tr("Indexing…")
                ui.query.isBlank() -> ""
                ui.hits.isEmpty() -> tr("0 results")
                else -> "${ui.current + 1} / ${ui.hits.size}"
            }
            Text(label, style = MaterialTheme.typography.labelMedium, maxLines = 1)
            if (ui.canRecognize && ui.hits.isEmpty()) TextButton(onClick = { ui.recognizeOpen = true }) { Text(tr("Read scans…"), maxLines = 1) }
            TextButton(enabled = ui.hits.isNotEmpty(), onClick = { ui.step(-1) }) { Text("‹", Modifier.semantics { contentDescription = tr("Previous result") }) }
            TextButton(enabled = ui.hits.isNotEmpty(), onClick = { ui.step(1) }) { Text("›", Modifier.semantics { contentDescription = tr("Next result") }) }
        },
    )
}

/**
 * Page thumbnails; bitmaps are rendered once per file and kept in a small LRU cache. Read-only: tap to jump. Editable:
 * tap to pick a page, then Go to, Rotate, Move up, Move down, Delete, add a blank page or a file after it, or Extract.
 */
@Composable
private fun Thumbnails(
    geometries: List<PageGeometry>, file: File?, pageCount: Int, currentPage: Int, render: suspend (Int, Int) -> Bitmap?,
    editable: Boolean, busy: Boolean, onEdit: (PageOp) -> Unit, onBlank: (Int) -> Unit, onInsert: (Int) -> Unit, onExtract: ((Int) -> Unit)?,
    onPick: (Int) -> Unit,
) {
    val cache = remember(file, geometries) { LruCache<Int, Bitmap>(48) }
    val widthPx = with(LocalDensity.current) { 104.dp.roundToPx() }
    var picked by remember { mutableStateOf(currentPage) }
    val sel = picked.coerceIn(0, maxOf(0, pageCount - 1))
    Column(Modifier.fillMaxWidth()) {
        if (editable) {
            FlowRow(Modifier.fillMaxWidth().padding(horizontal = 8.dp), itemVerticalAlignment = Alignment.CenterVertically) {
                Text(tr("Page {n}", "n" to sel + 1), style = MaterialTheme.typography.titleSmall, modifier = Modifier.padding(horizontal = 8.dp))
                TextButton(onClick = { onPick(sel) }) { Text(tr("Go to"), maxLines = 1) }
                TextButton(enabled = !busy, onClick = { onEdit(PageOp.Rotate(sel)) }) { Text(tr("Rotate"), maxLines = 1) }
                TextButton(enabled = !busy && sel > 0, onClick = { onEdit(PageOp.Move(sel, sel - 1)); picked = sel - 1 }) { Text(tr("Move up"), maxLines = 1) }
                TextButton(enabled = !busy && sel < pageCount - 1, onClick = { onEdit(PageOp.Move(sel, sel + 1)); picked = sel + 1 }) { Text(tr("Move down"), maxLines = 1) }
                TextButton(enabled = !busy && pageCount > 1, onClick = { onEdit(PageOp.Delete(sel)); picked = minOf(sel, pageCount - 2) }) {
                    Text(tr("Delete"), color = if (pageCount > 1) MaterialTheme.colorScheme.error else Color.Unspecified, maxLines = 1)
                }
            }
            FlowRow(Modifier.fillMaxWidth().padding(horizontal = 8.dp), itemVerticalAlignment = Alignment.CenterVertically) {
                TextButton(enabled = !busy, onClick = { onBlank(sel) }) { Text(tr("Blank page after"), maxLines = 1) }
                TextButton(enabled = !busy, onClick = { onInsert(sel) }) { Text(tr("Insert file after…"), maxLines = 1) }
                if (onExtract != null) TextButton(enabled = !busy, onClick = { onExtract(sel) }) { Text(tr("Extract…"), maxLines = 1) }
            }
        }
        LazyVerticalGrid(
            columns = GridCells.Adaptive(104.dp), state = rememberLazyGridState(initialFirstVisibleItemIndex = currentPage),
            contentPadding = PaddingValues(12.dp), modifier = Modifier.fillMaxWidth().heightIn(max = 520.dp),
        ) {
            items(pageCount) { index ->
                val g = geometries[index]
                val bitmap by produceState(cache.get(index), index, file, cache) {
                    // after a page change the old picture stays until the new file is open, then this runs again
                    if (file != null) value = cache.get(index) ?: render(index, widthPx)?.also { cache.put(index, it) }
                }
                val marked = if (editable) index == sel else index == currentPage
                Column(Modifier.padding(6.dp).clickable { if (editable) picked = index else onPick(index) }, horizontalAlignment = Alignment.CenterHorizontally) {
                    Box(Modifier.fillMaxWidth().aspectRatio((g.width / g.height).toFloat()).background(Color.White)
                        .border(if (marked) 3.dp else 1.dp, if (marked) MaterialTheme.colorScheme.primary else Color(0x22000000))) {
                        bitmap?.let { androidx.compose.foundation.Image(it.asImageBitmap(), tr("Page {n}", "n" to index + 1), Modifier.fillMaxSize()) }
                    }
                    Text("${index + 1}", style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(top = 4.dp))
                }
            }
        }
    }
}

/** The document's outline; an entry that leads to a page can be tapped. */
@Composable
private fun OutlineList(entries: List<OutlineEntry>, onPick: (OutlineEntry) -> Unit) {
    LazyColumn(Modifier.fillMaxWidth().heightIn(max = 520.dp).padding(vertical = 8.dp)) {
        items(entries.size) { i ->
            val e = entries[i]
            Row(Modifier.fillMaxWidth().then(if (e.page != null) Modifier.clickable { onPick(e) } else Modifier)
                .padding(start = (20 + 16 * minOf(e.level, 6)).dp, end = 20.dp).heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(e.title, Modifier.weight(1f), style = if (e.level == 0) MaterialTheme.typography.titleSmall else MaterialTheme.typography.bodyMedium)
                if (e.page != null) Text("${e.page + 1}", Modifier.padding(start = 12.dp), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

/** Asks for the document's languages before it is sent to the server for text recognition. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RecognizeDialog(server: String, onDismiss: () -> Unit, onDone: (List<String>) -> Unit) {
    val tr = translator()
    var problem by remember { mutableStateOf<String?>(null) }
    var languages by remember { mutableStateOf<List<String>?>(null) }
    var chosen by remember { mutableStateOf(setOf<String>()) }
    var all by remember { mutableStateOf(false) }
    LaunchedEffect(server) {
        withContext(Dispatchers.IO) { runCatching { PdfStudioServer(server).health() } }.onSuccess { h ->
            if (!h.ocr) { problem = tr("This server has no text recognition installed."); return@onSuccess }
            val device = runCatching { java.util.Locale.getDefault().isO3Language }.getOrDefault("")
            languages = h.ocrLanguages.filter { it != "osd" }.sortedBy { l -> PdfStudioServer.LANGUAGE_NAMES.keys.indexOf(l).let { if (it < 0) 999 else it } }
            chosen = setOf("eng", device).filter { it in h.ocrLanguages }.toSet()
        }.onFailure { problem = tr.error(it) }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(tr("Read scanned pages")) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text(problem ?: tr("The document is sent to the PDF Studio server. Scanned pages get text you can search. Pages that already have text stay as they are."))
                if (problem == null) {
                    Text(tr("Document languages"), style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 12.dp))
                    val list = languages
                    if (list == null) CircularProgressIndicator(Modifier.padding(12.dp)) else {
                        val shown = list.filter { all || it in PdfStudioServer.LANGUAGE_NAMES || it in chosen }
                        FlowRow { shown.forEach { l ->
                            FilterChip(l in chosen, { chosen = if (l in chosen) chosen - l else chosen + l }, { Text(tr.languageName(l)) }, Modifier.padding(end = 6.dp))
                        } }
                        if (shown.size < list.size) TextButton(onClick = { all = true }) { Text(tr("Show all {n} languages", "n" to list.size)) }
                    }
                }
            }
        },
        confirmButton = { if (problem == null) Button(enabled = chosen.isNotEmpty(), onClick = { onDone(chosen.toList()) }) { Text(tr("Start")) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(if (problem == null) tr("Cancel") else tr("Close")) } },
    )
}

/** Asks which pages go in a new PDF. */
@Composable
private fun ExtractDialog(page: Int, pageCount: Int, onDismiss: () -> Unit, onDone: (List<Int>) -> Unit) {
    var value by remember { mutableStateOf("${page + 1}") }
    val pages = PageEdits.parsePages(value, pageCount)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(tr("Extract pages")) },
        text = {
            Column {
                Text(tr("The pages are saved as a new PDF with their marks. This document stays as it is."))
                OutlinedTextField(value, { value = it }, singleLine = true, isError = pages == null, label = { Text(tr("Pages")) },
                    supportingText = { Text(tr("For example 1-3, 5. This document has {n}.", "n" to pageCount)) }, modifier = Modifier.fillMaxWidth().padding(top = 12.dp))
            }
        },
        confirmButton = { Button(enabled = pages != null, onClick = { onDone(pages!!) }) { Text(tr("Save as…")) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(tr("Cancel")) } },
    )
}

/** The round handle under one end of a text selection; dragging it moves that end. [px] is pixels per page unit. */
@Composable
private fun SelectionHandle(text: PageText, start: Int, end: Int, first: Boolean, px: Double, onDrag: (Pt) -> Unit) {
    val at = text.edge(start, end, first) ?: return
    val tr = translator()
    val density = LocalDensity.current
    val size = 44.dp
    val wide = with(density) { size.toPx() }
    // the two handles hang outwards, so they stay apart under a short word
    val left = first != text.rightToLeft(start, end)
    val color = MaterialTheme.colorScheme.primary
    val now = androidx.compose.runtime.rememberUpdatedState(at)
    val drag = androidx.compose.runtime.rememberUpdatedState(onDrag)
    // the touch area is larger than the dot, and its top is at the text's bottom so the finger doesn't cover the line
    Box(Modifier.offset { IntOffset((at.x * px - if (left) wide else 0f).toInt(), (at.y * px).toInt()) }.size(size)
        .semantics { contentDescription = if (first) tr("Start of the selection") else tr("End of the selection") }
        .pointerInput(text, first, px) {
            var from = Pt(0.0, 0.0); var moved = androidx.compose.ui.geometry.Offset.Zero
            detectDragGestures(onDragStart = { from = now.value; moved = androidx.compose.ui.geometry.Offset.Zero }) { change, by ->
                change.consume(); moved += by
                // aim inside the line above the handle, not at its bottom edge
                drag.value(Pt(from.x + moved.x / px, from.y - 5 + moved.y / px))
            }
        }) {
        Canvas(Modifier.fillMaxSize()) { 
            val r = 9.dp.toPx()
            val x = if (left) wide - r else r
            drawCircle(color, r, androidx.compose.ui.geometry.Offset(x, r))
            drawRect(color, androidx.compose.ui.geometry.Offset(if (left) x else 0f, 0f), androidx.compose.ui.geometry.Size(r, r)) // the corner at the text
        }
    }
}

/** The drawing scale for new measurements: "paper value + unit = real value + unit", and decimals. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ScaleDialog(initial: ScaleSetting, onDismiss: () -> Unit, onDone: (ScaleSetting) -> Unit) {
    fun fmt(v: Double) = if (v % 1.0 == 0.0) v.toLong().toString() else v.toString()
    var paper by remember { mutableStateOf(fmt(initial.paperValue)) }
    var world by remember { mutableStateOf(fmt(initial.worldValue)) }
    var paperUnit by remember { mutableStateOf(initial.paperUnit) }
    var worldUnit by remember { mutableStateOf(initial.worldUnit) }
    var precision by remember { mutableStateOf(initial.precision) }
    val p = paper.replace(',', '.').toDoubleOrNull()?.takeIf { it > 0 }
    val w = world.replace(',', '.').toDoubleOrNull()?.takeIf { it > 0 }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(tr("Scale")) },
        text = {
            Column {
                Text(tr("On the page"), style = MaterialTheme.typography.labelLarge)
                OutlinedTextField(paper, { paper = it }, singleLine = true, isError = p == null, modifier = Modifier.fillMaxWidth(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal))
                FlowRow { Measure.PAPER_UNITS.keys.forEach { u -> FilterChip(paperUnit == u, { paperUnit = u }, { Text(u) }, Modifier.padding(end = 6.dp)) } }
                Text(tr("In the real world"), style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 8.dp))
                OutlinedTextField(world, { world = it }, singleLine = true, isError = w == null, modifier = Modifier.fillMaxWidth(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal))
                FlowRow { Measure.WORLD_UNITS.forEach { u -> FilterChip(worldUnit == u, { worldUnit = u }, { Text(u) }, Modifier.padding(end = 6.dp)) } }
                Text(tr("Decimals"), style = MaterialTheme.typography.labelLarge, modifier = Modifier.padding(top = 8.dp))
                Row { (0..4).forEach { d -> FilterChip(precision == d, { precision = d }, { Text("$d") }, Modifier.padding(end = 6.dp)) } }
            }
        },
        confirmButton = {
            Button(enabled = p != null && w != null, onClick = { onDone(ScaleSetting(p!!, paperUnit, w!!, worldUnit, precision)) }) { Text(tr("Set")) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(tr("Cancel")) } },
    )
}

/** The run of non-whitespace characters around [i] as `start until end`. */
private fun wordAround(s: String, i: Int): Pair<Int, Int> {
    if (s[i].isWhitespace()) return i to i + 1
    var a = i; var b = i + 1
    while (a > 0 && !s[a - 1].isWhitespace()) a--
    while (b < s.length && !s[b].isWhitespace()) b++
    return a to b
}

private fun textMarkup(kind: AnnotationKind, page: Int, rects: List<com.pdfstudio.sdk.Box>, author: String, color: String): Annotation? {
    if (rects.isEmpty()) return null
    return if (kind == AnnotationKind.HIGHLIGHT) Annotation(page = page, kind = kind, color = "#ffd84d", opacity = 0.45, strokeWidth = 0.0, rects = rects, author = author)
    else Annotation(page = page, kind = kind, color = color, strokeWidth = 1.5, rects = rects, author = author)
}

