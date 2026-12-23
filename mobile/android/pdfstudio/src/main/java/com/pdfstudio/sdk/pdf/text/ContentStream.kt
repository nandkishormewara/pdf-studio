package com.pdfstudio.sdk.pdf.text

import java.io.ByteArrayOutputStream

/** A value in a content stream. */
internal sealed interface Operand {
    class Num(val v: Double) : Operand
    class Name(val v: String) : Operand
    class Str(val v: ByteArray) : Operand
    class Arr(val v: List<Operand>) : Operand
    class Dict(val v: Map<String, Operand>, /** where each entry (key and value) is */ val at: Map<String, IntRange>) : Operand
    data object Other : Operand
}

internal val Operand?.number: Double? get() = (this as? Operand.Num)?.v
internal val Operand?.name: String? get() = (this as? Operand.Name)?.v

/** [start] and [end]: from the first operand to the end of the operator. */
internal class ContentOp(val op: String, val args: List<Operand>, val start: Int, val end: Int) {
    fun num(i: Int): Double = args.getOrNull(i).number ?: 0.0
}

internal class Edit(val start: Int, val end: Int, val text: String)

/**
 * A PDF content stream split into operators, each with its place in the bytes, so that one operator can be replaced while
 * everything else stays exactly as it was. Same as the web's contentStream.ts.
 */
internal class ContentParser private constructor(private val b: ByteArray) {
    private class Word(val v: String)
    private object Stray

    private var p = 0

    private fun at(i: Int): Int = if (i in b.indices) b[i].toInt() and 255 else -1

    private fun skip() {
        while (p < b.size) {
            if (white(at(p))) p++ else if (at(p) == '%'.code) { while (p < b.size && at(p) != 10 && at(p) != 13) p++ } else return
        }
    }

    private fun word(): String {
        val s = p
        while (p < b.size && !white(at(p)) && !delimiter(at(p))) p++
        return String(b, s, p - s, Charsets.ISO_8859_1)
    }

    private fun literal(): ByteArray {
        val out = ByteArrayOutputStream()
        var depth = 1
        p++
        while (p < b.size) {
            var c = at(p++)
            if (c == '('.code) depth++
            else if (c == ')'.code) { if (--depth == 0) break }
            else if (c == '\\'.code) {
                if (p >= b.size) break
                c = at(p++)
                when (c) {
                    in 48..55 -> {
                        var v = c - 48
                        for (i in 0 until 2) { val d = at(p); if (d !in 48..55) break; v = v * 8 + d - 48; p++ }
                        out.write(v and 255); continue
                    }
                    13 -> { if (at(p) == 10) p++; continue }
                    10 -> continue
                    'n'.code -> c = 10
                    'r'.code -> c = 13
                    't'.code -> c = 9
                    'b'.code -> c = 8
                    'f'.code -> c = 12
                }
            } else if (c == 13) { if (at(p) == 10) p++; c = 10 }
            out.write(c)
        }
        return out.toByteArray()
    }

    private fun hex(): ByteArray {
        val out = ByteArrayOutputStream()
        var high = -1
        p++
        while (p < b.size && at(p) != '>'.code) {
            val v = Character.digit(at(p++), 16)
            if (v < 0) continue
            if (high >= 0) { out.write(high * 16 + v); high = -1 } else high = v
        }
        p++
        if (high >= 0) out.write(high * 16)
        return out.toByteArray()
    }

