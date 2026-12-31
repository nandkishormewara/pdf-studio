package com.pdfstudio.sdk

import com.pdfstudio.sdk.viewer.trKey
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull

/** What the server found out about one signature. [headline] says it in words. */
data class SignatureCheck(
    val field: String,
    val intact: Boolean,
    val valid: Boolean,
    val trusted: Boolean,
    val signer: String? = null,
    /** ISO 8601 */
    val signedAt: String? = null,
    val timestamped: Boolean = false,
    /** `ENTIRE_FILE` when nothing was added after this signature */
    val coverage: String? = null,
    /** what was changed after signing: LTA_UPDATES, FORM_FILLING, ANNOTATIONS or OTHER */
    val modificationLevel: String? = null,
    /** false when the later changes are not allowed by the signature */
    val changesAllowed: Boolean? = null,
    val reason: String? = null,
    val location: String? = null,
    val error: String? = null,
) {
    enum class State { GOOD, WARNING, BAD }

    private val coversAll get() = coverage == "ENTIRE_FILE"
    private val altered get() = changesAllowed == false && !coversAll

    val state get() = if (!intact || !valid || altered) State.BAD else if (trusted && coversAll) State.GOOD else State.WARNING

    /** The same words as in the web app. */
    val headline get() = when {
        !intact -> trKey("The document was altered after signing. The signature is broken.")
        !valid -> trKey("Signature is not valid")
        altered -> trKey("The document was changed after signing in a way the signature doesn't allow")
        !trusted -> trKey("Valid, but the signer's certificate is not trusted")
        coversAll -> trKey("Valid and trusted")
        else -> trKey("Valid; the document was changed after this signature")
    }

    /** What was changed after signing; null when nothing was. */
    val laterChanges get() = if (coversAll) null else when (modificationLevel) {
        null -> null
        "ANNOTATIONS" -> trKey("Comments or markup")
        "FORM_FILLING" -> trKey("Form entries or another signature")
        "OTHER" -> trKey("Other content")
        else -> trKey("Signature information")
    }

    internal companion object {
        fun list(answer: JsonElement): List<SignatureCheck> = ((answer as JsonObject)["signatures"] as JsonArray).map { e ->
            val o = e as JsonObject
            fun text(k: String) = (o[k] as? JsonPrimitive)?.contentOrNull
            fun flag(k: String) = (o[k] as? JsonPrimitive)?.booleanOrNull
            SignatureCheck(text("field").orEmpty(), flag("intact") == true, flag("valid") == true, flag("trusted") == true, text("signer"), text("signed_at"),
                flag("timestamped") == true, text("coverage"), text("modification_level"), flag("docmdp_ok"), text("reason"), text("location"), text("error"))
        }
    }
}
