package com.pdfstudio.sdk.sharing

import com.pdfstudio.sdk.Annotation
import com.pdfstudio.sdk.AnnotationJson
import com.pdfstudio.sdk.AnnotationKind
import com.pdfstudio.sdk.Box
import com.pdfstudio.sdk.PdfStudioServer
import com.pdfstudio.sdk.viewer.EditHistory
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.math.max

/** Time that passes only when a test says so. */
private class FakeClock : ShareClock {
    override var now = 100.0; private set
    private class Item(val at: Double, val run: () -> Unit)
    private val queue = ArrayList<Item>()

    override fun after(delay: Double, action: () -> Unit): () -> Unit {
        val item = Item(now + max(0.0, delay), action)
        val i = queue.indexOfFirst { it.at > item.at }
        queue.add(if (i < 0) queue.size else i, item)
        return { queue.remove(item) }
    }

    fun pass(seconds: Double = 0.5) {
        val end = now + seconds
        while (queue.isNotEmpty() && queue[0].at <= end) { val i = queue.removeAt(0); now = max(now, i.at); i.run() }
        now = end
    }
}

/** The rules of server/app/sharing.py, in memory. */
private class Room(val clock: FakeClock) {
    class Item(val value: JsonElement, val seq: Int, val by: String)
    val items = LinkedHashMap<String, Item>()
    var seq = 0
    val links = ArrayList<Link>()
    var refuse: String? = null

    fun write(by: String, vararg changes: Pair<String, JsonElement>): Int {
        seq++
        for ((k, v) in changes) items[k] = Item(v, seq, by)
        return seq
    }
    /** Stores what someone sent; returns what it made of their changes and someone else's. */
    fun receive(by: String, changes: JsonArray): List<JsonObject> {
        val merged = ArrayList<JsonObject>()
        val stored = changes.map { it.jsonObject }.map { c ->
            val key = c["key"]!!.jsonPrimitive.content; val value = c["value"]!!
            val was = items[key]?.value as? JsonObject; val only = c["only"]?.jsonArray?.map { it.jsonPrimitive.content }
            if (was == null || only == null || value !is JsonObject) return@map key to value
            val result = JsonObject(was.filterKeys { it !in only } + value.filterKeys { it in only })
            if (result != value) merged += JsonObject(mapOf("key" to JsonPrimitive(key), "value" to result, "seq" to JsonPrimitive(seq + 1)))
            key to result
        }
        write(by, *stored.toTypedArray())
        return merged
    }
    fun put(vararg marks: Annotation) = write("", *marks.map { "a:${it.id}" to AnnotationJson.toJson(it) }.toTypedArray())
    fun tell() = links.toList().forEach { it.update() }
    val marks get() = items.filter { it.key.startsWith("a:") && it.value.value !is JsonNull }.map { (k, i) -> k.drop(2) to AnnotationJson.fromJson(i.value as JsonObject) }.toMap()
}

/** One connection, with a delay each way; in order, as a socket delivers. */
private class Link(val room: Room, val role: String, val lag: () -> Double) : ShareSocket {
    val me = "c${++ids}"
    var seen = 0
    var dead = false
    var silent = false
    private var last = 0.0
    private lateinit var onText: (String) -> Unit
    private lateinit var onClose: () -> Unit

