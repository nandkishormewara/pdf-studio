package com.pdfstudio.sdk

import com.pdfstudio.sdk.sharing.SharedDocumentLink
import com.pdfstudio.sdk.viewer.UserText
import com.pdfstudio.sdk.viewer.trKey
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonPrimitive
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID

/** An error answer from the server ([status] is its HTTP code), or a server that can't be reached. */
class PdfStudioServerException(message: String, val status: Int? = null) : IOException(message) {
    /** The message with its values apart, to show it translated. */
    @Transient internal var text: UserText? = null
        private set

    internal constructor(text: UserText, status: Int? = null) : this(text.toString(), status) { this.text = text }
}

/**
 * Client for the PDF Studio processing server (`server/`), the counterpart of the web SDK's `PdfServer`. Calls block: use a
 * background thread.
 */
class PdfStudioServer(baseUrl: String) {
    private val base = baseUrl.trimEnd('/')

    /** What the server can do. */
    data class Health(val version: String, val convert: Boolean, val ocr: Boolean, val ocrLanguages: List<String>, val sign: Boolean = false)

    /** Pages (0-based) that got a text layer, and pages left as they were. */
    data class OcrReport(val ocrPages: List<Int>, val skippedPages: List<Int>)

    /**
     * What to remove from [page] (0-based): rectangles `[x1, y1, x2, y2]` in PDF user space (from the bottom left corner), and
     * exact words near a rectangle, whose letters the server finds itself.
     */
    data class RedactRegion(val page: Int, val rects: List<List<Double>>, val texts: List<RedactText> = emptyList())
    data class RedactText(val text: String, val near: List<Double>)

    /** What `/redact` did: the redacted pages (0-based), the number of areas, annotations removed with them, and hidden information cleaned. */
    data class RedactReport(val pages: List<Int>, val regions: Int, val annotationsRemoved: Int, val sanitized: List<String>, val ocrPages: List<Int>)

    /** `GET /health`. */
    fun health(timeoutMs: Int = 4_000): Health {
        val conn = (URL("$base/health").openConnection() as HttpURLConnection).apply { connectTimeout = timeoutMs; readTimeout = timeoutMs }
        val text = answer(conn) { it.inputStream.use { s -> s.readBytes().decodeToString() } }
        return runCatching {
            val o = Json.parseToJsonElement(text) as JsonObject
            val f = o["features"] as JsonObject
            Health(o["version"]?.jsonPrimitive?.contentOrNull.orEmpty(), f["convert"]?.jsonPrimitive?.booleanOrNull ?: false, f["ocr"]?.jsonPrimitive?.booleanOrNull ?: false,
                (o["ocrLanguages"] as? JsonArray).orEmpty().mapNotNull { it.jsonPrimitive.contentOrNull }, f["sign"]?.jsonPrimitive?.booleanOrNull ?: false)
        }.getOrElse { throw PdfStudioServerException(UserText(trKey("Not a PDF Studio server: {server}"), "server" to base)) }
    }

    /** `POST /convert`: an Office document as a PDF. */
    fun convert(source: File, extension: String, output: File) {
        post("convert", source, "document.$extension", "application/octet-stream", emptyMap(), 180_000, output)
    }

    /**
     * `POST /ocr`: a copy of [source] whose scanned pages have a hidden text layer, so they can be searched and copied from.
     * [languages] are Tesseract codes ("eng", "hin"); pages that have text are left alone unless [force].
     */
    fun recognizeText(source: File, output: File, languages: List<String> = listOf("eng"), pages: List<Int>? = null, force: Boolean = false): OcrReport {
        val fields = buildMap {
            put("languages", languages.joinToString("+"))
            pages?.let { put("pages", it.joinToString(",", "[", "]")) }
            if (force) put("force", "true")
        }
        val report = post("ocr", source, "doc.pdf", "application/pdf", fields, 600_000, output)
        fun list(key: String) = (report?.get(key) as? JsonArray).orEmpty().map { (it as JsonPrimitive).int }
        return OcrReport(list("ocrPages"), list("skippedPages"))
    }

