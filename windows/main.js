'use strict';
// Electron main process: window, menu, IPC and all app state.

const { app, BrowserWindow, Menu, clipboard, Tray, dialog, ipcMain, shell, safeStorage, nativeTheme, screen } = require('electron');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { createPaths } = require('./src/paths');
const { Prefs } = require('./src/prefs');
const providers = require('./src/providers');
const { AppStore, GENERAL_ID } = require('./src/store');
const models = require('./src/models');
const tailscale = require('./src/tailscale');
const { createHost } = require('./src/host');
const { SessionView } = require('./src/sessionview');
const { TerminalManager, countRunning, REMOTE_ALLOWED, LOCAL_ONLY_ACTIONS } = require('./src/terminals');

let win = null;
let store = null;
let prefs = null;
let managerRef = null;
let hostServerRef = null;

// Crash / diagnostics log: %APPDATA%\Backroom\backroom-main.log (kept under 512 KB).
function crashLog(message) {
  try {
    const file = path.join(app.getPath('userData'), 'backroom-main.log');
    try {
      if (fs.statSync(file).size > 512 * 1024) fs.renameSync(file, file + '.old');
    } catch {}
    fs.appendFileSync(file, `[${new Date().toISOString()}] ${String(message).slice(0, 4000)}\n`);
  } catch {}
}

process.on('uncaughtException', (err) => {
  crashLog('uncaughtException: ' + (err && err.stack ? err.stack : String(err)));
});
process.on('unhandledRejection', (reason) => {
  crashLog('unhandledRejection: ' + (reason && reason.stack ? reason.stack : String(reason)));
});

function safeSend(channel, payload) {
  try {
    if (win && !win.isDestroyed() && win.webContents && !win.webContents.isDestroyed()) win.webContents.send(channel, payload);
  } catch (err) {
    crashLog('send ' + channel + ' failed: ' + (err && err.stack ? err.stack : String(err)));
  }
}

function keyCipher() {
  try {
    if (safeStorage && safeStorage.isEncryptionAvailable()) {
      return {
        encrypt: (s) => 'enc:' + safeStorage.encryptString(s).toString('base64'),
        decrypt: (s) => {
          if (typeof s === 'string' && s.startsWith('enc:')) {
            return safeStorage.decryptString(Buffer.from(s.slice(4), 'base64'));
          }
          return null;
        },
      };
    }
  } catch {}
  // Never write API keys in plain text: if OS encryption is unavailable, saving fails.
  return {
    encrypt: () => {
      throw new Error('OS encryption is unavailable');
    },
    decrypt: () => null,
  };
}

const IMAGE_TYPES = {
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.gif': 'image/gif',
  '.webp': 'image/webp',
  '.bmp': 'image/bmp',
  '.heic': 'image/heic',
};

function attachmentFromPath(filePath) {
  let stat;
  try {
    stat = fs.statSync(filePath);
  } catch {
    return null;
  }
  const name = path.basename(filePath);
  if (stat.isFile()) {
    const mime = IMAGE_TYPES[path.extname(filePath).toLowerCase()];
    if (mime) {
      try {
        return { name, isImage: true, mediaType: mime, data: fs.readFileSync(filePath).toString('base64') };
      } catch {
        return null;
      }
    }
  }
  return { name: name + (stat.isDirectory() ? '/' : ''), isImage: false, path: filePath };
}

// Opening these runs them (Windows runs even a .js file), so a click in Outputs or a request
// from a controlling machine shows them in the folder instead.
const RUNNABLE = /\.(exe|com|scr|pif|bat|cmd|ps1|psm1|vbs|vbe|js|jse|mjs|cjs|wsf|wsh|hta|msi|msp|msc|cpl|reg|lnk|url|jar|py|pyw|sh|application|appref-ms|scf|inf|chm)[\s.]*$/i;

function openPath(p) {
  const file = String(p || '');
  if (RUNNABLE.test(file)) {
    shell.showItemInFolder(file);
    return '';
  }
  return shell.openPath(file);
}

function setZoom(kind) {
  const current = Number(prefs.get('textZoom')) || 1;
  const steps = models.TEXT_ZOOM_STEPS;
  let next;
  if (kind === 'in') next = steps.find((z) => z > current + 0.001) || steps[steps.length - 1];
  else if (kind === 'out') next = [...steps].reverse().find((z) => z < current - 0.001) || steps[0];
  else next = 1;
  store.setPref('textZoom', next);
}

