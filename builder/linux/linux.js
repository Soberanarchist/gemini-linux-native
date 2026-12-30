'use strict';
// linux.js - the Linux part of the Gemini desktop app. SPDX-License-Identifier: MIT
//
// Google's app is in google/app.asar, exactly as Google made it. This file starts it, and does the job of the small Windows
// program that comes with it (GeminiAppLauncher.exe): the tray icon, the keyboard shortcuts and starting at login.
// The two talk through a pipe on Windows, one line of JSON per message. Here the same messages stay inside the app.
// It never sees or touches your sign-in, and it opens no connection to anything.

const {app, BaseWindow, BrowserWindow, Menu, Notification, Tray, globalShortcut, nativeImage, systemPreferences} = require('electron');
const {Duplex} = require('node:stream');
const childProcess = require('node:child_process');
const fs = require('node:fs');
const Module = require('node:module');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');

const PIPE = '\\\\.\\pipe\\Google.Gemini.AppLauncher';
const GOOGLE = path.join(__dirname, 'google', 'app.asar');
const DESKTOP = 'gemini-desktop.desktop';
const TEST = process.env.GEMINI_DESKTOP_TEST === '1';       // the builder starts a new version once like this before it installs it
const log = (...a) => console.log('[linux]', ...a);

app.setDesktopName?.(DESKTOP);
app.commandLine.appendSwitch('enable-features', 'GlobalShortcutsPortal');   // shortcuts under Wayland, with the desktop's permission

if (TEST) {
  app.commandLine.appendSwitch('proxy-server', 'http://127.0.0.1:9');       // no internet for the test
  const failed = why => { console.log('TEST FAILED:', why); app.exit(1); };
  process.on('uncaughtException', e => failed(e?.stack || e));
  setTimeout(() => failed('it took too long'), 60000);
}

// ------------------------------------------------------------------ two kinds of windows
// Google's app gets these in place of Electron's own. Everything else it gets from Electron as it is
const ours = {
  // Mini Chat is a small card in a bigger, see-through window. Extensions that round corners or draw shadows would show that window.
  // With a name of its own, you can leave out just this one (gemini-desktop-mini), or give it rules, such as "keep above"
  BrowserWindow: class extends BrowserWindow {
    constructor(options) {
      if (options?.transparent) app.setDesktopName?.(DESKTOP.replace('.desktop', '-mini.desktop'));
      try { super(options); } finally { app.setDesktopName?.(DESKTOP); }
    }
  },
  // Electron 45 crashes when a window with built-in buttons opens without a screen. So in the builder's test, leave the buttons out
  ...(TEST && {BaseWindow: class extends BaseWindow {
    constructor(options) { super({...options, titleBarOverlay: undefined}); }
    setTitleBarOverlay() {}
  }}),
};
const load = Module._load, electron = require('electron');
const stand = new Proxy({}, {
  get: (_, key) => ours[key] ?? electron[key], has: (_, key) => key in electron, ownKeys: () => Object.keys(electron),
  getOwnPropertyDescriptor: (_, key) => key in electron ? {value: ours[key] ?? electron[key], enumerable: true, configurable: true} : undefined,
});
Module._load = function (name) { return name === 'electron' ? stand : load.apply(this, arguments); };

const tested = new Set();
function passed(step) {     // the window, its top bar, and the messages between Google's app and this file
  if (!TEST || tested.has(step)) return;
  tested.add(step); console.log('TEST:', step);
  if (tested.size === 3) setTimeout(() => { console.log('TEST PASSED'); app.exit(0); }, 2000);
}

// ------------------------------------------------------------------ small things only Windows has
// Windows can block the microphone and camera for all apps. Linux has no such switch, so nothing is blocked there
systemPreferences.getMediaAccessStatus ??= () => 'granted';

