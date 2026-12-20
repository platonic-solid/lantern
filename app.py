#!/usr/bin/env python3
"""Lantern — a small, dependency-light LAN scanner with a phone-friendly UI.

Run:  ./run.sh          (or: python3 app.py --port 8787)
Open: http://<your-lan-ip>:8787  — also from your iPhone on the same Wi-Fi.
"""

from __future__ import annotations

import argparse
import os
import socket
import threading
import time
from dataclasses import asdict
from pathlib import Path

from flask import Flask, jsonify, render_template, request, send_file

import scanner
from db import Store

APP_DIR = Path(__file__).parent
VERSION = "1.0.0"
DEMO = os.environ.get("LANTERN_DEMO") == "1"

app = Flask(__name__, template_folder=str(APP_DIR / "templates"),
            static_folder=str(APP_DIR / "static"))
app.config["JSON_SORT_KEYS"] = False

store = Store(os.environ.get("LANTERN_DB", APP_DIR / "data" / "lantern.db"))


def demo_devices() -> list[dict]:
    """Synthetic devices for screenshots and offline UI testing."""
    rows = [
        ("192.168.1.1", "02:00:00:00:01:01", "home-router", "Demo Networks", "network",
         [{"port": 80, "service": "http"}, {"port": 443, "service": "https"}]),
        ("192.168.1.10", "02:00:00:00:01:0a", "studio-mac", "Apple", "computer",
         [{"port": 22, "service": "ssh"}, {"port": 548, "service": "afp"}]),
        ("192.168.1.11", "02:00:00:00:01:0b", "living-room-tv", "Demo Media", "media",
         [{"port": 7000, "service": "airplay"}, {"port": 8009, "service": "cast"}]),
        ("192.168.1.12", "02:00:00:00:01:0c", "office-printer", "Demo Print", "printer",
         [{"port": 631, "service": "ipp"}, {"port": 9100, "service": "printer"}]),
        ("192.168.1.13", "02:00:00:00:01:0d", "alex-iphone", "Apple", "phone",
         [{"port": 62078, "service": "iphone-sync"}]),
        ("192.168.1.14", "02:00:00:00:01:0e", "studio-nas", "Demo Storage", "storage",
         [{"port": 445, "service": "smb"}, {"port": 5000, "service": "upnp"}]),
        ("192.168.1.15", "02:00:00:00:01:0f", "desk-lamp", "Demo IoT", "iot", []),
        ("192.168.1.16", "02:00:00:00:01:10", "bedroom-roku", "Demo Media", "media",
         [{"port": 8008, "service": "cast"}]),
        ("192.168.1.17", "02:00:00:00:01:11", "garage-cam", "Demo Camera", "camera",
         [{"port": 554, "service": "rtsp"}]),
        ("192.168.1.18", "02:00:00:00:01:12", "workshop-pi", "Raspberry Pi", "computer",
         [{"port": 22, "service": "ssh"}]),
        ("192.168.1.19", "02:00:00:00:01:13", "guest-laptop", "Demo PC", "computer", []),
        ("192.168.1.20", "02:00:00:00:01:14", "living-room-speaker", "Demo Audio", "media",
         [{"port": 1883, "service": "mqtt"}]),
    ]
    return [
        {"ip": ip, "mac": mac, "hostname": host, "vendor": vendor, "kind": kind,
         "is_self": ip == "192.168.1.10", "open_ports": ports}
        for ip, mac, host, vendor, kind, ports in rows
    ]


# ---------------------------------------------------------------- scan state