    private fun later(f: () -> Unit) {
        last = max(last, room.clock.now + lag())
        room.clock.after(last - room.clock.now) { if (!dead && !silent) f() }
    }
    override fun start(onOpen: () -> Unit, onText: (String) -> Unit, onClose: () -> Unit) { this.onText = onText; this.onClose = onClose; later(onOpen) }
    fun say(text: String) = later { onText(text) }
    fun update() {
        val news = room.items.filter { it.value.seq > seen && it.value.by != me }.toList().sortedBy { it.second.seq }
        seen = room.seq
        if (news.isNotEmpty()) say("""{"type":"changes","seq":$seen,"changes":${JsonArray(news.map { (k, i) -> JsonObject(mapOf("key" to JsonPrimitive(k), "value" to i.value, "seq" to JsonPrimitive(i.seq))) })}}""")
    }
    override fun send(text: String) {
        val m = Json.parseToJsonElement(text).jsonObject
        later {
            when (m["type"]!!.jsonPrimitive.content) {
                "hello" -> {
                    seen = m["since"]!!.jsonPrimitive.int
                    say("""{"type":"welcome","you":"$me","role":"$role","name":"x.pdf"}""")
                    update()
                    say("""{"type":"ready","seq":$seen}""")
                    room.links += this
                }
                "changes" -> {
                    val n = m["n"]!!.jsonPrimitive.int
                    if (room.refuse != null || role == "view") say("""{"type":"refused","n":$n,"error":"${room.refuse ?: "view only"}"}""") else {
                        val merged = JsonArray(room.receive(me, m["changes"]!!.jsonArray))
                        say("""{"type":"saved","n":$n,"seq":${room.seq},"merged":$merged}""")
                        room.tell()
                    }
                }
                "ping" -> say("""{"type":"pong"}""")
            }
        }
    }
    override fun close() = cut()
    /** the network goes away: nothing in flight arrives */
    fun cut() {
        if (dead) return
        dead = true
        room.links -= this
        room.clock.after(0.0) { onClose() }
    }
    private companion object { var ids = 0 }
}

/** What the viewer does with its marks and Undo, without the screen. */
private class User(room: Room, role: String = "edit", lag: () -> Double = { 0.005 }) {
    lateinit var link: Link
    val list = ArrayList<Annotation>()
    val history = EditHistory<List<Annotation>>()
    val session = SharedSession("k", "User", room.clock) { Link(room, role, lag).also { link = it } }
    val editor = SharedEditor(session, list, history, { it }, { _, m -> m })
    val statuses = ArrayList<ShareStatus>()
    var refused: String? = null
    val marks get() = list.associateBy { it.id }
    val status get() = editor.info.status

    init {
        editor.onInfo = { if (statuses.lastOrNull() != it.status) statuses += it.status }
        editor.onRefused = { refused = it }
        editor.start()
    }

    fun change(edit: MutableList<Annotation>.() -> Unit) {
        if (editor.info.isViewOnly) return
        history.record(list.toList()); list.edit(); editor.changed()
    }
    fun add(a: Annotation) = change { add(a) }
    fun remove(id: String) = change { removeAll { it.id == id } }
    fun update(id: String, f: (Annotation) -> Annotation) = change { replaceAll { if (it.id == id) f(it) else it } }
    fun undo() { history.undo()?.let { list.clear(); list.addAll(it); editor.changed() } }
}

class SharingTest {
    private fun mark(id: String) = Annotation(id = id, page = 0, kind = AnnotationKind.RECT, color = "#e5484d", rect = Box(1.0, 2.0, 30.0, 40.0), author = "User 1", createdAt = "2026-12-24T06:00:00.000Z")
    private val clock = FakeClock()
    private val room = Room(clock)

    @Test fun keepsWhatTwoPeopleChangeAboutTheSameMark() {
        room.put(mark("m"))
        val a = User(room, lag = { 0.05 }); val b = User(room, lag = { 0.05 })
        clock.pass()
        val moved = Box(90.0, 90.0, 30.0, 40.0)
        a.update("m") { it.copy(rect = moved) }
        b.update("m") { it.copy(comment = "Second") }
        b.update("m") { it.copy(color = "#00ff00") }
        clock.pass()
        for (u in listOf(a, b)) assertEquals(mark("m").copy(rect = moved, comment = "Second", color = "#00ff00"), u.marks["m"])
        a.link.cut()
        a.update("m") { it.copy(comment = null) }
        b.update("m") { it.copy(strokeWidth = 7.0) }
        clock.pass(20.0)
        for (u in listOf(a, b)) assertEquals(mark("m").copy(rect = moved, color = "#00ff00", strokeWidth = 7.0), u.marks["m"])
    }

