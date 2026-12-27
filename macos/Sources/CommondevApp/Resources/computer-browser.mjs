import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import { ChromePipe } from './chrome-pipe.mjs';

const read = name => readFileSync(new URL(name, import.meta.url), 'utf8');
const worldName = 'Commondev';
const source = read('computer-dom.js') + '\n' + read('computer-guard.js');
const demo = 'data:text/html;charset=utf-8;base64,' + Buffer.from(read('computer-demo.html')).toString('base64');
const width = 1024, height = 640;
const stale = 'Страница или цель изменилась. Снова осмотрите страницу.';
const uncertain = 'Действие не подтверждено. Проверьте результат перед повтором.';
class WorkspaceError extends Error {}
function check(value, message = stale) { if (!value) throw new WorkspaceError(message); }

let armed;
const delivered = new Set();
let browser, session, page, origin, frame, generation = 0, snapshot, drag;
const send = (method, params) => browser.send(method, params, session);
function stop() {
  if (browser) browser.close();
  else process.exit(0);
}

function allowed(url) {
  if (origin === 'demo') return url === demo;
  try {
    const parsed = new URL(url);
    return ['https:', 'http:'].includes(parsed.protocol) && !parsed.username && !parsed.password && parsed.origin === origin;
  } catch { return false; }
}

async function event({method, params, sessionId}) {
  if (method === 'Target.targetCreated' && page && params.targetInfo.type === 'page' && params.targetInfo.targetId !== page) {
    await browser.send('Target.closeTarget', {targetId: params.targetInfo.targetId});
    return;
  }
  if (sessionId !== session) return;
  if (method === 'Runtime.bindingCalled' && params.name === 'reportInput' && params.payload.startsWith(armed + ':')) {
    delivered.add(params.payload.slice(armed.length + 1));
  }
  if (method === 'Page.frameNavigated' && !params.frame.parentId ||
      method === 'Page.navigatedWithinDocument' && params.frameId === frame) {
    snapshot = undefined;
    generation++;
  } else if (method === 'Page.javascriptDialogOpening') {
    await send('Page.handleJavaScriptDialog', {accept: false});
  } else if (method === 'Fetch.requestPaused') {
    const {requestId, request, resourceType, frameId} = params;
    if (!allowed(request.url) || (resourceType === 'Document' && frameId !== frame)) {
      await send('Fetch.failRequest', {requestId, errorReason: 'BlockedByClient'});
    } else {
      await send('Fetch.continueRequest', {requestId});
    }
  } else if (method === 'Input.dragIntercepted' && drag) {
    drag.data = params.data;
  }
}

async function open(url) {
  check(!browser);
  if (url === 'demo') origin = 'demo';
  else {
    const parsed = new URL(url);
    origin = parsed.origin;
    check(allowed(url) && !url.includes('\\'));
  }
  browser = new ChromePipe(message => event(message).catch(() => stop()), () => process.exit(0));
  const {targetInfos} = await browser.send('Target.getTargets');
  page = targetInfos.find(target => target.type === 'page' && target.url === 'about:blank')?.targetId;
  check(page, 'Не удалось открыть чистую вкладку Chrome.');
  session = (await browser.send('Target.attachToTarget', {targetId: page, flatten: true})).sessionId;
  await browser.send('Target.setDiscoverTargets', {discover: true});
  await browser.send('Browser.setDownloadBehavior', {behavior: 'deny'});
  await send('Page.enable');
  await send('Runtime.enable');
  await send('Runtime.addBinding', {name: 'reportInput', executionContextName: worldName});
  await send('Page.setInterceptFileChooserDialog', {enabled: true});
  await send('Page.addScriptToEvaluateOnNewDocument', {source, worldName});
  await send('Emulation.setDeviceMetricsOverride', {width, height, deviceScaleFactor: 1, mobile: false});
  await send('Network.setBypassServiceWorker', {bypass: true});
  await send('Input.setInterceptDrags', {enabled: true});
  frame = (await send('Page.getFrameTree')).frameTree.frame.id;
  await send('Fetch.enable', {patterns: [{urlPattern: '*'}]});
  const result = await send('Page.navigate', {url: origin === 'demo' ? demo : url});
  check(!result.errorText && !result.isDownload, 'Не удалось открыть страницу. Проверьте адрес и переходы на другой сайт.');
  for (let i = 0; i < 100; i++) {
    await delay(55);
    const info = (await send('Page.getFrameTree')).frameTree.frame;
    if (info.loaderId === result.loaderId && allowed(info.url) && !info.unreachableUrl &&
        await evaluate('document.readyState !== "loading" && !!document.body')) return {origin, width, height};
  }
  throw new WorkspaceError('Не удалось дождаться загрузки страницы.');
}