    private fun next(): Any {
        val c = at(p)
        when (c) {
            '('.code -> return Operand.Str(literal())
            '/'.code -> { p++; return Operand.Name(name(word())) }
            '['.code -> {
                p++
                val v = ArrayList<Operand>()
                while (true) {
                    skip()
                    if (p >= b.size) break
                    if (at(p) == ']'.code) { p++; break }
                    (next() as? Operand)?.let(v::add)
                }
                return Operand.Arr(v)
            }
            '<'.code -> {
                if (at(p + 1) != '<'.code) return Operand.Str(hex())
                p += 2
                val v = HashMap<String, Operand>(); val where = HashMap<String, IntRange>()
                while (true) {
                    skip()
                    if (p >= b.size) break
                    if (at(p) == '>'.code) { p += 2; break }
                    val s = p
                    val k = (next() as? Operand).name ?: continue
                    skip()
                    if (p >= b.size || at(p) == '>'.code) continue
                    (next() as? Operand)?.let { v[k] = it; where[k] = s until p }
                }
                return Operand.Dict(v, where)
            }
        }
        if (delimiter(c)) { p++; return Stray }
        val w = word()
        number(w)?.let { return Operand.Num(it) }
        return if (w == "true" || w == "false" || w == "null") Operand.Other else Word(w)
    }

    private fun ops(): List<ContentOp> {
        val out = ArrayList<ContentOp>()
        var args = ArrayList<Operand>()
        var start = -1
        while (true) {
            skip()
            if (p >= b.size) break
            val s = p
            val t = next()
            if (t === Stray) continue
            if (start < 0) start = s
            if (t is Operand) { args.add(t); continue }
            val op = (t as Word).v
            if (op == "BI") skipImage()
            p = minOf(p, b.size)
            out.add(ContentOp(op, args, start, p))
            args = ArrayList()
            start = -1
        }
        return out
    }

    /** Past an inline image's data, up to an EI that stands alone and is followed by something that reads as content. */
    private fun skipImage() {
        fun end(i: Int) = i >= b.size || white(at(i))
        while (p < b.size && !(at(p) == 'I'.code && at(p + 1) == 'D'.code && white(at(p - 1)) && end(p + 2))) p++
        p += 3
        while (p < b.size) {
            if (at(p) == 'E'.code && at(p + 1) == 'I'.code && white(at(p - 1)) && end(p + 2) &&
                (p + 2 until minOf(b.size, p + 12)).all { white(at(it)) || at(it) in 32..126 }) break
            p++
        }
        p += 2
    }

    companion object {
        fun parse(b: ByteArray): List<ContentOp> = ContentParser(b).ops()

        private fun white(c: Int) = c == 32 || c == 10 || c == 13 || c == 9 || c == 12 || c == 0
        private fun delimiter(c: Int) = c >= 0 && c.toChar() in "()<>[]{}/%"

        /** With `#xx` decoded, and read as PdfBox reads the names of resources. */
        private fun name(w: String): String {
            val out = ByteArrayOutputStream()
            var i = 0
            while (i < w.length) {
                val h = if (w[i] == '#' && i + 2 < w.length) Character.digit(w[i + 1], 16) * 16 + Character.digit(w[i + 2], 16) else -1
                if (h >= 0 && Character.digit(w[i + 2], 16) >= 0) { out.write(h); i += 3 } else out.write(w[i++].code)
            }
            val bytes = out.toByteArray()
            return runCatching { Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(bytes)).toString() }.getOrElse { String(bytes, charset("windows-1252")) }
        }

        private val NUMBER = Regex("""^([+-]*)(\d+\.?\d*|\.\d+)""")

        /** Like JavaScript's parseFloat, with extra signs left out. */
        private fun number(w: String): Double? {
            val m = NUMBER.find(w) ?: return null
            return m.groupValues[2].toDouble() * if (m.groupValues[1].endsWith("-")) -1 else 1
        }

        /** The bytes with the given ranges replaced, set apart from their neighbours by spaces. Ranges must not overlap. */
        fun splice(b: ByteArray, edits: List<Edit>): ByteArray {
            val out = ByteArrayOutputStream()
            var at = 0
            for (e in edits.sortedBy { it.start }) {
                out.write(b, at, e.start - at)
                out.write(" ${e.text} ".toByteArray(Charsets.ISO_8859_1))
                at = e.end
            }
            out.write(b, at, b.size - at)
            return out.toByteArray()
        }
    }
}