    @Test fun everyoneSeesTheOthersChanges() {
        room.put(mark("old"))
        val a = User(room); val b = User(room)
        assertTrue("nothing can be changed before the marks are there", a.editor.info.isViewOnly)
        clock.pass()
        a.add(mark("new"))
        b.update("old") { it.copy(comment = "Looks right") }
        clock.pass()
        assertEquals(a.marks, b.marks)
        assertEquals("Looks right", a.marks["old"]!!.comment)
        a.remove("old"); clock.pass()
        assertEquals(listOf("new"), b.list.map { it.id })
        assertFalse(a.session.unsaved || b.session.unsaved)
    }

    @Test fun undoTakesBackOnlyOwnChanges() {
        val a = User(room); val b = User(room); clock.pass()
        a.add(mark("mine")); clock.pass()
        b.add(mark("theirs")); clock.pass()
        a.undo(); clock.pass()
        assertEquals(listOf("theirs"), b.list.map { it.id })
        assertEquals(a.marks, b.marks)
    }

    @Test fun undoSkipsAMarkSomeoneElseChangedAfterwards() {
        val a = User(room); val b = User(room); clock.pass()
        a.add(mark("one")); a.add(mark("two")); a.update("two") { it.copy(color = "#111111") }; clock.pass()
        b.update("two") { it.copy(color = "#222222") }; clock.pass()
        a.undo(); clock.pass()
        assertEquals(listOf("two"), b.list.map { it.id })
        assertEquals("#222222", b.marks["two"]!!.color)
    }

    @Test fun workDoneWhileAwayIsSent() {
        val a = User(room); val b = User(room); clock.pass()
        a.link.cut(); clock.pass(0.001)
        a.add(mark("offline")); b.add(mark("meanwhile"))
        assertEquals(ShareStatus.CONNECTING, a.status)
        clock.pass(0.1)
        assertTrue(a.session.unsaved)
        clock.pass(3.0)
        assertEquals(ShareStatus.LIVE, a.status)
        assertEquals(setOf("offline", "meanwhile"), a.marks.keys)
        assertEquals(a.marks, b.marks)
    }

    @Test fun aSilentConnectionIsReplaced() {
        val a = User(room); clock.pass()
        a.link.silent = true; a.add(mark("x")); clock.pass(60.0)
        assertEquals(setOf("x"), room.marks.keys)
        // coming back to the app doesn't wait for that
        a.link.silent = true; clock.pass(20.0)
        a.editor.reconnect(); clock.pass(0.1)
        assertEquals(ShareStatus.LIVE, a.status)
        assertFalse(a.link.silent)
    }

    @Test fun refusedChangesArePutBack() {
        room.put(mark("old"))
        val a = User(room); clock.pass()
        room.refuse = "too large"
        a.add(mark("big")); a.remove("old"); clock.pass()
        assertEquals(listOf("old"), a.list.map { it.id })
        assertEquals("too large", a.refused)
        assertFalse(a.session.unsaved)
    }

    @Test fun aViewingLinkSendsNothing() {
        room.put(mark("old"))
        val v = User(room, role = "view"); clock.pass()
        assertTrue(v.editor.info.isViewOnly)
        v.list += mark("x"); v.editor.changed(); clock.pass()
        assertEquals(1, room.seq)
    }

    @Test fun sharingEnds() {
        val a = User(room); clock.pass()
        a.add(mark("x")); clock.pass()
        a.link.say("""{"type":"ended"}"""); clock.pass(60.0)
        assertEquals(listOf(ShareStatus.LIVE, ShareStatus.ENDED), a.statuses.filter { it != ShareStatus.CONNECTING })
        assertTrue(room.links.isEmpty())
        a.add(mark("own"))
        assertEquals(2, a.list.size)
        assertEquals(1, room.marks.size)
    }

    @Test fun lastChangesAreSentWhenLeaving() {
        val a = User(room); User(room); clock.pass()
        a.add(mark("a")); a.editor.leave(); clock.pass(1.0)
        assertEquals(setOf("a"), room.marks.keys)
        assertEquals(1, room.links.size)
    }

