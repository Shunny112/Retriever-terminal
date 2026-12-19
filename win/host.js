// Retriever の窓の中身: タブ、面の分割、面の見出し。
// 面の並びは木で持つ: { t: "pane", id } と { t: "split", d: "h"（左右）|"v"（上下）, c: [子], s: [割合] }。
// 面の要素は #area に入れたまま動かさず、位置と大きさだけを決める（webview を DOM の中で移すと、中身が読み直されるため）。
"use strict";
const GAP = 6;
const $ = s => document.querySelector(s);
const area = $("#area"), tabsEl = $("#tabs"), dragCover = $("#drag");
let LANG = "ja", PLATFORM = "win32";
const L = (ja, en) => LANG === "en" ? en : ja;

const panes = new Map();   // 面の番号 → 面
let tabs = [], cur = 0, seq = 0;
const tab = () => tabs[cur];

const ICON = {
  right: '<svg viewBox="0 0 16 16"><rect x="2" y="3" width="12" height="10" rx="2"/><path d="M8 3v10"/></svg>',
  down: '<svg viewBox="0 0 16 16"><rect x="2" y="3" width="12" height="10" rx="2"/><path d="M2 8h12"/></svg>',
  term: '<svg viewBox="0 0 16 16"><path d="M3 4.5l3.5 3.5L3 11.5M8 12h5"/></svg>',
  browser: '<svg viewBox="0 0 16 16"><rect x="5" y="5" width="8" height="8" rx="1.5"/><path d="M3 10.5V4.5A1.5 1.5 0 0 1 4.5 3h6"/></svg>',
  zoom: '<svg viewBox="0 0 16 16"><path d="M9.5 3H13v3.5M13 3L9 7M6.5 13H3V9.5M3 13l4-4"/></svg>',
  close: '<svg viewBox="0 0 16 16"><path d="M4.5 4.5l7 7M11.5 4.5l-7 7"/></svg>',
};
const TIPS = () => ({
  right: L("右に分ける（Ctrl+Shift+D）", "Split Right (Ctrl+Shift+D)"), down: L("下に分ける（Ctrl+Shift+E）", "Split Down (Ctrl+Shift+E)"),
  term: L("ターミナルを右に開く（Ctrl+Shift+J）", "Open Terminal on the Right (Ctrl+Shift+J)"), browser: L("ブラウザで開く", "Open in Browser"),
  zoom: L("この面を広げる（Ctrl+Shift+Enter）", "Maximize Pane (Ctrl+Shift+Enter)"), close: L("この面を閉じる（Ctrl+Shift+W）", "Close Pane (Ctrl+Shift+W)"),
});

// ---- 面 ----
function newPane(key) {
  const id = "p" + (++seq);
  const el = document.createElement("div"); el.className = "pane hide";
  el.innerHTML = `<div class="head"><img src="icon-64.png" alt=""><span class="t"></span>
    <button class="pb" data-a="right" type="button">${ICON.right}</button><button class="pb" data-a="down" type="button">${ICON.down}</button>
    <button class="pb" data-a="term" type="button">${ICON.term}</button><button class="pb only-site" data-a="browser" type="button">${ICON.browser}</button>
    <button class="pb" data-a="zoom" type="button">${ICON.zoom}</button><button class="pb" data-a="close" type="button">${ICON.close}</button></div><div class="veil"></div>`;
  const web = document.createElement("webview");
  web.setAttribute("src", "about:blank");
  el.insertBefore(web, el.querySelector(".veil"));
  const p = { id, el, web, title: "", key: key || null, kind: "blank", attached: false, pending: [] };
  panes.set(id, p);
  web.addEventListener("dom-ready", () => {
    if (p.attached) return;
    p.attached = true;
    window.api.send("pane:attach", id, web.getWebContentsId(), p.key);
    for (const f of p.pending.splice(0)) f();
  });
  web.addEventListener("focus", () => activate(p, false));
  el.addEventListener("mousedown", () => activate(p, false), true);
  el.querySelector(".head").addEventListener("dblclick", e => { if (!e.target.closest("button")) toggleZoom(p); });
  el.querySelectorAll(".pb").forEach(b => b.addEventListener("click", () => paneButton(p, b.dataset.a)));
  paintTips(p);
  area.appendChild(el);
  return p;
}
function paintTips(p) { const t = TIPS(); p.el.querySelectorAll(".pb").forEach(b => { b.title = t[b.dataset.a]; }); }
// 面がつながってから送る（つながる前に頼まれたものは、つながったときに送る）
function whenReady(p, f) { if (p.attached) f(); else p.pending.push(f); }
function paneButton(p, a) {
  if (a === "right") split(p, "h");
  if (a === "down") split(p, "v");
  if (a === "term") openTerminal(p);
  if (a === "browser") window.api.send("pane:browser", p.id);
  if (a === "zoom") toggleZoom(p);
  if (a === "close") closePane(p);
}

