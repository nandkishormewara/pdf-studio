package com.pdfstudio.sdk

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.net.ServerSocket
import kotlin.concurrent.thread

/** The server client: against canned answers, and a running server when started with `-e server http://10.0.2.2:8787`. */
@RunWith(AndroidJUnit4::class)
class ServerDeviceTest {
    private val ctx = InstrumentationRegistry.getInstrumentation().targetContext
    private val dir = File(ctx.cacheDir, "test-server").apply { mkdirs() }

    @Before fun setUp() = PdfStudio.init(ctx)

    private fun scan(): File {
        val png = File(dir, "scan.png")
        val bmp = Bitmap.createBitmap(1240, 1754, Bitmap.Config.ARGB_8888)
        Canvas(bmp).apply { drawColor(Color.WHITE); drawText("Student answer sheet", 120f, 300f, Paint().apply { textSize = 60f; isAntiAlias = true }) }
        png.outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
        val pdf = PdfStudio.imagesToPdf(listOf(png), File(dir, "scan.pdf"))
        val marked = File(dir, "marked.pdf")
        PdfStudio.writeAnnotations(pdf, listOf(Annotation(id = "box", page = 0, kind = AnnotationKind.RECT, color = "#e5484d", rect = Box(50.0, 50.0, 60.0, 60.0), author = "User 1")), marked)
        return marked
    }

    /** Answers one request with [status], [headers] and [body]; returns the port and what was received. */
    private fun answer(status: String, body: ByteArray, headers: String = ""): Pair<Int, () -> String> {
        val socket = ServerSocket(0)
        var got = ""
        val t = thread {
            socket.accept().use { s ->
                val seen = StringBuilder(); val buf = ByteArray(65536)
                // a chunked body ends with an empty chunk; a GET has no body
                while (true) {
                    val n = s.getInputStream().read(buf); if (n < 0) break
                    seen.append(String(buf, 0, n, Charsets.ISO_8859_1))
                    if (seen.endsWith("0\r\n\r\n") || (seen.startsWith("GET") && seen.endsWith("\r\n\r\n"))) break
                }
                got = seen.toString()
                s.getOutputStream().apply { write("HTTP/1.1 $status\r\nContent-Length: ${body.size}\r\n${headers}Connection: close\r\n\r\n".toByteArray()); write(body); flush() }
            }
            socket.close()
        }
        return socket.localPort to { t.join(5000); got }
    }

    @Test fun sendsTheFormAndReadsTheReport() {
        val pdf = scan(); val out = File(dir, "out.pdf")
        val report = android.util.Base64.encodeToString("""{"ocrPages":[0],"skippedPages":[2]}""".toByteArray(), android.util.Base64.NO_WRAP)
        val (port, got) = answer("200 OK", pdf.readBytes(), "X-PDFStudio-Report: $report\r\n")
        assertEquals(PdfStudioServer.OcrReport(listOf(0), listOf(2)), PdfStudioServer("http://127.0.0.1:$port/").recognizeText(pdf, out, listOf("eng", "hin"), pages = listOf(0)))
        assertTrue(got().let { it.startsWith("POST /ocr ") && "name=\"languages\"\r\n\r\neng+hin\r\n" in it && "name=\"pages\"\r\n\r\n[0]\r\n" in it && "%PDF-" in it })
        assertEquals(pdf.length(), out.length())
    }

    @Test fun errorsSayWhatTheServerSaid() {
        val (port, _) = answer("400 Bad Request", """{"error": "OCR language(s) not installed: xx"}""".toByteArray())
        val e = assertThrows(PdfStudioServerException::class.java) { PdfStudioServer("http://127.0.0.1:$port").recognizeText(scan(), File(dir, "x.pdf"), listOf("xx")) }
        assertEquals(400 to "OCR language(s) not installed: xx", e.status to e.message)
        val (page, _) = answer("200 OK", "<html>".toByteArray())
        assertThrows(PdfStudioServerException::class.java) { PdfStudioServer("http://127.0.0.1:$page").health() }
        assertThrows(PdfStudioServerException::class.java) { PdfStudioServer("http://127.0.0.1:9").health() }
    }

    @Test fun aRunningServerReadsAScan() {
        val server = InstrumentationRegistry.getArguments().getString("server")
        assumeTrue("no server given", server != null)
        val out = File(dir, "read.pdf")
        assertTrue(PdfStudioServer(server!!).health().ocr)
        assertEquals(listOf(0), PdfStudioServer(server).recognizeText(scan(), out).ocrPages)
        assertEquals(1, PdfStudio.search(out, "answer sheet").size)
        assertEquals("box", PdfStudio.readAnnotations(out).single().id)
    }
}
