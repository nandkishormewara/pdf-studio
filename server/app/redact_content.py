"""
Redaction inside a page's content: takes out what lies under the marks and leaves the rest as it is, so the page keeps
its text, links and sharpness.

What is under a mark is removed from the file, never just covered:
  * letters: taken out of their text operators, with one gap for all letters in a row;
  * pictures: the pixels are painted over in a new copy;
  * straight lines and rectangles: cut at the mark; drawings that lie under a mark completely: removed;
  * replacement texts (/ActualText and others) are dropped from the whole page.

Anything this module is not sure about raises `Unsure`, and the caller turns the page into a picture instead: other
drawings that reach under a mark, fonts whose letters can't be measured, soft masks and so on. `check` then looks at the
finished page with PDFium, which knows nothing of the code here.
"""
from __future__ import annotations

import io
import math
from collections import defaultdict
from dataclasses import dataclass, field, replace

import pikepdf
import pypdfium2 as pdfium
import pypdfium2.raw as pdfium_c
from PIL import Image, ImageChops, ImageDraw, ImageFilter
from pikepdf import Array, Dictionary, Name, Operator

from .render import MAX_PIXELS, render_unrotated

Box = tuple[float, float, float, float]
Matrix = tuple[float, float, float, float, float, float]
Point = tuple[float, float]
IDENTITY: Matrix = (1, 0, 0, 1, 0, 0)

# A letter of a neighbouring line may reach a little under a mark. It stays when more than half of it can be seen; for the
# box that a letter is given here, which is larger than its ink, that is a little less.
COVERED, INK_COVERED = 0.4, 0.5


class Unsure(Exception):
    """The page can't be redacted in place with certainty."""


class Left(Unsure):
    """Letters were found under the marks: `ink` is where."""

    def __init__(self, ink: list[Box]):
        super().__init__("a letter is left under a mark")
        self.ink = ink


def mul(a: Matrix, b: Matrix) -> Matrix:
    """First a, then b."""
    return (a[0] * b[0] + a[1] * b[2], a[0] * b[1] + a[1] * b[3], a[2] * b[0] + a[3] * b[2], a[2] * b[1] + a[3] * b[3],
            a[4] * b[0] + a[5] * b[2] + b[4], a[4] * b[1] + a[5] * b[3] + b[5])


def apply(m: Matrix, x: float, y: float) -> Point:
    return m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]


def invert(m: Matrix) -> Matrix:
    det = m[0] * m[3] - m[1] * m[2]
    if abs(det) < 1e-12:
        raise Unsure("flat matrix")
    return (m[3] / det, -m[1] / det, -m[2] / det, m[0] / det, (m[2] * m[5] - m[3] * m[4]) / det, (m[1] * m[4] - m[0] * m[5]) / det)


def quad(m: Matrix, x1: float, y1: float, x2: float, y2: float) -> list[Point]:
    return [apply(m, x1, y1), apply(m, x2, y1), apply(m, x2, y2), apply(m, x1, y2)]


def bounds(points: list[Point]) -> Box:
    xs, ys = [p[0] for p in points], [p[1] for p in points]
    return min(xs), min(ys), max(xs), max(ys)


def touches(a: Box, b: Box) -> bool:
    return a[0] <= b[2] and b[0] <= a[2] and a[1] <= b[3] and b[1] <= a[3]


def inside(a: Box, b: Box) -> bool:
    return a[0] >= b[0] and a[1] >= b[1] and a[2] <= b[2] and a[3] <= b[3]


def covered(q: list[Point], boxes: list[Box]) -> float:
    """How much of a parallelogram lies under the boxes, 0 to 1."""
    if not any(touches(bounds(q), b) for b in boxes):
        return 0
    steps = 8
    hits = 0
    for i in range(steps):
        for j in range(steps):
            u, v = (i + 0.5) / steps, (j + 0.5) / steps
            x = q[0][0] + u * (q[1][0] - q[0][0]) + v * (q[3][0] - q[0][0])
            y = q[0][1] + u * (q[1][1] - q[0][1]) + v * (q[3][1] - q[0][1])
            hits += any(b[0] <= x <= b[2] and b[1] <= y <= b[3] for b in boxes)
    return hits / steps ** 2


# ------------------------------------------------------------------ fonts


