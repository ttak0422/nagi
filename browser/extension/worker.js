// One explicit toolbar click binds one active tab. Never accept a target ID,
// a URL, or an arbitrary debugger command from the native host.
const host = 'io.github.ttak0422.nagi.mirror';
let session;

function bounds({left, top, width, height}) {
  return {left, top, width, height};
}

function matches(a, b) {
  return a && b && Object.keys(bounds(a)).every(key => a[key] === b[key]);
}

async function badge(text, title) {
  await chrome.action.setBadgeText({text});
  await chrome.action.setTitle({title});
}

function selectedTab(s, w) {
  const [tab] = w.tabs;
  return w.tabs.length === 1 && tab.id === s.target.tabId && tab.active && !tab.discarded;
}

async function disconnect(s, failure, showWindow = false) {
  if (!s || s !== session || s.closed) return;
  s.closed = true;
  s.port.disconnect();
  // If a move is in flight wait for its actual bounds before restoring.
  await s.moving?.catch(() => {});
  if (s.attaching) {
    try {
      await s.attaching;
      await chrome.debugger.detach(s.target);
    } catch {} // The tab or debugger can already be gone.
  }
  if (s.parked) {
    try {
      const current = await chrome.windows.get(s.windowId, {populate: showWindow});
      if (current.state === 'normal' && matches(current, s.parked)) {
        const changes = {...s.original};
        if (showWindow && selectedTab(s, current)) changes.focused = true;
        await chrome.windows.update(s.windowId, changes);
      }
    } catch {
      if (showWindow) failure = 'Could not restore the shared window';
    }
  }
  session = undefined;
  await badge(failure ? '!' : '', failure || 'Connect this tab to Nagi');
}

async function checkTab(s) {
  const w = await chrome.windows.get(s.windowId, {populate: true});
  if (s.closed || w.state !== 'normal' || !matches(w, s.parked || s.original) || !selectedTab(s, w))
    throw new Error('The selected window or tab changed');
  return w.tabs[0];
}

async function move(s, requested) {
  const frame = bounds(requested);
  if (!Object.values(frame).every(Number.isSafeInteger) || frame.width < 320 || frame.height < 240)
    throw new Error('Invalid window size');
  const moved = await chrome.windows.update(s.windowId, frame);
  s.parked = bounds(moved);
}

async function command(s, method, params) {
  if (s.closed) throw new Error('Disconnected');
  return chrome.debugger.sendCommand(s.target, method, params);
}

const keys = {
  Backspace: 8, Tab: 9, Enter: 13, PageUp: 33, PageDown: 34, End: 35, Home: 36,
  ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40, Delete: 46
};

async function input(s, m, page) {
  const tab = await checkTab(s);
  if (page !== s.page || tab.status === 'loading') return;
  const modifiers = m.modifiers & 15;
  if (s.focused && m.type === 'text' && typeof m.text === 'string' && m.text.length <= 4096) {
    await command(s, 'Input.insertText', {text: m.text});
    return;
  }
  if (s.focused && m.type === 'key' && Object.hasOwn(keys, m.key)) {
    const params = {key: m.key, code: m.key, windowsVirtualKeyCode: keys[m.key], modifiers};
    await command(s, 'Input.dispatchKeyEvent', {type: 'rawKeyDown', ...params});
    if (m.key === 'Enter') await command(s, 'Input.dispatchKeyEvent', {type: 'char', text: '\r', ...params});
    await command(s, 'Input.dispatchKeyEvent', {type: 'keyUp', ...params});
    return;
  }
  if (!['mousePressed', 'mouseReleased', 'mouseMoved', 'mouseWheel'].includes(m.type)) return;
  const {width, height} = s.parked;
  // Tab dimensions describe the content area in window points. The captured window
  // includes the tab strip, omnibox and debugger infobar above that area.
  if (!tab.width || !tab.height || Math.abs(width - tab.width) > 4 || height < tab.height)
    throw new Error('Close side panels and docked DevTools');
  const x = m.x * width - (width - tab.width)/2;
  const y = m.y * height - (height - tab.height);
  if (!Number.isFinite(x) || !Number.isFinite(y)) return;
  const outside = x < 0 || x >= tab.width || y < 0 || y >= tab.height;
  if (m.type === 'mousePressed') s.focused = !outside;
  if (outside && !s.pressed) return;
  if ((m.type === 'mouseReleased' || m.type === 'mouseMoved') && !s.pressed) return;
  const zoom = await chrome.tabs.getZoom(s.target.tabId);
  if (page !== s.page) return;
  const point = {x: x/zoom, y: y/zoom, modifiers};
  if (m.type === 'mouseWheel') {
    if (!Number.isFinite(m.deltaX) || !Number.isFinite(m.deltaY)) return;
    await command(s, 'Input.dispatchMouseEvent', {type: m.type, ...point, deltaX: m.deltaX, deltaY: m.deltaY});
  } else {
    if (m.type === 'mousePressed') s.pressed = true;
    if (m.type === 'mouseReleased') s.pressed = false;
    await command(s, 'Input.dispatchMouseEvent', {
      type: m.type, ...point, button: 'left', buttons: s.pressed ? 1 : 0,
      clickCount: m.type === 'mouseMoved' ? 0 : (m.clickCount === 2 ? 2 : 1)
    });
  }
}