async function evaluate(expression) {
  const epoch = generation;
  const info = (await send('Page.getFrameTree')).frameTree.frame;
  check(info.id === frame && allowed(info.url) && !info.unreachableUrl);
  const {executionContextId: contextId} = await send('Page.createIsolatedWorld', {frameId: frame, worldName});
  const {result, exceptionDetails} = await send('Runtime.evaluate', {
    contextId, expression, returnByValue: true, timeout: 2000
  });
  check(!exceptionDetails && generation === epoch);
  return result.value;
}

async function dom(request) {
  const value = await evaluate('computerDOM(' + JSON.stringify(request) + ')');
  check(value && !value.error, value?.error ?? stale);
  return value;
}

async function capture() {
  const masks = 'JSON.stringify([performance.timeOrigin, scrollX, scrollY, innerWidth, innerHeight, visualViewport.scale, computerDOM({action:"masks"})])';
  const before = await evaluate(masks);
  const [, , , w, h, scale, {rects}] = JSON.parse(before);
  check(w === width && h === height && scale === 1 && Array.isArray(rects));
  const {data} = await send('Page.captureScreenshot', {format: 'jpeg', quality: 84, captureBeyondViewport: false});
  check(data.length < 3000000 && before === await evaluate(masks));
  // The host draws opaque masks before displaying the local frame. Neither
  // pixels nor rectangles are part of an agent response.
  return {data, rects, generation};
}

function mouse(type, {x, y}, extra = {}) {
  check(x >= 0 && x < width && y >= 0 && y < height);
  return send('Input.dispatchMouseEvent', {type, x, y, ...extra});
}

function reference(req, target = req.target) {
  check(req.snapshot && req.snapshot === snapshot);
  return {action: 'resolve', snapshot, target, ...(!target ? {x: req.x, y: req.y} : {})};
}

async function arm(ref) {
  // A navigation can destroy the document before the command returns. Record
  // the trusted event in the isolated world synchronously, keyed to this arm.
  armed = randomUUID();
  delivered.clear();
  const result = await evaluate('(() => {const ref=' + JSON.stringify(ref) +
    '; const target=computerDOM(ref);if(!target.error) armInput(ref,"' + armed + '");return target;})()');
  check(!result.error, result.error);
  return result;
}

async function confirm(...expected) {
  // The binding notification can trail the CDP response. Wait only for
  // acknowledgement, never resend the input.
  const received = () => expected.some(type => delivered.has(type));
  for (let i = 0; i < 30 && !delivered.has('blocked') && !received(); i++) await delay(5);
  check(!delivered.has('blocked') && received(), uncertain);
}

const keys = new Map(Object.entries({Enter: 13, Space: 32, Escape: 27, Tab: 9, Backspace: 8, Delete: 46,
  ArrowUp: 38, ArrowDown: 40, ArrowLeft: 37, ArrowRight: 39, Home: 36, End: 35}));

async function execute(req) {
  const ref = reference(req);
  const action = req.action;
  if (action === 'scroll') {
    await dom({action: 'check', snapshot});
    await mouse('mouseWheel', req, {deltaX: req.deltaX, deltaY: req.deltaY});
    snapshot = undefined;
    await delay(65);
    return;
  }
  if (action === 'pressKey') {
    check(keys.has(req.key));
    await arm({...ref, focused: true});
    const code = req.key;
    const key = code === 'Space' ? ' ' : code;
    const text = code === 'Enter' ? '\r' : code === 'Space' ? ' ' : '';
    const args = {code, key, windowsVirtualKeyCode: keys.get(code)};
    await send('Input.dispatchKeyEvent', {...args, type: 'keyDown', text});
    await send('Input.dispatchKeyEvent', {...args, type: 'keyUp'});
    await confirm('keydown', 'beforeinput', 'click');
    return;
  }
  const point = await dom(ref);
  await mouse('mouseMoved', point);
  if (action === 'hover' || action === 'moveTo') return;
  if (action === 'typeText') {
    check(point.editable && req.text && !/\b(?:sk-|gh[porsu]_|AKIA|eyJ)[a-z0-9._-]{8,}|(?:\d[ -]*){13,}|bearer\s|password\s*[:=]/i.test(req.text),
      'Ввод в это поле или передача конфиденциальных данных запрещены.');
    await arm({...ref, action: 'focus', focused: true});
    await send('Input.insertText', {text: req.text});
    await confirm('beforeinput');
    return;
  }
  check(['click','doubleClick','rightClick','dragAndDrop'].includes(action));
  const button = action === 'rightClick' ? 'right' : 'left';
  for (let clickCount = 1; clickCount <= (action === 'doubleClick' ? 2 : 1); clickCount++) {
    if (action === 'dragAndDrop') await dom(reference(req, req.to));
    await arm(ref);
    await mouse('mousePressed', point, {button, clickCount, buttons: button === 'right' ? 2 : 1});
    if (action === 'dragAndDrop') {
      drag = {point, ref: reference(req, req.to)};
      await confirm('pointerdown');
      return;
    }
    await mouse('mouseReleased', point, {button, clickCount, buttons: 0});
    await confirm(button === 'right' ? 'contextmenu' : clickCount === 2 ? 'dblclick' : 'click');
  }
}