class Font:
    """Splits a string into codes and knows how wide each one is (for size 1)."""

    def __init__(self, obj: pikepdf.Object):
        subtype = obj.get("/Subtype")
        self.two_bytes = subtype == Name.Type0
        self.widths: dict[int, float] = {}
        self.default: float | None = None
        if self.two_bytes:
            if obj.get("/Encoding") != Name("/Identity-H"):
                raise Unsure("font encoding")
            inner = obj.DescendantFonts[0]
            self.default = float(inner.get("/DW", 1000)) / 1000
            self._cid_widths(inner.get("/W", Array()))
        elif subtype in (Name.Type1, Name.TrueType, Name.MMType1):
            inner = obj
            if "/Widths" in obj:
                first = int(obj.get("/FirstChar", 0))
                self.widths = {first + i: float(w) / 1000 for i, w in enumerate(obj.Widths)}
                self.default = float(obj.get("/FontDescriptor", Dictionary()).get("/MissingWidth", 0)) / 1000
            else:
                self.widths = standard_widths(obj)
        else:
            raise Unsure("font type")
        about = inner.get("/FontDescriptor", Dictionary())
        self.top = min(0.95, max(0.72, float(about.get("/Ascent", 0)) / 1000))
        self.bottom = max(-0.35, min(-0.2, float(about.get("/Descent", 0)) / 1000))

    def _cid_widths(self, w: Array) -> None:
        i = 0
        while i < len(w):
            first = int(w[i])
            if isinstance(w[i + 1], Array):
                for k, v in enumerate(w[i + 1]):
                    self.widths[first + k] = float(v) / 1000
                i += 2
            else:
                last = int(w[i + 1])
                if last - first > 65535:
                    raise Unsure("font widths")
                for k in range(first, last + 1):
                    self.widths[k] = float(w[i + 2]) / 1000
                i += 3

    def codes(self, s: bytes) -> list[bytes]:
        if not self.two_bytes:
            return [s[i:i + 1] for i in range(len(s))]
        if len(s) % 2:
            raise Unsure("odd string")
        return [s[i:i + 2] for i in range(0, len(s), 2)]

    def width(self, code: bytes) -> float:
        w = self.widths.get(int.from_bytes(code, "big"), self.default)
        if w is None:
            raise Unsure("unknown width")
        return w


def standard_widths(font: pikepdf.Object) -> dict[int, float]:
    """Widths of one of the 14 fonts every reader has, which files may leave out."""
    name = str(font.get("/BaseFont", "")).lstrip("/")
    encoding = font.get("/Encoding")
    if not name.startswith(("Helvetica", "Times", "Courier")) or encoding not in (None, Name.WinAnsiEncoding):
        raise Unsure("font without widths")
    doc = pdfium.PdfDocument.new()
    try:
        handle = pdfium_c.FPDFText_LoadStandardFont(doc, name.encode())
        if not handle:
            raise Unsure("font without widths")
        out = {}
        for code in range(32, 256 if encoding is not None else 127):
            char = bytes([code]).decode("cp1252", "ignore")
            # the two characters that StandardEncoding has in other places
            if not char or (encoding is None and char in "'`"):
                continue
            width = pdfium_c.c_float()
            if pdfium_c.FPDFFont_GetGlyphWidth(handle, ord(char), 1000.0, width):
                out[code] = width.value / 1000
        pdfium_c.FPDFFont_Close(handle)
        return out
    finally:
        doc.close()


# ------------------------------------------------------------------ the page


@dataclass
class State:
    ctm: Matrix
    clip: Box | None = None
    line: float = 1
    font: Font | None = None
    size: float = 0
    char: float = 0
    word: float = 0
    stretch: float = 1
    leading: float = 0
    rise: float = 0
    mode: int = 0


@dataclass
class Report:
    removed: list[Box] = field(default_factory=list)  # what was taken out, also where it was visible beside a mark
    grazed: list[Box] = field(default_factory=list)  # letters left in that reach under a mark


