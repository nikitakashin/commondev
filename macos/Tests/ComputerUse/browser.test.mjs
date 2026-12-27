import assert from "node:assert/strict";
import { once } from "node:events";
import { spawn } from "node:child_process";
import { createServer } from "node:http";
import { createInterface } from "node:readline";
import { test } from "node:test";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";

const driver = fileURLToPath(new URL("../../Sources/CommondevApp/Resources/computer-browser.mjs", import.meta.url));

async function site(t, respond) {
  const server = createServer(respond);
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  t.after(() => { server.close(); server.closeAllConnections(); });
  return "http://127.0.0.1:" + server.address().port;
}

function workspace(t) {
  const child = spawn(process.execPath, [driver], { stdio: ["pipe", "pipe", "inherit"] });
  const stream = createInterface({ input: child.stdout, crlfDelay: Infinity })[Symbol.asyncIterator]();
  const closed = once(child, "close");
  t.after(async () => { child.stdin.end(); await closed; });
  let id = 0;
  return async (op, request, point) => {
    child.stdin.write(JSON.stringify({ id: ++id, op, request, ...point }) + "\n");
    const { value } = await stream.next();
    assert.ok(value, "Driver exited before replying");
    const result = JSON.parse(value);
    assert.equal(result.id, id);
    return result;
  };
}

test("Chrome RPC isolates the origin, masks local frames and checks at input dispatch", { timeout: 30000 }, async t => {
  const denied = [];
  const other = await site(t, (req, res) => { denied.push(req.url); res.end("Cross origin"); });
  const root = await site(t, (req, res) => {
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    if (req.url === "/embedded") denied.push(req.url);
    res.end(`<!doctype html>
      <style>body {margin:0;height:1280px}input{display:block;width:150px;height:30px;border:0;padding:0}
        button{width:120px;height:40px} #bottom{position:absolute;top:1080px}
      </style>
      <script>window.computerDOM = () => ({compromised:true});</script>
      <input aria-label="Query" value="private-fixture">
      <input type="password" value="hidden-fixture">
      <button onmouseenter="this.textContent='Changed'" onclick="document.title='clicked'; log.textContent='Unexpected'">Hover</button>
      <button onmousedown="this.disabled=true" onclick="log.textContent='Unexpected'">Disable</button>
      <button onmousedown="this.replaceWith(this.cloneNode(true))" onclick="log.textContent='Unexpected'">Clone</button>
      <button onmousedown="this.textContent='Delete'" onclick="log.textContent='Unexpected'">Relabel</button>
      <button onclick="log.textContent=event.isTrusted?'Trusted':'Synthetic'">Safe</button>
      <div id="log">Initial</div>
      <img src="${other}/denied.png"><iframe src="/embedded"></iframe>
      <button id="bottom" onclick="location.hash='changed'">Bottom</button>`);
  });
  const rpc = workspace(t);
  assert.ok((await rpc("address", { url: "file:///tmp/test" })).error);
  assert.ok((await rpc("address", { url: "https://name:secret@example.org/" })).error);
  assert.ok((await rpc("address", { url: "https://example.org/?access_%74oken=fixture" })).error);
  const opened = await rpc("open", { url: root });
  assert.equal(opened.origin, root);
  assert.deepEqual([opened.width, opened.height], [1024, 640]);
  const observe = async () => {
    const { observation, error } = await rpc("observe");
    assert.equal(error, undefined);
    assert.doesNotMatch(observation, /private-fixture|hidden-fixture|compromised|Unexpected/);
    return JSON.parse(observation);
  };
  const view = await observe();
  const ref = (name, source = view) => ({
    snapshot: source.snapshot, target: source.elements.find(item => item.name === name).id
  });
  const frame = await rpc("frame");
  assert.equal(frame.error, undefined);
  assert.deepEqual([...Buffer.from(frame.data, "base64").subarray(0, 3)], [255, 216, 255]);
  for (const y of [0, 30]) assert.ok(frame.rects.some(r =>
    r.left === 0 && r.top <= y && r.width >= 150 && r.top + r.height >= y + 30));
  assert.equal(view.elements.filter(el => el.role === "textbox").length, 1);
  assert.ok((await rpc("resolve", { snapshot: view.snapshot, x: 50, y: 45 })).error);
  assert.ok((await rpc("execute", { action: "typeText", ...ref("Query"), text: "unfocused" })).error);
  const focused = await rpc("execute", { action: "click", ...ref("Query") });
  assert.ok(focused.ok, focused.error);
  assert.ok((await rpc("execute", { action: "typeText", ...ref("Query"), text: "password=sensitive" })).error);
  assert.ok((await rpc("execute", { action: "typeText", ...ref("Query"), text: "ordinary" })).ok);
  for (const name of ["Hover", "Disable", "Clone", "Relabel"]) {
    assert.ok((await rpc("execute", { action: "click", ...ref(name) })).error, name);
    assert.equal((await rpc("wait", { name: "Initial" })).found, true, name);
  }
  assert.ok((await rpc("execute", { action: "click", ...ref("Safe") })).ok);
  assert.equal((await rpc("wait", { name: "Trusted" })).found, true);
  assert.equal((await rpc("wait", { name: "Bottom" })).found, false);
  assert.ok((await rpc("execute", {
    action: "scroll", snapshot: view.snapshot, x: 500, y: 440, deltaX: 0, deltaY: 600
  })).ok);
  assert.ok((await rpc("resolve", ref("Safe"))).error);
  for (let i = 0; i < 20 && !(await rpc("wait", { name: "Bottom" })).found; i++) await delay(30);
  const scrolled = await observe();
  const bottom = ref("Bottom", scrolled);
  const point = await rpc("resolve", bottom);
  assert.equal(point.y, 500);
  assert.ok((await rpc("execute", { action: "click", ...bottom })).ok);
  await delay(50);
  assert.ok((await rpc("resolve", bottom)).error);
  assert.deepEqual(denied, []);
});