// ---- 木の操作 ----
const leaf = id => ({ t: "pane", id });
function findParent(node, id, parent = null) {
  if (node.t === "pane") return node.id === id ? { node, parent } : null;
  for (const c of node.c) { const r = findParent(c, id, node); if (r) return r; }
  return null;
}
function idsOf(node) { return node.t === "pane" ? [node.id] : node.c.flatMap(idsOf); }
const tabOf = p => tabs.find(t => idsOf(t.root).includes(p.id));
const even = n => Array.from({ length: n }, () => 1 / n);

// 面を分ける: 同じ向きならその隣に、違う向きなら、その面を新しい入れ物で包んでから足す
function split(p, d, key = null) {
  const t = tabOf(p); if (!t) return;
  t.zoomed = null;
  const q = newPane(key);
  const hit = findParent(t.root, p.id);
  if (hit.parent && hit.parent.d === d) {
    const i = hit.parent.c.indexOf(hit.node);
    hit.parent.c.splice(i + 1, 0, leaf(q.id)); hit.parent.s = even(hit.parent.c.length);
  } else {
    const box = { t: "split", d, c: [leaf(p.id), leaf(q.id)], s: [0.5, 0.5] };
    if (!hit.parent) t.root = box; else hit.parent.c[hit.parent.c.indexOf(hit.node)] = box;
  }
  t.active = q.id;
  render(); focusPane(q); save();
  return q;
}
// 面を閉じる。最後の1つならタブを閉じる
function closePane(p) {
  const t = tabOf(p); if (!t) return;
  if (idsOf(t.root).length === 1) return closeTab(tabs.indexOf(t));
  const hit = findParent(t.root, p.id), par = hit.parent, i = par.c.indexOf(hit.node);
  par.c.splice(i, 1); par.s.splice(i, 1);
  const sum = par.s.reduce((a, b) => a + b, 0) || 1; par.s = par.s.map(x => x / sum);
  // 中身が1つだけになった入れ物は、ほどいて親に戻す
  if (par.c.length === 1) {
    const only = par.c[0], up = findParentNode(t.root, par);
    if (!up) t.root = only; else up.c[up.c.indexOf(par)] = only;
  }
  dropPane(p);
  if (t.zoomed === p.id) t.zoomed = null;
  if (t.active === p.id) t.active = idsOf(t.root)[Math.max(0, i - 1)] || idsOf(t.root)[0];
  render(); if (t === tab()) focusPane(panes.get(t.active)); save();
}
function findParentNode(node, target) {
  if (node.t === "pane") return null;
  if (node.c.includes(target)) return node;
  for (const c of node.c) { const r = findParentNode(c, target); if (r) return r; }
  return null;
}
function dropPane(p) { window.api.send("pane:close", p.id); p.el.remove(); panes.delete(p.id); }
function toggleZoom(p) {
  const t = tabOf(p); if (!t) return;
  if (t.zoomed) t.zoomed = null; else if (idsOf(t.root).length > 1) t.zoomed = p.id;
  render(); focusPane(p);
}
function openTerminal(p) {
  // その面のプロジェクトで開く。サイトの面ならプロジェクトの場所、ターミナルならそのフォルダ（無ければホーム）
  const k = p && p.key ? p.key : "";
  split(p || panes.get(tab().active), "h", "term:" + (k.startsWith("term:") ? k.slice(5) : k));
}

