// 窓（host.html）の画面からメインの処理へ。使える知らせを決めておき、それ以外は送らない。
"use strict";
const { contextBridge, ipcRenderer } = require("electron");
const SEND = new Set(["pane:attach", "pane:open", "pane:close", "pane:reload", "pane:browser", "pane:pick", "pane:action", "layout:save", "menu:popup"]);
const ON = new Set(["pane:state", "pane:focus", "cmd", "lang"]);
contextBridge.exposeInMainWorld("api", {
  init: () => ipcRenderer.invoke("host:init"),
  send: (ch, ...a) => { if (SEND.has(ch)) ipcRenderer.send(ch, ...a); },
  on: (ch, f) => { if (ON.has(ch)) ipcRenderer.on(ch, (e, ...a) => f(...a)); },
});
