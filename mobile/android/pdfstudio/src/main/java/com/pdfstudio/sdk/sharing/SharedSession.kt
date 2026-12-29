package com.pdfstudio.sdk.sharing

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import com.pdfstudio.sdk.Annotation
import com.pdfstudio.sdk.AnnotationJson
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.put
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.random.Random

/** A form field's value: text (also a radio button's or list's choice), a checkbox, or a list with several choices. */
internal sealed interface FormValue : SharedValue {
    data class Text(val text: String) : FormValue
    data class Checked(val on: Boolean) : FormValue
    data class Choices(val list: List<String>) : FormValue

    fun toJson(): JsonElement = when (this) {
        is Text -> JsonPrimitive(text)
        is Checked -> JsonPrimitive(on)
        is Choices -> JsonArray(list.map(::JsonPrimitive))
    }

    companion object {
        fun fromJson(e: JsonElement?): FormValue? = when {
            e is JsonPrimitive && e.isString -> Text(e.content)
            e is JsonPrimitive -> e.booleanOrNull?.let(::Checked)
            e is JsonArray && e.all { it is JsonPrimitive && it.isString } -> Choices(e.map { (it as JsonPrimitive).content })
            else -> null
        }
    }
}

internal sealed interface SharedValue
internal data class SharedMark(val mark: Annotation) : SharedValue

internal enum class ShareRole { OWNER, EDIT, VIEW }

/** Someone who has the shared document open; [page] is 0-based. */
internal data class SharedPerson(val id: String, val name: String, val page: Int, val canEdit: Boolean)

/** CONNECTING covers the first connection and every reconnection; the last three are final. */
internal enum class ShareStatus { CONNECTING, LIVE, ENDED, FULL, CLOSED }

/**
 * Someone else's changes; null removes the mark or field value. [version] goes up by one with every batch; the last one
 * applied is handed back in [SharedSession.push].
 */
internal class RemoteBatch(val version: Int, val marks: Map<String, Annotation?>, val fields: Map<String, FormValue?>)

/** All callbacks arrive on the thread the session is used on. */
internal interface ShareSocket {
    fun start(onOpen: () -> Unit, onText: (String) -> Unit, onClose: () -> Unit)
    fun send(text: String)
    fun close()
}

/** Time in seconds and timers, so tests can run hours of network trouble in a moment. */
internal interface ShareClock {
    val now: Double
    /** Runs [action] after [delay] seconds; the returned function cancels it. */
    fun after(delay: Double, action: () -> Unit): () -> Unit
}

internal object MainClock : ShareClock {
    private val handler by lazy { Handler(Looper.getMainLooper()) }
    override val now get() = SystemClock.elapsedRealtime() / 1000.0
    override fun after(delay: Double, action: () -> Unit): () -> Unit {
        val run = Runnable(action)
        handler.postDelayed(run, (delay * 1000).toLong())
        return { handler.removeCallbacks(run) }
    }
}

/**
 * Keeps one document's marks and form values the same for everyone who has it open: the counterpart of the web's
 * `SharedSession` (web/src/sdk/sharing.ts) and the one in the iOS SDK, with the same rules. Used on one thread.
 *
 * The server keeps the current value of each mark and field and numbers every change. This side sends what the user
 * changed, applies what others changed, and after a break asks for what it missed. A change to a mark says which of its
 * properties it is about, so two people can change different things about it. For each property the last change wins;
 * while a change of ours is on its way, the server's older value for that mark is ignored.
 */
internal class SharedSession(private val key: String, private val name: String, private val clock: ShareClock, private val connect: () -> ShareSocket) {
    interface Listener {
        fun remote(batch: RemoteBatch) {}
        fun people(people: List<SharedPerson>, me: String) {}
        fun status(status: ShareStatus) {}
        /** the server did not accept a change; it has been put back */
        fun refused(why: String) {}
    }

    private object Silent : Listener

    var listener: Listener = Silent
    var status = ShareStatus.CONNECTING; private set
    var role: ShareRole? = null; private set

