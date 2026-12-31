package com.pdfstudio.sdk.pdf

import com.pdfstudio.sdk.PdfPasswordException
import com.pdfstudio.sdk.PdfPermission
import com.pdfstudio.sdk.PdfPermissionException
import com.pdfstudio.sdk.viewer.trKey
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSBase
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.encryption.DecryptionMaterial
import com.tom_roush.pdfbox.pdmodel.encryption.InvalidPasswordException
import com.tom_roush.pdfbox.pdmodel.encryption.PDEncryption
import com.tom_roush.pdfbox.pdmodel.encryption.SecurityHandler
import java.io.File
import java.io.FileOutputStream
import java.io.IOException

/** Opening and saving PDFs with PdfBox, password-protected ones included: a saved copy keeps the file's protection. */
internal object Documents {
    /** @throws PdfPasswordException when [password] is neither the user nor the owner password. */
    fun load(file: File, password: String = ""): PDDocument =
        try {
            PDDocument.load(file, password, MemoryUsageSetting.setupTempFileOnly())
        } catch (e: InvalidPasswordException) {
            throw PdfPasswordException(wrong = password.isNotEmpty())
        }

    /** What the owner allows; everything for an unprotected file, or one opened with the owner password. */
    fun isProtected(file: File, password: String): Boolean = load(file, password).use { it.isEncrypted }

    fun permissions(doc: PDDocument): Set<PdfPermission> {
        val p = doc.currentAccessPermission
        if (!doc.isEncrypted || p.isOwnerPermission) return PdfPermission.entries.toSet()
        val modify = p.canModify()
        return buildSet {
            if (modify) add(PdfPermission.MODIFY)
            if (modify || p.canModifyAnnotations()) add(PdfPermission.ANNOTATE)
            if (modify || p.canModifyAnnotations() || p.canFillInForm()) add(PdfPermission.FILL_FORMS)
            if (modify || p.canAssembleDocument()) add(PdfPermission.ASSEMBLE)
        }
    }

    fun require(doc: PDDocument, permission: PdfPermission) {
        if (permission !in permissions(doc)) throw PdfPermissionException(permission)
    }

    /** Saves with the passwords, permissions and encryption the document was opened with. */
    fun save(doc: PDDocument, output: File) {
        if (doc.isEncrypted) keepProtection(doc, doc.encryption, doc.encryption.cosObject as COSDictionary)
        output.parentFile?.mkdirs()
        FileOutputStream(output).use { doc.save(it) }
    }

    /** Saves without protection: the viewer's working copy (Android's renderer can't open protected files). */
    fun saveOpen(doc: PDDocument, output: File) {
        doc.isAllSecurityToBeRemoved = true
        FileOutputStream(output).use { doc.save(it) }
    }

    /** Writes [plain] to [output] with the protection of [original], if it has any. */
    fun protectLike(original: File, password: String, plain: File, output: File) {
        load(original, password).use { from ->
            if (!from.isEncrypted) { if (plain != output) plain.copyTo(output, overwrite = true); return }
            load(plain).use { doc ->
                val dict = COSDictionary(from.encryption.cosObject as COSDictionary)
                // the key was made from the first part of the file's ID, so that has to stay
                from.document.trailer.getDictionaryObject(COSName.ID)?.let { id ->
                    doc.document.trailer.setItem(COSName.ID, COSArray().apply { (id as COSArray).forEach { add(it) } })
                }
                doc.document.encryptionDictionary = dict
                val encryption = PDEncryption(dict)
                keepProtection(doc, encryption, dict, from.encryption.securityHandler)
                doc.setEncryptionDictionary(encryption)
                output.parentFile?.mkdirs()
                FileOutputStream(output).use { doc.save(it) }
            }
        }
    }

    private fun keepProtection(
        doc: PDDocument, encryption: PDEncryption, dict: COSDictionary, opened: SecurityHandler = encryption.securityHandler,
    ) {
        val v = dict.getInt(COSName.V)
        val clear = v >= 4 && listOf(COSName.STM_F, COSName.STR_F).any { (dict.getCOSName(it) ?: COSName.IDENTITY) == COSName.IDENTITY }
        if (clear) throw IOException(trKey("This PDF is only partly encrypted, which can't be saved."))
        encryption.securityHandler = SameKey(opened, encryption.isEncryptMetaData)
        doc.isAllSecurityToBeRemoved = false
    }

    /**
     * Encrypts with the key a file was opened with. PdfBox's own handler makes a new key from both passwords, and only
     * the one typed is known.
     */
    private class SameKey(opened: SecurityHandler, private val encryptMetadata: Boolean) : SecurityHandler() {
        init {
            setEncryptionKey(opened.encryptionKey)
            isAES = opened.isAES
            keyLength = opened.keyLength.toShort()
            currentAccessPermission = opened.currentAccessPermission
        }

        override fun hasProtectionPolicy() = true
        override fun prepareDocumentForEncryption(doc: PDDocument) = Unit // the encryption dictionary stays as it is
        override fun prepareForDecryption(encryption: PDEncryption, id: COSArray, material: DecryptionMaterial) = Unit
        override fun encryptStream(stream: COSStream, objNum: Long, genNum: Int) {
            val type: COSBase? = stream.getDictionaryObject(COSName.TYPE)
            if (!encryptMetadata && type == COSName.METADATA) return
            super.encryptStream(stream, objNum, genNum)
        }
    }
}