    @Test fun formEntries() {
        val a = User(room); val b = User(room); clock.pass()
        a.editor.fill(mapOf("name" to FormValue.Text("Asha"), "agree" to FormValue.Checked(true), "days" to FormValue.Choices(listOf("Mon", "Wed")))); clock.pass()
        assertEquals("[\"Mon\",\"Wed\"]", room.items["f:days"]!!.value.toString())
        assertEquals("true", room.items["f:agree"]!!.value.toString())
        assertEquals(a.editor.fields, b.editor.fields)
        room.write("", "f:name" to JsonNull); room.tell(); clock.pass()
        assertEquals(setOf("agree", "days"), a.editor.fields.keys)
        assertEquals("what came from someone else is not sent back", 2, room.seq)
    }

    // Slow and broken networks, three people on the same few marks: everyone must end up with what the server has.
    @Test fun randomEditsUndoAndLostConnections() {
        for (seed in 1..60) {
            var x = seed * 7919L
            fun rnd(n: Int): Int { x = (x * 1_103_515_245 + 12345) and 0x7fffffff; return ((x / 65536) % n).toInt() }
            val clock = FakeClock(); val room = Room(clock)
            val users = List(3) { User(room, lag = { (1 + rnd(200)) / 1000.0 }) }
            clock.pass(1.5)
            repeat(80) { i ->
                val u = users[rnd(3)]; val id = "m${rnd(6)}"
                when (rnd(11)) {
                    in 0..3 -> if (id in u.marks) u.update(id) { it.copy(strokeWidth = i.toDouble()) } else u.add(mark(id).copy(strokeWidth = i.toDouble()))
                    4, 5 -> if (id in u.marks) u.remove(id)
                    in 6..8 -> u.undo()
                    9 -> u.update(id) { it.copy(opacity = i / 100.0) }
                    else -> u.link.cut()
                }
                clock.pass(rnd(120) / 1000.0)
            }
            clock.pass(40.0)
            for (u in users) {
                assertEquals("seed $seed", ShareStatus.LIVE, u.status)
                assertFalse("seed $seed", u.session.unsaved)
                assertEquals("seed $seed", room.marks, u.marks)
                assertEquals("seed $seed", u.marks.size, u.list.size)
            }
        }
    }