// The settings page asks the Windows registry whether the app starts at login. Answer with the Linux way, and leave the rest alone
const autostart = path.join(process.env.XDG_CONFIG_HOME || path.join(os.homedir(), '.config'), 'autostart', DESKTOP);
const execFile = childProcess.execFile;
childProcess.execFile = function (file, args, options, done) {
  if (file !== 'reg.exe') return execFile.apply(this, arguments);
  const login = String(args?.[1]).endsWith('\\CurrentVersion\\Run') && fs.existsSync(autostart);
  setImmediate(() => login ? done(null, '    Gemini    REG_SZ    gemini-desktop --hide\r\n', '') : done(new Error('not set'), '', ''));
};

// ------------------------------------------------------------------ settings and texts, both Google's
const settings = () => {
  try { return JSON.parse(fs.readFileSync(path.join(app.getPath('userData'), 'settings.json'), 'utf8')); } catch { return {}; }
};
let texts;
function text(key, fallback) {
  if (!texts) {
    texts = {};
    const lang = app.getLocale().replace('-', '_');
    for (const l of ['en', lang.split('_')[0], lang])
      try { Object.assign(texts, JSON.parse(fs.readFileSync(path.join(GOOGLE, 'src', '_locales', l, 'messages.json'), 'utf8'))); } catch {}
  }
  const t = texts[key];
  return (typeof t === 'string' ? t : t?.message) || fallback;
}

// ------------------------------------------------------------------ the main window
let main = null, quitting = false;
app.on('before-quit', () => { quitting = true; });
// The first window without a parent is the main one. Closing it only hides it, so messages and shortcuts keep working, and Quit in
// the tray menu ends the app. Some desktops have no tray, like GNOME without an extension for it. There, closing the window ends the app
const desktopHasTray = () => new Promise(done => execFile('busctl', ['--user', 'call', 'org.freedesktop.DBus', '/org/freedesktop/DBus',
  'org.freedesktop.DBus', 'NameHasOwner', 's', 'org.kde.StatusNotifierWatcher'], {timeout: 2000}, (error, out) => done(!!error || !/false/.test(out))));
const on = BaseWindow.prototype.on;
BaseWindow.prototype.on = function (event, listener) {
  if (event !== 'close' || this.getParentWindow?.() || (main && main !== this && !main.isDestroyed())) return on.call(this, event, listener);
  if (main !== this) {
    main = this;
    passed('window');
    for (const e of ['show', 'hide', 'minimize', 'restore']) on.call(this, e, () => setImmediate(updateTray));
  }
  return on.call(this, event, function (e) {
    if (!quitting && tray) { e.preventDefault(); desktopHasTray().then(yes => yes ? main.hide() : app.quit()); return; }
    return listener.apply(this, arguments);
  });
};
const shown = () => !!main && !main.isDestroyed() && main.isVisible() && !main.isMinimized();

// Google's top bar keeps room for the window buttons on the right, as on Windows. Many Linux desktops have them on the left, so ask
// where they are and keep that room free instead. It follows by itself when you move the buttons to the other side.
app.on('web-contents-created', (_, page) => page.on('dom-ready', () => {
  if (!page.getURL().endsWith('/top_bar.html')) return;
  passed('top bar');
  page.insertCSS(`.top-bar-container {
    left: env(titlebar-area-x, 0px) !important;
    right: calc(100% - env(titlebar-area-x, 0px) - env(titlebar-area-width, calc(100% - var(--window-controls-width, 138px)))) !important;
  }`).catch(e => log('top bar:', e.message));
}));