@dataclass
class Path:
    """One part of a drawing: its operators as they were, and its corners on the page."""
    ops: list = field(default_factory=list)
    points: list[Point] = field(default_factory=list)
    curved: bool = False
    closed: bool = False

    def straight(self) -> bool:
        """Only horizontal and vertical lines."""
        p = self.points + ([self.points[0]] if self.closed else [])
        return not self.curved and all(abs(a[0] - b[0]) < 0.01 or abs(a[1] - b[1]) < 0.01 for a, b in zip(p, p[1:]))

    def rectangle(self) -> bool:
        p = self.points[:-1] if len(self.points) == 5 and math.dist(self.points[0], self.points[4]) < 0.01 else self.points
        return len(p) == 4 and Path(points=p, closed=True, curved=self.curved).straight() and math.dist(p[0], p[1]) + math.dist(p[1], p[2]) + 0.05 > (
            abs(p[0][0] - p[2][0]) + abs(p[0][1] - p[2][1]))


class Content:
    def __init__(self, pdf: pikepdf.Pdf, boxes: list[Box], fill: tuple[int, int, int], found: list[Box]):
        self.pdf, self.boxes, self.fill = pdf, boxes, fill
        self.found = [((b[0] + b[2]) / 2, (b[1] + b[3]) / 2) for b in found]  # letters that must go
        self.report = Report()
        self.fonts: dict = {}

    def run(self, stream, resources: pikepdf.Object, ctm: Matrix, depth: int = 0) -> tuple[bytes, Dictionary]:
        """The content without what is under the boxes, and only the resources it still uses."""
        if depth > 8:
            raise Unsure("nested too deeply")
        self_out: list = []
        used: dict[str, dict[str, pikepdf.Object]] = defaultdict(dict)
        state, stack = State(ctm), []
        tm = tlm = IDENTITY
        pending = 0.0  # the gap that removed letters leave, until the next letter that stays
        path: list[Path] = []
        clip = None
        marks: list[bool] = []

        def emit(op: str, *args) -> None:
            self_out.append((list(args), Operator(op)))

        def resource(kind: str, name) -> pikepdf.Object:
            try:
                found = resources[kind][str(name)]
            except KeyError as exc:
                raise Unsure("missing resource") from exc
            used[kind][str(name)] = found
            return found

        def user(p: Point) -> Point:
            return apply(invert(state.ctm), *p)

        def show(items: list, original: tuple) -> None:
            nonlocal tm, pending
            s = state
            if s.font is None or not s.size or not s.stretch:
                raise Unsure("text without a font")
            if s.mode > 3:
                raise Unsure("text used as a mask")
            out: list = []
            run = bytearray()
            changed = pending != 0
            was_removed = False

            def flush() -> None:
                if run:
                    out.append(pikepdf.String(bytes(run)))
                    run.clear()

            def gap(d: float) -> None:
                flush()
                if d:
                    out.append(round(-d * 1000 / (s.size * s.stretch), 2))

            for item in items:
                if not isinstance(item, bytes):
                    d = -float(item) / 1000 * s.size * s.stretch
                    tm = mul((1, 0, 0, 1, d, 0), tm)
                    if pending:
                        pending += d
                    else:
                        gap(d)
                    continue
                for code in s.font.codes(item):
                    w = s.font.width(code)
                    m = mul((s.size * s.stretch, 0, 0, s.size, 0, s.rise), mul(tm, s.ctm))
                    # letters without a width sit on their neighbour
                    q = quad(m, 0, s.font.bottom, w, s.font.top) if w else quad(m, -0.5, s.font.bottom, 0.5, s.font.top)
                    share = covered(q, self.boxes)
                    b = bounds(q)
                    remove = share >= COVERED or (not w and was_removed) or any(b[0] <= x <= b[2] and b[1] <= y <= b[3] for x, y in self.found)
                    d = (w * s.size + s.char + (s.word if code == b" " else 0)) * s.stretch
                    if remove:
                        self.report.removed.append(b)
                        pending += d
                        changed = True
                    else:
                        if any(touches(b, o) for o in self.boxes):
                            self.report.grazed.append(b)
                        if pending:
                            gap(pending)
                            pending = 0.0
                        run += code
                    was_removed = remove
                    tm = mul((1, 0, 0, 1, d, 0), tm)
            flush()
            if not changed:
                self_out.append(original)
            elif any(isinstance(o, pikepdf.String) for o in out):
                emit("TJ", Array(out))
            else:
                pending += sum(-float(o) / 1000 * s.size * s.stretch for o in out)

        def next_line(x: float, y: float) -> None:
            nonlocal tm, tlm, pending
            tlm = tm = mul((1, 0, 0, 1, x, y), tlm)
            pending = 0.0

        def paint(op: str) -> None:
            nonlocal path, clip
            parts, clipping = path, clip
            path, clip = [], None
            if not parts:
                return
            pad = 0.0
            if op not in ("f", "F", "f*", "n"):
                c = state.ctm
                pad = max(0.5, state.line * max(math.hypot(c[0], c[1]), math.hypot(c[2], c[3])) / 2)

            def area(p: Path) -> Box:
                b = bounds(p.points)
                return b[0] - pad, b[1] - pad, b[2] + pad, b[3] + pad

            def hit(p: Path) -> bool:
                return any(touches(area(p), b) for b in self.boxes)

            whole = bounds([p for part in parts for p in part.points])
            if clipping:
                if len(parts) == 1 and parts[0].rectangle():
                    old = state.clip
                    state.clip = whole if old is None else (max(whole[0], old[0]), max(whole[1], old[1]), min(whole[2], old[2]), min(whole[3], old[3]))
                    if op == "n" and any(inside(whole, b) for b in self.boxes):
                        # everything drawn in it is under a mark, and its size could tell how long the text was
                        emit("re", 0, 0, 0, 0), emit(clipping), emit("n")
                        return
                elif any(map(hit, parts)):
                    raise Unsure("clipped to a shape")
                if op != "n" and any(map(hit, parts)):
                    raise Unsure("clipped and painted")
            elif op == "n":
                return
            if clipping or not any(map(hit, parts)):
                for part in parts:
                    self_out.extend(part.ops)
                if clipping:
                    emit(clipping)
                emit(op)
                return
            if op in ("s", "b", "b*"):
                parts[-1].closed = True
                parts[-1].ops.append(([], Operator("h")))
            filled = {"f": "f", "F": "f", "f*": "f*", "B": "f", "b": "f", "B*": "f*", "b*": "f*"}.get(op)
            stroked = op not in ("f", "F", "f*")
            left = [p for p in parts if not any(inside(area(p), b) for b in self.boxes)]
            if any(hit(p) and not (p.straight() and (not filled or p.rectangle())) for p in left):
                raise Unsure("drawing under a mark")
            if filled and left:
                for part in left:
                    if not hit(part):
                        self_out.extend(part.ops)
                        continue
                    # drawn the same way round as before: a frame is often a rectangle in a rectangle, one of them reversed
                    q = part.points
                    clockwise = (q[1][0] - q[0][0]) * (q[2][1] - q[1][1]) - (q[1][1] - q[0][1]) * (q[2][0] - q[1][0]) < 0
                    for r in without(bounds(q), self.boxes):
                        a, b = user((r[0], r[1])), user((r[2], r[3]))
                        c = state.ctm
                        if clockwise != ((b[0] - a[0]) * (b[1] - a[1]) * (c[0] * c[3] - c[1] * c[2]) < 0):
                            a, b = (b[0], a[1]), (a[0], b[1])
                        emit("re", *(round(v, 4) for v in (a[0], a[1], b[0] - a[0], b[1] - a[1])))
                emit(filled)
            if stroked and left:
                for part in left:
                    if not hit(part):
                        self_out.extend(part.ops)
                        continue
                    p = part.points + ([part.points[0]] if part.closed else [])
                    for a, b in zip(p, p[1:]):
                        for x1, y1, x2, y2 in line_without(a, b, pad, self.boxes):
                            emit("m", *(round(v, 4) for v in user((x1, y1))))
                            emit("l", *(round(v, 4) for v in user((x2, y2))))
                emit("S")

        for instruction in pikepdf.parse_content_stream(stream):
            if isinstance(instruction, pikepdf.ContentStreamInlineImage):
                if any(touches(bounds(quad(state.ctm, 0, 0, 1, 1)), b) for b in self.boxes):
                    raise Unsure("inline picture")
                cs = instruction.iimage.obj.get("/ColorSpace") if hasattr(instruction.iimage, "obj") else None
                if isinstance(cs, Name) and str(cs) in resources.get("/ColorSpace", Dictionary()):
                    resource("/ColorSpace", cs)
                self_out.append(instruction)
                continue
            args, op = list(instruction.operands), str(instruction.operator)
            original = (args, instruction.operator)
            keep = True
            if op == "q":
                stack.append(replace(state))
            elif op == "Q":
                keep = bool(stack)
                if stack:
                    state = stack.pop()
            elif op == "cm":
                state.ctm = mul(tuple(map(float, args)), state.ctm)  # type: ignore[arg-type]
            elif op == "w":
                state.line = float(args[0])
            elif op == "gs":
                gs = resource("/ExtGState", args[0])
                if gs.get("/SMask", Name.None_) != Name.None_ or "/Font" in gs:
                    raise Unsure("soft mask")
                state.line = float(gs.get("/LW", state.line))
            # ---- text
            elif op == "BT":
                tm = tlm = IDENTITY
                pending = 0.0
            elif op == "ET":
                pending = 0.0
            elif op == "Tf":
                obj = resource("/Font", args[0])
                key = obj.objgen if obj.is_indirect else (id(resources), str(args[0]), depth)
                if key not in self.fonts:
                    try:
                        self.fonts[key] = Font(obj)
                    except Unsure as exc:
                        self.fonts[key] = exc
                state.font, state.size = self.fonts[key], float(args[1])
            elif op == "Tc":
                state.char = float(args[0])
            elif op == "Tw":
                state.word = float(args[0])
            elif op == "Tz":
                state.stretch = float(args[0]) / 100
            elif op == "TL":
                state.leading = float(args[0])
            elif op == "Ts":
                state.rise = float(args[0])
            elif op == "Tr":
                state.mode = int(args[0])
            elif op in ("Td", "TD"):
                if op == "TD":
                    state.leading = -float(args[1])
                next_line(float(args[0]), float(args[1]))
            elif op == "Tm":
                tm = tlm = tuple(map(float, args))  # type: ignore[assignment]
                pending = 0.0
            elif op == "T*":
                next_line(0, -state.leading)
            elif op in ("Tj", "TJ", "'", '"'):
                keep = False
                if isinstance(state.font, Unsure):
                    raise state.font
                if op == '"':
                    state.word, state.char = float(args[0]), float(args[1])
                    emit("Tw", args[0]), emit("Tc", args[1])
                if op in ("'", '"'):
                    next_line(0, -state.leading)
                    emit("T*")
                if op == "TJ":
                    show([bytes(a) if isinstance(a, pikepdf.String) else a for a in args[0]], original)
                else:
                    show([bytes(args[-1])], ([args[-1]], Operator("Tj")))
            # ---- drawings
            elif op in ("m", "re"):
                keep = False
                v = list(map(float, args))
                if op == "m":
                    path.append(Path([original], [apply(state.ctm, *v)]))
                else:
                    path.append(Path([original], quad(state.ctm, v[0], v[1], v[0] + v[2], v[1] + v[3]), closed=True))
            elif op in ("l", "c", "v", "y", "h"):
                keep = False
                if not path:
                    raise Unsure("drawing without a start")
                part = path[-1]
                if part.closed and op != "h":  # goes on from the corner where the last part was closed
                    raise Unsure("drawing goes on after its end")
                part.ops.append(original)
                part.points += [apply(state.ctm, float(args[i]), float(args[i + 1])) for i in range(0, len(args), 2)]
                part.curved |= op in ("c", "v", "y")
                part.closed |= op == "h"
            elif op in ("W", "W*"):
                keep = False
                clip = op
            elif op in ("S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n"):
                keep = False
                paint(op)
            elif op == "sh":
                resource("/Shading", args[0])
                if state.clip is None or any(touches(state.clip, b) for b in self.boxes):
                    raise Unsure("shading")
            elif op in ("cs", "CS"):
                if str(args[0]) in resources.get("/ColorSpace", Dictionary()):
                    resource("/ColorSpace", args[0])
            elif op in ("scn", "SCN"):
                if args and isinstance(args[-1], Name):
                    resource("/Pattern", args[-1])
            # ---- pictures and parts
            elif op == "Do":
                obj = resource("/XObject", args[0])
                new = self.xobject(obj, resources, state.ctm, depth)
                if new is not obj:
                    # the same picture may be used again elsewhere on the page
                    keep = False
                    name = f"/Redacted{len(used['/XObject'])}"
                    while name in used["/XObject"] or name in resources["/XObject"]:
                        name += "x"
                    if not any(str(i[1]) == "Do" and i[0][0] == args[0] for i in self_out if isinstance(i, tuple)):
                        del used["/XObject"][str(args[0])]
                    used["/XObject"][name] = new
                    emit("Do", Name(name))
            # ---- marked content: only layers are kept, everything else can hold copies of the text
            elif op in ("BMC", "BDC"):
                keep = op == "BDC" and args[0] == Name.OC and isinstance(args[1], Name)
                if keep:
                    resource("/Properties", args[1])
                marks.append(keep)
            elif op == "EMC":
                keep = marks.pop() if marks else False
            elif op in ("MP", "DP"):
                keep = False
            elif op not in ("J", "j", "M", "d", "ri", "i", "g", "G", "rg", "RG", "k", "K", "sc", "SC", "BX", "EX"):
                raise Unsure(f"operator {op}")
            if keep:
                self_out.append(original)
        self_out.extend(([], Operator("EMC")) for m in marks if m)
        self_out.extend(([], Operator("Q")) for _ in stack)
        content = pikepdf.unparse_content_stream(self_out)
        return content, Dictionary({kind: Dictionary(names) for kind, names in used.items() if names})

    def xobject(self, obj: pikepdf.Object, resources: pikepdf.Object, ctm: Matrix, depth: int) -> pikepdf.Object:
        if obj.get("/Subtype") == Name.Form:
            m = mul(tuple(map(float, obj.get("/Matrix", IDENTITY))), ctm)  # type: ignore[arg-type]
            if not any(touches(bounds(quad(m, *map(float, obj.BBox))), b) for b in self.boxes):
                return obj
            content, res = self.run(obj, obj.get("/Resources", resources), m, depth + 1)
            new = pikepdf.Stream(self.pdf, content)
            new.Type, new.Subtype, new.Resources = Name.XObject, Name.Form, res
            for key in ("/BBox", "/Matrix", "/Group", "/OC"):
                if key in obj:
                    new[key] = obj[key]
            return new
        if obj.get("/Subtype") != Name.Image:
            raise Unsure("unknown object")
        hit = [b for b in self.boxes if touches(bounds(quad(ctm, 0, 0, 1, 1)), b)]
        return self.picture(obj, ctm, hit) if hit else obj

    def picture(self, obj: pikepdf.Object, ctm: Matrix, boxes: list[Box]) -> pikepdf.Object:
        """A copy with the pixels under the boxes painted over."""
        if obj.get("/ImageMask", False) or "/Mask" in obj or "/Decode" in obj or int(obj.Width) * int(obj.Height) > MAX_PIXELS:
            raise Unsure("picture")
        back = invert(ctm)

        def cover(im: Image.Image, colour) -> None:
            draw = ImageDraw.Draw(im)
            for b in boxes:
                points = [(u * im.width, (1 - v) * im.height) for u, v in quad(back, *b)]
                draw.polygon(points, fill=colour, outline=colour, width=3)

        def read(o: pikepdf.Object) -> Image.Image:
            try:
                return pikepdf.PdfImage(o).as_pil_image()
            except Exception as exc:  # noqa: BLE001 - pikepdf has many ways to say that it can't read a picture
                raise Unsure("picture") from exc

        def stream(im: Image.Image, colours: pikepdf.Object, jpeg: bool) -> pikepdf.Stream:
            if jpeg:
                data = io.BytesIO()
                im.save(data, format="JPEG", quality=92, optimize=True)
                new = pikepdf.Stream(self.pdf, data.getvalue())
                new.Filter = Name.DCTDecode
            else:
                new = pikepdf.Stream(self.pdf, im.tobytes())
            new.Type, new.Subtype = Name.XObject, Name.Image
            new.Width, new.Height, new.BitsPerComponent, new.ColorSpace = im.width, im.height, 8, colours
            return new

        filters = obj.get("/Filter")
        jpeg = filters == Name.DCTDecode or (isinstance(filters, Array) and len(filters) == 1 and filters[0] == Name.DCTDecode)
        # whole pixels are painted over, so in a coarse picture a little more than the box
        edge = 2 * max(math.hypot(ctm[0], ctm[1]) / int(obj.Width), math.hypot(ctm[2], ctm[3]) / int(obj.Height))
        self.report.removed += [(b[0] - edge, b[1] - edge, b[2] + edge, b[3] + edge) for b in boxes]
        im = read(obj)
        if im.mode in ("RGBA", "LA"):  # with its soft mask, which is copied on its own below
            im = im.convert(im.mode[:-1])
        colours = obj.get("/ColorSpace")
        if im.mode in ("1", "P"):
            im, colours = im.convert("RGB" if im.mode == "P" else "L"), None
        if im.mode not in ("L", "RGB"):
            raise Unsure("picture colours")
        if colours is None or int(obj.get("/BitsPerComponent", 8)) != 8:
            colours = Name.DeviceRGB if im.mode == "RGB" else Name.DeviceGray
        r, g, b = self.fill
        cover(im, self.fill if im.mode == "RGB" else round(0.299 * r + 0.587 * g + 0.114 * b))
        new = stream(im, colours, jpeg)
        if "/SMask" in obj:
            if "/Matte" in obj.SMask or "/Decode" in obj.SMask:
                raise Unsure("picture")
            mask = read(obj.SMask).convert("L")
            cover(mask, 255)
            new.SMask = self.pdf.make_indirect(stream(mask, Name.DeviceGray, False))
        for key in ("/Intent", "/Interpolate", "/OC"):
            if key in obj:
                new[key] = obj[key]
        return new