// ---- タブ ----
function addTab(keys, select = true) {
  const ps = (keys && keys.length ? keys : [null]).map(k => newPane(k));
  const root = ps.length === 1 ? leaf(ps[0].id) : { t: "split", d: "h", c: ps.map(q => leaf(q.id)), s: even(ps.length) };
  const t = { root, active: ps[0].id, zoomed: null };
  tabs.push(t);
  if (select) selectTab(tabs.length - 1); else render();
  save();
  return t;
}
function selectTab(i) {
  if (!tabs[i]) return;
  cur = i; render();
  focusPane(panes.get(tab().active));
}
function closeTab(i) {
  const t = tabs[i]; if (!t) return;
  if (tabs.length === 1) { for (const id of idsOf(t.root)) dropPane(panes.get(id)); tabs = []; save(); window.close(); return; }
  for (const id of idsOf(t.root)) dropPane(panes.get(id));
  tabs.splice(i, 1);
  if (i < cur || cur >= tabs.length) cur = Math.max(0, cur - (i < cur ? 1 : 0));
  cur = Math.min(cur, tabs.length - 1);
  render(); focusPane(panes.get(tab().active)); save();
}

// ---- 選んでいる面 ----
function activate(p, focus) {
  const t = tabOf(p); if (!t) return;
  // 見えていないタブの面（読み込んだ画面が自分でフォーカスを取ったときなど）では、タブを切り替えない
  if (t !== tab()) { if (!focus) return; cur = tabs.indexOf(t); render(); }
  if (t.active !== p.id) { t.active = p.id; paint(); renderTabs(); }
  if (focus) focusPane(p);
}
function focusPane(p) {
  if (!p) return;
  const t = tabOf(p); if (t) t.active = p.id;
  paint(); renderTabs();
  p.web.focus();
  whenReady(p, () => window.api.send("pane:action", p.id, "focus"));
}
// 矢印の向きにある、いちばん近い面に移る
function focusDir(dir) {
  const t = tab(); if (!t || t.zoomed) return;
  const a = panes.get(t.active); if (!a) return;
  const r = a.el.getBoundingClientRect(), cx = r.left + r.width / 2, cy = r.top + r.height / 2;
  let best = null, bd = Infinity;
  for (const id of idsOf(t.root)) {
    if (id === a.id) continue;
    const q = panes.get(id).el.getBoundingClientRect(), qx = q.left + q.width / 2, qy = q.top + q.height / 2;
    const ok = dir === "left" ? q.right <= r.left + 1 : dir === "right" ? q.left >= r.right - 1 : dir === "up" ? q.bottom <= r.top + 1 : q.top >= r.bottom - 1;
    if (!ok) continue;
    const dd = Math.hypot(qx - cx, qy - cy);
    if (dd < bd) { bd = dd; best = panes.get(id); }
  }
  if (best) focusPane(best);
}