    /**
     * `POST /redact`: a copy of [source] without the content under [regions]; a page where the rest can't be kept as it is becomes a picture. [sanitize]
     * also removes metadata, scripts, attachments and other hidden information. [ocrLanguages] make the rest of those pages
     * searchable again. Send a file without redaction annotations; [PdfStudio.applyRedactions] does that.
     */
    fun redact(source: File, output: File, regions: List<RedactRegion>, sanitize: Boolean = true, ocrLanguages: List<String> = emptyList()): RedactReport {
        val fields = buildMap {
            put("regions", regionsJson(regions))
            put("sanitize", sanitize.toString())
            if (ocrLanguages.isNotEmpty()) put("ocr_languages", ocrLanguages.joinToString("+"))
        }
        val report = post("redact", source, "doc.pdf", "application/pdf", fields, 600_000, output)
        fun list(key: String) = (report?.get(key) as? JsonArray).orEmpty().map { it as JsonPrimitive }
        fun count(key: String) = (report?.get(key) as? JsonPrimitive)?.int ?: 0
        return RedactReport(list("pages").map { it.int }, count("regions"), count("annotationsRemoved"), list("sanitized").map { it.content }, list("ocrPages").map { it.int })
    }

    /**
     * How to sign. [signerName] is shown in the signature's box; the certificate says who really signed. [fieldName] is an empty
     * signature field; without it a new one is made on [page] (0-based) at [box], `[x1, y1, x2, y2]` in PDF user space, or an
     * invisible one when there is no box. [image] is a PNG of the handwritten signature. [certify] locks the document:
     * afterwards only form filling is allowed.
     */
    class SignOptions(val signerName: String? = null, val reason: String? = null, val location: String? = null, val fieldName: String? = null,
        val page: Int = 0, val box: List<Double>? = null, val image: ByteArray? = null, val certify: Boolean = false)

    /** Whose certificate signed, and whether it is the server's own test certificate, which other readers don't trust. */
    data class SignReport(val signer: String, val development: Boolean)

    /** `POST /sign`: a copy of [source] with a digital signature (PAdES) by the server's certificate. Earlier signatures stay valid. */
    fun sign(source: File, output: File, options: SignOptions = SignOptions()): SignReport {
        val fields = buildMap {
            for ((k, v) in listOf("signer_name" to options.signerName, "reason" to options.reason, "location" to options.location, "field_name" to options.fieldName)) if (!v.isNullOrEmpty()) put(k, v)
            put("page", options.page.toString())
            options.box?.let { put("box", JsonArray(it.map(::JsonPrimitive)).toString()) }
            if (options.certify) put("certify", "true")
        }
        val report = post("sign", source, "doc.pdf", "application/pdf", fields, 120_000, output, options.image)
        return SignReport((report?.get("signer") as? JsonPrimitive)?.contentOrNull.orEmpty(), (report?.get("development") as? JsonPrimitive)?.booleanOrNull == true)
    }

    /** `POST /verify`: what the server found out about each signature of [source]; empty when it has none. */
    fun verify(source: File): List<SignatureCheck> {
        val text = send("verify", source, "doc.pdf", "application/pdf", emptyMap(), 120_000) { c -> c.inputStream.use { it.readBytes().decodeToString() } }
        return runCatching { SignatureCheck.list(Json.parseToJsonElement(text)) }.getOrElse { throw PdfStudioServerException(trKey("Unexpected answer from the server.")) }
    }

    /** `GET /shared/{id}/file`: writes the PDF of a shared document to [output] and returns its name. */
    fun sharedFile(link: SharedDocumentLink, output: File): String {
        val conn = (URL("$base/shared/${link.room}/file").openConnection() as HttpURLConnection).apply {
            connectTimeout = 20_000; readTimeout = 60_000; useCaches = false
            setRequestProperty("X-Share-Key", link.key)
        }
        val report = answer(conn) { saved(it, output, ::hasPdfHeader) } // opening it says what is wrong, or asks for its password
        return (report?.get("name") as? JsonPrimitive)?.contentOrNull ?: "document.pdf"
    }

    internal fun liveUrl(room: String) = "$base/shared/$room/live"

    /** Sends [source] as a form and writes the PDF that comes back; returns the server's report. */
    private fun post(path: String, source: File, name: String, type: String, fields: Map<String, String>, timeoutMs: Int, output: File, image: ByteArray? = null): JsonObject? =
        send(path, source, name, type, fields, timeoutMs, image) { saved(it, output) }