def without(r: Box, boxes: list[Box]) -> list[Box]:
    """A rectangle minus the boxes, as rectangles."""
    left = [r]
    for b in boxes:
        parts = []
        for x1, y1, x2, y2 in left:
            if not touches((x1, y1, x2, y2), b):
                parts.append((x1, y1, x2, y2))
                continue
            lo, hi = max(y1, b[1]), min(y2, b[3])
            parts += [(x1, y1, x2, lo), (x1, hi, x2, y2), (x1, lo, b[0], hi), (b[2], lo, x2, hi)]
        left = [p for p in parts if p[2] > p[0] and p[3] > p[1]]
    return left


def line_without(a: Point, b: Point, pad: float, boxes: list[Box]) -> list[Box]:
    """A horizontal or vertical line minus the boxes."""
    along = 0 if abs(a[0] - b[0]) >= abs(a[1] - b[1]) else 1
    across = a[1 - along]
    left = [(min(a[along], b[along]), max(a[along], b[along]))]
    for box in boxes:
        if not box[1 - along] - pad <= across <= box[3 - along] + pad:
            continue
        lo, hi = box[along] - pad, box[2 + along] + pad
        left = [p for x, y in left for p in ((x, min(y, lo)), (max(x, hi), y)) if p[1] > p[0]]
    return [(x, across, y, across) if along == 0 else (across, x, across, y) for x, y in left]