// ---- 描く ----
function render() { layout(); paint(); renderTabs(); }
function layout() {
  for (const s of area.querySelectorAll(".split")) s.remove();
  const t = tab(), shown = new Set();
  const W = area.clientWidth, H = area.clientHeight;
  const place = (p, x, y, w, h) => { shown.add(p.id); Object.assign(p.el.style, { left: x + "px", top: y + "px", width: Math.max(0, w) + "px", height: Math.max(0, h) + "px" }); };
  const walk = (node, x, y, w, h) => {
    if (node.t === "pane") return place(panes.get(node.id), x, y, w, h);
    const horiz = node.d === "h", n = node.c.length, total = (horiz ? w : h) - GAP * (n - 1);
    let off = 0;
    node.c.forEach((c, i) => {
      const size = Math.round(total * node.s[i]);
      const len = i === n - 1 ? total - off : size;
      horiz ? walk(c, x + off + GAP * i, y, len, h) : walk(c, x, y + off + GAP * i, w, len);
      if (i < n - 1) splitter(node, i, horiz ? { left: x + off + len + GAP * i, top: y, width: GAP, height: h } : { left: x, top: y + off + len + GAP * i, width: w, height: GAP }, total);
      off += len;
    });
  };
  if (t) { if (t.zoomed && panes.get(t.zoomed)) place(panes.get(t.zoomed), 0, 0, W, H); else walk(t.root, 0, 0, W, H); }
  for (const p of panes.values()) p.el.classList.toggle("hide", !shown.has(p.id));
}
// 面のすき間をつかんで、大きさを変える。動かしている間は、面の中身（webview）にマウスを取られないよう、全体に覆いをかける
function splitter(node, i, rect, total) {
  const s = document.createElement("div"); s.className = "split " + node.d;
  for (const k in rect) s.style[k] = rect[k] + "px";
  s.addEventListener("mousedown", e => {
    e.preventDefault();
    const horiz = node.d === "h", start = horiz ? e.clientX : e.clientY, a = node.s[i], b = node.s[i + 1];
    dragCover.style.display = "block"; dragCover.style.cursor = horiz ? "col-resize" : "row-resize";
    const move = ev => {
      const dv = ((horiz ? ev.clientX : ev.clientY) - start) / Math.max(1, total), min = 80 / Math.max(1, total);
      const na = Math.min(a + b - min, Math.max(min, a + dv));
      node.s[i] = na; node.s[i + 1] = a + b - na; layout();
    };
    const up = () => { dragCover.style.display = "none"; removeEventListener("mousemove", move); removeEventListener("mouseup", up); save(); };
    addEventListener("mousemove", move); addEventListener("mouseup", up);
  });
  s.addEventListener("dblclick", () => { node.s = even(node.c.length); layout(); save(); });
  area.appendChild(s);
}
function paint() {
  const t = tab(); const many = t && idsOf(t.root).length > 1 && !t.zoomed;
  for (const p of panes.values()) {
    const on = t && t.active === p.id;
    p.el.classList.toggle("on", !!on);
    p.el.classList.toggle("dim", !!(many && !on && tabOf(p) === t));
    p.el.classList.toggle("site", p.kind === "site");
    p.el.querySelector(".head .t").textContent = p.title;
  }
}
function tabTitle(t) { const p = panes.get(t.active) || panes.get(idsOf(t.root)[0]); return p ? p.title || "…" : "…"; }
function renderTabs() {
  tabsEl.textContent = "";
  tabs.forEach((t, i) => {
    const el = document.createElement("div"); el.className = "tab" + (i === cur ? " on" : "");
    const s = document.createElement("span"); s.className = "t"; s.textContent = tabTitle(t);
    const x = document.createElement("span"); x.className = "x"; x.innerHTML = ICON.close; x.title = L("タブを閉じる", "Close Tab");
    el.append(s, x); el.title = tabTitle(t);
    el.addEventListener("mousedown", e => { if (e.button === 1) { e.preventDefault(); closeTab(i); } });
    el.addEventListener("click", e => { if (e.target.closest(".x")) closeTab(i); else selectTab(i); });
    tabsEl.appendChild(el);
  });
  const t = tab(); document.title = t ? "Retriever — " + tabTitle(t) : "Retriever";
}