// ------------------------------------------------------------------ tray
let tray = null;
function updateTray() {
  if (!tray) return;
  const s = settings();
  tray.setContextMenu(Menu.buildFromTemplate([
    {label: shown() ? text('tray_hide', 'Hide Gemini') : text('tray_show', 'Show Gemini'), click: () => tell({cmd: shown() ? 'HIDE' : 'SHOW'})},
    ...(s.minichatEnabled ? [{label: text('minichat_title', 'Mini chat'), click: () => tell({cmd: 'MINICHAT_TRIGGER'})}] : []),
    {label: text('tray_settings', 'Settings…'), click: () => tell({cmd: 'OPEN_SETTINGS'})},
    {type: 'separator'},
    ...(notice ? [{label: text('tray_restart_to_update', 'Restart to update'), click: restart}] : []),
    {label: text('tray_quit', 'Quit'), click: () => tell({cmd: 'QUIT'})},
  ]));
}
function makeTray() {
  if (tray) return;
  try {
    const icon = nativeImage.createFromPath(path.join(GOOGLE, 'assets', 'icon.png')).resize({width: 32, height: 32, quality: 'best'});
    tray = new Tray(icon);
    tray.setToolTip('Gemini');
    tray.on('click', () => tell({cmd: shown() ? 'HIDE' : 'SHOW'}));
    updateTray();
  } catch (e) { tray = null; log('no tray icon:', e.message); }
}

// ------------------------------------------------------------------ keyboard shortcuts
// main = show or hide Gemini, minichat = the small window. "Speak to Window" types into other programs, which only the Windows
// part can do, so its shortcut is reported as not available.
const taken = {};
// Under Wayland the desktop asks once if Gemini may have its shortcuts. Asked too early, that question ends up behind the window
function firstShortcuts(tries = 0) {
  if (process.argv.includes('--hide') || tries > 40 || (shown() && main.isFocused())) setTimeout(updateShortcuts, 1500);
  else setTimeout(firstShortcuts, 500, tries + 1);
}
function wanted() {
  const s = settings();
  return {main: s.shortcut || 'Alt+G', minichat: s.minichatEnabled ? s.minichatShortcut || 'None' : 'None'};
}
const press = {
  main: () => tell({cmd: shown() && main.isFocused() ? 'HIDE' : 'SHOW'}),
  minichat: () => tell({cmd: 'MINICHAT_TRIGGER'}),
};
function updateShortcuts() {
  const want = wanted();
  const changed = Object.keys(want).filter(slot => taken[slot]?.keys !== want[slot]);
  for (const slot of changed) if (taken[slot]?.ok) globalShortcut.unregister(taken[slot].accelerator);
  for (const slot of changed) {
    const keys = want[slot], accelerator = keys.replace(/\bWin\b/g, 'Super').replace(/\bNum(?=\d)/g, 'num');
    let ok = false;
    if (keys !== 'None') try { ok = globalShortcut.register(accelerator, press[slot]); } catch (e) { log('shortcut', keys, e.message); }
    taken[slot] = {keys, accelerator, ok};
  }
  for (const slot of Object.keys(want))
    tell({cmd: 'HOTKEY_STATUS', slot, shortcut: want[slot], registered: taken[slot].ok, ...(taken[slot].ok || want[slot] === 'None' ? {} : {error: 'in use'})});
  const s = settings();
  if (s.speakToWindowEnabled) tell({cmd: 'HOTKEY_STATUS', slot: 'stc', shortcut: s.stcShortcut || 'Alt+Shift+D', registered: false, error: 'not on Linux'});
}

// ------------------------------------------------------------------ start at login
function setAutostart(yes) {
  try {
    if (!yes) { fs.rmSync(autostart, {force: true}); return; }
    fs.mkdirSync(path.dirname(autostart), {recursive: true});
    fs.writeFileSync(autostart, '[Desktop Entry]\nType=Application\nName=Gemini\nExec=gemini-desktop --hide\nIcon=gemini-desktop\nX-GNOME-Autostart-enabled=true\n');
  } catch (e) { log('start at login:', e.message); }
}

