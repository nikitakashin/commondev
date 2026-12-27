import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { test } from "node:test";
import { ChromePipe } from "../../Sources/CommondevApp/Resources/chrome-pipe.mjs";

test("Isolated-world observations, masks and stale-target checks in Chrome", async t => {
  const source = await readFile(new URL("../../Sources/CommondevApp/Resources/computer-dom.js", import.meta.url), "utf8");
  const browser = new ChromePipe(() => {}, () => {});
  t.after(() => browser.close());
  const { targetId } = await browser.send("Target.createTarget", { url: "about:blank" });
  const { sessionId } = await browser.send("Target.attachToTarget", { targetId, flatten: true });
  const send = (method, params) => browser.send(method, params, sessionId);
  const { frameTree: { frame: { id: frameId } } } = await send("Page.getFrameTree");
  const { executionContextId } = await send("Page.createIsolatedWorld", { frameId, worldName: "test" });
  async function run(expression, contextId) {
    const { result, exceptionDetails } = await send("Runtime.evaluate", { expression, contextId, returnByValue: true });
    assert.equal(exceptionDetails, undefined);
    return result.value;
  }
  const dom = request => run("computerDOM(" + JSON.stringify(request) + ")", executionContextId);
  const observe = () => dom({ action: "observe" });
  await run(source, executionContextId);
  await run(`
    window.computerDOM = () => ({ unsafe: true });
    document.body.innerHTML = '<button><span>Run</span></button><input aria-label="Search" value="fixture-value">' +
    '<input type="password" value="fixture-pass"><input autocomplete="one-time-code">' +
    '<input aria-label="API key"><textarea>fixture-textarea</textarea>' +
    '<div contenteditable>fixture-editor</div><span data-private><b>fixture-private</b></span>' +
    '<div>Bearer fixture-secret</div><label for="tel">Telephone</label><input type="tel" id="tel">' +
    '<div draggable="true">Task</div><div role="region" data-dropzone>Done</div>' +
    '<a href="https://example.org/?token=fixture-param">Details</a>';
  `);
  const observation = await observe();
  assert.doesNotMatch(JSON.stringify(observation), /fixture-|API key|password|one-time-code|Telephone|unsafe/);
  assert.deepEqual(observation.elements.map(e => e.role),
    ["button", "textbox", "textbox", "textbox", "draggable", "region", "link"]);
  const { snapshot, elements } = observation;
  const target = elements[1].id;
  assert.ok((await dom({ action: "focus", snapshot, target })).error);
  await run("document.querySelector('input').focus()");
  assert.equal((await dom({ action: "focus", snapshot, target })).editable, true);
  const { rects } = await dom({ action: "masks" });
  const boxes = await run(`[...document.querySelectorAll('input,textarea,[contenteditable],b,div:not([role],[draggable],[contenteditable])')]
    .map(el => {
      if (!el.matches('div:not([contenteditable])')) return el.getBoundingClientRect().toJSON();
      const range = document.createRange();
      range.selectNodeContents(el);
      return range.getBoundingClientRect().toJSON();
    })`);
  for (const b of boxes) assert.ok(rects.some(r => r.left <= b.left && r.top <= b.top &&
    r.left + r.width >= b.right && r.top + r.height >= b.bottom));
  assert.ok((await dom({ action: "resolve", snapshot, x: boxes[1].x + 2, y: boxes[1].y + 2 })).error);
  assert.ok((await dom({ action: "resolve", snapshot, x: observation.width, y: 0 })).error);
  assert.equal((await dom({ action: "wait", name: "Search" })).found, true);
  assert.equal((await dom({ action: "wait", name: "fixture-editor" })).found, false);
  await run("document.querySelector('input').type = 'password'");
  assert.ok((await dom({ action: "focus", snapshot, target })).error);
  await run("document.querySelector('a').href = 'https://example.org/other'");
  assert.ok((await dom({ action: "resolve", snapshot, target: elements.at(-1).id })).error);
  await observe();
  assert.ok((await dom({ action: "check", snapshot })).error);

  for (const [method, params] of [
    ["Emulation.setDeviceMetricsOverride", { width: 1000, height: 620, deviceScaleFactor: 2, mobile: false }],
    ["Emulation.setPageScaleFactor", { pageScaleFactor: 1.5 }]
  ]) {
    const { snapshot, elements: [{ id }] } = await observe();
    await send(method, params);
    assert.ok((await dom({ action: "resolve", snapshot, target: id })).error);
  }
  await send("Emulation.setPageScaleFactor", { pageScaleFactor: 1 });

  for (const edit of [
    "el.remove()", "el.replaceWith(el.cloneNode(true))", "el.disabled = true",
    "el.style.transform = 'translateX(12px)'", "el.style.opacity = '0'",
    "el.textContent = 'Delete'", "el.setAttribute('aria-label','Pay')",
    "document.body.appendChild(document.createElement('div')).style.cssText = 'position:fixed;inset:0'",
    "location.hash = 'new'", "document.body.style.height = '3000px'; scrollTo(0, 5)"
  ]) {
    await run("document.body.innerHTML = '<button>Run</button>'; window.el = document.querySelector('button'); void 0");
    const { snapshot, elements: [{ id }] } = await observe();
    const request = { action: "resolve", snapshot, target: id };
    assert.equal((await dom(request)).name, "Run");
    await run(edit + "; void 0");
    assert.ok((await dom(request)).error, edit);
  }
});