// ---- 覚える・戻す ----
let saveTimer = 0;
function save() {
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => {
    const ser = node => node.t === "pane" ? { k: panes.get(node.id)?.key ?? null } : { d: node.d, s: node.s, c: node.c.map(ser) };
    window.api.send("layout:save", { cur, tabs: tabs.map(t => ({ root: ser(t.root), active: idsOf(t.root).indexOf(t.active) })) });
  }, 300);
}
function restore(layout, first) {
  const build = n => {
    if (n && Array.isArray(n.c) && n.c.length) {
      const c = n.c.map(build).filter(Boolean); if (!c.length) return null;
      if (c.length === 1) return c[0];
      const s = Array.isArray(n.s) && n.s.length === c.length ? n.s.map(Number) : even(c.length);
      return { t: "split", d: n.d === "v" ? "v" : "h", c, s };
    }
    return leaf(newPane(n && typeof n.k === "string" ? n.k : null).id);
  };
  for (const t of (layout && Array.isArray(layout.tabs) ? layout.tabs : [])) {
    const root = build(t.root); if (!root) continue;
    const ids = idsOf(root);
    tabs.push({ root, active: ids[Math.min(ids.length - 1, Math.max(0, Number(t.active) || 0))], zoomed: null });
  }
  if (!tabs.length) addTab([first], false);
  selectTab(Math.min(tabs.length - 1, Math.max(0, Number(layout && layout.cur) || 0)));
}

// ---- メインの処理からの知らせ ----
window.api.on("pane:state", (id, s) => {
  const p = panes.get(id); if (!p) return;
  const keyChanged = p.key !== s.key;
  p.title = s.title; p.kind = s.kind; p.key = s.key;
  paint(); renderTabs();
  if (keyChanged) save();
});
window.api.on("pane:focus", id => { const p = panes.get(id); if (p) activate(p, true); });
window.api.on("lang", code => { LANG = code; document.documentElement.lang = code; for (const p of panes.values()) paintTips(p); barTips(); renderTabs(); });
window.api.on("cmd", (name, id, arg) => {
  const t = tab(); if (!t && !["newTab", "openInNewTab", "openFolderInNewTab"].includes(name)) return;
  const p = (id && panes.get(id)) || (t && panes.get(t.active));
  switch (name) {
    case "newTab": addTab([null]); break;
    case "closePane": if (p) closePane(p); break;
    case "splitRight": if (p) split(p, "h"); break;
    case "splitDown": if (p) split(p, "v"); break;
    case "terminal": openTerminal(p); break;
    case "launcher": if (p) window.api.send("pane:open", p.id, null); break;
    case "openFolder": if (p) window.api.send("pane:pick", p.id); break;
    case "reload": if (p) window.api.send("pane:reload", p.id); break;
    case "browser": if (p) window.api.send("pane:browser", p.id); break;
    case "zoom": if (p) toggleZoom(p); break;
    case "side": case "palette": case "find": case "guide": if (p) window.api.send("pane:action", p.id, name); break;
    case "nextTab": if (tabs.length) selectTab((cur + 1) % tabs.length); break;
    case "prevTab": if (tabs.length) selectTab((cur - 1 + tabs.length) % tabs.length); break;
    case "selectTab": selectTab(Math.min(Number(arg) || 0, tabs.length - 1)); break;
    case "focusDir": focusDir(arg); break;
    case "openInNewTab": addTab([String(arg)]); break;
    case "openFolderInNewTab": { const nt = addTab([null]); const q = panes.get(nt.active); whenReady(q, () => window.api.send("pane:pick", q.id)); break; }
  }
});

function barTips() { $("#add").title = L("新しいタブ（Ctrl+Shift+T）", "New Tab (Ctrl+Shift+T)"); $("#menu").title = L("メニュー", "Menu"); }
$("#add").addEventListener("click", () => addTab([null]));
$("#menu").addEventListener("click", e => { const r = e.currentTarget.getBoundingClientRect(); window.api.send("menu:popup", r.left, r.bottom + 4); });
$("#fill").addEventListener("dblclick", () => addTab([null]));
new ResizeObserver(() => layout()).observe(area);

window.api.init().then(s => {
  if (!s) return;
  LANG = s.lang; PLATFORM = s.platform;
  document.documentElement.lang = LANG;
  document.body.classList.add(PLATFORM === "darwin" ? "mac" : "win");
  barTips();
  restore(s.layout, s.first);
});
