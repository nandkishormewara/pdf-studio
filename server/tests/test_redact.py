"""Redaction inside the page's content: what is under a mark is gone, the rest is still text, and doubtful pages become a picture."""
from __future__ import annotations

import io

import pikepdf
import pypdfium2 as pdfium
import pytest
from PIL import Image
from pikepdf import Array, Dictionary, Name

from app.redact import TextTarget, redact_pdf


def page(ops: str | bytes, rotate: int = 0, **resources) -> bytes:
    pdf = pikepdf.new()
    made = {}
    for kind, items in resources.items():
        made[f"/{kind}"] = Dictionary({f"/{k}": v(pdf) if callable(v) else v for k, v in items.items()})
    made.setdefault("/Font", Dictionary(F1=Dictionary(Type=Name.Font, Subtype=Name.Type1, BaseFont=Name.Helvetica)))
    pdf.pages.append(pikepdf.Page(pdf.make_indirect(Dictionary(
        Type=Name.Page, MediaBox=[0, 0, 600, 800], Rotate=rotate, Resources=Dictionary(made),
        Contents=pdf.make_stream(ops if isinstance(ops, bytes) else ops.encode())))))
    out = io.BytesIO()
    pdf.save(out)
    return out.getvalue()


def text(data: bytes) -> str:
    doc = pdfium.PdfDocument(data)
    try:
        return doc[0].get_textpage().get_text_range()
    finally:
        doc.close()


def place(data: bytes, word: str) -> tuple:
    doc = pdfium.PdfDocument(data)
    try:
        tp = doc[0].get_textpage()
        return tp.get_charbox(tp.get_text_range().index(word))
    finally:
        doc.close()


def picture(data: bytes) -> Image.Image:
    doc = pdfium.PdfDocument(data)
    try:
        return doc[0].render(scale=1).to_pil().convert("RGB")
    finally:
        doc.close()


def everything(data: bytes) -> bytes:
    """All that is in the file, unpacked."""
    with pikepdf.open(io.BytesIO(data)) as pdf:
        return b"\n".join(o.read_bytes() if isinstance(o, pikepdf.Stream) and o.get("/Filter") != Name.DCTDecode else o.unparse() for o in pdf.objects)


def redact(data: bytes, *boxes, texts=None):
    out, report = redact_pdf(data, {0: list(boxes)}, texts={0: texts} if texts else None)
    return out, report


LINE = "BT /F1 14 Tf 72 700 Td (Name: ) Tj [(Jo) 20 (hn D) -30 (oe)] TJ (, class 12) Tj 0 -14 Td (Next line, gyp) Tj ET"


def test_only_the_marked_letters_go():
    src = page(LINE)
    out, report = redact(src, texts=[TextTarget("John Doe", (112, 698, 170, 712))])
    assert report.image_pages == []
    assert "Name: " in text(out) and ", class 12" in text(out) and "Next line, gyp" in text(out)
    for part in ("John", "Doe", "hn", "oe"):
        assert part not in text(out)
    assert b"hn D" not in everything(out)
    for word in ("Name", ", class", "Next"):  # nothing has moved
        assert place(out, word) == pytest.approx(place(src, word), abs=0.05)
    assert picture(out).getpixel((130, 95)) == (0, 0, 0)


@pytest.mark.parametrize("rotate,ops", [
    (90, LINE),
    (0, "q 0.5 0 0 0.5 0 350 cm BT /F1 28 Tf 144 700 Td (Name: John Doe, class 12) Tj ET Q"),
    (0, "BT /F1 1 Tf 14 0 0 14 72 700 Tm 120 Tz 0.1 Tc 0.2 Tw 16 TL (Name: ) Tj (John Doe) Tj (, class 12) ' (more) Tj ET"),
])
def test_text_set_in_other_ways(rotate, ops):
    src = page(ops, rotate)
    out, report = redact(src, texts=[TextTarget("John Doe", (112, 690, 190, 712))])
    assert report.image_pages == []
    assert "John" not in text(out) and "Doe" not in text(out) and "Name" in text(out)
    assert place(out, "class") == pytest.approx(place(src, "class"), abs=0.05)


def test_copies_of_the_text_and_unused_parts_go_too():
    ops = "/Span << /ActualText (SECRET1) >> BDC BT /F1 14 Tf 72 700 Td (Hidden) Tj ET EMC /P /M1 BDC BT /F1 14 Tf 72 600 Td (Shown) Tj ET EMC"
    out, report = redact(page(ops, Properties={"M1": Dictionary(E=pikepdf.String("SECRET2"))}, XObject={"X": lambda pdf: pdf.make_stream(b"(SECRET3)", Subtype=Name.Form, BBox=[0, 0, 1, 1])}), (70, 690, 130, 715))
    assert report.image_pages == [] and "Shown" in text(out)
    for secret in (b"SECRET1", b"SECRET2", b"SECRET3", b"Hidden"):
        assert secret not in everything(out)


def test_text_nobody_sees_goes_as_well():
    # invisible (as under a scan), white, and outside the clip
    ops = "BT /F1 14 Tf 3 Tr 72 700 Td (Invisible) Tj 0 Tr 1 g 0 -20 Td (White) Tj ET q 0 0 10 10 re W n BT /F1 14 Tf 72 660 Td (Clipped) Tj ET Q"
    out, report = redact(page(ops), (60, 640, 200, 720))
    assert report.image_pages == []
    assert not text(out).strip()
    for secret in (b"Invisible", b"White", b"Clipped"):
        assert secret not in everything(out)


