"""Writes mobile/shared/encrypted/*.pdf: one small page with text, a link, a text field and a highlight, protected with each
standard PDF encryption. Read by the web, iOS and Android tests.

Passwords: user "user", owner "owner"; the `restricted-*` files open without a password but forbid changes.
Run: server/.venv/bin/python server/tests/make_encrypted_fixtures.py
"""
from __future__ import annotations

from pathlib import Path

import pikepdf
from pikepdf import Array, Dictionary, Name, String

OUT = Path(__file__).resolve().parents[2] / "mobile" / "shared" / "encrypted"


def sample() -> pikepdf.Pdf:
    pdf = pikepdf.new()
    font = pdf.make_indirect(Dictionary(Type=Name.Font, Subtype=Name.Type1, BaseFont=Name.Helvetica))
    page = pdf.add_blank_page(page_size=(612, 792))
    page.obj.Resources = Dictionary(Font=Dictionary(F1=font))
    page.obj.Contents = pdf.make_stream(b"BT /F1 14 Tf 72 700 Td (Secret page (one)) Tj ET")
    link = Dictionary(Type=Name.Annot, Subtype=Name.Link, Rect=[72, 600, 200, 620], Border=[0, 0, 0],
                      A=Dictionary(S=Name.URI, URI=String("https://example.com/")))
    mark = Dictionary(Type=Name.Annot, Subtype=Name.Highlight, Rect=[72, 696, 180, 712], C=[1, 0.85, 0.3], NM=String("mark-1"),
                      QuadPoints=[72, 712, 180, 712, 72, 696, 180, 696], T=String("User 1"), Contents=String("शाबाश (good)"), F=4)
    field = pdf.make_indirect(Dictionary(Type=Name.Annot, Subtype=Name.Widget, FT=Name.Tx, T=String("name"), V=String("Asha"),
                                         DA=String("/Helv 12 Tf 0 g"), Rect=[72, 500, 300, 522], F=4))
    page.obj.Annots = Array([pdf.make_indirect(link), pdf.make_indirect(mark), field])
    pdf.Root.AcroForm = Dictionary(Fields=[field], DR=Dictionary(Font=Dictionary(Helv=font)), DA=String("/Helv 12 Tf 0 g"))
    pdf.docinfo["/Title"] = "Protected sample"
    return pdf


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    locked = pikepdf.Permissions(modify_annotation=False, modify_form=False, modify_other=False, modify_assembly=False, extract=False)
    kinds = {
        "rc4-40": dict(R=2, aes=False, metadata=False),
        "rc4-128": dict(R=3, aes=False, metadata=False),
        "aes-128": dict(R=4, aes=True),
        "aes-256-r5": dict(R=5, aes=True),
        "aes-256": dict(R=6, aes=True),
    }
    for name, kind in kinds.items():
        streams = pikepdf.ObjectStreamMode.generate if name in ("aes-128", "aes-256") else pikepdf.ObjectStreamMode.disable
        sample().save(OUT / f"{name}.pdf", encryption=pikepdf.Encryption(user="user", owner="owner", **kind), object_stream_mode=streams)
    for name in ("aes-128", "aes-256"):
        sample().save(OUT / f"restricted-{name}.pdf", encryption=pikepdf.Encryption(user="", owner="owner", allow=locked, **kinds[name]),
                      object_stream_mode=pikepdf.ObjectStreamMode.generate)


if __name__ == "__main__":
    main()
