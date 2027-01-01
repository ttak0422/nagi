import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import test from 'node:test';
import {setImmediate as settle} from 'node:timers/promises';
import {runInNewContext} from 'node:vm';

const worker = readFileSync(new URL('./extension/worker.js', import.meta.url), 'utf8');
const original = {left: 20, top: 40, width: 900, height: 700};
const parked = {left: 100, top: 120, width: 800, height: 600};
const park = {type: 'park', bounds: parked};
const confirm = {type: 'confirm'};
const press = {type: 'mousePressed', x: .5, y: .5};
const release = {...press, type: 'mouseReleased'};
const text = {type: 'text', text: 'なぎ'};

function event() {
  const listeners = [];
  return {
    addListener: fn => listeners.push(fn),
    emit: (...args) => listeners.forEach(fn => fn(...args))
  };
}

// Each worker runs with only in-memory browser and native messaging APIs.
function fixture() {
  const tab = {id: 5, windowId: 2, active: true, url: 'https://example.invalid/', width: 800, height: 500};
  const win = {id: tab.windowId, type: 'normal', state: 'normal', tabs: [tab], ...original};
  const messages = [], calls = [];
  const port = {
    onDisconnect: event(), onMessage: event(),
    postMessage: m => messages.push(structuredClone(m)),
    disconnect() { this.closed = true; }
  };
  const chrome = {
    runtime: {connectNative: () => port},
    action: {
      onClicked: event(),
      async setBadgeText({text}) { this.badge = text; },
      async setTitle() {}
    },
    tabs: {
      onActivated: event(), onCreated: event(), onDetached: event(), onRemoved: event(),
      onReplaced: event(), onAttached: event(), onUpdated: event(),
      get: async id => id === tab.id ? {...tab} : undefined,
      getZoom: async () => 2
    },
    windows: {
      onBoundsChanged: event(),
      get: async id => id === win.id ? structuredClone(win) : undefined,
      async update(id, changes) {
        if (id !== win.id) throw new Error('Unexpected window');
        Object.assign(win, changes);
        return structuredClone(win);
      }
    },
    debugger: {
      onDetach: event(),
      attach: async target => calls.push(structuredClone({target, method: 'attach'})),
      detach: async target => calls.push(structuredClone({target, method: 'detach'})),
      sendCommand: async (target, method, params) => calls.push(structuredClone({target, method, params}))
    }
  };
  runInNewContext(worker, {chrome});
  async function send(...input) {
    for (const message of input) port.onMessage.emit(message);
    // Drain the worker's promise chain before inspecting browser state.
    await settle();
  }
  async function start(...input) {
    chrome.action.onClicked.emit(tab);
    await settle();
    await send(...input);
  }
  return {chrome, tab, win, messages, calls, port, start, send};
}

test('the selected tab accepts input only after moving and confirmation', async () => {
  const {start, messages, calls, chrome, send} = fixture();
  await start(press, text, park, press, text);
  assert.deepEqual(messages, [{type: 'hello', bounds: original}, {type: 'moved', bounds: parked}]);
  assert.deepEqual(calls, []);
  await send(confirm, press, release, {...press, type: 'mouseWheel', deltaX: 0, deltaY: 20},
    text, {type: 'key', key: 'Enter'});
  assert.equal(chrome.action.badge, 'ON');
  assert.deepEqual(messages.at(-1), {type: 'ready'});
  assert.ok(calls.every(c => c.target.tabId === 5));
  assert.deepEqual(calls.map(c => c.method), [
    'attach', 'Emulation.setFocusEmulationEnabled',
    'Input.dispatchMouseEvent', 'Input.dispatchMouseEvent', 'Input.dispatchMouseEvent',
    'Input.insertText', 'Input.dispatchKeyEvent', 'Input.dispatchKeyEvent', 'Input.dispatchKeyEvent'
  ]);
  // Subtract the 100-point toolbar, then apply 200% zoom.
  assert.deepEqual(calls.slice(2, 5).map(({params: p}) => [p.type, p.x, p.y]), [
    ['mousePressed', 200, 100], ['mouseReleased', 200, 100], ['mouseWheel', 200, 100]
  ]);
  assert.equal(calls[4].params.deltaY, 20);
  assert.equal(calls[5].params.text, text.text);
  assert.deepEqual(calls.slice(6).map(c => c.params.type), ['rawKeyDown', 'char', 'keyUp']);
});