def test_parts_used_twice_lose_the_text_only_where_it_is_marked():
    form = lambda pdf: pdf.make_stream(b"BT /F1 14 Tf 0 0 Td (Stamp) Tj ET", Type=Name.XObject, Subtype=Name.Form, BBox=[0, -5, 100, 20])
    out, report = redact(page("q 1 0 0 1 72 700 cm /X Do Q q 1 0 0 1 72 500 cm /X Do Q", XObject={"X": form}), (70, 690, 130, 715))
    assert report.image_pages == []
    assert text(out).count("Stamp") == 1 and place(out, "Stamp")[1] == pytest.approx(500, abs=1)


def image(mode="RGB", colour=(200, 40, 40), secret=(10, 200, 10), smask=False):
    def make(pdf):
        im = Image.new("RGB", (100, 100), colour)
        im.paste(secret, (50, 0, 100, 50))  # top right
        x = pdf.make_stream(im.tobytes(), Type=Name.XObject, Subtype=Name.Image, Width=100, Height=100, BitsPerComponent=8, ColorSpace=Name.DeviceRGB)
        if smask:
            m = Image.new("L", (100, 100), 255)
            m.paste(0, (50, 0, 100, 50))
            x.SMask = pdf.make_stream(m.tobytes(), Type=Name.XObject, Subtype=Name.Image, Width=100, Height=100, BitsPerComponent=8, ColorSpace=Name.DeviceGray)
        return x
    return make


@pytest.mark.parametrize("smask", [False, True])
def test_pixels_under_a_mark_are_painted_over(smask):
    out, report = redact(page("q 200 0 0 200 100 400 cm /I Do Q BT /F1 14 Tf 72 700 Td (Caption) Tj ET", XObject={"I": image(smask=smask)}), (199, 499, 302, 602))
    assert report.image_pages == [] and "Caption" in text(out)
    with pikepdf.open(io.BytesIO(out)) as pdf:
        (x,) = pdf.pages[0].obj.Resources.XObject.values()
        im = pikepdf.PdfImage(x).as_pil_image().convert("RGB")
        assert (im.getpixel((75, 25)), im.getpixel((25, 75))) == ((0, 0, 0), (200, 40, 40))
        assert (10, 200, 10) not in [c for _, c in im.getcolors()]
        if smask:
            assert pikepdf.PdfImage(x.SMask).as_pil_image().getpixel((75, 25)) == 255


def test_lines_and_boxes_are_cut_at_the_mark():
    # a row's background, a frame of two rectangles, a rule through the mark, and a bar that is under it completely
    ops = "0.9 g 50 690 400 30 re f 0.2 g 50 600 400 200 re 450 602 -400 196 re f 2 w 50 705 m 450 705 l S 1 0 0 rg 212 696 33 9 re f"
    out, report = redact(page(ops), (200, 685, 260, 725))
    assert report.image_pages == []
    raw = everything(out)
    assert b"212 696 33 9" not in raw and b"50 690 400 30" not in raw
    a, b = picture(page(ops)), picture(out)
    for x, y in ((100, 90), (300, 95), (100, 150), (300, 199), (460, 95)):
        assert a.getpixel((x, y)) == b.getpixel((x, y))
    assert b.getpixel((230, 95)) == (0, 0, 0)


@pytest.mark.parametrize("ops,resources", [
    ("0 0 m 100 700 300 700 500 0 c S", {}),  # a curve that goes on under the mark
    ("BT /F2 14 Tf 90 620 Td (Secret) Tj ET", {"Font": {"F2": Dictionary(Type=Name.Font, Subtype=Name.Type1, BaseFont=Name.Unknown)}}),
    ("BT /F2 14 Tf 90 620 Td <00010002> Tj ET", {"Font": {"F2": Dictionary(Type=Name.Font, Subtype=Name.Type0, BaseFont=Name.X, Encoding=Name("/90ms-RKSJ-H"), DescendantFonts=Array([Dictionary(Type=Name.Font, Subtype=Name.CIDFontType2, BaseFont=Name.X)]))}}),
    ("BT /F1 60 Tf 7 Tr 90 600 Td (Secret) Tj ET 0 0 600 800 re f", {}),  # text as a stencil
    ("q 100 0 0 100 80 580 cm BI /W 1 /H 1 /BPC 8 /CS /G ID \x80 EI Q", {}),
])
def test_pages_in_doubt_become_a_picture(ops, resources):
    out, report = redact(page(ops.encode("latin-1"), **resources), (80, 400, 300, 640))
    assert report.image_pages == [0]
    assert "Secret" not in text(out) and b"Secret" not in everything(out)
    assert picture(out).getpixel((150, 200)) == (0, 0, 0)


def test_damaged_content():
    out, _ = redact(page("BT /F1 14 Tf 90 620 Td (Secret) Tj Q Q ET EMC BT /F1 14 Tf 90 600 Td (Secret"), (80, 400, 300, 640))
    assert "Secret" not in text(out) and b"Secret" not in everything(out)
