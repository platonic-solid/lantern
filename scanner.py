"""Lantern scan engine.

Discovery strategy on macOS without root or third-party tools:
  1. find the active LAN interface + subnet (psutil)
  2. concurrent ICMP ping sweep to force neighbours to answer
  3. read the kernel ARP table (`arp -an`) for IP -> MAC
  4. resolve names from the ARP table, reverse DNS, and mDNS (.local)
  5. classify device kind heuristically (vendor + hostname + ports)
  6. optional TCP connect port scan on demand

Nothing here needs sudo. ARP scanning would catch ICMP-silent hosts, but
requires raw sockets, so we stay unprivileged.
"""

from __future__ import annotations

import ipaddress
import os
import gzip
import re
import socket
import subprocess
import threading
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, field, asdict
from pathlib import Path
from typing import Callable, Iterable, Optional

import psutil

DATA_DIR = Path(__file__).parent / "data"
OUI_PATH = DATA_DIR / "oui.tsv.gz"

# ---------------------------------------------------------------- ports/util

COMMON_PORTS = {
    22: "ssh", 23: "telnet", 80: "http", 443: "https", 445: "smb",
    548: "afp", 554: "rtsp", 631: "ipp", 1883: "mqtt", 2049: "nfs",
    3000: "dev", 3389: "rdp", 5000: "upnp", 5001: "upnp-tls", 5060: "sip",
    5900: "vnc", 7000: "airplay", 8008: "cast", 8009: "cast", 8080: "http-alt",
    8081: "http-alt", 8443: "https-alt", 9100: "printer", 9090: "cockpit",
    32400: "plex", 62078: "iphone-sync",
}

ARP_RE = re.compile(
    r"^(?P<name>\S+)\s+\((?P<ip>[\d.]+)\)\s+at\s+(?P<mac>[0-9a-fA-F:]+)"
    r"(?:\s+on\s+(?P<iface>\w+))?"
)


def _run(cmd: list[str], timeout: float = 10.0) -> str:
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return p.stdout
    except (subprocess.TimeoutExpired, FileNotFoundError, OSError):
        return ""


def norm_mac(mac: str) -> Optional[str]:
    """Pad and lowercase a MAC. macOS prints '52:54:0:fd:99:26'."""
    parts = mac.lower().split(":")
    if len(parts) != 6:
        return None
    try:
        return ":".join(f"{int(p, 16):02x}" for p in parts)
    except ValueError:
        return None


# ---------------------------------------------------------------- OUI vendor

class VendorDB:
    _lock = threading.Lock()
    _map: Optional[dict[str, str]] = None

    @classmethod
    def load(cls) -> dict[str, str]:
        with cls._lock:
            if cls._map is None:
                m: dict[str, str] = {}
                try:
                    with gzip.open(OUI_PATH, "rt", encoding="utf-8", errors="replace") as f:
                        for line in f:
                            prefix, _, vendor = line.rstrip("\n").partition("\t")
                            if prefix and vendor:
                                m[prefix] = vendor
                except FileNotFoundError:
                    pass
                cls._map = m
            return cls._map

    @classmethod
    def lookup(cls, mac: Optional[str]) -> Optional[str]:
        if not mac:
            return None
        key = mac.replace(":", "").upper()[:6]
        return cls.load().get(key)


# ---------------------------------------------------------------- interfaces

@dataclass
class Interface:
    name: str
    ip: str
    netmask: str
    network: str          # e.g. 192.168.1.0/24
    prefixlen: int

    @property
    def is_private(self) -> bool:
        try:
            return ipaddress.ip_network(self.network, strict=False).is_private
        except ValueError:
            return False


def local_interfaces() -> list[Interface]:
    out: list[Interface] = []
    for name, addrs in psutil.net_if_addrs().items():
        for a in addrs:
            if a.family != socket.AF_INET or not a.netmask:
                continue
            if a.address.startswith("127."):
                continue
            try:
                iface = ipaddress.ip_interface(f"{a.address}/{a.netmask}")
            except ValueError:
                continue
            net = iface.network
            if net.prefixlen >= 31:          # point-to-point tunnels
                continue
            out.append(Interface(
                name=name, ip=a.address, netmask=a.netmask,
                network=str(net), prefixlen=net.prefixlen,
            ))
    # prefer real LAN ranges over VPN/tunnel ranges
    out.sort(key=lambda i: (i.name.startswith(("utun", "tun", "tap")),
                            i.name.startswith(("bridge", "llw")),
                            0 if i.ip.startswith("192.168.") else 1))
    return out


def pick_interface(preferred: Optional[str] = None) -> Optional[Interface]:
    ifaces = local_interfaces()
    if preferred:
        for i in ifaces:
            if i.name == preferred or i.ip == preferred:
                return i
    return ifaces[0] if ifaces else None