    private var socket: ShareSocket? = null
    private var me = ""
    private var seq = 0
    /** what the document held when it last called [push] */
    private var known: MutableMap<String, SharedValue> = HashMap()
    /** batches given out that the document may not have applied yet */
    private val handed = ArrayDeque<RemoteBatch>()
    private var version = 0
    /** the server's value and number of each key */
    private val server = HashMap<String, SharedValue>()
    private val revs = HashMap<String, Int>()
    /** a null value removes the key */
    private val waiting = LinkedHashMap<String, SharedValue?>()
    private val sent = LinkedHashMap<Int, Map<String, SharedValue?>>()
    /** for each change to a mark that is not confirmed yet: the properties it is about; none for a new or deleted mark */
    private val edits = HashMap<String, Set<String>>()
    private val sentEdits = HashMap<Int, Map<String, Set<String>>>()
    private var n = 0
    private var ready = false
    private var leaving = false
    private var timer: (() -> Unit)? = null
    private var retry: (() -> Unit)? = null
    private var beat: (() -> Unit)? = null
    private var heard = 0.0
    private var attempts = 0
    private var nextSend = 0.0
    private var page = 0

    fun start() { if (socket == null) open() }

    /** Changes of ours that the server has not confirmed yet. */
    val unsaved get() = waiting.isNotEmpty() || sent.isNotEmpty()

    private val over get() = status == ShareStatus.ENDED || status == ShareStatus.FULL || status == ShareStatus.CLOSED

    private fun set(s: ShareStatus) {
        if (status == s || over) return
        status = s
        listener.status(s)
    }

    private fun open() {
        if (over) return
        retry?.invoke(); retry = null
        val s = connect()
        socket = s
        heard = clock.now
        s.start(
            onOpen = { if (socket === s) s.send(buildJsonObject { put("type", "hello"); put("key", key); put("name", name); put("since", seq) }.toString()) },
            onText = { if (socket === s) receive(it) },
            onClose = { if (socket === s) lost() },
        )
        beat?.invoke()
        scheduleBeat()
    }

    /** A network that went away without a word: ask regularly, and start again when nothing has come back. */
    private fun scheduleBeat() {
        beat = clock.after(12.0) {
            val s = socket ?: return@after
            if (clock.now - heard > 35) { lost(); s.close() } else {
                if (ready) s.send("""{"type":"ping"}""")
                scheduleBeat()
            }
        }
    }

    private fun lost() {
        socket = null
        ready = false
        beat?.invoke(); beat = null
        if (over) return
        for ((n, batch) in sent) for (k in batch.keys) {
            val was = sentEdits[n]?.get(k); val later = edits[k]
            if (was != null && (later != null || k !in waiting)) edits[k] = was + later.orEmpty() else edits.remove(k)
            waiting[k] = known[k] // counts as waiting for the next batch in this loop
        }
        sentEdits.clear()
        // whatever was not confirmed goes out again; several unconfirmed batches can hold the same key, and the newest
        // is what the document shows
        for (k in sent.values.flatMap { it.keys }.toSet() + waiting.keys) waiting[k] = known[k]
        sent.clear()
        set(ShareStatus.CONNECTING)
        val delay = min(10.0, 0.5 * 2.0.pow(min(attempts, 10))) * Random.nextDouble(0.75, 1.25)
        attempts++
        retry = clock.after(delay) { open() }
    }

    /** Try again now, for example because the app is on screen again. A connection that has been silent is not trusted. */
    fun reconnect() {
        if (over) return
        socket?.let {
            if (clock.now - heard <= 15) return
            lost()
            it.close()
        }
        attempts = 0
        open()
    }

