"""Shared documents: several people marking up one PDF at the same time.

A shared document ("room") is a PDF file plus its current marks and form values in SQLite. Every worker process reads
the same database, so people connected to different workers see each other. Each write gets the room's next number
(`seq`); a client that knows everything up to N asks for what came after N, both while connected and after a break.
Deleted marks stay as empty rows, so a client that was away learns about them.

Keys are random, sent in a header or in the first socket message (never in a URL, which would end up in access logs),
and stored only as hashes.
"""
from __future__ import annotations

import asyncio
import contextlib
import hashlib
import hmac
import json
import logging
import re
import secrets
import sqlite3
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

from fastapi import WebSocket, WebSocketDisconnect

from .errors import ToolError

log = logging.getLogger("pdfstudio")

POLL_S = 0.15          # how soon a change made through another worker shows up
HEARTBEAT_S = 15       # how often a connection says it is still there
GONE_S = 45            # a person not heard of for this long is no longer listed (a worker was killed, say)
MAX_ITEM = 2_000_000   # characters of JSON in one mark (signatures and image stamps carry their picture)
MAX_BATCH = 2000
MAX_ITEMS = 20_000     # marks and form fields in one room, deleted ones included
MAX_ROOM_JSON = 100_000_000
ID_RE = re.compile(r"^[A-Za-z0-9_-]{16,64}$")

SCHEMA = """
CREATE TABLE IF NOT EXISTS rooms(
  id TEXT PRIMARY KEY, owner TEXT NOT NULL, edit TEXT NOT NULL, view TEXT NOT NULL, name TEXT NOT NULL,
  bytes INTEGER NOT NULL, created REAL NOT NULL, active REAL NOT NULL,
  seq INTEGER NOT NULL DEFAULT 0, people_seq INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS items(
  room TEXT NOT NULL, key TEXT NOT NULL, value TEXT, seq INTEGER NOT NULL, by TEXT NOT NULL, PRIMARY KEY(room, key)) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS items_seq ON items(room, seq);
CREATE TABLE IF NOT EXISTS people(
  id TEXT PRIMARY KEY, room TEXT NOT NULL, name TEXT NOT NULL, page INTEGER NOT NULL, role TEXT NOT NULL, joined REAL NOT NULL, seen REAL NOT NULL);
CREATE INDEX IF NOT EXISTS people_room ON people(room);
"""


def _hash(key: str) -> str:
    return hashlib.sha256(key.encode()).hexdigest()


def clean_name(name: Any) -> str:
    text = "".join(c for c in str(name or "") if c.isprintable()).strip()
    return text[:60] or "Guest"


# Properties of a mark that only make sense together: one person's text with the other's styling would not fit.
TOGETHER = [{"text", "richText"}, {"page", "rect", "rects", "points", "paths", "rotation", "inset", "callout", "calloutEnd", "measure"}]


def check_only(changes: Any) -> dict[str, list[str]]:
    """The properties each change is about, for changes to marks that say so. The rest of such a mark is left as it is."""
    out = {}
    for c in changes:
        only = c.get("only")
        if only is None:
            out.pop(c["key"], None)
        elif not isinstance(only, list) or len(only) > 100 or not all(isinstance(p, str) for p in only):
            raise ToolError("Invalid change.")
        else:
            out[c["key"]] = only
    return out