function sendCommand(cmd) {
  if (win && !win.isDestroyed()) win.webContents.send('command', cmd);
}

function buildHandlers() {
  return {
    ready: () => {
      store.pushAll();
      return true;
    },
    select: (sel) => store.select(sel),
    newTask: (projectId) => store.newTask(projectId),
    toggleProject: (id) => store.toggleProject(id),
    addProjectPath: ({ path: dirPath }) => store.addProjectPath(dirPath),
    addProject: async () => {
      const r = await dialog.showOpenDialog(win, {
        title: 'Add Project',
        properties: ['openDirectory'],
        defaultPath: store.paths.home,
      });
      if (r.canceled || !r.filePaths || !r.filePaths[0]) return null;
      return store.addProjectPath(r.filePaths[0]);
    },
    renameProject: ({ id, name }) => store.renameProject(id, name),
    removeProject: (id) => store.removeProject(id),
    drop: ({ items, targetId }) => store.drop(items, targetId),
    renameSession: ({ session, projectId, title }) => store.rename(session, projectId, title),
    summarizeTitle: ({ session, projectId }) => store.summarizeTitle(session, projectId),
    summarizeAll: (projectId) => store.summarizeAll(projectId),
    deleteSession: ({ session, projectId }) => store.deleteSession(session, projectId),
    moveSession: ({ session, from, to }) => store.move(session, from, to),
    continueClaude: ({ info, projectId }) => store.continueClaude(info, projectId),
    continueFresh: () => store.continueFreshActive(),
    send: ({ text, attachments }) => store.sendActive(text, attachments),
    removeQueued: ({ id }) => store.removeQueuedActive(id),
    resumeQueue: () => store.resumeQueueActive(),
    clearQueue: () => store.clearQueueActive(),
    compact: () => store.compactActive(),
    interrupt: () => store.interruptActive(),
    stopProcess: (id) => store.stopProcessActive(id),
    answer: ({ reqId, allow, always }) => store.answerActive(reqId, allow, always),
    answerQuestion: ({ reqId, answers }) => store.answerQuestionActive(reqId, answers),
    skipQuestion: ({ reqId }) => store.skipQuestionActive(reqId),
    setMode: (raw) => store.setMode(raw),
    setEffort: (raw) => store.setEffort(raw),
    setDefaultEffort: (raw) => store.setDefaultEffort(raw),
    setProvider: (id) => store.useProvider(id),
    setPref: ({ key, value }) => store.setPref(key, value),
    setDraft: ({ key, text }) => store.setDraft(key, text),
    refreshBalance: () => store.refreshBalance(),
    // A controlling client sends its raw daily spend so this host's shared pace includes it.
    shareUsage: (payload) => {
      const id = payload && typeof payload.id === 'string' ? payload.id : '';
      if (!id || !store.usageLog) return null;
      if (!payload.days || typeof payload.days !== 'object' || Array.isArray(payload.days)) return null;
      if (store.usageLog.mergePeer(id, payload.days)) store.emitState();
      return null;
    },
    // A controlling client could not apply an incremental session patch: forget every
    // client's baseline and push the current state and conversation in full.
    resyncSession: () => {
      if (hostServerRef) hostServerRef.resync();
      return null;
    },
    openPath,
    showInFolder: (p) => shell.showItemInFolder(String(p || '')),
    openExternal: (url) => {
      if (/^https?:\/\//i.test(String(url || ''))) shell.openExternal(String(url));
    },
    openTempImage: ({ data, mediaType }) => {
      try {
        const ext = mediaType === 'image/jpeg' ? '.jpg' : '.png';
        const file = path.join(app.getPath('temp'), 'backroom-' + crypto.randomUUID() + ext);
        fs.writeFileSync(file, Buffer.from(String(data || ''), 'base64'));
        shell.openPath(file);
      } catch {}
    },
    pickFiles: async ({ projectPath }) => {
      const r = await dialog.showOpenDialog(win, {
        title: 'Attach files or folders',
        properties: ['openFile', 'openDirectory', 'multiSelections'],
        defaultPath: projectPath || store.paths.home,
      });
      if (r.canceled || !r.filePaths) return [];
      return r.filePaths.map(attachmentFromPath).filter(Boolean);
    },
    saveProvider: (p) => store.updateProvider(p),
    addProvider: (kind) => store.addProvider(kind),
    removeProvider: (id) => store.removeProvider(id),
    useProvider: (id) => store.useProvider(id),
    saveKey: ({ providerId, key }) => store.saveKey(providerId, key),
    hasKey: (providerId) => store.providerHasKey(providerId),
    importClaudeConfig: () => store.claudeImport.importConfig(),
    openConfigFolder: async () => {
      try {
        fs.mkdirSync(store.paths.configDir, { recursive: true });
      } catch {}
      shell.openPath(store.paths.configDir);
    },
    editBlocked: async () => {
      try {
        if (!fs.existsSync(store.paths.blockedFile)) {
          fs.mkdirSync(store.paths.configDir, { recursive: true });
          fs.writeFileSync(
            store.paths.blockedFile,
            '# One folder per line. Backroom never runs inside these.\n'
          );
        }
      } catch {}
      shell.openPath(store.paths.blockedFile);
    },
    copyText: (text) => {
      clipboard.writeText(String(text || ''));
      return true;
    },
  };
}

const DEFAULT_WINDOW = { width: 1440, height: 920 };
let quitting = false;
let tray = null;
let boundsTimer = null;

function windowSize() {
  let width = DEFAULT_WINDOW.width;
  let height = DEFAULT_WINDOW.height;
  const saved = prefs && prefs.get('windowBounds');
  if (saved && typeof saved === 'object' && Number(saved.width) >= 900 && Number(saved.height) >= 580) {
    width = Math.round(Number(saved.width));
    height = Math.round(Number(saved.height));
  }
  try {
    const area = screen.getPrimaryDisplay().workAreaSize;
    width = Math.max(900, Math.min(width, area.width - 16));
    height = Math.max(580, Math.min(height, area.height - 16));
  } catch {}
  return { width, height };
}

function saveWindowBounds() {
  if (!win || win.isDestroyed() || !prefs) return;
  const b = win.getNormalBounds ? win.getNormalBounds() : win.getBounds();
  if (!b || b.width < 900 || b.height < 580) return;
  prefs.set('windowBounds', { width: b.width, height: b.height });
}

function showWindow() {
  if (!win || win.isDestroyed()) {
    createWindow();
    return;
  }
  if (win.isMinimized()) win.restore();
  win.show();
  win.focus();
}

function createTray() {
  if (tray) return;
  try {
    tray = new Tray(path.join(__dirname, 'assets', 'icon.ico'));
    tray.setToolTip('Backroom');
    tray.setContextMenu(
      Menu.buildFromTemplate([
        { label: 'Show Backroom', click: () => showWindow() },
        { type: 'separator' },
        {
          label: 'Exit',
          click: () => {
            crashLog('exit from tray menu');
            quitting = true;
            app.quit();
          },
        },
      ])
    );
    tray.on('click', () => showWindow());
  } catch {
    tray = null;
  }
}

function createWindow() {
  const { width, height } = windowSize();
  win = new BrowserWindow({
    width,
    height,
    minWidth: 900,
    minHeight: 580,
    center: true,
    title: 'Backroom',
    backgroundColor: '#FFFFFF',
    show: false,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: false,
    },
  });
  win.once('ready-to-show', () => {
    if (!process.env.BACKROOM_CAPTURE) win.show();
  });
  win.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https?:\/\//i.test(url)) shell.openExternal(url);
    return { action: 'deny' };
  });
  win.webContents.on('will-navigate', (e, url) => {
    if (!url.startsWith('file://')) e.preventDefault();
  });
  win.webContents.on('render-process-gone', (_e, details) => crashLog('render-process-gone: ' + JSON.stringify(details)));
  win.webContents.on('unresponsive', () => crashLog('renderer unresponsive'));
  win.on('unresponsive', () => crashLog('window unresponsive'));
  win.webContents.on('did-fail-load', (_e, code, desc) => crashLog('did-fail-load: ' + code + ' ' + desc));
  if (process.env.BACKROOM_CAPTURE) {
    win.webContents.on('console-message', (_e, level, message) => {
      console.log('[renderer]', level, message);
    });
  }
  win.on('resize', () => {
    if (boundsTimer) clearTimeout(boundsTimer);
    boundsTimer = setTimeout(() => {
      boundsTimer = null;
      saveWindowBounds();
    }, 350);
  });
  // Closing the window keeps Backroom running in the tray; Exit (menu or tray) really quits.
  win.on('close', (e) => {
    if (boundsTimer) {
      clearTimeout(boundsTimer);
      boundsTimer = null;
    }
    saveWindowBounds();
    if (!quitting) {
      e.preventDefault();
      win.hide();
    }
  });
  win.on('closed', () => {
    win = null;
  });
  win.loadFile(path.join(__dirname, 'renderer', 'index.html'));
}