# ---------------------------------------------------------------- ARP table

def arp_table() -> dict[str, dict]:
    """ip -> {mac, name, iface} from the kernel neighbour table.

    Reads `arp -an`. Some restricted environments (sandboxes) let the binary
    run but return no rows; set LANTERN_ARP_FILE to a saved `arp -an` dump to
    work around that, which is also handy for offline testing.
    """
    text = _run(["/usr/sbin/arp", "-an"], timeout=5)
    if not text.strip():
        snapshot = os.environ.get("LANTERN_ARP_FILE")
        if snapshot:
            try:
                text = Path(snapshot).read_text(errors="replace")
            except OSError:
                text = ""
    table: dict[str, dict] = {}
    for line in text.splitlines():
        m = ARP_RE.match(line.strip())
        if not m:
            continue
        mac = norm_mac(m.group("mac"))
        if not mac:
            continue
        ip = m.group("ip")
        name = m.group("name")
        if name == "?":
            name = ""
        table[ip] = {"mac": mac, "name": name, "iface": m.group("iface")}
    return table


# ---------------------------------------------------------------- probing

def ping(ip: str, timeout_ms: int = 700) -> bool:
    return subprocess.run(
        ["/sbin/ping", "-c", "1", "-W", str(timeout_ms), "-q", "-n", ip],
        capture_output=True,
    ).returncode == 0


def ping_sweep(network: str, progress: Optional[Callable[[int, int], None]] = None,
               workers: int = 128) -> list[str]:
    net = ipaddress.ip_network(network, strict=False)
    hosts = [str(h) for h in net.hosts()]
    alive: list[str] = []
    total, done = len(hosts), 0
    with ThreadPoolExecutor(max_workers=min(workers, max(1, total))) as ex:
        futs = {ex.submit(ping, h): h for h in hosts}
        for f in as_completed(futs):
            done += 1
            try:
                if f.result():
                    alive.append(futs[f])
            except Exception:
                pass
            if progress and done % 8 == 0:
                progress(done, total)
    if progress:
        progress(total, total)
    return sorted(alive, key=lambda s: ipaddress.ip_address(s))


def reverse_dns(ip: str, timeout: float = 1.5) -> Optional[str]:
    result: list[Optional[str]] = [None]

    def worker():
        try:
            result[0] = socket.gethostbyaddr(ip)[0]
        except (socket.herror, socket.gaierror, OSError):
            pass

    t = threading.Thread(target=worker, daemon=True)
    t.start()
    t.join(timeout)
    return result[0]


def port_open(ip: str, port: int, timeout: float = 0.35) -> Optional[int]:
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        if s.connect_ex((ip, port)) == 0:
            return port
    except OSError:
        pass
    finally:
        s.close()
    return None


def scan_ports(ip: str, ports: Iterable[int] = COMMON_PORTS.keys(),
               workers: int = 64) -> list[dict]:
    ports = list(ports)
    open_ports: list[int] = []
    with ThreadPoolExecutor(max_workers=min(workers, len(ports))) as ex:
        for res in ex.map(lambda p: port_open(ip, p), ports):
            if res:
                open_ports.append(res)
    return [{"port": p, "service": COMMON_PORTS.get(p, "?")} for p in sorted(open_ports)]


# ---------------------------------------------------------------- classify

_VENDOR_KIND = [
    (("apple",), "computer"),
    (("samsung", "xiaomi", "oneplus", "oppo", "vivo", "motorola", "huawei"), "phone"),
    (("espressif", "tuya", "shelly", "sonoff"), "iot"),
    (("raspberry",), "computer"),
    (("intel", "dell", "hp ", "lenovo", "asustek", "micro-star", "gigabyte"), "computer"),
    (("canon", "brother", "epson", "hewlett", "xerox", "ricoh"), "printer"),
    (("ubiquiti", "tp-link", "netgear", "d-link", "cisco", "aruba", "mikrotik"), "network"),
    (("sonos", "roku", "vizio", "lg electronics", "tcl"), "media"),
    (("midea", "daikin", "philips", "ikea", "aeotec", "nest"), "appliance"),
    (("qemu", "proxmox", "vmware", "parallels"), "vm"),
    (("hon hai", "foxconn", "liteon", "azurewave"), "device"),
]