    private fun receive(text: String) {
        heard = clock.now
        val m = runCatching { Json.parseToJsonElement(text) as? JsonObject }.getOrNull() ?: return
        fun int(k: String) = (m[k] as? JsonPrimitive)?.intOrNull ?: 0
        fun str(k: String) = (m[k] as? JsonPrimitive)?.contentOrNull
        when (str("type")) {
            "welcome" -> {
                me = str("you").orEmpty()
                role = when (str("role")) { "owner" -> ShareRole.OWNER; "edit" -> ShareRole.EDIT; else -> ShareRole.VIEW }
            }
            "ready" -> {
                seq = max(seq, int("seq"))
                ready = true
                attempts = 0
                set(ShareStatus.LIVE)
                sendPage()
                flush()
            }
            "changes" -> {
                remote(m["changes"] as? JsonArray ?: JsonArray(emptyList()))
                seq = max(seq, int("seq"))
            }
            "people" -> listener.people((m["people"] as? JsonArray).orEmpty().mapNotNull(::person), me)
            "saved" -> {
                sent.remove(int("n"))?.forEach { (k, v) -> confirm(k, v, int("seq")) }
                sentEdits.remove(int("n"))
                (m["merged"] as? JsonArray)?.let { remote(it, merged = true) } // what the server made of our change and someone else's
                if (leaving && !unsaved) close()
            }
            "refused" -> {
                val batch = sent.remove(int("n")).orEmpty()
                sentEdits.remove(int("n"))
                // put back what the server has, except where a newer change of ours is on its way
                hand(batch.keys.filter { !pending(it) }.map { it to server[it] })
                listener.refused(str("error").orEmpty())
                if (leaving && !unsaved) close()
            }
            "ended" -> finish(ShareStatus.ENDED)
            "full" -> finish(ShareStatus.FULL)
        }
    }

    private fun person(e: JsonElement): SharedPerson? {
        val o = e as? JsonObject ?: return null
        return SharedPerson((o["id"] as? JsonPrimitive)?.contentOrNull ?: return null, (o["name"] as? JsonPrimitive)?.contentOrNull.orEmpty(),
            max(0, (o["page"] as? JsonPrimitive)?.intOrNull ?: 0), (o["canEdit"] as? JsonPrimitive)?.booleanOrNull == true)
    }

    private fun pending(key: String) = key in waiting || sent.values.any { key in it }

    private fun confirm(key: String, value: SharedValue?, seq: Int) {
        if (seq < (revs[key] ?: 0)) return
        revs[key] = seq
        if (value == null) server.remove(key) else server[key] = value
    }

    private fun remote(changes: JsonArray, merged: Boolean = false) {
        val news = ArrayList<Pair<String, SharedValue?>>()
        for (e in changes) {
            val c = e as? JsonObject ?: continue
            val key = (c["key"] as? JsonPrimitive)?.contentOrNull ?: continue
            val seq = (c["seq"] as? JsonPrimitive)?.intOrNull ?: continue
            if (seq < (revs[key] ?: 0) + (if (merged) 0 else 1)) continue // our own change, heard again after a reconnection
            val raw = c["value"]
            // marks from others are drawn and saved like our own, so a malformed one must not get in
            val value = if (raw == null || raw is JsonNull) null else
                (if (key.startsWith("a:")) SharedMarks.read(raw, key.drop(2))?.let(::SharedMark) else FormValue.fromJson(raw)) ?: continue
            confirm(key, value, seq)
            if (!pending(key)) news += key to value
        }
        hand(news)
    }

    private fun hand(news: List<Pair<String, SharedValue?>>) {
        if (news.isEmpty()) return
        val marks = LinkedHashMap<String, Annotation?>(); val fields = LinkedHashMap<String, FormValue?>()
        for ((k, v) in news) if (k.startsWith("a:")) marks[k.drop(2)] = (v as? SharedMark)?.mark else fields[k.drop(2)] = v as? FormValue
        val batch = RemoteBatch(++version, marks, fields)
        handed.addLast(batch)
        listener.remote(batch)
    }

