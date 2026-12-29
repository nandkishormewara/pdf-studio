from __future__ import annotations

import json
import time

import pytest
from starlette.websockets import WebSocketDisconnect

from app import main, sharing
from app.errors import ToolError
from conftest import text_pdf


def mark(i: str, **more) -> dict:
    return {"id": i, "page": 0, "kind": "rect", "rect": {"x": 1, "y": 2, "w": 3, "h": 4}, **more}


def put(i: str, **more) -> dict:
    return {"key": f"a:{i}", "value": mark(i, **more)}


@pytest.fixture
def share(tmp_path, monkeypatch):
    """A client with sharing on, and a function that shares a one-page document."""
    from fastapi.testclient import TestClient

    store = sharing.Store(tmp_path, days=7, max_mb=1, max_people=3)
    monkeypatch.setattr(main, "hub", sharing.Hub(store))
    with TestClient(main.app) as client:
        def create(changes=()):
            r = client.post("/shared", files={"file": ("plan.pdf", text_pdf([(72, 700, "Plan")]), "application/pdf"), "changes": ("changes.json", json.dumps(list(changes)), "application/json")})
            assert r.status_code == 200, r.text
            return r.json()
        # the tests look in through their own connection, as another process would
        client.hub_store, client.store, client.share = store, sharing.Store(tmp_path, days=7, max_mb=1, max_people=3), create
        yield client


class Person:
    def __init__(self, client, room, key="editKey", name="Asha", since=0):
        self.cm = client.websocket_connect(f"/shared/{room['id']}/live")
        self.ws = self.cm.__enter__()
        self.people = []
        self.ws.send_json({"type": "hello", "key": room[key], "name": name, "since": since})

    def until(self, kind, test=lambda m: True):
        for _ in range(100):
            m = self.ws.receive_json()
            if m["type"] == "people":
                self.people = m["people"]
            if m["type"] == kind and test(m):
                return m
        raise AssertionError(f"no {kind}")

    def until_people(self, test):
        """The list may have arrived already, while waiting for something else."""
        if not test(self.people):
            self.until("people", lambda m: test(m["people"]))
        return self.people

    def change(self, n, *changes):
        self.ws.send_json({"type": "changes", "n": n, "changes": list(changes)})

    def close(self):
        self.cm.__exit__(None, None, None)


def test_off_unless_turned_on(client):
    assert client.get("/health").json()["features"]["share"] is False
    r = client.post("/shared", files={"file": ("a.pdf", text_pdf([(72, 700, "x")]), "application/pdf")})
    assert r.status_code == 503 and "not turned on" in r.json()["error"]


def test_file_needs_a_key(share):
    room = share.share()
    url = f"/shared/{room['id']}/file"
    for key in ("ownerKey", "editKey", "viewKey"):
        r = share.get(url, headers={"X-Share-Key": room[key]})
        assert r.status_code == 200 and r.content.startswith(b"%PDF") and r.headers["cache-control"] == "no-store"
    assert share.get(url).status_code == 404
    assert share.get(url, headers={"X-Share-Key": "wrong"}).status_code == 404
    assert share.get("/shared/..%2f..%2fetc/file", headers={"X-Share-Key": "x"}).status_code == 404
    stored = (share.store.folder / "shared.db").read_bytes() + b"".join(p.read_bytes() for p in share.store.folder.glob("shared.db-wal"))
    assert not any(room[k].encode() in stored for k in ("ownerKey", "editKey", "viewKey")), "keys are stored only as hashes"


def test_two_people_see_each_others_changes(share):
    room = share.share([put("old"), {"key": "f:name", "value": "Asha"}])
    a, b = Person(share, room, name="Asha"), Person(share, room, name="Ben")
    first = a.until("changes")
    assert {c["key"] for c in first["changes"]} == {"a:old", "f:name"}
    a.until("ready"), b.until("ready")
    assert [p["name"] for p in a.until_people(lambda p: len(p) == 2)] == ["Asha", "Ben"]
    a.change(1, put("new", comment="नमस्ते"))
    seq = a.until("saved")["seq"]
    got = b.until("changes", lambda m: any(c["key"] == "a:new" for c in m["changes"]))
    assert got["changes"] == [{"key": "a:new", "value": mark("new", comment="नमस्ते"), "seq": seq}]
    b.change(1, {"key": "a:new", "value": None})
    assert a.until("changes")["changes"] == [{"key": "a:new", "value": None, "seq": seq + 1}]
    b.ws.send_json({"type": "here", "page": 4})
    a.until_people(lambda p: p[1]["page"] == 4)
    b.close()
    a.until_people(lambda p: len(p) == 1)
    a.close()