// ------------------------------------------------------------------ updates
// gemini-desktop-update installs them for the whole computer. If Gemini is open at that moment, it says so once
const installed = () => { try { return JSON.parse(fs.readFileSync(path.join(__dirname, 'package.json'), 'utf8')).version; } catch { return app.getVersion(); } };
// Electron's own restart doesn't work any more once an update has replaced the program. So wait for this one to end, then start the new one
app.relaunch = ({args = process.argv.slice(1)} = {}) => {
  childProcess.spawn('/bin/sh', ['-c', 'i=0; while kill -0 "$0" 2>/dev/null && [ $i -lt 300 ]; do sleep 0.2; i=$((i+1)); done; exec "$@"',
    String(process.pid), path.join(__dirname, '..', '..', 'gemini-desktop'), ...args], {detached: true, stdio: 'ignore', cwd: os.homedir()}).unref();
  return true;
};
const restart = () => { app.relaunch({args: []}); app.quit(); };
let notice = null;
function watchForUpdate() {
  let timer;
  const look = () => {
    if (notice || installed() === app.getVersion()) return;
    notice = new Notification({title: text('settings_update_ready', 'Update ready'), body: text('settings_update_subtext', 'Restart Gemini to apply the update'), icon: path.join(GOOGLE, 'assets', 'icon.png')});
    notice.on('click', restart);
    notice.show();
    updateTray();
  };
  try { fs.watch(__dirname, () => { clearTimeout(timer); timer = setTimeout(look, 20000); }).unref(); } catch (e) { log('updates:', e.message); }
}

// ------------------------------------------------------------------ the messages
let line = null;            // the open connection from Google's app
const tell = message => { line?.push(JSON.stringify(message) + '\n'); };
function heard(message) {
  switch (message.cmd) {
    case 'HELLO': passed('messages'); if (TEST) break; makeTray(); watchForUpdate(); firstShortcuts(); break;
    case 'CONFIG_CHANGED': {
      const keys = String(message.key).split(',');
      if (keys.includes('openAtLogin')) setAutostart(settings().openAtLogin === true);
      if (keys.some(k => /shortcut|minichat/i.test(k))) { updateShortcuts(); updateTray(); }
      break;
    }
    // Google's settings page then says "Updates are managed by your installation"
    case 'CHECK_FOR_UPDATES': case 'DOWNLOAD_UPDATE': tell({cmd: 'UPDATE_CHECK_RESULT', status: 'unavailable'}); break;
    case 'ROTATE_LOGS': tell({cmd: 'LOGS_ROTATED'}); break;
  }
}
class Line extends Duplex {
  constructor() {
    super({decodeStrings: false});
    this.rest = '';
    line = this;
    setImmediate(() => { if (!this.destroyed) this.emit('connect'); });
  }
  _read() {}
  _write(chunk, encoding, done) {
    const parts = (this.rest + chunk).split('\n');
    this.rest = parts.pop();
    for (const p of parts) { let m; try { m = JSON.parse(p); } catch { continue; } setImmediate(heard, m); }
    done();
  }
  _destroy(error, done) { if (line === this) line = null; done(error); }
}
const createConnection = net.createConnection;
net.createConnection = function (target) { return target === PIPE ? new Line() : createConnection.apply(this, arguments); };

// ------------------------------------------------------------------ first start
// On Windows, Gemini starts at every login unless you turn that off. Here it's off until you turn it on in its settings.
// It also leaves out one question at the first start, about sending crash reports from "Gemini on Windows". They stay off.
app.setName('Gemini');      // the name Google's app uses, and with it the folder ~/.config/Gemini
try {
  const file = path.join(app.getPath('userData'), 'settings.json');
  fs.mkdirSync(path.dirname(file), {recursive: true, mode: 0o700});
  fs.writeFileSync(file, JSON.stringify({openAtLogin: false, openAtLoginIntent: false, hasSeenCrashReportingNotice: true}, null, 2), {mode: 0o600, flag: 'wx'});
} catch (e) { if (e.code !== 'EEXIST') log('settings:', e.message); }

app.setAppPath(GOOGLE);
require(path.join(GOOGLE, JSON.parse(fs.readFileSync(path.join(GOOGLE, 'package.json'), 'utf8')).main));