    /**
     * Tells the session what the document holds now; whatever differs from last time is the user's own work and is sent.
     * [version] is the last remote batch included in it (0: none).
     */
    fun push(annotations: List<Annotation>, fields: Map<String, FormValue>, version: Int) {
        fun put(k: String, v: SharedValue?) { if (v == null) known.remove(k) else known[k] = v }
        while (handed.isNotEmpty() && handed.first().version <= version) {
            val b = handed.removeFirst()
            for ((id, a) in b.marks) put("a:$id", a?.let(::SharedMark))
            for ((name, f) in b.fields) put("f:$name", f)
        }
        val now = HashMap<String, SharedValue>(2 * (annotations.size + fields.size))
        for (a in annotations) now["a:${a.id}"] = SharedMark(a)
        for ((k, v) in fields) now["f:$k"] = v
        if (!over && role != ShareRole.VIEW) {
            for ((k, v) in now) {
                val was = known[k]
                if (was == v) continue
                if (was is SharedMark && v is SharedMark && (k in edits || k !in waiting)) edits[k] = edits[k].orEmpty() + differences(was.mark, v.mark)
                else edits.remove(k)
                waiting[k] = v
            }
            for (k in known.keys) if (k !in now) { waiting[k] = null; edits.remove(k) }
        }
        known = now
        flush()
    }

    private fun flush() {
        if (!ready || waiting.isEmpty() || timer != null) return
        timer = clock.after(max(0.0, nextSend - clock.now)) {
            timer = null
            val socket = socket
            if (!ready || socket == null) return@after
            val batch = LinkedHashMap<String, SharedValue?>()
            val parts = ArrayList<String>()
            var size = 0
            for ((k, v) in waiting) {
                val json = when (v) { null -> JsonNull; is SharedMark -> AnnotationJson.toJson(v.mark); is FormValue -> v.toJson() }
                val only = edits[k]?.takeIf { v != null }?.let { mapOf("only" to JsonArray(it.map(::JsonPrimitive))) }.orEmpty()
                val part = JsonObject(mapOf("key" to JsonPrimitive(k), "value" to json) + only).toString()
                if (batch.isNotEmpty() && (batch.size >= MAX_BATCH || size + part.length > MAX_BATCH_CHARS)) break
                batch[k] = v
                parts += part
                size += part.length
            }
            if (batch.isEmpty()) return@after
            waiting.keys.removeAll(batch.keys)
            n++
            sent[n] = batch
            sentEdits[n] = edits.filterKeys { it in batch }
            edits.keys.removeAll(batch.keys)
            nextSend = clock.now + max(MIN_GAP, size / CHARS_PER_SECOND)
            socket.send(parts.joinToString(",", """{"type":"changes","n":$n,"changes":[""", "]}"))
            flush()
        }
    }

    /** The properties in which two versions of a mark differ. */
    private fun differences(a: Annotation, b: Annotation): Set<String> {
        val x = AnnotationJson.toJson(a); val y = AnnotationJson.toJson(b)
        return (x.keys + y.keys).filterTo(HashSet()) { x[it] != y[it] }
    }

    private fun sendPage() { socket?.send("""{"type":"here","page":$page}""") }

    /** The page the user is on, for the list of people. */
    fun here(page: Int) {
        if (page == this.page) return
        this.page = page
        if (ready) sendPage()
    }

    private fun finish(s: ShareStatus) {
        set(s)
        for (cancel in listOf(timer, retry, beat)) cancel?.invoke()
        timer = null; retry = null; beat = null
        waiting.clear()
        sent.clear()
        edits.clear()
        sentEdits.clear()
        ready = false
        val old = socket
        socket = null
        old?.close()
    }

    fun close() { if (!over) finish(ShareStatus.CLOSED) }

    /** Closes once the last changes have arrived, or after a few seconds without a connection. */
    fun leave() {
        if (over || leaving) return
        listener = Silent
        if (!unsaved) return close()
        leaving = true
        clock.after(8.0) { close() }
    }

    private companion object {
        const val MIN_GAP = 0.08
        /** Dragging a mark sends it many times a second; bigger ones (a signature's picture) go less often. */
        const val CHARS_PER_SECOND = 100_000.0
        const val MAX_BATCH = 500
        const val MAX_BATCH_CHARS = 4_000_000
    }
}