    private val shared = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "shared") }.first { File(it, "shared-marks.json").exists() }

    @Test fun marksFromOthersAreChecked() {
        val all = Json.parseToJsonElement(File(shared, "shared-marks.json").readText()).jsonObject
        for ((name, v) in all["accepted"]!!.jsonObject) assertNotNull(name, SharedMarks.read(v, "a"))
        for ((name, v) in all["ignored"]!!.jsonObject) assertNull(name, SharedMarks.read(v, "a"))
        assertNull(SharedMarks.read(all["accepted"]!!.jsonObject.values.first(), "b"))
    }

    @Test fun links() {
        val id = "r".repeat(22); val key = "k".repeat(32)
        val l = SharedDocumentLink.parse(" https://pdf.example.com/app/#share=$id.$key\n")!!
        assertEquals(listOf(id, key, null), listOf(l.room, l.key, l.server))
        assertEquals("https://tools.example.com/pdf-api", SharedDocumentLink.parse("https://pdf.example.com/#share=$id.$key&server=https%3A%2F%2Ftools.example.com%2Fpdf-api")!!.server)
        assertTrue(SharedDocumentLink.sameServer("https://a.test/x", "https://A.test/"))
        assertFalse(SharedDocumentLink.sameServer("http://a.test", "https://a.test"))
        for (bad in listOf("", "https://x.test/", "https://x.test/#page=2", "https://x.test/#share=abc", "https://x.test/#share=../../xxxxxxxxxxxx.$key",
            "https://x.test/#share=$id.$key.$key", "https://x.test/#share=$id.$key&server=javascript:alert(1)")) assertNull(bad, SharedDocumentLink.parse(bad))
    }

    /** Against a real server with sharing on: `PDFSTUDIO_SHARING_TEST=http://127.0.0.1:8787 ./gradlew :pdfstudio:testDebugUnitTest`. */
    @Test fun withARealServer() {
        val address = System.getenv("PDFSTUDIO_SHARING_TEST")
        assumeTrue(address != null)
        val made = Json.parseToJsonElement(upload(address!!, File(shared, "form.pdf"), """[{"key":"a:old","value":${AnnotationJson.encode(mark("old").copy(comment = "नमस्ते"))}}]""")).jsonObject
        fun of(k: String) = made[k]!!.jsonPrimitive.content
        val out = File.createTempFile("shared", ".pdf")
        PdfStudioServer(address).sharedFile(SharedDocumentLink.parse("https://x.test/#share=${of("id")}.${of("viewKey")}")!!, out)
        assertEquals(File(shared, "form.pdf").length(), out.length())

        // everything runs on this thread, as it does on the main thread in the app
        val queue = LinkedBlockingQueue<() -> Unit>()
        val timers = java.util.concurrent.Executors.newSingleThreadScheduledExecutor()
        val real = object : ShareClock {
            override val now get() = System.nanoTime() / 1e9
            override fun after(delay: Double, action: () -> Unit): () -> Unit { val f = timers.schedule({ queue.put(action) }, (delay * 1000).toLong(), TimeUnit.MILLISECONDS); return { f.cancel(false) } }
        }
        fun join(key: String, name: String): Pair<SharedEditor<List<Annotation>>, ArrayList<Annotation>> {
            val list = ArrayList<Annotation>()
            val s = SharedSession(of(key), name, real) { WebSocketConnection(PdfStudioServer(address).liveUrl(of("id"))) { queue.put(it) } }
            return SharedEditor(s, list, EditHistory<List<Annotation>>(), { it }, { _, m -> m }).also { it.start() } to list
        }
        fun until(what: String, ok: () -> Boolean) {
            val end = System.nanoTime() + 5_000_000_000
            while (!ok() && System.nanoTime() < end) queue.poll(50, TimeUnit.MILLISECONDS)?.invoke()
            assertTrue(what, ok())
        }
        val (a, mine) = join("editKey", "Asha"); val (v, theirs) = join("viewKey", "Ravi")
        until("connected") { a.info.status == ShareStatus.LIVE && v.info.status == ShareStatus.LIVE && a.info.others.size == 1 }
        assertEquals("नमस्ते", theirs.single().comment)
        assertEquals(ShareRole.VIEW, v.info.role)
        mine += mark("sig").copy(kind = AnnotationKind.SIGNATURE, image = "data:image/png;base64," + "A".repeat(1_500_000)); a.changed()
        a.here(3)
        a.fill(mapOf("name" to FormValue.Text("Asha")))
        until("a big mark, the page and the form") { theirs.any { it.id == "sig" } && v.info.others.firstOrNull()?.page == 3 && v.fields["name"] == FormValue.Text("Asha") }
        (java.net.URL("$address/shared/${of("id")}").openConnection() as java.net.HttpURLConnection).run { requestMethod = "DELETE"; setRequestProperty("X-Share-Key", of("ownerKey")); assertEquals(200, responseCode) }
        until("ended") { a.info.status == ShareStatus.ENDED && v.info.status == ShareStatus.ENDED }
        timers.shutdownNow()
    }

    private fun upload(address: String, pdf: File, changes: String): String {
        val c = java.net.URL("$address/shared").openConnection() as java.net.HttpURLConnection
        c.doOutput = true; c.setRequestProperty("Content-Type", "multipart/form-data; boundary=b")
        c.outputStream.use { o ->
            fun part(name: String, file: String, type: String, data: ByteArray) { o.write("--b\r\nContent-Disposition: form-data; name=\"$name\"; filename=\"$file\"\r\nContent-Type: $type\r\n\r\n".toByteArray()); o.write(data); o.write("\r\n".toByteArray()) }
            part("file", "form.pdf", "application/pdf", pdf.readBytes()); part("changes", "c.json", "application/json", changes.toByteArray())
            o.write("--b--\r\n".toByteArray())
        }
        return c.inputStream.use { it.readBytes().decodeToString() }
    }
}
