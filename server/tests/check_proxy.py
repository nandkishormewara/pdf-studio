"""Checks a running deployment through its proxy: two people share a document and see each other's marks.

    python server/tests/check_proxy.py http://localhost            # web app at /, server at /pdf-api/

Needs PDFSTUDIO_SHARING=1 on the server. The document it shares is made up and deleted at the end.
"""
from __future__ import annotations

import asyncio
import io
import json
import os
import sys

import httpx
import pikepdf
import websockets


def big_pdf(size: int) -> bytes:
    """Larger than nginx's own 1 MB limit for uploads, so a missing client_max_body_size shows."""
    pdf = pikepdf.new()
    pdf.add_blank_page()
    pdf.Root.Padding = pdf.make_stream(os.urandom(size))
    out = io.BytesIO()
    pdf.save(out)
    return out.getvalue()


def put(i: str, **more) -> dict:
    return {"key": f"a:{i}", "value": {"id": i, "page": 0, "kind": "rect", "rect": {"x": 1, "y": 2, "w": 3, "h": 4}, **more}}


async def until(ws, kind: str, test=lambda m: True) -> dict:
    async with asyncio.timeout(20):
        while True:
            m = json.loads(await ws.recv())
            if m["type"] == kind and test(m):
                return m


async def join(base: str, room: str, key: str, name: str):
    ws = await websockets.connect(base.replace("http", "ws", 1) + f"/pdf-api/shared/{room}/live", origin=base, max_size=None)
    await ws.send(json.dumps({"type": "hello", "key": key, "name": name, "since": 0}))
    welcome = await until(ws, "welcome")
    await until(ws, "ready")
    return ws, welcome["role"]


async def main(base: str) -> None:
    pdf = big_pdf(3_000_000)
    async with httpx.AsyncClient(base_url=base, timeout=30) as http:
        page = await http.get("/")
        assert page.status_code == 200 and "text/html" in page.headers["content-type"], f"web app: {page.status_code}"
        r = await http.post("/pdf-api/shared", files={"file": ("plan.pdf", pdf, "application/pdf")})
        assert r.status_code == 200, f"share: {r.status_code} {r.text[:200]}"
        room = r.json()
        try:
            asha, role = await join(base, room["id"], room["editKey"], "Asha")
            assert role == "edit", role
            ravi, _ = await join(base, room["id"], room["editKey"], "Ravi")
            guest, role = await join(base, room["id"], room["viewKey"], "Guest")
            assert role == "view", role
            has = lambda i: lambda m: any(c["key"] == f"a:{i}" for c in m["changes"])  # noqa: E731
            await asha.send(json.dumps({"type": "changes", "n": 1, "changes": [put("one")]}))
            await asyncio.gather(until(ravi, "changes", has("one")), until(guest, "changes", has("one")))
            # the other way, and with a picture-sized mark
            await ravi.send(json.dumps({"type": "changes", "n": 1, "changes": [put("two", comment="x" * 1_000_000)]}))
            await until(asha, "changes", has("two"))
            got = await http.get(f"/pdf-api/shared/{room['id']}/file", headers={"X-Share-Key": room["viewKey"]})
            assert got.content == pdf, "the file came back different"
        finally:
            ended = await http.delete(f"/pdf-api/shared/{room['id']}", headers={"X-Share-Key": room["ownerKey"]})
        assert ended.status_code < 300, f"stop sharing: {ended.status_code}"
        await until(asha, "ended")
        for ws in (asha, ravi, guest):
            await ws.close()
    print(f"OK: two people shared a document through {base}")


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1].rstrip("/")))