test("Built-in board accepts trusted text, keyboard, pointer and HTML drag events", { timeout: 20000 }, async t => {
  const rpc = workspace(t);
  assert.equal((await rpc("open", { url: "demo" })).origin, "demo");
  const observe = async () => JSON.parse((await rpc("observe")).observation);
  let view = await observe();
  const id = name => view.elements.find(item => item.name === name).id;
  const act = async (action, target, extra) => {
    const result = await rpc("execute", { action, snapshot: view.snapshot, target: id(target), ...extra });
    assert.ok(result.ok, action + " " + result.error);
  };
  const input = "Название задачи";
  await act("click", input);
  await act("typeText", input, { text: "Тест" });
  await act("pressKey", input, { key: "Enter" });
  view = await observe();
  await act("doubleClick", "Тест");
  assert.equal((await rpc("wait", { name: "Двойной клик" })).found, true);
  await act("rightClick", "Тест");
  assert.equal((await rpc("wait", { name: "Контекстное меню" })).found, true);
  const to = id("Готово");
  const { x, y } = await rpc("resolve", { snapshot: view.snapshot, target: to });
  await act("dragAndDrop", "Тест", { to });
  const drop = await rpc("drop", undefined, { x, y });
  assert.ok(drop.ok, drop.error);
  assert.match((await observe()).text, /Задача перемещена/);
});

test("Chrome RPC refuses redirects to an unapproved origin", { timeout: 20000 }, async t => {
  let requested = false;
  const other = await site(t, (_, res) => { requested = true; res.end("Unexpected"); });
  const root = await site(t, (_, res) => {
    res.writeHead(302, { Location: other + "/private" });
    res.end();
  });
  const rpc = workspace(t);
  assert.ok((await rpc("open", { url: root })).error);
  assert.ok((await rpc("observe")).error);
  assert.equal(requested, false);
});

test("Chrome RPC supports checked controls and rejects IDs from the previous document", { timeout: 20000 }, async t => {
  const root = await site(t, (req, res) => {
    res.setHeader("Content-Type", "text/html; charset=utf-8");
    if (req.url === "/next") return res.end('<button>Arrived</button>');
    res.end(`<input type="checkbox" aria-label="Subscribe" onchange="document.querySelector('span').textContent='Checked'">
      <span style="display:inline-block;width:120px">Ready</span><a href="/next">Next</a>
      <form onsubmit="event.preventDefault(); document.querySelector('output').textContent='Submitted'">
        <input aria-label="Name"><button>Submit</button><output></output>
      </form>`);
  });
  const rpc = workspace(t);
  assert.equal((await rpc("open", { url: root })).origin, root);
  const { observation, generation } = await rpc("observe");
  const { snapshot, elements } = JSON.parse(observation);
  const ref = name => ({ snapshot, target: elements.find(e => e.name === name).id });
  const click = name => rpc("execute", { action: "click", ...ref(name) });
  assert.ok((await click("Subscribe")).ok);
  assert.equal((await rpc("wait", { name: "Checked" })).found, true);
  assert.ok((await click("Name")).ok);
  assert.ok((await rpc("execute", { action: "pressKey", ...ref("Name"), key: "Enter" })).ok);
  assert.equal((await rpc("wait", { name: "Submitted" })).found, true);
  const nav = await click("Next");
  for (let i = 0; i < 40 && !(await rpc("wait", { name: "Arrived" })).found; i++) await delay(30);
  const after = await rpc("observe");
  assert.ok(after.generation > generation);
  assert.match(after.observation, /Arrived/);
  assert.ok((await click("Next")).error);
  assert.ok(nav.ok, nav.error);
});
