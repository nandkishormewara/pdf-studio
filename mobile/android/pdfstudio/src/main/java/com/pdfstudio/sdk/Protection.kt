package com.pdfstudio.sdk

import com.pdfstudio.sdk.viewer.trKey
import java.io.IOException

/** A PDF needs a password to open. [wrong]: one was given, and it is not the file's user or owner password. */
class PdfPasswordException(val wrong: Boolean) :
    IOException(if (wrong) trKey("The password is not correct.") else trKey("This PDF is password-protected."))

/** What the owner of a protected PDF can allow or forbid. The owner password allows everything. */
enum class PdfPermission { MODIFY, ANNOTATE, FILL_FORMS, ASSEMBLE }

/** The owner of a protected PDF doesn't allow this change; opening it with the owner password does. */
class PdfPermissionException(val permission: PdfPermission) :
    IOException(trKey("The owner of this PDF doesn't allow this change. Use the owner password."))