# ------------------------------------------------------------------ the check


def check(pdf: pikepdf.Pdf, page: pikepdf.Object, content: pikepdf.Object, resources: pikepdf.Object, before: pdfium.PdfPage,
          boxes: list[Box], fill: tuple[int, int, int], report: Report) -> None:
    """Draws and reads the new content, without the boxes on top: nothing may be left under the marks, and everything else
    must look as it did."""
    one = pikepdf.new()
    copy = Dictionary(Type=Name.Page, Contents=one.copy_foreign(content), Resources=one.copy_foreign(resources))
    for key in ("/MediaBox", "/CropBox", "/Rotate"):
        value = getattr(pikepdf.Page(page), {"/MediaBox": "mediabox", "/CropBox": "cropbox"}[key]) if key != "/Rotate" else inherited(page, key)
        if value is not None:
            copy[key] = Array([float(v) for v in value]) if key != "/Rotate" else int(value)
    if "/Group" in page:
        copy.Group = one.copy_foreign(pdf.make_indirect(page.Group))
    if "/OCProperties" in pdf.Root:
        one.Root.OCProperties = one.copy_foreign(pdf.make_indirect(pdf.Root.OCProperties))
    one.pages.append(pikepdf.Page(one.make_indirect(copy)))
    data = io.BytesIO()
    one.save(data)
    after = pdfium.PdfDocument(data.getvalue())
    try:
        textpage = after[0].get_textpage()
        try:
            left = []
            for i in range(textpage.count_chars()):
                if not textpage.get_text_range(i, 1).strip():
                    continue
                x1, y1, x2, y2 = textpage.get_charbox(i)
                if covered(quad(IDENTITY, x1, y1, x2, y2), boxes) >= INK_COVERED:
                    left.append((x1, y1, x2, y2))
            if left:
                raise Left(left)
        finally:
            textpage.close()
        dpi = 100
        was, now = render_unrotated(before, dpi, draw_annots=False), render_unrotated(after[0], dpi, draw_annots=False)
        if was.image.size != now.image.size:
            raise Unsure("page size")

        def mask(areas: list[Box], grow: float) -> Image.Image:
            im = Image.new("L", now.image.size, 0)
            draw = ImageDraw.Draw(im)
            for x1, y1, x2, y2 in areas:
                p = [(x1 - now.crop[0]) * now.scale - grow, (now.crop[3] - y2) * now.scale - grow, (x2 - now.crop[0]) * now.scale + grow, (now.crop[3] - y1) * now.scale + grow]
                if p[2] >= p[0] and p[3] >= p[1]:
                    draw.rectangle(p, fill=255)
            return im

        def strong(im: Image.Image) -> Image.Image:
            r, g, b = im.split()
            return ImageChops.lighter(ImageChops.lighter(r, g), b).point(lambda v: 255 if v > 60 else 0)

        def differ(a: Image.Image, b: Image.Image) -> Image.Image:
            return strong(ImageChops.difference(a, b))

        def moved(a: Image.Image, b: Image.Image) -> Image.Image:
            """Where b has something that a doesn't have within a pixel: PDFium puts small letters on whole pixels, and a
            rounding difference can tip them over to the next one."""
            low, high = a.filter(ImageFilter.MinFilter(3)), a.filter(ImageFilter.MaxFilter(3))
            return strong(ImageChops.lighter(ImageChops.subtract(b, high), ImageChops.subtract(low, b)))

        def count(im: Image.Image) -> int:
            return im.histogram()[255]

        under = ImageChops.subtract(mask(boxes, -1.5), mask(report.grazed, 2))
        blank = ImageChops.darker(differ(now.image, Image.new("RGB", now.image.size, "white")), differ(now.image, Image.new("RGB", now.image.size, fill)))
        if count(ImageChops.darker(blank, under)) > 3:
            raise Unsure("something is left under a mark")
        around = ImageChops.lighter(mask(boxes, 3), mask(report.removed, 3))
        changed = ImageChops.lighter(moved(was.image, now.image), moved(now.image, was.image))
        if count(ImageChops.subtract(changed, around)) > 20:
            raise Unsure("the page looks different")
    finally:
        after.close()


