"""SQLite persistence: device history, favourites, notes."""

from __future__ import annotations

import sqlite3
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional

DEFAULT_DB = Path(__file__).parent / "data" / "lantern.db"

_SCHEMA = """
CREATE TABLE IF NOT EXISTS devices (
    key        TEXT PRIMARY KEY,
    mac        TEXT,
    ip         TEXT,
    hostname   TEXT,
    vendor     TEXT,
    kind       TEXT,
    first_seen TEXT NOT NULL,
    last_seen  TEXT NOT NULL,
    fav        INTEGER NOT NULL DEFAULT 0,
    note       TEXT NOT NULL DEFAULT '',
    custom_name TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS scans (
    id       INTEGER PRIMARY KEY AUTOINCREMENT,
    started  TEXT NOT NULL,
    finished TEXT,
    network  TEXT,
    found    INTEGER
);
"""


def _now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


class Store:
    def __init__(self, path: Path | str = DEFAULT_DB):
        self.path = Path(path)
        self._lock = threading.Lock()
        self._local = threading.local()
        self._init()

    # -- connection per thread (Flask is threaded) -------------------------
    @property
    def conn(self) -> sqlite3.Connection:
        c = getattr(self._local, "conn", None)
        if c is None:
            c = sqlite3.connect(self.path, timeout=10)
            c.row_factory = sqlite3.Row
            c.execute("PRAGMA journal_mode=WAL")
            self._local.conn = c
        return c

    def _init(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with self._lock:
            self.conn.executescript(_SCHEMA)
            self.conn.commit()

    # -- scan bookkeeping --------------------------------------------------
    def start_scan(self, network: str) -> int:
        with self._lock:
            cur = self.conn.execute(
                "INSERT INTO scans(started, network) VALUES (?, ?)", (_now(), network)
            )
            self.conn.commit()
            return int(cur.lastrowid)

    def finish_scan(self, scan_id: int, found: int) -> None:
        with self._lock:
            self.conn.execute(
                "UPDATE scans SET finished=?, found=? WHERE id=?",
                (_now(), found, scan_id),
            )
            self.conn.commit()

    def last_scan(self) -> Optional[dict]:
        row = self.conn.execute(
            "SELECT * FROM scans ORDER BY id DESC LIMIT 1"
        ).fetchone()
        return dict(row) if row else None

    # -- device upsert -----------------------------------------------------
    def upsert_devices(self, devices: list[dict]) -> dict[str, bool]:
        """Store a scan result. Returns {device_key: is_new}."""
        now = _now()
        is_new: dict[str, bool] = {}
        with self._lock:
            for d in devices:
                key = d["key"]
                row = self.conn.execute(
                    "SELECT key, first_seen, fav, note, custom_name FROM devices WHERE key=?",
                    (key,),
                ).fetchone()
                if row is None:
                    self.conn.execute(
                        """INSERT INTO devices
                           (key, mac, ip, hostname, vendor, kind, first_seen, last_seen)
                           VALUES (?,?,?,?,?,?,?,?)""",
                        (key, d.get("mac"), d.get("ip"), d.get("hostname"),
                         d.get("vendor"), d.get("kind"), now, now),
                    )
                    is_new[key] = True
                else:
                    self.conn.execute(
                        """UPDATE devices SET mac=?, ip=?, hostname=?, vendor=?, kind=?,
                           last_seen=? WHERE key=?""",
                        (d.get("mac"), d.get("ip"), d.get("hostname"),
                         d.get("vendor"), d.get("kind"), now, key),
                    )
                    is_new[key] = False
            self.conn.commit()
        return is_new

    def decorations(self) -> dict[str, dict]:
        rows = self.conn.execute(
            "SELECT key, fav, note, custom_name, first_seen, last_seen FROM devices"
        ).fetchall()
        return {r["key"]: dict(r) for r in rows}

    def set_fav(self, key: str, fav: bool) -> None:
        with self._lock:
            self.conn.execute("UPDATE devices SET fav=? WHERE key=?", (1 if fav else 0, key))
            self.conn.commit()

    def set_note(self, key: str, note: str) -> None:
        with self._lock:
            self.conn.execute("UPDATE devices SET note=? WHERE key=?", (note, key))
            self.conn.commit()

    def set_name(self, key: str, name: str) -> None:
        with self._lock:
            self.conn.execute("UPDATE devices SET custom_name=? WHERE key=?", (name, key))
            self.conn.commit()

    def forget(self, key: str) -> None:
        with self._lock:
            self.conn.execute("DELETE FROM devices WHERE key=?", (key,))
            self.conn.commit()

    def counts(self) -> dict:
        row = self.conn.execute(
            "SELECT COUNT(*) n, SUM(fav) f FROM devices"
        ).fetchone()
        return {"known": row["n"] or 0, "favorites": row["f"] or 0}