function buildMenu() {
  const template = [
    {
      label: 'File',
      submenu: [
        {
          label: 'New Session',
          accelerator: 'CmdOrCtrl+N',
          click: () => store.newTask(GENERAL_ID),
        },
        {
          label: 'Settings…',
          accelerator: 'CmdOrCtrl+,',
          click: () => sendCommand('open-settings'),
        },
        { type: 'separator' },
        {
          label: 'Exit',
          click: () => {
            crashLog('exit from File menu');
            quitting = true;
            app.quit();
          },
        },
      ],
    },
    {
      label: 'View',
      submenu: [
        { label: 'Zoom In', accelerator: 'CmdOrCtrl+=', click: () => setZoom('in') },
        { label: 'Zoom Out', accelerator: 'CmdOrCtrl+-', click: () => setZoom('out') },
        { label: 'Actual Size', accelerator: 'CmdOrCtrl+0', click: () => setZoom('reset') },
        { type: 'separator' },
        { label: 'Toggle Info Panel', click: () => store.setPref('showInspector', !(prefs.get('showInspector') !== false)) },
        ...(process.env.BACKROOM_CAPTURE ? [{ role: 'toggleDevTools' }] : []),
      ],
    },
    {
      label: 'Help',
      submenu: [
        { label: 'Backroom FAQ', accelerator: 'CmdOrCtrl+Shift+/', click: () => sendCommand('open-faq') },
      ],
    },
  ];
  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

async function runCapture() {
  const out = process.env.BACKROOM_CAPTURE;
  try {
    await new Promise((r) => setTimeout(r, Number(process.env.BACKROOM_CAPTURE_DELAY || 1800)));
    if (process.env.BACKROOM_CAPTURE_JS) {
      const code = fs.readFileSync(process.env.BACKROOM_CAPTURE_JS, 'utf8');
      const result = await win.webContents.executeJavaScript(code, true);
      console.log('SCRIPT', JSON.stringify(result));
      await new Promise((r) => setTimeout(r, 600));
    }
    const img = await win.webContents.capturePage();
    fs.writeFileSync(out, img.toPNG());
    console.log('CAPTURED', out);
  } catch (err) {
    console.error('CAPTURE FAILED', err);
  }
  app.quit();
}

const gotLock = app.requestSingleInstanceLock();
if (!gotLock) {
  app.quit();
} else {
  app.on('second-instance', () => {
    showWindow();
  });

  app.whenReady().then(() => {
    crashLog('start ' + require('./package.json').version + ' electron ' + process.versions.electron + ' pid ' + process.pid);
    // The Windows app is light-only (Daylight Native): keep native menus and controls light too.
    nativeTheme.themeSource = 'light';

    const home = process.env.BACKROOM_HOME || require('os').homedir();
    const configDir = process.env.BACKROOM_CONFIG_DIR || undefined;
    const paths = createPaths({ home, configDir });
    const prefsFile = path.join(app.getPath('userData'), 'prefs.json');
    prefs = new Prefs(prefsFile, process.env.BACKROOM_PREFS ? JSON.parse(process.env.BACKROOM_PREFS) : {});
    const keyStore = new providers.KeyStore(paths.configDir, keyCipher());

    const deps = {
      trashItem: async (file) => {
        await shell.trashItem(file);
      },
      claudePath: process.env.BACKROOM_CLAUDE_PATH || null,
    };
    store = new AppStore({ paths, prefs, keyStore, deps });
    const handlers = buildHandlers();

    // Remote terminal hosting and switching (Tailscale).
    const hostName = require('os').hostname();
    let hostServer = null;
    let hostStatus = { enabled: prefs.get('allowRemote') === true, running: false, address: '', port: tailscale.DEFAULT_PORT, error: '' };

    let hostQueue = Promise.resolve();
    function queueHost(fn) {
      const run = hostQueue.then(fn, fn);
      hostQueue = run.catch(() => {});
      return run;
    }

    function startHost() {
      return queueHost(doStartHost);
    }

    function stopHost() {
      return queueHost(doStopHost);
    }

    async function doStartHost() {
      if (hostServer) return hostStatus;
      const status = { enabled: true, running: false, address: '', port: tailscale.DEFAULT_PORT, error: '' };
      try {
        const st = await tailscale.getStatus();
        const ip = st && st.self ? st.self.ip : '';
        if (!ip) throw new Error(st && st.error ? st.error : 'Tailscale is not connected');
        const version = require('./package.json').version;
        const dispatch = (name, payload) => {
          if (!REMOTE_ALLOWED.has(name)) throw new Error('Action not allowed: ' + name);
          if (name === 'setPref' && payload && payload.key === 'allowBypass') throw new Error('Action not allowed: ' + name);
          const fn = handlers[name];
          if (!fn) throw new Error('Unknown action: ' + name);
          return fn(payload);
        };
        hostServer = createHost({
          store,
          dispatch,
          bindAddress: ip,
          port: tailscale.DEFAULT_PORT,
          info: { name: hostName, os: process.platform, version, running: () => countRunning(store), usage: () => store.usageLog.days() },
        });
        const bound = await hostServer.start();
        hostServerRef = hostServer;
        status.running = true;
        status.address = bound.address;
        status.port = bound.port;
      } catch (err) {
        if (hostServer) {
          try {
            await hostServer.close();
          } catch {}
          hostServer = null;
          hostServerRef = null;
        }
        status.error = err && err.message ? err.message : String(err);
      }
      hostStatus = status;
      return hostStatus;
    }

    async function doStopHost() {
      if (hostServer) {
        try {
          await hostServer.close();
        } catch {}
        hostServer = null;
        hostServerRef = null;
      }
      hostStatus = { enabled: false, running: false, address: '', port: tailscale.DEFAULT_PORT, error: '' };
      return hostStatus;
    }

    const manager = new TerminalManager({
      store,
      handlers,
      info: { name: hostName, os: process.platform },
      prefs,
      port: tailscale.DEFAULT_PORT,
    });
    managerRef = manager;
    manager.hostStatus = hostStatus;
    manager.onSetHost = async (enabled) => {
      const next = enabled ? await startHost() : await stopHost();
      manager.hostStatus = { ...next };
    };
    manager.on('state', (s) => safeSend('state', s));
    const view = new SessionView({ send: (s) => safeSend('session', s) });
    manager.on('session', (s) => view.push(s));
    ipcMain.on('session-resend', () => view.resend());
    ipcMain.on('renderer-error', (_e, msg) => crashLog('renderer-error: ' + String(msg || '')));
    store.on('state', (s) => manager.onLocalState(s));
    store.on('session', (s) => manager.onLocalSession(s));
    manager.startPolling();
    async function resumeHost() {
      if (!prefs.get('allowRemote') || hostServer) return;
      const before = JSON.stringify(manager.hostStatus);
      const st = await startHost();
      // Turned off while it was starting: the switch has already reported that.
      if (!prefs.get('allowRemote')) return;
      manager.hostStatus = { ...st };
      if (JSON.stringify(st) !== before) manager.reemit();
    }
    resumeHost();
    // Tailscale often connects after Backroom starts with Windows; keep trying until it is up.
    setInterval(resumeHost, 30000).unref();

    ipcMain.handle('action', async (_e, name, payload) => {
      if (LOCAL_ONLY_ACTIONS.has(name)) {
        if (name === 'ready') {
          view.resend();
          return await manager.ready();
        }
        const fn = handlers[name];
        if (!fn) throw new Error('Unknown action: ' + name);
        return await fn(payload);
      }
      return await manager.action(name, payload);
    });

    buildMenu();
    createWindow();
    createTray();
    if (process.env.BACKROOM_CAPTURE) {
      win.webContents.once('did-finish-load', () => {
        runCapture();
      });
    }
    app.on('activate', () => {
      showWindow();
    });
    app.on('child-process-gone', (_e, details) => crashLog('child-process-gone: ' + JSON.stringify(details)));
  });

  app.on('window-all-closed', () => {
    crashLog('window-all-closed quitting=' + quitting);
    if (quitting) app.quit();
  });
  app.on('before-quit', () => {
    crashLog('before-quit');
    quitting = true;
    if (boundsTimer) {
      clearTimeout(boundsTimer);
      boundsTimer = null;
    }
    saveWindowBounds();
    if (tray) {
      try {
        tray.destroy();
      } catch {}
      tray = null;
    }
    if (managerRef) managerRef.stop();
    if (hostServerRef && hostServerRef.close) {
      try {
        hostServerRef.close();
      } catch {}
    }
    if (store) store.stopAll();
  });
}