async function dragMove(point, end) {
  check(drag && snapshot === drag.ref.snapshot);
  const dest = await dom(drag.ref);
  const from = drag.point;
  // Always cross the drag threshold, even if the host skipped all animation.
  const n = Math.min(16, Math.ceil(Math.hypot(point.x - from.x, point.y - from.y) / 24));
  for (let i = 1; i <= n; i++) {
    const x = from.x + (point.x - from.x) * i / n, y = from.y + (point.y - from.y) * i / n;
    if (!drag.data) await mouse('mouseMoved', {x, y}, {button: 'left', buttons: 1});
    if (drag.data) {
      check(!drag.data.files?.length);
      await send('Input.dispatchDragEvent', {type: drag.entered ? 'dragOver' : 'dragEnter', x, y, data: drag.data});
      drag.entered = true;
    }
  }
  drag.point = point;
  if (!end) return;
  check(dest.x === point.x && dest.y === point.y);
  const {x, y} = dest;
  await arm(drag.ref);
  if (drag.data) {
    await send('Input.dispatchDragEvent', {type: 'dragOver', x, y, data: drag.data});
    await arm(drag.ref);
    await send('Input.dispatchDragEvent', {type: 'drop', x, y, data: drag.data});
    await confirm('drop');
  } else {
    await mouse('mouseReleased', dest, {button: 'left', buttons: 0, clickCount: 1});
    await confirm('mouseup', 'click');
  }
  drag = undefined;
}

async function command({op, request: req, x, y}) {
  if (op === 'address') {
    const url = new URL(req.url);
    check(['https:', 'http:'].includes(url.protocol) && !url.username && !url.password);
    const sensitive = /password|passwd|secret|token|signature|api[-_]?key|^auth$|^code$|^key$|^sig$/i;
    check(![...url.searchParams.keys()].some(key => sensitive.test(key)) &&
      !sensitive.test(url.hash) && !/\b(?:sk-|gh[porsu]_|AKIA|eyJ)[a-z0-9._-]{8,}/i.test(url.pathname),
      'Укажите адрес без секретов.');
    return {address: url.href, origin: url.origin};
  }
  if (op === 'open') return open(req.url);
  check(browser && session);
  if (op === 'frame') return capture();
  if (op === 'observe') {
    const view = await dom({action: 'observe'});
    check(view.width === width && view.height === height);
    snapshot = view.snapshot;
    return {observation: JSON.stringify(view), generation};
  }
  if (op === 'wait') return dom({action: 'wait', name: req.name});
  if (op === 'resolve') {
    const {id, ...target} = await dom(reference(req));
    return target;
  }
  if (op === 'execute') await execute(req);
  else if (op === 'step' || op === 'drop') await dragMove({x, y}, op === 'drop');
  else throw new WorkspaceError(stale);
  return {ok: true};
}

process.on('SIGTERM', stop);
process.stdin.on('end', stop);
process.stdout.on('error', stop);
const lines = createInterface({input: process.stdin, crlfDelay: Infinity});
for await (const line of lines) {
  const message = JSON.parse(line);
  const reply = body => process.stdout.write(JSON.stringify({id: message.id, ...body}) + '\n');
  try { reply(await command(message)); }
  catch (error) {
    reply({error: error instanceof WorkspaceError ? error.message : error.message === 'chrome'
      ? 'Установите Google Chrome или Chromium в «Программы».' : uncertain});
    if (drag && message.op !== 'frame') stop();
  }
}
