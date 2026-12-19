// 設定の窓の画面からメインの処理へ。
"use strict";
const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld("api", {
  get: () => ipcRenderer.invoke("settings:get"),
  set: (k, v) => ipcRenderer.invoke("settings:set", k, v),
  run: (what, arg) => ipcRenderer.invoke("settings:do", what, arg),
  on: (ch, f) => { if (ch === "settings:show" || ch === "settings:changed") ipcRenderer.on(ch, (e, ...a) => f(...a)); },
});
