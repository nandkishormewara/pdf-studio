package com.pdfstudio.sdk.viewer

import android.content.Context
import android.content.res.Configuration
import android.content.res.Resources
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.unit.LayoutDirection
import com.pdfstudio.sdk.EditTextException
import com.pdfstudio.sdk.PdfStudioServer
import com.pdfstudio.sdk.PdfStudioServerException
import java.text.DateFormat
import java.util.Date
import java.util.Locale

/*
 * English texts are the keys, as in the web app. mobile/i18n/build.mjs finds them in the code, so a text has to stand as one
 * plain literal inside tr("…") or trKey("…"), with {name} for a value.
 */

/** [text] in the user's language. */
@Composable
internal fun tr(text: String, vararg values: Pair<String, Any>): String = translator()(text, *values)

internal fun tr(context: Context, text: String, vararg values: Pair<String, Any>): String = Translator(context)(text, *values)

/** Only marks [text] for the translators. It is translated where it is shown; until then it stays English. */
internal fun trKey(text: String): String = text

/** `val tr = translator()` makes `tr("…")` work in the callbacks of a composable too. */
@Composable
internal fun translator(): Translator {
    val context = LocalContext.current
    return remember(context) { Translator(context) }
}

/** Looks texts up in the language of [context]; without one they stay English. */
internal class Translator(private val context: Context?) {
    private val locale: Locale get() = context?.resources?.configuration?.locales?.takeIf { !it.isEmpty }?.get(0) ?: Locale.getDefault()

    /** A text without a translation is shown as it is. */
    operator fun invoke(text: String, vararg values: Pair<String, Any>): String =
        fillHoles(TRANSLATION_KEYS[text]?.let { context?.resources?.getString(it) } ?: text,
            values.associate { (name, v) -> name to if (v is UserText) this(v.key, *v.values) else v })

    /** What went wrong, for the user. */
    fun error(e: Throwable): String? = when (e) {
        is PdfStudioServerException -> e.text
        is DocumentLoadException -> e.text
        is EditTextException -> e.text
        else -> null
    }?.let { this(it.key, *it.values) } ?: e.message?.let { this(it) }

    fun date(date: Date): String = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT, locale).format(date)

    /** The name of a language by its Tesseract code. The system knows them in every language. */
    fun languageName(code: String): String {
        val english = PdfStudioServer.LANGUAGE_NAMES[code] ?: code
        if (locale.language == "en") return english
        if (code == "chi_sim") return Locale.forLanguageTag("zh-Hans").getDisplayName(locale)
        val short = Locale.getISOLanguages().firstOrNull { l -> runCatching { Locale.forLanguageTag(l).isO3Language }.getOrNull() == code } ?: return english
        return Locale.forLanguageTag(short).getDisplayLanguage(locale).ifEmpty { english }
    }
}

internal val ENGLISH = Translator(null)

/** A text with the values for its holes, for an exception: its message is English, and the viewer shows it translated. */
internal class UserText(val key: String, vararg val values: Pair<String, Any>) {
    override fun toString() = fillHoles(key, values.toMap())
}

private val HOLE = Regex("\\{(\\w+)\\}")

/** Puts [values] in the {name} holes of [text]. A hole without a value stays. */
internal fun fillHoles(text: String, values: Map<String, Any>): String =
    if (values.isEmpty()) text else HOLE.replace(text) { (values[it.groupValues[1]] ?: it.value).toString() }

/** The resources of [context] in [language] (BCP 47), or null to keep the app's language. */
internal fun resourcesIn(context: Context, language: String?): Resources? {
    val locale = language?.trim()?.replace('_', '-')?.let(Locale::forLanguageTag)?.takeIf { it.language.isNotEmpty() } ?: return null
    // 0: not set, so the user's font size stays
    return context.createConfigurationContext(Configuration().apply { fontScale = 0f; setLocale(locale) }).resources
}

/** A page keeps its left and right in a right-to-left language: marks, taps and drags are in page coordinates. */
@Composable
internal fun LeftToRight(content: @Composable () -> Unit) = CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr, content = content)
