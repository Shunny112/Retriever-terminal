// Keep the original Japanese on the DOM node so switching back is lossless.
// Only observe the English UI. Live updates replace individual text nodes.
(() => {
  const attrs = ["aria-label", "title", "placeholder", "data-tip", "alt"];
  const skip = 'script,style,iframe,code,[translate="no"],#ptitle,#proj,#wz-proj,#doctitle,.pt,#fsb-list b,#sidepins,#pins b,#wz-pins .t,.repo-h h3';
  const original = new WeakMap();
  const english = s => {
    const key = s.trim();
    if (!/[ぁ-ヿ一-龯]/.test(key)) return s;
    return s.replace(key, () => retrieverTranslate(key));
  };
  const root = document.documentElement;
  window.uiText = s => root.lang === "en" ? english(s) : s;
  function update(node, attr) {
    const current = attr ? node.getAttribute(attr) : node.data;
    if (!current) return;
    const saved = original.get(node)?.get(attr);
    const source = saved && saved.translated === current ? saved.source : current;
    const translated = uiText(source);
    if (translated === current) return;
    if (!original.has(node)) original.set(node, new Map());
    original.get(node).set(attr, { source, translated });
    if (attr) node.setAttribute(attr, translated);
    else node.data = translated;
  }
  function visit(node) {
    if (node.nodeType === Node.TEXT_NODE) {
      const parent = node.parentElement;
      if (!parent || !node.data.trim() || parent.matches("textarea,button[data-f]") || parent.closest(skip)) return;
      update(node);
    } else if (node.nodeType === Node.ELEMENT_NODE && !node.matches(skip)) {
      for (const attr of attrs) if (node.hasAttribute(attr)) update(node, attr);
      for (const child of node.childNodes) visit(child);
    }
  }
  const observer = new MutationObserver(records => {
    for (const r of records) {
      if (!r.target.isConnected) continue;
      if (r.type === "attributes") {
        if (!r.target.closest(skip)) update(r.target, r.attributeName);
      } else if (r.type === "characterData") visit(r.target);
      else for (const n of r.addedNodes) if (n.isConnected) visit(n);
    }
    observer.takeRecords();
  });
  function apply(language) {
    if (!["ja", "en"].includes(language)) return;
    observer.disconnect();
    root.lang = language;
    for (const select of document.querySelectorAll(".language-select")) select.value = language;
    visit(document.body);
    if (language === "en") observer.observe(document.body, {
      subtree: true, childList: true, characterData: true, attributeFilter: attrs
    });
  }
  window.setRetrieverLanguage = language => {
    if (!["ja", "en"].includes(language)) return;
    window.retrieverLanguage = language;
    apply(language);
    window.dispatchEvent(new Event("retriever-language"));
    if (PREFS.language !== language) savePref({ language });
  };
  document.addEventListener("change", e => {
    if (!e.target.matches(".language-select")) return;
    const language = e.target.value;
    setRetrieverLanguage(language);
    window.webkit?.messageHandlers?.retriever?.postMessage({ t: "language", language });
  });
  apply(window.retrieverLanguage ?? PREFS.language ?? "ja");
})();
