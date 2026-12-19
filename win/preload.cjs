// 面（webview）の中の画面に入れる橋渡し。Mac アプリ（WKWebView）と同じ形で、画面からアプリへ知らせを送れるようにする:
//   window.webkit.messageHandlers.term.postMessage(...)       ターミナルの画面から
//   window.webkit.messageHandlers.retriever.postMessage(...)  手元のサイトから（ターミナルを開く・文字の大きさ・言語・設定）
//   window.retrieverApp                                        プロジェクトの一覧の画面から
// どの知らせも、受け取る側（main.js）で、送ってきた画面の場所を確かめてから使う。
"use strict";
const { contextBridge, ipcRenderer, webUtils } = require("electron");

const hello = ipcRenderer.sendSync("guest:hello") || { lang: "ja", platform: "win32" };
const isTermPage = location.protocol === "file:" && /\/term\/index\.html$/i.test(location.pathname);

contextBridge.executeInMainWorld({
  func: (lang, platform) => {
    window.retrieverLanguage = lang;
    window.retrieverPlatform = platform;
    // サイトに「アプリの中」と知らせる印。サイトはこれを見て、面と同じ色・等幅の文字にする。
    // この時点ではまだ <html> が無いことがあるので、できたらすぐに付ける（サイトのスクリプトが読むより前に）
    const mark = () => { if (!document.documentElement) return false; document.documentElement.setAttribute("data-skin", "pane"); return true; };
    if (!mark()) { const mo = new MutationObserver(() => { if (mark()) mo.disconnect(); }); mo.observe(document, { childList: true }); }
  },
  args: [hello.lang, hello.platform],
});

const plain = m => { try { return JSON.parse(JSON.stringify(m)); } catch { return null; } };
contextBridge.exposeInMainWorld("webkit", {
  messageHandlers: {
    term: { postMessage: m => ipcRenderer.send("guest:term", plain(m)) },
    retriever: { postMessage: m => ipcRenderer.send("guest:retriever", plain(m)) },
  },
});
contextBridge.exposeInMainWorld("retrieverApp", {
  list: () => ipcRenderer.invoke("guest:launcher", "list"),
  open: root => ipcRenderer.invoke("guest:launcher", "open", String(root)),
  pick: () => ipcRenderer.invoke("guest:launcher", "pick"),
  term: () => ipcRenderer.invoke("guest:launcher", "term"),
});

if (isTermPage) {
  // ファイル・画像を重ねたとき: エクスプローラーのファイルは場所を、文字は 1 行にして入れる（Enter は送らない）
  const hint = on => document.body && document.body.classList.toggle("drop", on);
  let depth = 0;
  window.addEventListener("dragenter", e => { e.preventDefault(); depth++; hint(true); }, true);
  window.addEventListener("dragleave", () => { if (--depth <= 0) { depth = 0; hint(false); } }, true);
  window.addEventListener("dragover", e => { e.preventDefault(); if (e.dataTransfer) e.dataTransfer.dropEffect = "copy"; }, true);
  window.addEventListener("drop", e => {
    e.preventDefault(); e.stopPropagation(); depth = 0; hint(false);
    const dt = e.dataTransfer; if (!dt) return;
    const paths = [...(dt.files || [])].map(f => { try { return webUtils.getPathForFile(f); } catch { return ""; } }).filter(Boolean);
    if (paths.length) return ipcRenderer.send("guest:term", { t: "paths", paths });
    const s = dt.getData("text/plain");
    if (s) ipcRenderer.send("guest:term", { t: "text", s });
  }, true);
  // Ctrl+V で文字が無いとき（エクスプローラーでコピーしたファイル・画像）は、アプリがその場所を入れる
  window.addEventListener("paste", e => {
    const cd = e.clipboardData; if (!cd || cd.getData("text/plain")) return;
    const files = [...(cd.files || [])];
    const paths = files.map(f => { try { return webUtils.getPathForFile(f); } catch { return ""; } }).filter(Boolean);
    if (!paths.length && !files.length && ![...(cd.types || [])].some(t => t === "Files" || t.startsWith("image/"))) return;
    e.preventDefault(); e.stopImmediatePropagation();
    if (paths.length) ipcRenderer.send("guest:term", { t: "paths", paths });
    else ipcRenderer.send("guest:term", { t: "pasteFiles" });
  }, true);
}