def inherited(page: pikepdf.Object, key: str):
    for _ in range(50):
        if key in page:
            return page[key]
        if "/Parent" not in page:
            return None
        page = page.Parent
    return None


def redact_in_place(pdf: pikepdf.Pdf, page: pikepdf.Object, before: pdfium.PdfPage, boxes: list[Box], fill: tuple[int, int, int]) -> None:
    """Replaces the page's content and resources. Raises `Unsure` and changes nothing when that is not certain to work."""
    try:
        found: list[Box] = []
        for again in (True, True, False):
            work = Content(pdf, boxes, fill, found)
            content, resources = work.run(page, inherited(page, "/Resources") or Dictionary(), IDENTITY)
            resources = pdf.make_indirect(resources)
            try:
                check(pdf, page, pikepdf.Stream(pdf, content), resources, before, boxes, fill, work.report)
                break
            except Left as left:
                if not again:
                    raise
                found += left.ink
    except Unsure:
        raise
    except Exception as exc:  # noqa: BLE001 - damaged content of any kind: the picture always works
        raise Unsure(str(exc)) from exc
    colour = " ".join(f"{c / 255:.3f}" for c in fill)
    cover = "".join(f"{x1:.3f} {y1:.3f} {x2 - x1:.3f} {y2 - y1:.3f} re " for x1, y1, x2, y2 in boxes)
    page.Contents = pikepdf.Stream(pdf, b"q\n" + content + f"\nQ\nq {colour} rg {cover}f Q\n".encode())
    page.Resources = resources
