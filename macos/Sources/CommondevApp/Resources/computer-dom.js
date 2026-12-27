// Installed only in the main frame's CDP isolated world. Node references,
// URLs, attribute fingerprints and form contents never cross this boundary.
(() => {
  if (Object.hasOwn(globalThis, "computerDOM")) return;
  const stale = { error: "Цель или страница изменилась. Снова осмотрите страницу." };
  const blocked = { error: "Элемент недоступен или содержит конфиденциальные данные." };
  const privateRegion = [
    "iframe", "frame", "object", "embed", "canvas", "video", "[data-private]", "[data-sensitive]",
    "[data-secret]", "[data-redact]", "[data-mask]", "[aria-secret=true]"
  ].join(",");
  const field = "input, textarea, select, [contenteditable]:not([contenteditable=false]), [role=textbox], [role=searchbox]";
  const controls = [
    "a[href]", "area[href]", "button", field, "summary", "label[for]", "[onclick]",
    "[tabindex]", "[draggable=true]", "[ondrop]", "[ondragover]", "[data-dropzone]", "[data-drop]",
    ...("button link checkbox radio switch tab menuitem menuitemcheckbox menuitemradio slider combobox " +
        "option listbox spinbutton treeitem region").split(" ").map(role => '[role="' + role + '"]')
  ].join(",");
  const confidential = /password|passcode|passwd|pwd|secret|token|api[-_ ]?key|credit[-_ ]?card|card[-_ ]?(number|no)|\b(?:pin|otp|cvc|cvv|iban|ssn|2fa|mfa)\b|one[- ]time|verification[-_ ]?code|парол|код подтверждения|номер карт|секрет|токен/iu;
  const exposed = /\S+@\S+\.\S+|(?:\d[ ().-]*){9,}|\b(?:sk-|gh[porsu]_|AKIA|eyJ)[a-zA-Z0-9._-]{8,}|[a-zA-Z0-9_-]{32,}|bearer\s|https?:\/\/\S*[@?#]/iu;
  const hidden = "script,style,template,noscript,[inert],[aria-hidden=true]";
  const clean = text => text.replace(/[\u0000-\u001f\u007f\u202a-\u202e\u2066-\u2069]/g, " ").replace(/\s+/gu, " ").trim();
  const clip = (text, size) => text.slice(0, size).replace(/\p{Surrogate}/gu, "\ufffd");
  const unsafe = text => text.length > 4096 || confidential.test(text) || exposed.test(text);
  const visible = element => element.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true });
  const intersects = rect => rect.width > 0 && rect.height > 0 && rect.right > 0 && rect.bottom > 0 &&
    rect.left < innerWidth && rect.top < innerHeight;
  const inBounds = (x, y) => Number.isFinite(x) && Number.isFinite(y) &&
    x >= 0 && x < innerWidth && y >= 0 && y < innerHeight;
  const token = () => {
    const bytes = crypto.getRandomValues(new Uint8Array(16));
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    return Array.from(bytes, (b, i) =>
      ([4, 6, 8, 10].includes(i) ? "-" : "") + b.toString(16).padStart(2, "0")).join("");
  };

  function sensitive(element) {
    if (!element || element.closest(privateRegion) || element.shadowRoot) return true;
    const input = element.closest(field);
    if (!input) return false;
    if (input.matches("input:is([type=password i],[type=file i],[type=hidden i],[type=tel i],[type=email i])") ||
        getComputedStyle(input).webkitTextSecurity !== "none") return true;
    const attrs = ["name", "id", "placeholder", "aria-label", "title", "autocomplete"].map(key => input.getAttribute(key));
    const labels = Array.from(input.labels ?? [], label => label.textContent);
    for (const id of (input.getAttribute("aria-labelledby") ?? "").split(/\s+/))
      labels.push(document.getElementById(id)?.textContent);
    return confidential.test([...attrs, ...labels].join(" ").replaceAll("_", " ")) ||
      (input.inputMode === "numeric" && input.maxLength >= 4 && input.maxLength <= 8) ||
      /\b(?:cc-|username|email|tel|transaction-|webauthn)/i.test(input.autocomplete);
  }

  function privateText(node) {
    const el = node.parentElement;
    if (el.closest(field + "," + privateRegion) || unsafe(clean(node.data)) ||
        getComputedStyle(el).webkitTextSecurity !== "none") return true;
    const label = el.closest("label");
    if (label?.control && sensitive(label.control)) return true;
    // A credential label and its value can occupy separate inline nodes.
    const before = node.previousSibling ?? el.previousSibling;
    return before && confidential.test(before.textContent?.slice(-80));
  }

  // Never read control values or textarea/contenteditable text. Use ranges
  // for line boxes so a tall page doesn't flood the observation off screen.
  function textIn(root, limit, viewportOnly = false) {
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    let output = "";
    for (let i = 0, node; i < 10000 && output.length < limit && (node = walker.nextNode()); i++) {
      const el = node.parentElement;
      if (!el || el.closest(hidden) || !visible(el) || privateText(node)) continue;
      const text = clean(node.data);
      if (!text) continue;
      if (viewportOnly) {
        const range = document.createRange();
        range.selectNode(node);
        if (!intersects(range.getBoundingClientRect())) continue;
      }
      output += " " + text;
    }
    return clip(output.trim(), limit);
  }

  function nameOf(el) {
    const refs = (el.getAttribute("aria-labelledby") ?? "").split(/\s+/);
    const labelled = refs.map(id => document.getElementById(id)).filter(Boolean).map(node => textIn(node, 120)).join(" ");
    const name = clean(labelled || el.getAttribute("aria-label") ||
      Array.from(el.labels ?? [], label => textIn(label, 120)).join(" ") ||
      textIn(el, 120) || el.getAttribute("alt") || el.getAttribute("title") || el.getAttribute("placeholder") || "");
    return unsafe(name) ? "" : clip(name, 120);
  }

  function roleOf(el) {
    const declared = el.getAttribute("role");
    if (declared && /^[a-z]{1,30}$/.test(declared) && !unsafe(declared)) return declared;
    if (el.matches("[draggable=true]")) return "draggable";
    if (el.matches("[ondrop],[ondragover],[data-dropzone],[data-drop]")) return "dropzone";
    if (el.matches("a,area")) return "link";
    if (el.matches("button,summary,input:is([type=button],[type=submit],[type=reset])")) return "button";
    if (el.matches("input:is([type=radio],[type=checkbox])")) return el.type;
    if (el.matches("textarea,input") || el.isContentEditable) return "textbox";
    return el.matches("select") ? "combobox" : "element";
  }

  function fingerprint(el) {
    // Keep the full destination and submit semantics private and compare
    // even when the displayed name is abbreviated or redacted.
    return JSON.stringify([
      el.href, el.formAction, el.form?.action, el.form?.method, el.type, el.readOnly,
      el.matches(field) ? null : el.textContent,
      el.matches("input:is([type=submit],[type=reset],[type=button])") ? el.getAttribute("value") : null,
      ...["id", "name", "role", "href", "target", "for", "aria-label", "aria-labelledby", "aria-checked", "aria-expanded",
        "formaction", "formmethod", "autocomplete", "placeholder", "title", "draggable"].map(attr => el.getAttribute(attr))
    ]);
  }

  function inspect(el, point) {
    if (!el?.isConnected || el.ownerDocument !== document || !visible(el) ||
        el.closest(hidden + ",:disabled,[disabled],[aria-disabled=true]") || sensitive(el)) return;
    if (el.matches("label") && sensitive(el.control)) return;
    const { left, top, width, height } = el.getBoundingClientRect();
    const x = point?.x ?? left + width / 2, y = point?.y ?? top + height / 2;
    if (!width || !height || !inBounds(x, y)) return;
    const hit = document.elementFromPoint(x, y);
    if (!el.contains(hit) || sensitive(hit)) return;
    const inner = hit.closest(controls);
    if (inner && inner !== el && el.contains(inner)) return;
    const editable = !el.readOnly && !el.matches("[aria-readonly=true]") &&
      (el.isContentEditable || el.matches("textarea") ||
      (el.matches("input") && ["text", "search", "url", "number"].includes(el.type)));
    return {
      el, hit, control: el.control, checked: el.checked, fingerprint: fingerprint(el),
      info: { x, y, left, top, width, height, name: nameOf(el), role: roleOf(el), editable }
    };
  }

  const viewport = () => JSON.stringify([
    location.href, globalThis.navigation?.currentEntry?.key, innerWidth, innerHeight, devicePixelRatio, scrollX, scrollY,
    visualViewport?.scale, visualViewport?.offsetLeft, visualViewport?.offsetTop
  ]);
  let last;
  addEventListener("pagehide", () => { last = undefined; }, true);

  function observe() {
    last = undefined;
    const snapshot = token();
    const targets = new Map(), elements = [];
    const candidates = document.querySelectorAll(controls);
    for (let i = 0; i < Math.min(candidates.length, 5000) && elements.length < 100; i++) {
      const entry = inspect(candidates[i]);
      if (!entry) continue;
      const id = snapshot.slice(0, 8) + "-" + (elements.length + 1);
      targets.set(id, entry);
      const { role, name, x, y, width, height } = entry.info;
      const item = { id, role, name, x, y, width, height };
      if (entry.info.editable) item.editable = true;
      if (entry.el === document.activeElement) item.focused = true;
      if (entry.el.matches("input:is([type=checkbox],[type=radio])")) item.checked = entry.checked;
      else if (entry.el.matches("[aria-checked=true],[aria-checked=false]"))
        item.checked = entry.el.getAttribute("aria-checked") === "true";
      elements.push(item);
    }
    last = { snapshot, targets, body: document.body, viewport: viewport() };
    return { snapshot, width: innerWidth, height: innerHeight, elements, text: textIn(document.body, 3500, true) };
  }

  function resolve(request, event) {
    const { target, x, y } = request;
    if (!event && request.action === "resolve" && !request.focused && target === undefined && inBounds(x, y)) {
      const hit = document.elementFromPoint(x, y);
      const current = inspect(hit, { x, y });
      return current ? { ...current.info, id: "" } : blocked;
    }
    const original = last.targets.get(target);
    if (!original) return stale;
    const { el, hit, fingerprint, info } = original;
    const current = inspect(el);
    if (!current || current.hit !== hit || current.control !== original.control || current.fingerprint !== fingerprint ||
        Object.keys(info).some(key => current.info[key] !== info[key])) return stale;
    // Native checkbox/radio pre-activation flips checked immediately before
    // capturing click. Reject the same change at every earlier checkpoint.
    const click = event?.isTrusted && event.type === "click";
    if (current.checked !== original.checked &&
        !(click && event.target === el && el.matches("input:is([type=checkbox],[type=radio])"))) return stale;
    if ((request.action === "focus" || request.focused) &&
        (document.activeElement !== el || !document.hasFocus())) return stale;
    if (request.action === "focus" && !info.editable) return blocked;
    if (event && !event.composedPath().includes(el)) {
      // Enter in a text field can activate the form's default submit button.
      // Revalidate that exact button against the same observation, too.
      const button = event.target;
      if (click && request.focused && info.editable && event.detail === 0 && el.form &&
          button.form === el.form && button.type === "submit") {
        for (const [id, entry] of last.targets)
          if (entry.el === button) return resolve({ target: id }, event);
      }
      if (!(click && el.matches("label") && el.control === event.target)) return stale;
    }
    return { ...info, id: target };
  }

  function masks() {
    const rects = [];
    function add(rect) {
      if (!intersects(rect)) return;
      const left = Math.max(0, Math.floor(rect.left) - 4);
      const top = Math.max(0, Math.floor(rect.top) - 4);
      const width = Math.min(innerWidth, Math.ceil(rect.right) + 4) - left;
      const height = Math.min(innerHeight, Math.ceil(rect.bottom) + 4) - top;
      rects.push({ left, top, width, height });
      if (rects.length > 256) throw new Error();
    }
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
    for (let i = 0, node; (node = walker.nextNode()); i++) {
      if (i > 30000) return blocked;
      if (node.nodeType === Node.ELEMENT_NODE) {
        // Include nested and absolutely positioned children overflowing a private box.
        if (node.shadowRoot || node.closest(field + "," + privateRegion)) add(node.getBoundingClientRect());
      } else if (node.parentElement && !node.parentElement.closest("script,style,template,noscript") && privateText(node)) {
        const range = document.createRange();
        range.selectNode(node);
        add(range.getBoundingClientRect());
      }
    }
    return { rects };
  }

  globalThis.computerDOM = (request, event) => {
    try {
      if (!document.body || window !== window.top) return stale;
      switch (request.action) {
        case "observe": return observe();
        case "masks": return masks();
        case "wait": {
          const name = clean(request.name ?? "");
          if (!name || unsafe(name)) return { found: false };
          if (textIn(document.body, 16000, true).includes(name)) return { found: true };
          const candidates = document.querySelectorAll(controls);
          for (let i = 0; i < Math.min(5000, candidates.length); i++)
            if (inspect(candidates[i])?.info.name === name) return { found: true };
          return { found: false };
        }
      }
      if (!last || request.snapshot !== last.snapshot || document.body !== last.body ||
          viewport() !== last.viewport) return stale;
      if (request.action === "check") return { ok: true };
      if (request.action === "resolve" || request.action === "focus") return resolve(request, event);
      return blocked;
    } catch {
      return blocked;
    }
  };
})();
