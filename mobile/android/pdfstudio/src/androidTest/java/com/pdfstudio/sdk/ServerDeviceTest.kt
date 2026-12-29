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

    @Test fun signsAndChecksSignatures() {
        val pdf = scan(); val out = File(dir, "signed.pdf")
        val report = android.util.Base64.encodeToString("""{"signer":"CN=Test","development":true}""".toByteArray(), android.util.Base64.NO_WRAP)
        val (port, got) = answer("200 OK", pdf.readBytes(), "X-PDFStudio-Report: $report\r\n")
        val options = PdfStudioServer.SignOptions("Asha", reason = "", page = 1, box = listOf(1.0, 2.0, 3.0, 4.5), image = byteArrayOf(65, 66), certify = true)
        assertEquals(PdfStudioServer.SignReport("CN=Test", true), PdfStudioServer("http://127.0.0.1:$port").sign(pdf, out, options))
        val sent = got()
        assertTrue(sent.startsWith("POST /sign "))
        for (part in listOf("name=\"signer_name\"\r\n\r\nAsha\r\n", "name=\"page\"\r\n\r\n1\r\n", "name=\"box\"\r\n\r\n[1.0,2.0,3.0,4.5]\r\n", "name=\"certify\"\r\n\r\ntrue\r\n", "Content-Type: image/png\r\n\r\nAB\r\n")) assertTrue(part, part in sent)
        assertTrue("name=\"reason\"" !in sent)

        val (port2, _) = answer("200 OK", """{"signatures":[{"field":"S1","intact":true,"valid":true,"trusted":true,"signer":"CN=Test","coverage":"ENTIRE_FILE","error":null},
            {"field":"S2","intact":true,"valid":true,"trusted":true,"coverage":"ENTIRE_REVISION","modification_level":"OTHER","docmdp_ok":false},{"field":"S3","intact":true,"valid":true,"trusted":false,"coverage":"ENTIRE_FILE"}]}""".toByteArray())
        val found = PdfStudioServer("http://127.0.0.1:$port2").verify(pdf)
        assertEquals(listOf(SignatureCheck.State.GOOD, SignatureCheck.State.BAD, SignatureCheck.State.WARNING), found.map { it.state })
        assertEquals(listOf(null, "Other content", null), found.map { it.laterChanges })
    }

    @Test fun aRunningServerSigns() {
        val server = InstrumentationRegistry.getArguments().getString("server")
        assumeTrue("no server given", server != null)
        val out = File(dir, "signed.pdf")
        PdfStudioServer(server!!).sign(scan(), out, PdfStudioServer.SignOptions("Asha", box = listOf(350.0, 40.0, 550.0, 104.0)))
        assertTrue(PdfStudio.keepsSignatures(out))
        assertEquals(SignatureCheck.State.GOOD, PdfStudioServer(server).verify(out).single().state)
        // a mark added on the phone keeps the signature valid
        val marked = File(dir, "signed-marked.pdf")
        PdfStudio.writeAnnotations(out, PdfStudio.readAnnotations(out) + Annotation(id = "later", page = 0, kind = AnnotationKind.RECT, color = "#1f6feb", rect = Box(150.0, 50.0, 60.0, 60.0), author = "User 1"), marked)
        PdfStudioServer(server).verify(marked).single().let { assertTrue(it.intact && it.valid); assertEquals("Comments or markup", it.laterChanges) }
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