async function receive(s, m, page) {
  if (s.closed) return;
  if (s.phase === 'waiting' && m.type === 'park') {
    await checkTab(s);
    s.moving = move(s, m.bounds);
    await s.moving;
    if (s.closed) return;
    s.phase = 'moved';
    s.port.postMessage({type: 'moved', bounds: s.parked});
  } else if (s.phase === 'moved' && m.type === 'confirm') {
    await checkTab(s);
    s.attaching = chrome.debugger.attach(s.target, '1.3');
    await s.attaching;
    await checkTab(s);
    await command(s, 'Emulation.setFocusEmulationEnabled', {enabled: true});
    if (s.closed) return;
    s.phase = 'ready';
    s.port.postMessage({type: 'ready'});
    await badge('ON', 'Disconnect this tab from Nagi');
  } else if (s.phase === 'ready') {
    await input(s, m, page);
  }
}

async function connect(tab) {
  if (session) return disconnect(session);
  if (!tab.active || !/^https?:\/\//.test(tab.url || ''))
    return badge('!', 'Open an HTTP or HTTPS page in its own window');
  const port = chrome.runtime.connectNative(host);
  const s = session = {port, page: 0, target: {tabId: tab.id}, windowId: tab.windowId};
  port.onDisconnect.addListener(() => {
    const error = chrome.runtime.lastError;
    disconnect(s, error && s.phase !== 'ready' && 'Open Nagi Mirror and click Control before connecting');
  });
  let queue = Promise.resolve(), pending = 0;
  port.onMessage.addListener(message => {
    // Switching to the source takes priority over any queued mirror input.
    if (message.type === 'showWindow') {
      if (s.phase === 'ready') return disconnect(s, undefined, true);
      return;
    }
    if (++pending > 128) return disconnect(s, 'Input queue full');
    const page = s.page;
    queue = queue.then(() => receive(s, message, page))
      .catch(error => disconnect(s, error.message)).finally(() => --pending);
  });
  try {
    const w = await chrome.windows.get(tab.windowId, {populate: true});
    if (s.closed) return;
    if (w.state !== 'normal' || w.type !== 'normal' || !selectedTab(s, w))
      return disconnect(s, 'Use a normal window with a single tab');
    s.original = bounds(w);
    s.phase = 'waiting';
    port.postMessage({type: 'hello', bounds: s.original});
  } catch {
    await disconnect(s, 'Could not connect to Nagi');
  }
}

chrome.action.onClicked.addListener(connect);
chrome.debugger.onDetach.addListener(({tabId}) => {
  if (session && tabId === session.target.tabId) {
    session.attaching = undefined;
    disconnect(session);
  }
});
chrome.tabs.onActivated.addListener(({tabId, windowId}) => {
  if (session?.windowId === windowId && tabId !== session.target.tabId) disconnect(session);
});
chrome.tabs.onUpdated.addListener((tabId, change) => {
  if (session?.target.tabId === tabId && change.status === 'loading') {
    // Do not deliver keystrokes queued for a previous document.
    session.page++;
    session.focused = session.pressed = false;
  }
});
chrome.tabs.onAttached.addListener((tabId, {newWindowId}) => {
  if (session?.windowId === newWindowId) disconnect(session);
});
chrome.tabs.onCreated.addListener(tab => {
  if (session?.windowId === tab.windowId) disconnect(session);
});
for (const event of [chrome.tabs.onDetached, chrome.tabs.onRemoved, chrome.tabs.onReplaced]) {
  event.addListener((id, other) => {
    if (session && (id === session.target.tabId || other === session.target.tabId)) disconnect(session);
  });
}
chrome.windows.onBoundsChanged.addListener(w => {
  if (session?.windowId === w.id && session.phase === 'ready' &&
      (w.state !== 'normal' || !matches(w, session.parked)))
    disconnect(session, 'Window moved. Reconnect to resume control.');
});