_NAME_HINT = [
    ("iphone", "phone"), ("ipad", "tablet"), ("android", "phone"),
    ("macbook", "computer"), ("desktop", "computer"), ("laptop", "computer"),
    ("printer", "printer"), ("print", "printer"),
    ("tv", "media"), ("roku", "media"), ("chromecast", "media"), ("apple-tv", "media"),
    ("camera", "camera"), ("cam", "camera"), ("doorbell", "camera"),
    ("router", "network"), ("gateway", "network"), ("switch", "network"), ("ap", "network"),
    ("nas", "storage"), ("synology", "storage"), ("truenas", "storage"), ("diskstation", "storage"),
    ("proxmox", "vm"), ("pve", "vm"), ("esxi", "vm"),
    ("dehumidifier", "appliance"), ("thermostat", "appliance"),
    ("speaker", "media"), ("sonos", "media"),
    ("pi", "computer"), ("tower", "computer"),
]

KINDS = {
    "computer": "💻", "phone": "📱", "tablet": "📲", "printer": "🖨️",
    "network": "🌐", "media": "📺", "camera": "📷", "iot": "🔌",
    "appliance": "🏠", "storage": "🗄️", "vm": "🧩", "device": "📡",
    "unknown": "❔",
}


def guess_kind(hostname: str, vendor: Optional[str], ports: list[int]) -> str:
    h = (hostname or "").lower()
    v = (vendor or "").lower()
    for needle, kind in _NAME_HINT:
        if needle in h:
            return kind
    if 9100 in ports or 631 in ports:
        return "printer"
    if 62078 in ports:
        return "phone"
    if 548 in ports or 445 in ports:
        return "computer"
    for needles, kind in _VENDOR_KIND:
        if any(n in v for n in needles):
            return kind
    if 22 in ports and (23 not in ports):
        return "computer"
    return "device" if vendor else "unknown"


# ---------------------------------------------------------------- device

@dataclass
class Device:
    ip: str
    mac: Optional[str] = None
    hostname: Optional[str] = None
    vendor: Optional[str] = None
    kind: str = "unknown"
    is_self: bool = False
    open_ports: list[dict] = field(default_factory=list)
    first_seen: Optional[str] = None
    last_seen: Optional[str] = None
    is_new: bool = False
    fav: bool = False
    note: str = ""
    rtt_ms: Optional[float] = None

    def to_dict(self) -> dict:
        return asdict(self)


def probe_host(ip: str, self_ip: Optional[str] = None) -> Device:
    dev = Device(ip=ip, is_self=(ip == self_ip))
    name = None
    arp_hit = arp_table().get(ip) or {}
    if arp_hit.get("mac"):
        dev.mac = arp_hit["mac"]
        name = arp_hit.get("name") or None
    if not name:
        name = reverse_dns(ip)
    if name:
        name = name.rstrip(".").replace(".local", "").replace(".lan", "")
    dev.hostname = name or None
    dev.vendor = VendorDB.lookup(dev.mac)
    if dev.is_self:
        dev.kind = "computer"
    else:
        dev.kind = guess_kind(dev.hostname or "", dev.vendor, [])
    return dev


def scan(network: Optional[str] = None, iface_name: Optional[str] = None,
         progress: Optional[Callable[[str, float, int], None]] = None,
         resolve_names: bool = True) -> dict:
    """Full sweep. progress(phase, fraction, found)."""
    iface = pick_interface(iface_name)
    if not iface:
        raise RuntimeError("no usable IPv4 LAN interface found")
    net = network or iface.network

    def report(phase: str, frac: float, found: int = 0):
        if progress:
            progress(phase, max(0.0, min(1.0, frac)), found)

    started = time.time()
    report("sweeping", 0.02)

    def sweep_progress(done: int, total: int) -> None:
        report("sweeping", 0.05 + 0.6 * done / max(1, total))

    alive = ping_sweep(net, progress=sweep_progress)
    if iface.ip not in alive:
        alive.insert(0, iface.ip)

    report("reading arp", 0.7, len(alive))
    table = arp_table()

    devices: list[Device] = []
    total = len(alive)
    for idx, ip in enumerate(alive):
        d = Device(ip=ip, is_self=(ip == iface.ip))
        hit = table.get(ip, {})
        mac = hit.get("mac")
        name = hit.get("name") or None
        if mac:
            d.mac = norm_mac(mac) or mac
        if resolve_names:
            if not name:
                name = reverse_dns(ip)
            d.hostname = (name.rstrip(".").replace(".local", "").replace(".lan", "")
                          if name else None)
        d.vendor = VendorDB.lookup(d.mac)
        d.kind = "computer" if d.is_self else guess_kind(d.hostname or "", d.vendor, [])
        devices.append(d)
        if total and idx % 4 == 0:
            report("resolving", 0.7 + 0.28 * (idx + 1) / total, len(devices))

    report("done", 1.0, len(devices))
    return {
        "interface": asdict(iface),
        "network": net,
        "self_ip": iface.ip,
        "duration_s": round(time.time() - started, 2),
        "devices": [d.to_dict() for d in devices],
    }
