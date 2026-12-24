package com.pdfstudio.sdk.sharing

import com.pdfstudio.sdk.Annotation
import com.pdfstudio.sdk.viewer.EditHistory

/** What the viewer shows about the shared document. */
internal data class Sharing(
    val status: ShareStatus = ShareStatus.CONNECTING,
    /** null until the server has answered */
    val role: ShareRole? = null,
    /** everyone who has the document open, this user ([me]) included */
    val people: List<SharedPerson> = emptyList(),
    val me: String = "",
) {
    /** false once sharing has ended: the document then stays open as the user's own copy */
    val isActive get() = status == ShareStatus.CONNECTING || status == ShareStatus.LIVE
    /** opened with a viewing link, or not connected for the first time yet */
    val isViewOnly get() = isActive && (role == null || role == ShareRole.VIEW)
    val others get() = people.filter { it.id != me }
}

/**
 * The viewer's marks, undo steps and form entries while the document is shared. [marks] is the viewer's own list; the
 * viewer calls [changed] after each edit of it.
 */
internal class SharedEditor<S>(
    private val session: SharedSession,
    private val marks: MutableList<Annotation>,
    private val history: EditHistory<S>,
    private val marksOf: (S) -> List<Annotation>,
    private val withMarks: (S, List<Annotation>) -> S,
) : SharedSession.Listener {
    /** the entries made since the document was shared, as the web app's `formValues` */
    var fields: Map<String, FormValue> = emptyMap(); private set
    var info = Sharing(); private set
    private var version = 0

    var onInfo: (Sharing) -> Unit = {}
    /** marks or undo steps changed because of someone else */
    var onMarks: () -> Unit = {}
    var onFields: () -> Unit = {}
    var onRefused: (String) -> Unit = {}

    fun start() {
        // the marks come from the server; those still in a signed file are the ones it was shared with
        marks.clear()
        session.listener = this
        session.start()
    }

    fun changed() { if (info.isActive) session.push(marks.toList(), fields, version) }

    fun fill(values: Map<String, FormValue>) {
        fields = fields + values
        changed()
        onFields()
    }

    /** The page the user is on (0-based), for the list of people. */
    fun here(page: Int) = session.here(page)
    fun reconnect() = session.reconnect()
    /** Changes on their way are still sent. */
    fun leave() = session.leave()

    private fun show(next: Sharing) { if (next != info) { info = next; onInfo(next) } }

    override fun remote(batch: RemoteBatch) {
        version = batch.version
        if (batch.marks.isNotEmpty()) {
            val past = history.states
            val r = SharedMarks.rebase(past.map(marksOf), marks.toList(), batch.marks)
            history.replace(r.keep.map { withMarks(past[it], r[it]) })
            marks.clear(); marks.addAll(r.now)
            onMarks()
        }
        if (batch.fields.isNotEmpty()) {
            fields = fields.toMutableMap().apply { batch.fields.forEach { (k, v) -> if (v == null) remove(k) else put(k, v) } }
            onFields()
        }
        changed()
    }

    override fun people(people: List<SharedPerson>, me: String) = show(info.copy(people = people, me = me, role = session.role))
    override fun status(status: ShareStatus) = show(info.copy(status = status, role = session.role))
    override fun refused(why: String) = onRefused(why)
}
