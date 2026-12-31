package com.pdfstudio.sdk.viewer

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import com.pdfstudio.sdk.sharing.SharedDocumentLink
import java.io.Serializable

/**
 * Viewer options. Defaults reproduce the read-only PDFTron `ViewerConfig` used by a typical app
 * (documentEditingEnabled=false, no annotation/edit/forms toolbars, no save-copy, page indicator on).
 */
data class ViewerConfig(
    val title: String? = null,
    /** false enables the markup tools (pen, highlighter, shapes, arrows, text, notes), comments and a Save action. */
    val readOnly: Boolean = true,
    val showPageIndicator: Boolean = true,
    /** XFDF layers drawn on top of the document (e.g. reviewer markup) without modifying the file. */
    val xfdfLayers: List<String> = emptyList(),
    /** Blocks screenshots / screen recording (FLAG_SECURE). */
    val secure: Boolean = false,
    /** Extension hint when the URI doesn't carry one (e.g. `viewer/stream?token=`): "pdf", "png", … */
    val extensionHint: String? = null,
    /** Extra HTTP headers for http(s) URIs (e.g. Authorization). */
    val headers: Map<String, String> = emptyMap(),
    /** Max download size for http(s) URIs. */
    val maxDownloadBytes: Long = 50L * 1024 * 1024,
    /** Optional PDF Studio server: converts Office files (docx/pptx/xlsx…) for display, recognises text on scanned pages (offered in the search bar), applies redaction marks, and signs documents or checks their signatures (offered in the Pages sheet). */
    val conversionServer: String? = null,
    val author: String = "Me",
    /** Search in the top bar (PDFTron `DocumentActivity` default). Text is indexed once, in the background. */
    val searchEnabled: Boolean = true,
    /** Page thumbnails sheet, tap to jump (PDFTron `DocumentActivity` default). */
    val thumbnailsEnabled: Boolean = true,
    /** With `readOnly = false`: long-press-drag selects text to highlight, underline or strike out. */
    val textMarkupEnabled: Boolean = true,
    /** With `readOnly = false`: a Form button to fill the file's form fields (shown only when it has some). */
    val formsEnabled: Boolean = true,
    /** With `readOnly = false`: "Compare with another PDF…" in the Pages sheet. */
    val compareEnabled: Boolean = true,
    /** With `readOnly = false`: an Edit text tool that changes the text already on the page. */
    val textEditingEnabled: Boolean = true,
    /** With `readOnly = false`: a Build a form tool that adds form fields and changes the ones in the file. */
    val formBuildingEnabled: Boolean = true,
    /** Password for a protected PDF. Without it (or if it is wrong) the viewer asks. */
    val password: String? = null,
    /** Language of the viewer's own texts as a BCP 47 tag, for example "de" or "pt-BR". null follows the app, which follows the device. */
    val language: String? = null,
) : Serializable

object PdfStudioViewer {
    internal const val EXTRA_URI = "com.pdfstudio.viewer.URI"
    internal const val EXTRA_CONFIG = "com.pdfstudio.viewer.CONFIG"
    internal const val EXTRA_LINK = "com.pdfstudio.viewer.LINK"
    internal const val EXTRA_NAME = "com.pdfstudio.viewer.NAME"
    internal const val EXTRA_SERVER = "com.pdfstudio.viewer.SERVER"

    /** Result extra (when `readOnly = false` and the user saved): URI of the annotated copy. */
    const val RESULT_SAVED_URI = "com.pdfstudio.viewer.SAVED_URI"

    /** Drop-in for `DocumentActivity.openDocument(context, uri, config)`. */
    fun open(context: Context, uri: Uri, config: ViewerConfig = ViewerConfig()) {
        context.startActivity(createIntent(context, uri, config).apply { if (context !is Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) })
    }

    /** For `startActivityForResult` / ActivityResult APIs. */
    fun createIntent(context: Context, uri: Uri, config: ViewerConfig = ViewerConfig()): Intent =
        Intent(context, PdfStudioViewerActivity::class.java).putExtra(EXTRA_URI, uri).putExtra(EXTRA_CONFIG, config)

    /**
     * Opens a document from a sharing link, with everyone's marks and form entries as they are made. An editing link
     * lets the user mark it up, a viewing link only shows it.
     *
     * [name] is what the others see; without it the user is asked. [server] is used for links that don't say which PDF
     * Studio server they belong to; before opening a document from any other server the user is asked.
     */
    fun openShared(context: Context, link: SharedDocumentLink, name: String? = null, server: String? = null, config: ViewerConfig = ViewerConfig(readOnly = false)) {
        context.startActivity(createSharedIntent(context, link, name, server, config).apply { if (context !is Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) })
    }

    /** For `startActivityForResult` / ActivityResult APIs. */
    fun createSharedIntent(context: Context, link: SharedDocumentLink, name: String? = null, server: String? = null, config: ViewerConfig = ViewerConfig(readOnly = false)): Intent =
        Intent(context, PdfStudioViewerActivity::class.java).putExtra(EXTRA_LINK, link).putExtra(EXTRA_NAME, name).putExtra(EXTRA_SERVER, server).putExtra(EXTRA_CONFIG, config)
}
