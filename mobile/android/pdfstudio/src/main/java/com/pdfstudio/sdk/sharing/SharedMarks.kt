package com.pdfstudio.sdk.sharing

import com.pdfstudio.sdk.Annotation
import com.pdfstudio.sdk.AnnotationJson
import com.pdfstudio.sdk.AnnotationKind
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlin.math.abs

internal object SharedMarks {
    private val COLOR = Regex("#[0-9a-fA-F]{3,8}")
    private val STATUS = setOf("none", "accepted", "rejected", "completed")

    /** The mark [id] in [e], or null unless it has everything its kind needs: the counterpart of the web's `isValidMark`. */
    fun read(e: JsonElement, id: String): Annotation? {
        val o = e as? JsonObject ?: return null
        fun of(k: String) = o[k]?.takeUnless { it is JsonNull }
        fun optional(k: String, ok: (JsonElement) -> Boolean) = of(k)?.let(ok) ?: true
        fun required(k: String, ok: (JsonElement) -> Boolean) = of(k)?.let(ok) ?: false

        if (id.isEmpty() || (of("id") as? JsonPrimitive)?.takeIf { it.isString }?.content != id) return null
        val kind = AnnotationKind.fromJson((of("kind") as? JsonPrimitive)?.takeIf { it.isString }?.content ?: return null) ?: return null
        val sound = required("page") { int(it) in 0..1_000_000 } && required("color", ::color) && optional("fill", ::color) &&
            required("opacity", ::num) && required("strokeWidth", ::num) &&
            listOf("author", "createdAt", "modifiedAt").all { required(it, ::text) } && required("status") { text(it) && (it as JsonPrimitive).content in STATUS } &&
            listOf("text", "comment", "calloutEnd", "intent", "subtype").all { optional(it, ::text) } && optional("fontSize", ::num) &&
            optional("rotation") { int(it) != null } &&
            optional("image") { text(it) && (it as JsonPrimitive).content.startsWith("data:image/") } &&
            optional("inset") { list(it, ::num) == 4 } && optional("callout") { list(it, ::point) >= 2 } &&
            optional("measure") { m -> m is JsonObject && m["factor"]?.let { (it as? JsonPrimitive)?.takeIf { p -> !p.isString }?.doubleOrNull?.isFinite() } == true && m["unit"]?.let(::text) == true && m["precision"]?.let { int(it) in 0..20 } == true } &&
            optional("richText") { list(it, ::run) >= 0 } &&
            optional("rect", ::box) && optional("rects") { list(it, ::box) >= 0 } && optional("points") { list(it, ::point) >= 0 } &&
            optional("paths") { list(it) { p -> list(p, ::point) > 0 } >= 0 }
        if (!sound) return null
        val complete = when (kind) {
            AnnotationKind.HIGHLIGHT, AnnotationKind.UNDERLINE, AnnotationKind.STRIKEOUT -> size(of("rects")) > 0
            AnnotationKind.INK -> size(of("paths")) > 0
            AnnotationKind.LINE, AnnotationKind.ARROW, AnnotationKind.DISTANCE, AnnotationKind.PERIMETER -> size(of("points")) >= 2
            AnnotationKind.AREA -> size(of("points")) >= 3
            else -> of("rect") != null
        }
        return if (complete) runCatching { AnnotationJson.fromJson(o) }.getOrNull() else null
    }

    private fun text(e: JsonElement) = e is JsonPrimitive && e.isString
    private fun color(e: JsonElement) = text(e) && COLOR.matches((e as JsonPrimitive).content)
    /** far outside any page, conversions to whole numbers would fail */
    private fun num(e: JsonElement?) = e is JsonPrimitive && !e.isString && e.doubleOrNull?.let { it.isFinite() && abs(it) <= 1_000_000 } == true
    private fun int(e: JsonElement) = (e as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull
    private fun point(e: JsonElement) = e is JsonObject && num(e["x"]) && num(e["y"])
    private fun box(e: JsonElement) = point(e) && num((e as JsonObject)["w"]) && num(e["h"])
    private fun run(e: JsonElement) = e is JsonObject && e["text"]?.let(::text) == true && e["color"].let { it == null || it is JsonNull || color(it) } &&
        listOf("bold", "italic", "underline").all { k -> e[k].let { it == null || it is JsonNull || (it is JsonPrimitive && !it.isString && it.booleanOrNull != null) } }
    /** how many items, or -1 unless [e] is a list of good ones */
    private fun list(e: JsonElement, ok: (JsonElement) -> Boolean): Int = if (e is JsonArray && e.all(ok)) e.size else -1
    private fun size(e: JsonElement?) = (e as? JsonArray)?.size ?: 0

    /** [list] after someone else's changes. */
    fun applied(changes: Map<String, Annotation?>, list: List<Annotation>): List<Annotation> {
        val seen = HashSet<String>()
        val out = list.mapNotNullTo(ArrayList(list.size + changes.size)) { a -> if (a.id in changes) { seen += a.id; changes[a.id] } else a }
        for ((id, m) in changes) if (m != null && seen.add(id)) out += m
        return out
    }

    /**
     * The states Undo goes back to ([past], oldest first) and the current one with someone else's changes in them, so that
     * undo takes back only the user's own work. Steps that a change made pointless (it replaced the very thing they
     * changed) are left out, so undo never seems stuck: `keep` has the indices in [past] that stay. As `remote` in
     * web/src/state/store.ts.
     */
    fun rebase(past: List<List<Annotation>>, now: List<Annotation>, changes: Map<String, Annotation?>): Rebased {
        val before = past + listOf(now)
        val after = before.map { applied(changes, it) }
        fun same(a: List<Annotation>, b: List<Annotation>) = a.size == b.size && (a == b || a.toHashSet() == b.toHashSet())
        val keep = past.indices.filter { i -> !same(after[i], after[i + 1]) || same(before[i], before[i + 1]) }
        return Rebased(after, keep)
    }

    class Rebased(private val after: List<List<Annotation>>, val keep: List<Int>) {
        val now get() = after.last()
        operator fun get(i: Int) = after[i]
    }
}
