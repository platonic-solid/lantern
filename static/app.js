/* Lantern front-end. Vanilla JS, no build step, no CDN. */

const $ = (id) => document.getElementById(id);

const state = {
  devices: [],
  filter: "",
  scanning: false,
  selected: null,
  poll: null,
  config: null,
};

/* ------------------------------------------------------------ utilities */

const esc = (s) => String(s ?? "");
const shortMac = (m) => (m ? m.toUpperCase() : "—");

async function api(path, opts = {}) {
  const res = await fetch(path, {
    headers: { "Content-Type": "application/json" },
    ...opts,
  });
  if (!res.ok) throw new Error(`${res.status} ${res.statusText}`);
  return res.status === 204 ? null : res.json();
}

let toastTimer = null;
function toast(msg) {
  const el = $("toast");
  el.textContent = msg;
  el.classList.add("on");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => el.classList.remove("on"), 2200);
}

function ago(iso) {
  if (!iso) return "";
  const s = Math.max(0, (Date.now() - new Date(iso).getTime()) / 1000);
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.floor(s / 60)}m ago`;
  if (s < 86400) return `${Math.floor(s / 3600)}h ago`;
  return `${Math.floor(s / 86400)}d ago`;
}

/* ------------------------------------------------------------ rendering */

function renderStats(summary) {
  const newCount = summary ? summary.new : state.devices.filter((d) => d.is_new).length;
  const favs = state.devices.filter((d) => d.fav).length;
  const total = state.devices.length;
  const chips = [
    `<span class="stat"><b>${total}</b> device${total === 1 ? "" : "s"}</span>`,
    newCount ? `<span class="stat new"><b>${newCount}</b> new</span>` : "",
    favs ? `<span class="stat fav"><b>${favs}</b> favourite${favs === 1 ? "" : "s"}</span>` : "",
    state.config?.vendor_db ? `<span class="stat">${state.config.vendor_db.toLocaleString()} vendors</span>` : "",
  ];
  $("stats").innerHTML = chips.filter(Boolean).join("");
}

function renderList() {
  const q = state.filter.trim().toLowerCase();
  const items = q
    ? state.devices.filter((d) =>
        [d.display_name, d.hostname, d.ip, d.mac, d.vendor, d.note, d.kind]
          .join(" ").toLowerCase().includes(q))
    : state.devices;

  const list = $("list");
  list.innerHTML = "";

  for (const d of items) {
    const li = document.createElement("li");
    li.className = "device" + (d.is_new ? " new-dev" : "") + (d.is_self ? " self" : "");
    li.dataset.key = d.key;

    const badges = [];
    if (d.is_self) badges.push('<span class="badge you">you</span>');
    else if (d.is_new) badges.push('<span class="badge new">new</span>');

    const second = [d.vendor, d.mac ? shortMac(d.mac) : null]
      .filter(Boolean).join(" · ") || (d.hostname ? "unknown vendor" : "no MAC");

    li.innerHTML = `
      <div class="icon">${d.kind_icon || "❓"}</div>
      <div class="meta">
        <div class="name">${esc(d.display_name)}${d.fav ? ' <span class="star">★</span>' : ""}</div>
        <div class="detail-line">${esc(second)}</div>
      </div>
      <div class="right">
        <span class="ip">${esc(d.ip)}</span>
        ${badges.join("")}
      </div>`;
    li.addEventListener("click", () => openSheet(d));
    list.appendChild(li);
  }

  const empty = $("empty");
  if (items.length === 0) {
    empty.hidden = false;
    $("emptyTitle").textContent = state.scanning
      ? "Scanning the network…"
      : q ? "No matches" : "No devices yet";
    $("emptyHint").textContent = state.scanning
      ? "Devices appear when the sweep finishes."
      : q ? `Nothing matching “${q}”.` : "Tap the refresh button to scan.";
  } else {
    empty.hidden = true;
  }
}

function renderHeader() {
  const c = state.config || {};
  const n = state.devices.length;
  const parts = [];
  if (c.network) parts.push(c.network);
  if (c.interface && c.interface.name) parts.push(c.interface.name);
  parts.push(`${n} device${n === 1 ? "" : "s"}`);
  if (state.scanning) parts.push("scanning…");
  else if (c.last_scan && c.last_scan.finished) parts.push(`scanned ${ago(c.last_scan.finished)}`);
  $("subtitle").textContent = parts.join(" · ");

  const btn = $("scanBtn");
  btn.classList.toggle("busy", state.scanning);
  btn.disabled = state.scanning;

  const foot = $("footText");
  if (c.urls && c.urls.length) {
    let html = `Open on your phone: <span class="mono">${esc(c.urls[0])}</span>`;
    if (c.remote_urls && c.remote_urls.length) {
      html += ` · anywhere: <span class="mono">${esc(c.remote_urls[0])}</span>`;
    }
    foot.innerHTML = html;
  } else {
    foot.textContent = `Lantern v${esc(c.version || "")}`;
  }
}

function renderAll(summary) {
  renderHeader();
  renderStats(summary);
  renderList();
}

/* ------------------------------------------------------------ data flow */

async function loadConfig() {
  try {
    state.config = await api("/api/config");
  } catch (e) {
    console.warn("config failed", e);
  }
}

async function loadDevices() {
  const data = await api("/api/devices");
  state.devices = data.devices;
  renderAll(data);
}

async function startScan() {
  if (state.scanning) return;
  try {
    const res = await api("/api/scan", { method: "POST", body: "{}" });
    if (res.started) {
      state.scanning = true;
      renderAll();
      pollScan();
    } else {
      toast("A scan is already running");
    }
  } catch (e) {
    toast("Could not start scan");
  }
}

function setProgress(p) {
  $("progress").classList.toggle("on", p > 0 && p < 1);
  $("progressBar").style.width = `${Math.round(p * 100)}%`;
}

async function pollScan() {
  clearInterval(state.poll);
  state.poll = setInterval(async () => {
    let s;
    try {
      s = await api("/api/scan");
    } catch {
      return;
    }
    setProgress(s.running ? s.progress : 0);

    if (s.running) {
      state.scanning = true;
      const label = {
        starting: "starting…", sweeping: "ping sweep", "reading arp": "reading ARP table",
        resolving: "resolving names", done: "done",
      }[s.phase] || s.phase;
      $("subtitle").textContent = `${label} · ${Math.round(s.progress * 100)}% · ${s.found} found`;
      if (s.found > 0) {
        await loadDevices();
      }
    } else {
      state.scanning = false;
      clearInterval(state.poll);
      state.poll = null;
      if (s.error) toast(`Scan failed: ${s.error}`);
      await loadConfig();
      await loadDevices();
      renderAll();
    }
  }, 900);
}

/* ------------------------------------------------------------ detail sheet */

function openSheet(d) {
  state.selected = d;
  $("shIcon").textContent = d.kind_icon || "❓";
  $("shName").textContent = d.display_name || d.ip;
  $("shSub").textContent = [d.vendor || "unknown vendor", d.kind].filter(Boolean).join(" · ");

  const rows = [
    ["IP address", d.ip],
    ["MAC address", d.mac ? shortMac(d.mac) : "unavailable"],
    ["Hostname", d.hostname || "—"],
    ["Vendor", d.vendor || "—"],
    ["First seen", d.first_seen ? ago(d.first_seen) : "this scan"],
    ["Last seen", d.last_seen ? ago(d.last_seen) : "now"],
  ];
  $("shKv").innerHTML = rows.map(([k, v]) =>
    `<dt>${esc(k)}</dt><dd>${esc(v)}</dd>`).join("");

  $("btnFav").textContent = d.fav ? "★ Favourited" : "☆ Favourite";
  $("btnFav").classList.toggle("primary", !!d.fav);

  const ports = d.open_ports || [];
  $("shPorts").innerHTML = ports.length
    ? ports.map((p) => `<span class="port">${p.port}<span>${esc(p.service)}</span></span>`).join("")
    : '<span class="none">not scanned yet</span>';

  $("shNote").value = d.note || "";
  $("noteStatus").textContent = "";
  $("btnForget").style.display = d.is_self ? "none" : "";

  $("scrim").classList.add("on");
  $("sheet").classList.add("on");
  document.body.style.overflow = "hidden";
}

function closeSheet() {
  $("scrim").classList.remove("on");
  $("sheet").classList.remove("on");
  document.body.style.overflow = "";
  state.selected = null;
}

async function scanPorts() {
  const d = state.selected;
  if (!d) return;
  const btn = $("btnPorts");
  btn.disabled = true;
  btn.textContent = "Scanning…";
  try {
    const res = await api(`/api/portscan/${d.ip}`, { method: "POST", body: "{}" });
    d.open_ports = res.ports;
    $("shPorts").innerHTML = res.ports.length
      ? res.ports.map((p) => `<span class="port">${p.port}<span>${esc(p.service)}</span></span>`).join("")
      : '<span class="none">no common ports open</span>';
    toast(res.ports.length ? `${res.ports.length} open port(s)` : "No open ports found");
  } catch (e) {
    toast("Port scan failed");
  } finally {
    btn.disabled = false;
    btn.textContent = "Scan ports";
  }
}

async function toggleFav() {
  const d = state.selected;
  if (!d) return;
  const next = !d.fav;
  try {
    await api(`/api/devices/${encodeURIComponent(d.key)}/fav`, {
      method: "POST", body: JSON.stringify({ fav: next }),
    });
    d.fav = next;
    $("btnFav").textContent = next ? "★ Favourited" : "☆ Favourite";
    $("btnFav").classList.toggle("primary", next);
    renderList();
    renderStats();
  } catch { toast("Could not save"); }
}

let noteTimer = null;
function queueNoteSave() {
  const d = state.selected;
  if (!d) return;
  $("noteStatus").textContent = "saving…";
  clearTimeout(noteTimer);
  noteTimer = setTimeout(async () => {
    try {
      await api(`/api/devices/${encodeURIComponent(d.key)}/note`, {
        method: "POST", body: JSON.stringify({ note: $("shNote").value }),
      });
      d.note = $("shNote").value;
      $("noteStatus").textContent = "saved";
      renderList();
      setTimeout(() => { if ($("noteStatus").textContent === "saved") $("noteStatus").textContent = ""; }, 1500);
    } catch {
      $("noteStatus").textContent = "could not save";
    }
  }, 600);
}

async function forgetDevice() {
  const d = state.selected;
  if (!d) return;
  if (!confirm(`Forget ${d.display_name}? It will show as new next time it appears.`)) return;
  try {
    await api(`/api/devices/${encodeURIComponent(d.key)}/forget`, { method: "POST", body: "{}" });
    state.devices = state.devices.filter((x) => x.key !== d.key);
    closeSheet();
    renderAll();
    toast("Device forgotten");
  } catch { toast("Could not forget device"); }
}

/* ------------------------------------------------------------ wiring */

function wire() {
  $("scanBtn").addEventListener("click", startScan);
  $("shClose").addEventListener("click", closeSheet);
  $("scrim").addEventListener("click", closeSheet);
  $("btnPorts").addEventListener("click", scanPorts);
  $("btnFav").addEventListener("click", toggleFav);
  $("btnForget").addEventListener("click", forgetDevice);
  $("shNote").addEventListener("input", queueNoteSave);
  $("search").addEventListener("input", (e) => {
    state.filter = e.target.value;
    renderList();
  });
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape") closeSheet();
    if (e.key === "/" && document.activeElement !== $("search")) {
      e.preventDefault(); $("search").focus();
    }
  });
}

async function boot() {
  wire();
  await loadConfig();
  await loadDevices();
  renderAll();

  // if a scan was already running when the page opened, follow it
  try {
    const s = await api("/api/scan");
    if (s.running) { state.scanning = true; renderAll(); pollScan(); }
    else if (!state.devices.length) startScan();
  } catch { /* ignore */ }

  // light background refresh so "last seen" stays honest
  setInterval(async () => {
    if (!state.scanning && document.visibilityState === "visible") {
      try { await loadConfig(); } catch { /* ignore */ }
      renderHeader();
    }
  }, 60000);
}

boot();