class ScanManager:
    """One background sweep at a time, with progress the UI can poll."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._thread: threading.Thread | None = None
        self.running = False
        self.phase = "idle"
        self.progress = 0.0
        self.found = 0
        self.error: str | None = None
        self.started_at: float | None = None
        self.finished_at: float | None = None
        self.results: list[dict] = []
        self.network: str | None = None

    def snapshot(self) -> dict:
        return {
            "running": self.running,
            "phase": self.phase,
            "progress": round(self.progress, 3),
            "found": self.found,
            "error": self.error,
            "network": self.network,
            "last_scan": store.last_scan(),
            "took_s": round((self.finished_at or time.time()) - self.started_at, 1)
            if self.started_at else None,
        }

    def start(self, network: str | None = None, iface: str | None = None) -> bool:
        with self._lock:
            if self.running:
                return False
            self.running = True
            self.phase = "starting"
            self.progress = 0.0
            self.found = 0
            self.error = None
            self.started_at = time.time()
            self.finished_at = None
            self._thread = threading.Thread(
                target=self._run, args=(network, iface), daemon=True
            )
            self._thread.start()
            return True

    def _run(self, network: str | None, iface: str | None) -> None:
        scan_id = None
        try:
            def on_progress(phase: str, frac: float, found: int) -> None:
                self.phase, self.progress, self.found = phase, frac, found

            if DEMO:
                on_progress("sweeping", 0.4, 0)
                time.sleep(0.25)
                result = {
                    "network": "192.168.1.0/24",
                    "self_ip": "192.168.1.10",
                    "devices": demo_devices(),
                }
                scan_id = store.start_scan(result["network"])
                on_progress("resolving", 0.85, len(result["devices"]))
            else:
                guessed = network or (scanner.pick_interface(iface).network
                                      if scanner.pick_interface(iface) else "?")
                scan_id = store.start_scan(guessed)
                result = scanner.scan(network=network, iface_name=iface,
                                      progress=on_progress)
            self.network = result["network"]
            devices = decorate(result["devices"], result["self_ip"])
            self.results = devices
            self.found = len(devices)
            self.phase = "done"
            self.progress = 1.0
            if scan_id:
                store.finish_scan(scan_id, len(devices))
        except Exception as exc:                      # noqa: BLE001
            self.error = f"{type(exc).__name__}: {exc}"
            self.phase = "error"
        finally:
            self.finished_at = time.time()
            self.running = False


scans = ScanManager()


# ---------------------------------------------------------------- helpers

JUNK_VENDORS = ("ieee registration authority", "private", "unknown", "none")


def clean_vendor(v: str | None) -> str | None:
    if not v:
        return None
    return None if v.strip().lower() in JUNK_VENDORS else v


def gateway_ip() -> str | None:
    if DEMO:
        return "192.168.1.1"
    out = scanner._run(["/usr/sbin/netstat", "-rn", "-f", "inet"], timeout=4)
    for line in out.splitlines():
        parts = line.split()
        if parts and parts[0] == "default" and len(parts) > 1:
            return parts[1]
    return None


def decorate(live: list[dict], self_ip: str | None = None) -> list[dict]:
    """Merge fresh scan results with stored names/favourites, persist, mark new."""
    mac_counts: dict[str, int] = {}
    for d in live:
        if d.get("mac"):
            mac_counts[d["mac"]] = mac_counts.get(d["mac"], 0) + 1

    for d in live:
        d["vendor"] = clean_vendor(d.get("vendor"))
        mac = d.get("mac")
        # A MAC seen on several IPs (bridged VM, dual-homed box) gets one row per
        # address so no address silently disappears; unique MACs stay the stable key.
        if mac and mac_counts.get(mac, 0) > 1:
            d["key"] = f"{mac}|{d['ip']}"
        else:
            d["key"] = mac or f"ip:{d['ip']}"
        d["kind_icon"] = scanner.KINDS.get(d.get("kind", "unknown"), "❓")
        d["is_self"] = bool(self_ip and d["ip"] == self_ip)

    is_new = store.upsert_devices(live)
    meta = store.decorations()
    gw = gateway_ip()

    merged = []
    for d in live:
        key = d["key"]
        m = meta.get(key, {})
        if d["ip"] == gw:
            d["kind"] = "network"
            d["kind_icon"] = scanner.KINDS["network"]
        d["is_new"] = bool(is_new.get(key))
        d["fav"] = bool(m.get("fav"))
        d["note"] = m.get("note") or ""
        d["custom_name"] = m.get("custom_name") or ""
        d["first_seen"] = m.get("first_seen")
        d["last_seen"] = m.get("last_seen")
        d["display_name"] = (d.get("custom_name") or d.get("hostname")
                             or d.get("vendor") or d["ip"])
        merged.append(d)

    merged.sort(key=lambda d: tuple(int(p) for p in d["ip"].split(".")))
    return merged


def remote_urls() -> list[str]:
    """Addresses reachable from outside the LAN (e.g. a Tailscale 100.x link).

    Point-to-point tunnel addresses are /32, so they are invisible to
    local_interfaces(); read them straight from psutil instead.
    """
    import psutil
    urls = []
    for name, addrs in psutil.net_if_addrs().items():
        if not name.startswith(("utun", "tailscale")):
            continue
        for a in addrs:
            if a.family == socket.AF_INET and (a.address.startswith("100.")
                                               or a.address.startswith("10.")):
                urls.append(f"http://{a.address}:{PORT}")
    return sorted(set(urls))


def lan_urls() -> list[str]:
    urls = []
    for iface in scanner.local_interfaces():
        if iface.ip.startswith("192.168.") or iface.ip.startswith("10.") or \
                iface.ip.startswith("172."):
            if "utun" in iface.name:
                continue
            urls.append(f"http://{iface.ip}:{PORT}")
    return urls


# ---------------------------------------------------------------- routes

@app.get("/")
def index():
    return render_template("index.html", version=VERSION)


@app.get("/api/config")
def api_config():
    if DEMO:
        return jsonify({
            "version": VERSION,
            "hostname": "lantern-demo",
            "interface": {
                "name": "en0", "ip": "192.168.1.10", "netmask": "255.255.255.0",
                "network": "192.168.1.0/24", "prefixlen": 24,
            },
            "self_ip": "192.168.1.10",
            "network": scans.network or "192.168.1.0/24",
            "port": PORT,
            "urls": [],
            "remote_urls": [],
            "arp_available": True,
            "counts": store.counts(),
            "vendor_db": len(scanner.VendorDB.load()),
        })
    iface = scanner.pick_interface()
    arp_ok = bool(scanner.arp_table())
    return jsonify({
        "version": VERSION,
        "hostname": socket.gethostname().split(".")[0],
        "interface": asdict(iface) if iface else None,
        "self_ip": iface.ip if iface else None,
        "network": scans.network or (iface.network if iface else None),
        "port": PORT,
        "urls": lan_urls(),
        "remote_urls": remote_urls(),
        "arp_available": arp_ok,
        "counts": store.counts(),
        "vendor_db": len(scanner.VendorDB.load()),
    })


@app.post("/api/scan")
def api_scan():
    body = request.get_json(silent=True) or {}
    started = scans.start(network=body.get("network"), iface=body.get("iface"))
    return jsonify({"started": started, "state": scans.snapshot()}), (202 if started else 409)


@app.get("/api/scan")
def api_scan_state():
    return jsonify(scans.snapshot())


@app.get("/api/devices")
def api_devices():
    q = (request.args.get("q") or "").strip().lower()
    items = scans.results
    if q:
        items = [d for d in items if q in " ".join(str(d.get(f, "")) for f in
                 ("ip", "mac", "hostname", "vendor", "display_name", "note")).lower()]
    return jsonify({
        "devices": items,
        "total": len(scans.results),
        "shown": len(items),
        "new": sum(1 for d in scans.results if d.get("is_new")),
        "favorites": sum(1 for d in scans.results if d.get("fav")),
        "port_scan_available": not scans.running,
    })


@app.post("/api/devices/<path:key>/fav")
def api_fav(key: str):
    body = request.get_json(silent=True) or {}
    fav = bool(body.get("fav"))
    store.set_fav(key, fav)
    for d in scans.results:
        if d["key"] == key:
            d["fav"] = fav
    return jsonify({"ok": True, "fav": fav})


@app.post("/api/devices/<path:key>/note")
def api_note(key: str):
    body = request.get_json(silent=True) or {}
    note = str(body.get("note") or "")[:500]
    store.set_note(key, note)
    for d in scans.results:
        if d["key"] == key:
            d["note"] = note
    return jsonify({"ok": True})


@app.post("/api/devices/<path:key>/name")
def api_name(key: str):
    body = request.get_json(silent=True) or {}
    name = str(body.get("name") or "")[:60]
    store.set_name(key, name)
    for d in scans.results:
        if d["key"] == key:
            d["custom_name"] = name
            d["display_name"] = name or d.get("hostname") or d.get("vendor") or d["ip"]
    return jsonify({"ok": True})


@app.post("/api/devices/<path:key>/forget")
def api_forget(key: str):
    store.forget(key)
    return jsonify({"ok": True})


@app.post("/api/portscan/<ip>")
def api_portscan(ip: str):
    try:
        socket.inet_aton(ip)
    except OSError:
        return jsonify({"error": "bad ip"}), 400
    if DEMO:
        ports = next((d.get("open_ports", []) for d in scans.results if d["ip"] == ip), [])
        return jsonify({"ip": ip, "ports": ports})
    ports = scanner.scan_ports(ip)
    for d in scans.results:
        if d["ip"] == ip:
            d["open_ports"] = ports
    return jsonify({"ip": ip, "ports": ports})


@app.get("/api/export.csv")
def api_export():
    import csv
    import io
    buf = io.StringIO()
    w = csv.writer(buf)
    w.writerow(["ip", "mac", "name", "hostname", "vendor", "kind",
                "first_seen", "last_seen", "favorite", "note"])
    for d in scans.results:
        w.writerow([d["ip"], d.get("mac"), d.get("display_name"), d.get("hostname"),
                    d.get("vendor"), d.get("kind"), d.get("first_seen"),
                    d.get("last_seen"), int(bool(d.get("fav"))), d.get("note")])
    data = buf.getvalue().encode()
    return app.response_class(data, mimetype="text/csv", headers={
        "Content-Disposition": "attachment; filename=lantern-devices.csv"
    })


# ---------------------------------------------------------------- main

PORT = 8787


def main() -> None:
    global PORT, DEMO
    ap = argparse.ArgumentParser(description="Lantern LAN scanner")
    ap.add_argument("--port", type=int, default=int(os.environ.get("LANTERN_PORT", 8787)))
    ap.add_argument("--host", default="0.0.0.0")
    ap.add_argument("--iface", default=None, help="interface name, e.g. en0")
    ap.add_argument("--demo", action="store_true",
                    help="serve synthetic demo data without scanning the network")
    ap.add_argument("--no-scan", action="store_true", help="serve without an initial scan")
    ap.add_argument("--once", action="store_true",
                    help="scan once, print a table, and exit (no server)")
    args = ap.parse_args()
    if args.demo:
        DEMO = True
    PORT = args.port

    if args.once:
        if DEMO:
            result = {"network": "192.168.1.0/24", "duration_s": 0.0,
                      "devices": demo_devices()}
        else:
            result = scanner.scan(iface_name=args.iface)
        rows = result["devices"]
        gw = gateway_ip()
        print(f"\n{result['network']}  ({len(rows)} devices, {result['duration_s']}s)\n")
        print(f"{'IP':<15} {'MAC':<18} {'VENDOR':<26} {'NAME':<26} KIND")
        print("-" * 100)
        for d in rows:
            kind = "network" if d["ip"] == gw else d["kind"]
            print(f"{d['ip']:<15} {str(d['mac'] or '-'):<18} "
                  f"{str(clean_vendor(d['vendor']) or '-'):<26} "
                  f"{str(d['hostname'] or '-'):<26} {kind}")
        return

    if DEMO:
        print("   mode      : synthetic demo data (no network scan)")
        print("   interface : en0  192.168.1.10  192.168.1.0/24")
        print(f"   open      : http://127.0.0.1:{PORT}")
    else:
        iface = scanner.pick_interface(args.iface)
        if not scanner.arp_table():
            print("!  Could not read the ARP table, so MAC/vendor columns will be blank.")
            print("   Run Lantern from Terminal.app (not from inside another sandbox).")
        print(f"   interface : {iface.name if iface else '?'}  {iface.ip if iface else '?'}"
              f"  {iface.network if iface else '?'}")
        for url in lan_urls() or [f"http://127.0.0.1:{PORT}"]:
            print(f"   open      : {url}")
        print(f"   vendors   : {len(scanner.VendorDB.load())} OUIs loaded")

    if not args.no_scan:
        scans.start(iface=args.iface)

    app.run(host=args.host, port=PORT, threaded=True, debug=False, use_reloader=False)


if __name__ == "__main__":
    main()
