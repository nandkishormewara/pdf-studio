package com.pdfstudio.sdk.sharing

import android.os.Handler
import android.os.Looper
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.io.Serializable
import java.net.URI
import java.net.URLDecoder
import java.util.concurrent.TimeUnit

/**
 * A link to a shared document, as the web app makes it: `https://…/#share=<document>.<key>`. Open it with
 * `PdfStudioViewer.openShared`.
 *
 * [server] is the PDF Studio server the document is on. It is null when the link doesn't say: it is then the server your
 * app uses.
 */
class SharedDocumentLink private constructor(val room: String, val key: String, val server: String?) : Serializable {
    companion object {
        private val ROOM = Regex("[A-Za-z0-9_-]{16,64}")
        private val KEY = Regex("[A-Za-z0-9_-]{16,128}")

        /** The link in [text], or null when it is not one. */
        @JvmStatic fun parse(text: String): SharedDocumentLink? {
            val hash = text.trim().substringAfter('#', "")
            val items = hash.split('&').mapNotNull { p ->
                runCatching { p.substringBefore('=') to URLDecoder.decode(p.substringAfter('=', "").replace("+", "%2B"), "UTF-8") }.getOrNull()
            }
            val parts = items.firstOrNull { it.first == "share" }?.second?.split('.') ?: return null
            if (parts.size != 2 || !ROOM.matches(parts[0]) || !KEY.matches(parts[1])) return null
            val server = items.firstOrNull { it.first == "server" }?.second?.ifEmpty { null }
            if (server != null && host(server) == null) return null
            return SharedDocumentLink(parts[0], parts[1], server?.trimEnd('/'))
        }

        /** Host and port of an http(s) address, for showing and comparing; null for anything else. */
        internal fun host(url: String): String? = runCatching {
            val u = URI(url.trim())
            if (u.scheme?.lowercase() !in listOf("http", "https") || u.host.isNullOrEmpty()) null else u.host.lowercase() + if (u.port > 0) ":${u.port}" else ""
        }.getOrNull()

        internal fun sameServer(a: String, b: String?) = b != null && host(a) == host(b) && a.trim().substringBefore(':').equals(b.trim().substringBefore(':'), ignoreCase = true)
    }
}

/** A WebSocket whose callbacks arrive through [post] (the main thread, in the app). */
internal class WebSocketConnection(private val url: String, private val post: (() -> Unit) -> Unit = { Handler(Looper.getMainLooper()).post(it) }) : ShareSocket {
    private var socket: WebSocket? = null
    private var closed = false
    private var onClose: () -> Unit = {}

    override fun start(onOpen: () -> Unit, onText: (String) -> Unit, onClose: () -> Unit) {
        this.onClose = onClose
        socket = CLIENT.newWebSocket(Request.Builder().url(url).build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) = post { if (!closed) onOpen() }
            override fun onMessage(webSocket: WebSocket, text: String) = post { if (!closed) onText(text) }
            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) = post { end() }
            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) = post { end() }
            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) = post { end() }
        })
    }

    override fun send(text: String) {
        // false: more is waiting than OkHttp keeps, so the connection is far too slow or gone
        if (!closed && socket?.send(text) == false) post { end() }
    }

    override fun close() {
        if (closed) return
        closed = true
        socket?.close(1000, null)
    }

    private fun end() {
        if (closed) return
        close()
        onClose()
    }

    private companion object {
        val CLIENT by lazy { OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS).readTimeout(0, TimeUnit.SECONDS).build() }
    }
}