def merge(stored: str | None, value: str | None, only: list[str]) -> str | None:
    """The stored mark with the `only` properties of the new one. The new one as it is when there is nothing to merge."""
    if stored is None or value is None or stored == value:
        return value
    old, new = json.loads(stored), json.loads(value)
    if old.get("kind") != new.get("kind"):
        return value
    changed = set(only)
    for group in TOGETHER:
        if changed & group:
            changed |= group
    for p in changed:
        if new.get(p) is None:
            old.pop(p, None)
        else:
            old[p] = new[p]
    return value if old == new else json.dumps(old, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def check_changes(changes: Any, most: int = MAX_BATCH) -> list[tuple[str, str | None]]:
    """Changes as (key, JSON or None). Keys: `a:<mark id>` and `f:<form field name>`; a null value removes it."""
    if not isinstance(changes, list) or len(changes) > most:
        raise ToolError(f"Expected a list of at most {most} changes.")
    out: dict[str, str | None] = {}
    for c in changes:
        if not isinstance(c, dict) or not isinstance(c.get("key"), str) or not 2 < len(c["key"]) <= 1000 or c["key"][:2] not in ("a:", "f:"):
            raise ToolError("Invalid change.")
        key, value = c["key"], c.get("value")
        if value is not None:
            if key.startswith("a:"):
                if not isinstance(value, dict) or value.get("id") != key[2:] or type(value.get("page")) is not int or not isinstance(value.get("kind"), str):
                    raise ToolError("Invalid mark.")
                # a picture from elsewhere would tell its server who opens the document
                if value.get("image") is not None and not str(value["image"]).startswith("data:image/"):
                    raise ToolError("Invalid mark.")
            elif not isinstance(value, (str, bool, list)):
                raise ToolError("Invalid form value.")
        try:  # NaN and half characters would be refused by every browser that receives them
            text = None if value is None else json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
            (key + (text or "")).encode()
        except ValueError:
            raise ToolError("Invalid change.") from None
        if text is not None and len(text) > MAX_ITEM:
            raise ToolError("This mark is too large to share.", status=413)
        out[key] = text
    return list(out.items())


class Store:
    """The database and files. Methods block; `Hub` calls them from one thread."""

    def __init__(self, folder: Path, *, days: float, max_mb: int, max_people: int):
        self.folder, self.days, self.max_bytes, self.max_people = folder, days, max_mb * 1024 * 1024, max_people
        folder.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.db = sqlite3.connect(folder / "shared.db", timeout=10, isolation_level=None, check_same_thread=False)
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.execute("PRAGMA synchronous=NORMAL")
        self.db.execute("PRAGMA secure_delete=ON")  # a removed document's marks are gone from the file too
        self.db.executescript(SCHEMA)

    @contextlib.contextmanager
    def _write(self):
        self.db.execute("BEGIN IMMEDIATE")
        try:
            yield
        except BaseException:
            self.db.execute("ROLLBACK")
            raise
        self.db.execute("COMMIT")

    def file(self, room: str) -> Path:
        return self.folder / f"{room}.pdf"

    def create(self, pdf: bytes, name: str, changes: list[tuple[str, str | None]]) -> dict:
        self.clean()
        room, keys = secrets.token_urlsafe(16), {k: secrets.token_urlsafe(24) for k in ("owner", "edit", "view")}
        now = time.time()
        path = self.file(room)
        path.touch(mode=0o600)
        try:
            path.write_bytes(pdf)
            with self._write():
                used = self.db.execute("SELECT COALESCE(SUM(bytes), 0) FROM rooms").fetchone()[0]
                if used + len(pdf) > self.max_bytes:
                    raise ToolError("The server has no space left for shared documents. Stop sharing another document first.", status=507)
                self.db.execute("INSERT INTO rooms(id, owner, edit, view, name, bytes, created, active, seq) VALUES(?,?,?,?,?,?,?,?,1)",
                                (room, _hash(keys["owner"]), _hash(keys["edit"]), _hash(keys["view"]), name[:200], len(pdf), now, now))
                self._check_space(room, changes)
                self.db.executemany("INSERT INTO items(room, key, value, seq, by) VALUES(?,?,?,1,'')", [(room, k, v) for k, v in changes])
        except BaseException:
            path.unlink(missing_ok=True)
            raise
        return {"id": room, "ownerKey": keys["owner"], "editKey": keys["edit"], "viewKey": keys["view"], "days": self.days}

    def role(self, room: str, key: str) -> tuple[str, str] | None:
        """(role, document name), or None when there is no such room or the key is wrong."""
        if not ID_RE.match(room or "") or not isinstance(key, str):
            return None
        row = self.db.execute("SELECT owner, edit, view, name FROM rooms WHERE id=? AND active>=?", (room, time.time() - self.days * 86400)).fetchone()
        if not row:
            return None
        given = _hash(key)
        for role, stored in zip(("owner", "edit", "view"), row):
            if hmac.compare_digest(given, stored):
                return role, row[3]
        return None

    def _check_space(self, room: str, changes: list[tuple[str, str | None]]) -> None:
        n, size = self.db.execute("SELECT COUNT(*), COALESCE(SUM(LENGTH(value)), 0) FROM items WHERE room=?", (room,)).fetchone()
        if n + len(changes) > MAX_ITEMS or size + sum(len(v or "") for _, v in changes) > MAX_ROOM_JSON:
            raise ToolError("This shared document has too many marks.", status=413)

    def write(self, room: str, by: str, changes: list[tuple[str, str | None]], only: dict[str, list[str]] | None = None) -> tuple[int, dict[str, str]] | None:
        """Stores the changes under the room's next number. Returns it, and what was stored where that is not what was
        sent, because it was merged with someone else's change (see `merge`). None when the room is gone."""
        merged: dict[str, str] = {}
        with self._write():
            row = self.db.execute("UPDATE rooms SET seq=seq+1, active=? WHERE id=? RETURNING seq", (time.time(), room)).fetchone()
            if not row:
                return None
            for i, (key, value) in enumerate(changes):
                if value is None or not key.startswith("a:") or key not in (only or {}):
                    continue
                found = self.db.execute("SELECT value FROM items WHERE room=? AND key=?", (room, key)).fetchone()
                result = merge(found[0] if found else None, value, only[key])
                if result != value:
                    if len(result) > MAX_ITEM:
                        raise ToolError("This mark is too large to share.", status=413)
                    merged[key] = result
                    changes[i] = (key, result)
            self._check_space(room, changes)
            self.db.executemany("INSERT INTO items(room, key, value, seq, by) VALUES(?,?,?,?,?) ON CONFLICT(room, key) DO UPDATE SET "
                                "value=excluded.value, seq=excluded.seq, by=excluded.by", [(room, k, v, row[0], by) for k, v in changes])
            return row[0], merged

    def heads(self, room: str) -> tuple[int, int] | None:
        return self.db.execute("SELECT seq, people_seq FROM rooms WHERE id=?", (room,)).fetchone()

    def since(self, room: str, seq: int) -> tuple[int, list[tuple[str, str | None, int, str]]] | None:
        """Everything after `seq`, with the number it brings the reader to; None when the room is gone."""
        self.db.execute("BEGIN")
        try:
            head = self.db.execute("SELECT seq FROM rooms WHERE id=?", (room,)).fetchone()
            rows = self.db.execute("SELECT key, value, seq, by FROM items WHERE room=? AND seq>? ORDER BY seq, key", (room, seq)).fetchall()
        finally:
            self.db.execute("COMMIT")
        return (head[0], rows) if head else None

    def people(self, room: str) -> list[dict]:
        rows = self.db.execute("SELECT id, name, page, role FROM people WHERE room=? AND seen>? ORDER BY joined, id", (room, time.time() - GONE_S)).fetchall()
        return [{"id": i, "name": n, "page": p, "canEdit": r != "view"} for i, n, p, r in rows]

    def join(self, room: str, person: str, name: str, role: str) -> bool:
        now = time.time()
        with self._write():
            if len(self.people(room)) >= self.max_people:
                return False
            self.db.execute("INSERT INTO people(id, room, name, page, role, joined, seen) VALUES(?,?,?,0,?,?,?)", (person, room, name, role, now, now))
            self.db.execute("UPDATE rooms SET people_seq=people_seq+1, active=? WHERE id=?", (now, room))
        return True

    def here(self, room: str, person: str, name: str | None = None, page: int | None = None) -> None:
        with self._write():
            self.db.execute("UPDATE people SET seen=?, name=COALESCE(?, name), page=COALESCE(?, page) WHERE id=?", (time.time(), name, page, person))
            self.db.execute("UPDATE rooms SET active=?, people_seq=people_seq+? WHERE id=?", (time.time(), int(name is not None or page is not None), room))

    def leave(self, room: str, person: str) -> None:
        with self._write():
            self.db.execute("DELETE FROM people WHERE id=?", (person,))
            self.db.execute("UPDATE rooms SET people_seq=people_seq+1 WHERE id=?", (room,))

    def remove(self, room: str) -> None:
        with self._write():
            for sql in ("DELETE FROM items WHERE room=?", "DELETE FROM people WHERE room=?", "DELETE FROM rooms WHERE id=?"):
                self.db.execute(sql, (room,))
        self.file(room).unlink(missing_ok=True)
        with contextlib.suppress(sqlite3.Error):
            self.db.execute("PRAGMA wal_checkpoint(TRUNCATE)")

    def clean(self) -> int:
        """Removes documents nobody has opened or changed for `days`, and files left behind by a crash."""
        now = time.time()
        old = [r[0] for r in self.db.execute("SELECT id FROM rooms WHERE active<?", (now - self.days * 86400,))]
        for room in old:
            self.remove(room)
        self.db.execute("DELETE FROM people WHERE seen<?", (now - 10 * GONE_S,))
        known = {r[0] for r in self.db.execute("SELECT id FROM rooms")}
        for f in self.folder.glob("*.pdf"):
            with contextlib.suppress(OSError):
                if f.stem not in known and f.stat().st_mtime < now - 3600:
                    f.unlink()
        return len(old)


class _Connection:
    def __init__(self, ws: WebSocket, person: str, seq: int):
        self.ws, self.person, self.seq = ws, person, seq
        self.lock = asyncio.Lock()  # one sender at a time, and `seq` changes with what was sent
        self.people: list[dict] | None = None

    async def send(self, message: dict) -> None:
        await self.ws.send_text(json.dumps(message, ensure_ascii=False, separators=(",", ":")))


class Hub:
    """The people connected to this process, and the task per room that tells them what changed."""

    def __init__(self, store: Store):
        self.store = store
        self.pool = ThreadPoolExecutor(max_workers=1, thread_name_prefix="sharing")
        self.rooms: dict[str, set[_Connection]] = {}
        self.wake: dict[str, asyncio.Event] = {}
        self.watchers: set[asyncio.Task] = set()  # asyncio itself keeps only weak references

    async def run(self, fn, *args):
        return await asyncio.get_running_loop().run_in_executor(self.pool, fn, *args)

    def nudge(self, room: str) -> None:
        if room in self.wake:
            self.wake[room].set()

    async def _update(self, room: str, c: _Connection) -> bool:
        """Sends one person what they have not seen yet. False when the room is gone."""
        async with c.lock:
            found = await self.run(self.store.since, room, c.seq)
            if found is None:
                await c.send({"type": "ended"})
                return False
            head, rows = found
            theirs = [{"key": k, "value": json.loads(v) if v is not None else None, "seq": s} for k, v, s, by in rows if by != c.person]
            if theirs:
                await c.send({"type": "changes", "seq": head, "changes": theirs})
            c.seq = head
            people = await self.run(self.store.people, room)
            if people != c.people:
                await c.send({"type": "people", "people": people})
                c.people = people
        return True

    async def _watch(self, room: str) -> None:
        last, checked = None, 0.0
        wake = self.wake[room]
        while self.rooms.get(room):
            with contextlib.suppress(TimeoutError):
                await asyncio.wait_for(wake.wait(), POLL_S)
            wake.clear()
            try:
                heads = await self.run(self.store.heads, room)
                now = time.monotonic()
                if heads == last and heads is not None and now - checked < HEARTBEAT_S:
                    continue
                last, checked = heads, now
                await asyncio.gather(*(self._update_or_drop(room, c) for c in list(self.rooms.get(room, ()))))
            except sqlite3.Error:
                log.exception("sharing: could not read the database")
                await asyncio.sleep(1)
        # no await between the check above and this, so nobody can join in between and be left without a watcher
        self.wake.pop(room, None)

    async def _update_or_drop(self, room: str, c: _Connection) -> None:
        try:
            # someone whose network is stuck must not hold up the others
            if await asyncio.wait_for(self._update(room, c), 20):
                return
            await c.ws.close(4404)
        except Exception:  # noqa: BLE001 - whatever went wrong with this connection, its own loop ends it
            with contextlib.suppress(Exception):
                await c.ws.close(1011)
        self.rooms.get(room, set()).discard(c)

    async def keep_clean(self, every_s: float = 3600) -> None:
        """Runs as long as the server does, so old documents go even when nobody uses sharing any more."""
        while True:
            try:
                await self.run(self.store.clean)
            except (sqlite3.Error, OSError):
                log.exception("sharing: could not remove old documents")
            await asyncio.sleep(every_s)

    async def _beat(self, room: str, person: str) -> None:
        while True:
            await asyncio.sleep(HEARTBEAT_S)
            with contextlib.suppress(sqlite3.Error):
                await self.run(self.store.here, room, person)

    async def connect(self, ws: WebSocket, room: str) -> None:
        await ws.accept()
        try:
            hello = json.loads(await asyncio.wait_for(ws.receive_text(), 10))
            assert isinstance(hello, dict) and hello.get("type") == "hello"
            seen = int(hello.get("since") or 0)
        except WebSocketDisconnect:
            return
        except Exception:  # noqa: BLE001
            await ws.close(4400)
            return
        access = await self.run(self.store.role, room, hello.get("key"))
        if not access:
            await ws.send_json({"type": "ended"})
            await ws.close(4404)
            return
        role, name = access
        person = secrets.token_urlsafe(9)
        if not await self.run(self.store.join, room, person, clean_name(hello.get("name")), role):
            await ws.send_json({"type": "full"})
            await ws.close(4429)
            return
        me = _Connection(ws, person, seen)
        beat = asyncio.create_task(self._beat(room, person))
        try:
            await me.send({"type": "welcome", "you": person, "role": role, "name": name})
            if not await self._update(room, me):
                return
            self.rooms.setdefault(room, set()).add(me)
            if room not in self.wake:
                self.wake[room] = asyncio.Event()
                self.watchers.add(task := asyncio.create_task(self._watch(room)))
                task.add_done_callback(self.watchers.discard)
            self.nudge(room)
            if not await self._update(room, me):  # what changed between the first update and joining the list
                return
            async with me.lock:
                await me.send({"type": "ready", "seq": me.seq})
            while True:
                await self._message(room, me, role, json.loads(await ws.receive_text()))
        except (WebSocketDisconnect, RuntimeError):  # RuntimeError: closed from the watching task
            pass
        except (ValueError, TypeError, AttributeError):
            with contextlib.suppress(Exception):
                await ws.close(4400)
        finally:
            beat.cancel()
            self.rooms.get(room, set()).discard(me)
            if not self.rooms.get(room):
                self.rooms.pop(room, None)
            await asyncio.shield(self.run(self.store.leave, room, person))
            self.nudge(room)

    async def _message(self, room: str, me: _Connection, role: str, m: dict) -> None:
        kind = m.get("type")
        if kind == "changes":
            n = int(m["n"])
            try:
                if role == "view":
                    raise ToolError("This link is for viewing only.", status=403)
                changes = check_changes(m.get("changes"))
                saved = await self.run(self.store.write, room, me.person, changes, check_only(m["changes"]))
            except ToolError as e:
                async with me.lock:
                    await me.send({"type": "refused", "n": n, "error": e.message})
                return
            if saved is not None:
                answer = {"type": "saved", "n": n, "seq": saved[0]}
                if saved[1]:
                    answer["merged"] = [{"key": k, "value": json.loads(v), "seq": saved[0]} for k, v in saved[1].items()]
                async with me.lock:
                    await me.send(answer)
        elif kind == "here":
            page = m.get("page")
            await self.run(self.store.here, room, me.person, clean_name(m["name"]) if "name" in m else None,
                           max(0, min(page, 100_000)) if type(page) is int else None)
        elif kind == "ping":
            async with me.lock:
                await me.send({"type": "pong"})
            return
        self.nudge(room)