    private fun <T> send(path: String, source: File, name: String, type: String, fields: Map<String, String>, timeoutMs: Int, image: ByteArray? = null, read: (HttpURLConnection) -> T): T {
        val boundary = "pdfstudio-${UUID.randomUUID()}"
        val conn = (URL("$base/$path").openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"; doOutput = true; connectTimeout = 20_000; readTimeout = timeoutMs
            setChunkedStreamingMode(0)
            setRequestProperty("Content-Type", "multipart/form-data; boundary=$boundary")
        }
        return answer(conn, send = { out ->
            fun line(s: String) = out.write("$s\r\n".toByteArray())
            for ((k, v) in fields) { line("--$boundary"); line("Content-Disposition: form-data; name=\"$k\""); line(""); line(v) }
            image?.let { line("--$boundary"); line("Content-Disposition: form-data; name=\"image\"; filename=\"signature.png\""); line("Content-Type: image/png"); line(""); out.write(it); line("") }
            line("--$boundary"); line("Content-Disposition: form-data; name=\"file\"; filename=\"$name\""); line("Content-Type: $type"); line("")
            source.inputStream().use { it.copyTo(out) }
            line(""); line("--$boundary--")
        }, read = read)
    }

    /** Writes the PDF of an answer to [output]; returns the report sent with it. */
    private fun saved(c: HttpURLConnection, output: File, valid: (File) -> Boolean = { PdfStudio.isValidPdf(it) }): JsonObject? {
        output.absoluteFile.parentFile?.mkdirs()
        c.inputStream.use { input -> FileOutputStream(output).use { input.copyTo(it) } }
        if (!valid(output)) { output.delete(); throw PdfStudioServerException(trKey("The server did not return a PDF.")) }
        return c.getHeaderField("X-PDFStudio-Report")?.let { h ->
            runCatching { Json.parseToJsonElement(android.util.Base64.decode(h, android.util.Base64.DEFAULT).decodeToString()) as JsonObject }.getOrNull()
        }
    }

    private fun hasPdfHeader(f: File) = f.inputStream().use { s -> ByteArray(1024).let { b -> String(b, 0, maxOf(0, s.read(b)), Charsets.ISO_8859_1) } }.contains("%PDF-")

    private fun <T> answer(conn: HttpURLConnection, send: ((OutputStream) -> Unit)? = null, read: (HttpURLConnection) -> T): T {
        try {
            val status = try {
                send?.let { s -> conn.outputStream.use(s) }
                conn.responseCode
            } catch (e: IOException) { throw PdfStudioServerException(UserText(trKey("Can't reach the PDF Studio server at {server}. Is it running?"), "server" to base)) }
            if (status !in 200..299) {
                val body = runCatching { conn.errorStream?.use { it.readBytes().decodeToString() } }.getOrNull().orEmpty()
                val said = runCatching { (Json.parseToJsonElement(body) as JsonObject).let { it["error"] ?: it["detail"] }?.jsonPrimitive?.contentOrNull }.getOrNull()
                throw if (said != null) PdfStudioServerException(said, status) else PdfStudioServerException(UserText(trKey("Server error {status}"), "status" to status), status)
            }
            return read(conn)
        } finally { conn.disconnect() }
    }

    companion object {
        internal fun regionsJson(regions: List<RedactRegion>): String {
            fun box(b: List<Double>) = JsonArray(b.map { JsonPrimitive(it) })
            return JsonArray(regions.map { r ->
                JsonObject(mapOf(
                    "page" to JsonPrimitive(r.page), "rects" to JsonArray(r.rects.map(::box)),
                    "texts" to JsonArray(r.texts.map { JsonObject(mapOf("text" to JsonPrimitive(it.text), "near" to box(it.near))) }),
                ))
            }).toString()
        }

        /** Languages offered first, by Tesseract code, with their names. */
        val LANGUAGE_NAMES: Map<String, String> = linkedMapOf(
            "eng" to "English", "hin" to "Hindi", "mar" to "Marathi", "guj" to "Gujarati", "ben" to "Bengali",
            "tam" to "Tamil", "tel" to "Telugu", "kan" to "Kannada", "mal" to "Malayalam", "pan" to "Punjabi", "urd" to "Urdu", "san" to "Sanskrit",
            "ori" to "Odia", "asm" to "Assamese", "nep" to "Nepali", "ara" to "Arabic", "msa" to "Malay", "fra" to "French",
            "deu" to "German", "spa" to "Spanish", "chi_sim" to "Chinese (Simplified)", "jpn" to "Japanese", "kor" to "Korean", "rus" to "Russian",
        )
    }
}
