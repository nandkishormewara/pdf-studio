"""
What was changed in a PDF after it was signed. pyHanko recognises form filling and further signatures; anything else counts
as an unexplained change. This adds marks (comments, highlights, drawings…), the third kind a signature allows unless the
document is certified against it (DocMDP level 3).
"""
from __future__ import annotations

from collections.abc import Iterable

from pyhanko.pdf_utils import generic
from pyhanko.pdf_utils.reader import HistoricalResolver, RawPdfPath
from pyhanko.sign.diff_analysis import (
    DEFAULT_DIFF_POLICY,
    ModificationLevel,
    ReferenceUpdate,
    StandardDiffPolicy,
    SuspiciousModification,
)
from pyhanko.sign.diff_analysis.commons import compare_dicts
from pyhanko.sign.diff_analysis.rules_api import QualifiedWhitelistRule, RelativeContext


class MarksRule(QualifiedWhitelistRule):
    """Annotations other than form fields may be added, changed and removed, as long as nothing else on the page changes."""

    def apply_qualified(self, old: HistoricalResolver, new: HistoricalResolver) -> Iterable[tuple[ModificationLevel, ReferenceUpdate]]:
        old_pages, new_pages = list(_pages(old)), list(_pages(new))
        if old_pages != new_pages:
            return  # pages were added or removed: not a mark
        for ref in old_pages:
            for update in self._page(ref, old, new):
                yield ModificationLevel.ANNOTATIONS, update

    @staticmethod
    def _page(ref: generic.Reference, old: HistoricalResolver, new: HistoricalResolver) -> Iterable[ReferenceUpdate]:
        before, after = old(ref), new(ref)
        try:
            compare_dicts(before, after, frozenset(["/Annots"]))
        except SuspiciousModification:
            return
        was, now = _annotations(before, old), _annotations(after, new)
        # form fields, signatures included, are for pyHanko's own rules
        if was is None or now is None or was.fields != now.fields:
            return
        yield ReferenceUpdate(ref)
        if now.array_ref is not None and (now.array_ref == was.array_ref or old.is_ref_unassignable(now.array_ref)):
            yield ReferenceUpdate(now.array_ref, context_checked=RelativeContext(ref, RawPdfPath("/Annots")))
        for mark in now.marks:
            if isinstance(mark, generic.IndirectObject) and mark.reference in was.mark_refs:
                yield ReferenceUpdate(mark.reference)
            for dep in new.collect_dependencies(mark, since_revision=old.revision + 1):
                yield ReferenceUpdate(dep)


class _Annotations:
    def __init__(self) -> None:
        self.array_ref: generic.Reference | None = None
        self.fields: list[generic.Reference] = []
        self.marks: list[generic.PdfObject] = []
        self.mark_refs: set[generic.Reference] = set()


def _annotations(page: generic.DictionaryObject, resolver: HistoricalResolver) -> _Annotations | None:
    """A page's annotations. None when they can't be told apart safely."""
    out = _Annotations()
    if "/Annots" not in page:
        return out
    array = page.raw_get("/Annots")
    if isinstance(array, generic.IndirectObject):
        out.array_ref = array.reference
        array = resolver(array.reference)
    if isinstance(array, generic.NullObject):
        return out
    if not isinstance(array, generic.ArrayObject):
        return None
    for i in range(len(array)):
        item = array.raw_get(i)
        ref = item.reference if isinstance(item, generic.IndirectObject) else None
        annot = resolver(ref) if ref else item
        if not isinstance(annot, generic.DictionaryObject):
            return None
        if annot.get("/Subtype") == "/Widget":
            if ref is None:
                return None
            out.fields.append(ref)
        else:
            out.marks.append(item)
            if ref is not None:
                out.mark_refs.add(ref)
    return out


def _pages(resolver: HistoricalResolver) -> Iterable[generic.Reference]:
    seen: set[generic.Reference] = set()

    def walk(ref: generic.Reference) -> Iterable[generic.Reference]:
        if ref in seen:
            return
        seen.add(ref)
        node = resolver(ref)
        if node.get("/Type") == "/Pages" or "/Kids" in node:
            kids = node["/Kids"]
            for i in range(len(kids)):
                yield from walk(kids.raw_get(i).reference)
        else:
            yield ref

    yield from walk(resolver.root.raw_get("/Pages").reference)


POLICY = StandardDiffPolicy(
    global_rules=[*DEFAULT_DIFF_POLICY.global_rules, MarksRule()],
    form_rule=DEFAULT_DIFF_POLICY.form_rule,
)
