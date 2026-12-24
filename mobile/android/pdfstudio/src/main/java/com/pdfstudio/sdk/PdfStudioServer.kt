package com.pdfstudio.sdk

import com.pdfstudio.sdk.sharing.SharedDocumentLink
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
class PdfStudioServerException(message: String, val status: Int? = null) : IOException(message)

/**
 * Client for the PDF Studio processing server (`server/`), the counterpart of the web SDK's `PdfServer`. Calls block: use a
 * background thread.
 */
class PdfStudioServer(baseUrl: String) {
    private val base = baseUrl.trimEnd('/')

    /** What the server can do. */
    data class Health(val version: String, val convert: Boolean, val ocr: Boolean, val ocrLanguages: List<String>)

    /** Pages (0-based) that got a text layer, and pages left as they were. */
    data class OcrReport(val ocrPages: List<Int>, val skippedPages: List<Int>)

    /** `GET /health`. */
    fun health(timeoutMs: Int = 4_000): Health {
        val conn = (URL("$base/health").openConnection() as HttpURLConnection).apply { connectTimeout = timeoutMs; readTimeout = timeoutMs }
        val text = answer(conn) { it.inputStream.use { s -> s.readBytes().decodeToString() } }
        return runCatching {
            val o = Json.parseToJsonElement(text) as JsonObject
            val f = o["features"] as JsonObject
            Health(o["version"]?.jsonPrimitive?.contentOrNull.orEmpty(), f["convert"]?.jsonPrimitive?.booleanOrNull ?: false, f["ocr"]?.jsonPrimitive?.booleanOrNull ?: false,
                (o["ocrLanguages"] as? JsonArray).orEmpty().mapNotNull { it.jsonPrimitive.contentOrNull })
        }.getOrElse { throw PdfStudioServerException("Not a PDF Studio server: $base") }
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
    private fun post(path: String, source: File, name: String, type: String, fields: Map<String, String>, timeoutMs: Int, output: File): JsonObject? {
        val boundary = "pdfstudio-${UUID.randomUUID()}"
        val conn = (URL("$base/$path").openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"; doOutput = true; connectTimeout = 20_000; readTimeout = timeoutMs
            setChunkedStreamingMode(0)
            setRequestProperty("Content-Type", "multipart/form-data; boundary=$boundary")
        }
        return answer(conn, send = { out ->
            fun line(s: String) = out.write("$s\r\n".toByteArray())
            for ((k, v) in fields) { line("--$boundary"); line("Content-Disposition: form-data; name=\"$k\""); line(""); line(v) }
            line("--$boundary"); line("Content-Disposition: form-data; name=\"file\"; filename=\"$name\""); line("Content-Type: $type"); line("")
            source.inputStream().use { it.copyTo(out) }
            line(""); line("--$boundary--")
        }) { saved(it, output) }
    }

    /** Writes the PDF of an answer to [output]; returns the report sent with it. */
    private fun saved(c: HttpURLConnection, output: File, valid: (File) -> Boolean = { PdfStudio.isValidPdf(it) }): JsonObject? {
        output.absoluteFile.parentFile?.mkdirs()
        c.inputStream.use { input -> FileOutputStream(output).use { input.copyTo(it) } }
        if (!valid(output)) { output.delete(); throw PdfStudioServerException("The server did not return a PDF.") }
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
            } catch (e: IOException) { throw PdfStudioServerException("Can't reach the PDF Studio server at $base. Is it running?") }
            if (status !in 200..299) {
                val body = runCatching { conn.errorStream?.use { it.readBytes().decodeToString() } }.getOrNull().orEmpty()
                val said = runCatching { (Json.parseToJsonElement(body) as JsonObject).let { it["error"] ?: it["detail"] }?.jsonPrimitive?.contentOrNull }.getOrNull()
                throw PdfStudioServerException(said ?: "Server error $status", status)
            }
            return read(conn)
        } finally { conn.disconnect() }
    }

    companion object {
        /** Languages offered first, by Tesseract code, with their names. */
        val LANGUAGE_NAMES: Map<String, String> = linkedMapOf(
            "eng" to "English", "hin" to "Hindi", "mar" to "Marathi", "guj" to "Gujarati", "ben" to "Bengali",
            "tam" to "Tamil", "tel" to "Telugu", "kan" to "Kannada", "mal" to "Malayalam", "pan" to "Punjabi", "urd" to "Urdu", "san" to "Sanskrit",
            "ori" to "Odia", "asm" to "Assamese", "nep" to "Nepali", "ara" to "Arabic", "msa" to "Malay", "fra" to "French",
            "deu" to "German", "spa" to "Spanish", "chi_sim" to "Chinese (Simplified)", "jpn" to "Japanese", "kor" to "Korean", "rus" to "Russian",
        )
    }
}