test('toolbar clicks cannot enable typing or arbitrary debugger commands', async () => {
  const {start, calls, send} = fixture();
  await start(park, confirm);
  await send({...press, y: .05}, {...release, y: .05}, text, {type: 'key', key: 'Enter'});
  assert.equal(calls.length, 2);
  await send(press, release, {type: 'Page.reload', target: {tabId: 99}}, {type: 'key', key: 'unknown'});
  assert.equal(calls.length, 4);
});

test('a second tab prevents moving the window or attaching', async () => {
  const {win, start, messages, calls, chrome} = fixture();
  win.tabs.push({id: 7});
  await start();
  assert.equal(chrome.action.badge, '!');
  assert.deepEqual(messages, []);
  assert.deepEqual(calls, []);
});

test('switching tabs stops queued input and restores the original frame', async () => {
  const {start, send, calls, chrome, port, win} = fixture();
  await start(park, confirm);
  const pending = send(press, text);
  chrome.tabs.onActivated.emit({windowId: win.id, tabId: 7});
  await pending;
  assert.ok(port.closed);
  assert.deepEqual(calls.map(c => c.method), ['attach', 'Emulation.setFocusEmulationEnabled', 'detach']);
  for (const key in original) assert.equal(win[key], original[key]);
});

test('user movement disconnects control without overwriting the new frame', async () => {
  const {start, chrome, calls, win} = fixture();
  await start(park, confirm);
  win.left = 420;
  chrome.windows.onBoundsChanged.emit(win);
  await settle();
  assert.equal(calls.at(-1).method, 'detach');
  assert.equal(win.left, 420);
});

test('a normal native host exit after pairing clears the badge', async () => {
  const {start, chrome, port, calls, win} = fixture();
  await start(park, confirm);
  chrome.runtime.lastError = {message: 'Native host has exited.'};
  port.onDisconnect.emit();
  await settle();
  assert.equal(calls.at(-1).method, 'detach');
  assert.equal(chrome.action.badge, '');
  for (const key in original) assert.equal(win[key], original[key]);
});

test('a frame change between move and confirmation prevents debugger access', async () => {
  const {start, send, calls, port, win} = fixture();
  await start(park);
  win.top += 50; // Bounds event has not arrived yet.
  await send(confirm, press, text);
  assert.ok(port.closed);
  assert.deepEqual(calls, []);
  assert.equal(win.top, parked.top + 50);
});

test('a disconnect during attachment still detaches and never issues input', async () => {
  const {start, chrome, port, messages, calls} = fixture();
  let finishAttach;
  chrome.debugger.attach = () => new Promise(resolve => { finishAttach = resolve; });
  await start(park, confirm, press, text);
  port.onDisconnect.emit();
  finishAttach();
  await settle();
  assert.deepEqual(calls, [{target: {tabId: 5}, method: 'detach'}]);
  assert.equal(messages.at(-1).type, 'moved');
});

test('navigation drops queued input and requires another click on the page', async () => {
  const {start, send, calls, chrome, tab} = fixture();
  await start(park, confirm, press, release);
  const pending = send(text);
  chrome.tabs.onUpdated.emit(tab.id, {status: 'loading'});
  await pending;
  await send(text);
  assert.equal(calls.length, 4);
  await send(press, release, text);
  assert.equal(calls.at(-1).method, 'Input.insertText');
});

test('an existing tab moved into the window disconnects control', async () => {
  const {start, chrome, port, win, calls} = fixture();
  await start(park, confirm);
  chrome.tabs.onAttached.emit(7, {newWindowId: win.id});
  await settle();
  assert.ok(port.closed);
  assert.equal(calls.at(-1).method, 'detach');
});

test('Show Window ends control and raises only the original window, dropping queued input', async () => {
  const {start, send, chrome, calls, port, win} = fixture();
  await start(park, confirm);
  const update = chrome.windows.update.bind(chrome.windows);
  const updates = [];
  chrome.windows.update = async (id, changes) => {
    updates.push([id, structuredClone(changes), calls.at(-1).method]);
    return update(id, changes);
  };
  await send(press, text, {type: 'showWindow', windowId: 999}, press);
  assert.ok(port.closed);
  assert.deepEqual(updates, [[win.id, {...original, focused: true}, 'detach']]);
  assert.equal(calls.filter(c => c.method.startsWith('Input.')).length, 0);
});

test('Show Window cannot focus an unconfirmed window or a replacement tab', async () => {
  const {start, send, win, calls} = fixture();
  await start(park);
  await send({type: 'showWindow'});
  assert.equal(win.focused, undefined);
  await send(confirm);
  win.tabs = [{...win.tabs[0], id: 33}];
  await send({type: 'showWindow'});
  assert.equal(calls.at(-1).method, 'detach');
  assert.equal(win.focused, undefined);
});