def test_two_changes_to_one_mark_are_merged(share):
    room = share.share([put("m", comment="", text="Old", richText=[{"text": "Old"}])])
    a, b = Person(share, room), Person(share, room, name="Ben")
    a.until("ready"), b.until("ready")
    moved = {"x": 50, "y": 2, "w": 3, "h": 4}
    a.change(1, {**put("m", comment="", text="Old", richText=[{"text": "Old"}], rect=moved), "only": ["rect"]})
    assert "merged" not in a.until("saved")
    b.until("changes")
    # Ben had not seen the move yet
    b.change(1, {**put("m", comment="Nice", text="New"), "only": ["comment", "text"]})
    saved = b.until("saved")
    both = mark("m", rect=moved, comment="Nice", text="New")
    assert saved["merged"] == [{"key": "a:m", "value": both, "seq": saved["seq"]}]
    assert a.until("changes")["changes"] == saved["merged"]
    # someone with an older app, and a change to a mark that is gone: the whole mark counts
    a.change(2, put("m"))
    assert b.until("changes")["changes"][0]["value"] == mark("m")
    b.change(2, {"key": "a:m", "value": None})
    b.until("saved")
    a.change(3, {**put("m", comment="Back"), "only": ["comment"]})
    assert "merged" not in a.until("saved")
    assert b.until("changes")["changes"][0]["value"] == mark("m", comment="Back")
    a.change(4, {**put("m"), "only": "rect"})
    assert a.until("refused")["n"] == 4
    a.close(), b.close()


def test_someone_who_was_away_gets_only_what_they_missed(share):
    room = share.share([put("one"), put("two")])
    a = Person(share, room)
    seq = a.until("ready")["seq"]
    a.close()
    share.store.write(room["id"], "x", sharing.check_changes([put("three"), {"key": "a:one", "value": None}]))
    a = Person(share, room, since=seq)
    assert {c["key"]: c["value"] is None for c in a.until("changes")["changes"]} == {"a:three": False, "a:one": True}
    a.close()


def test_changes_through_another_worker_arrive(share, tmp_path):
    room = share.share()
    a = Person(share, room)
    a.until("ready")
    other = sharing.Store(tmp_path, days=7, max_mb=1, max_people=3)  # what a second process has: its own connection to the same files
    other.write(room["id"], "someone", sharing.check_changes([put("far")]))
    assert a.until("changes")["changes"][0]["key"] == "a:far"
    other.remove(room["id"])
    a.until("ended")
    a.close()


def test_many_marks_and_big_pictures_from_the_start(share):
    room = share.share([put(f"m{i}") for i in range(2500)] + [put("sig", kind="signature", image="data:image/png;base64," + "A" * 1_500_000)])
    a = Person(share, room)
    assert len(a.until("changes")["changes"]) == 2501
    a.close()


def test_view_link_cannot_change_or_stop(share):
    room = share.share([put("one")])
    v = Person(share, room, "viewKey")
    assert v.until("welcome")["role"] == "view"
    v.until("ready")
    v.change(1, {"key": "a:one", "value": None})
    assert v.until("refused")["n"] == 1
    assert share.store.since(room["id"], 0)[1][0][1] is not None
    v.close()
    for key, status in (("viewKey", 403), ("editKey", 403), ("ownerKey", 200)):
        assert share.delete(f"/shared/{room['id']}", headers={"X-Share-Key": room[key]}).status_code == status
    assert not share.store.file(room["id"]).exists()
    assert share.get(f"/shared/{room['id']}/file", headers={"X-Share-Key": room["ownerKey"]}).status_code == 404


def test_wrong_key_and_full_room(share):
    room = share.share()
    w = Person(share, {**room, "editKey": "nope"})
    assert w.ws.receive_json() == {"type": "ended"}
    with pytest.raises(WebSocketDisconnect):
        w.ws.receive_json()
    w.close()
    people = [Person(share, room) for _ in range(3)]
    for p in people:
        p.until("ready")
    late = Person(share, room)
    assert late.ws.receive_json() == {"type": "full"}
    for p in [*people, late]:
        p.close()


@pytest.mark.parametrize("change", [
    {"key": "x:1", "value": 1}, {"key": "a:1", "value": {"id": "2", "page": 0, "kind": "rect"}}, {"key": "a:1", "value": {"id": "1", "page": "0", "kind": "rect"}},
    {"key": "a:1", "value": {"id": "1", "page": 0, "kind": "signature", "image": "https://example.com/x.png"}}, {"key": "f:1", "value": {"a": 1}}, {"value": 1}, "text",
    {"key": "f:1", "value": "\ud800"}, {"key": "f:1", "value": [float("nan")]},
])
def test_bad_changes_are_refused(change):
    with pytest.raises(ToolError):
        sharing.check_changes([change])


def test_old_documents_go_by_themselves(tmp_path, monkeypatch):
    from fastapi.testclient import TestClient

    store = sharing.Store(tmp_path, days=7, max_mb=1, max_people=3)
    room = store.create(b"%PDF-", "old.pdf", [])
    store.db.execute("UPDATE rooms SET active=?", (time.time() - 8 * 86400,))
    assert store.role(room["id"], room["editKey"]) is None, "an expired link stops working at once"
    monkeypatch.setattr(main, "hub", sharing.Hub(store))
    with TestClient(main.app):
        for _ in range(50):
            if not store.file(room["id"]).exists():
                break
            time.sleep(0.05)
    assert not store.file(room["id"]).exists()


def test_old_documents_and_space(share):
    room = share.share()
    share.store.db.execute("UPDATE rooms SET active=?", (time.time() - 8 * 86400,))
    assert share.store.clean() == 1 and not share.store.file(room["id"]).exists()
    share.hub_store.max_bytes = 10
    r = share.post("/shared", files={"file": ("a.pdf", text_pdf([(72, 700, "x")]), "application/pdf")})
    assert r.status_code == 507 and not list(share.store.folder.glob("*.pdf"))
