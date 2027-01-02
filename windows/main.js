'use strict';
// Electron main process: window, menu, IPC and all app state.

const { app, BrowserWindow, Menu, clipboard, Tray, dialog, ipcMain, shell, safeStorage, nativeImage, nativeTheme, screen } = require('electron');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { createPaths } = require('./src/paths');
const { Prefs } = require('./src/prefs');
const providers = require('./src/providers');
const { AppStore, GENERAL_ID } = require('./src/store');
const models = require('./src/models');
const { SessionView } = require('./src/sessionview');
const { inspect } = require('./src/worktree');
const { removeAll } = require('./src/incognito');
const { readManual } = require('./src/manual');

let win = null;
let store = null;
let prefs = null;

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

// Never write API keys in plain text: if OS encryption is unavailable, saving fails.
const keyCipher = {
  encrypt: async (s) => {
    if (!(await safeStorage.isAsyncEncryptionAvailable())) throw new Error('OS encryption is unavailable');
    return 'enc:' + (await safeStorage.encryptStringAsync(s)).toString('base64');
  },
  decrypt: async (s) => {
    if (typeof s !== 'string' || !s.startsWith('enc:')) return null;
    return (await safeStorage.decryptStringAsync(Buffer.from(s.slice(4), 'base64'))).result;
  },
};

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

// A task's picture for the model. Large ones are made smaller: the whole message may not get too big.
// null = take the file as it is.
function readPicture(file) {
  let image = nativeImage.createFromPath(file);
  if (image.isEmpty()) return null;
  const { width, height } = image.getSize();
  const longest = Math.max(width, height);
  const small = fs.statSync(file).size <= MAX_PICTURE;
  if (small && longest <= 2000) return null;
  if (longest > 2000) image = image.resize(width >= height ? { width: 2000 } : { height: 2000 });
  const png = image.toPNG();
  if (png.length <= MAX_PICTURE) return { mediaType: 'image/png', data: png.toString('base64') };
  return { mediaType: 'image/jpeg', data: image.toJPEG(80).toString('base64') };
}
const MAX_PICTURE = 3 * 1024 * 1024;

// Opening these runs them (Windows runs even a .js file), so a click in Outputs shows them in the
// folder instead.
const RUNNABLE = /\.(exe|com|scr|pif|bat|cmd|ps1|psm1|vbs|vbe|js|jse|mjs|cjs|wsf|wsh|hta|msi|msp|msc|cpl|reg|lnk|url|jar|py|pyw|sh|application|appref-ms|scf|inf|chm)[\s.]*$/i;

function openPath(p) {
  const file = String(p || '');
  if (RUNNABLE.test(file)) {
    shell.showItemInFolder(file);
    return '';
  }
  return shell.openPath(file);
}

// The end of what a background command printed; the file may be very large.
async function processOutput({ id, key }) {
  const p = store.withActive((s) => s.processes().find((x) => x.id === id), key);
  // Agents write a transcript there, not text for people.
  if (!p || p.name !== 'Bash' || !p.outputPath) return '';
  let h;
  try {
    h = await fs.promises.open(p.outputPath, 'r');
    const { size } = await h.stat();
    const buf = Buffer.alloc(Math.min(size, 8000));
    await h.read(buf, 0, buf.length, size - buf.length);
    return buf.toString('utf8');
  } catch {
    return '';
  } finally {
    if (h) await h.close();
  }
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
    openProject: (id) => store.openProject(id),
    startNew: (id) => store.startNew(id),
    openChat: ({ projectId, message }) => store.openChat(projectId, message || null),
    rewriteDraft: (projectId) => store.rewriteDraft(projectId),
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
    // `key` names the conversation: the project's chat and a thread can both be in view.
    continueFresh: ({ key }) => store.continueFreshActive(key),
    send: ({ text, attachments, key }) => store.sendActive(text, attachments, key),
    sendQueuedNow: ({ key }) => store.withActive((c) => c.sendQueuedNow(), key),
    clearConversation: ({ key }) => store.clearActive(key),
    askSide: ({ text, key }) => store.askSideActive(text, key),
    cancelSide: ({ id, key }) => store.withActive((c) => c.cancelSide(id), key),
    clearSide: ({ key }) => store.withActive((c) => c.clearSide(), key),
    setThinking: ({ raw, key }) => store.setThinking(raw, key),
    setModelChoice: ({ choice, key }) => store.setModelChoice(choice, key),
    setTaskModel: ({ id, choice }) => store.setTaskModel(id, choice),
    answerProHold: ({ id, usePro }) => store.answerProHold(id, usePro),
    stopTask: (id) => store.stopTask(id),
    mergeNow: (id) => store.mergeNow(id),
    moveOnBoard: ({ projectId, id, place, words }) => store.moveOnBoard(projectId, id, place, words),
    finishFromBoard: (id) => store.finishFromBoard(id),
    setBoardNote: ({ projectId, id, text }) => store.setBoardNote(projectId, id, text),
    saveProgressNotes: ({ projectId, notes }) => store.saveProgressNotes(projectId, notes),
    moveProject: ({ id, slot }) => store.moveProject(id, slot),
    openGeneral: () => store.openGeneral(),
    togglePanel: () => store.togglePanel(),
    showThreads: (projectId) => store.showThreads(projectId),
    closeThread: () => store.closeThread(),
    setThreadFull: (full) => store.setThreadFull(full),
    toggleSideChat: (sel) => store.toggleSideChat(sel || undefined),
    usageWeek: () => store.usageWeek(),
    popupMenu: ({ label, x, y }) => {
      const item = Menu.getApplicationMenu().items.find((i) => i.label === label);
      if (item) return new Promise((done) => item.submenu.popup({ window: win, x: Math.round(x), y: Math.round(y), callback: () => done(true) }));
      return false;
    },
    newIncognito: () => store.newIncognito(),
    endIncognito: (token) => store.endIncognito(token),
    startTask: (id) => {
      const t = store.task(id);
      if (t) store.ownerIsHere(t.projectID);
      store.startNow(id);
    },
    setUpTask: ({ id, skipCommand }) => store.setUpTask(id, { skipCommand }),
    continueTask: (id) => store.continueTask(id),
    renameTask: ({ id, title }) => store.renameTask(id, title),
    discardTask: (id) => store.discardTask(id),
    closeTask: (id) => store.discardTask(id, { answered: true }),
    reopenTask: (id) => store.reopenTask(id),
    forgetTask: (id) => store.forgetTask(id),
    loadChanges: async (id) => (await store.loadChanges(id)) || store.taskChanges.get(id) || null,
    setComments: ({ id, comments }) => store.setComments(id, comments),
    sendComments: (id) => store.sendComments(id),
    mergeTask: ({ id, message }) => store.mergeTask(id, message),
    resolveConflicts: ({ id, files }) => store.resolveConflicts(id, files),
    startPart: (id) => store.startPart(id),
    resumePart: (id) => store.resumePart(id),
    reviewPart: (id) => store.reviewPart(id),
    undoPart: (id) => store.undoPart(id),
    editSetup: ({ projectId, change }) => store.editSetup(projectId, change),
    acceptDraft: (projectId) => store.acceptDraft(projectId),
    dropDraft: (projectId) => store.dropDraft(projectId),
    refreshBoard: (projectId) => store.refreshBoard(projectId),
    addToBoard: ({ projectId, title }) => store.addToBoard(projectId, title),
    setBoardDates: ({ projectId, id, start, due }) => store.setBoardDates(projectId, id, { start, due }),
    setBoardDone: ({ projectId, id, done }) => store.setBoardDone(projectId, id, done),
    removeFromBoard: ({ projectId, id }) => store.removeFromBoard(projectId, id),
    startItem: ({ projectId, id }) => store.startItem(projectId, id),
    removeRole: ({ projectId, name }) => store.removeRole(projectId, name),
    inspectRepo: (projectId) => inspect(store.project(projectId).path).catch((err) => ({ error: err.message })),
    openManual,
    openCosts,
    openWeek,
    costs: (which) => ({ zoom: zoom(), ...store.costs(which) }),
    importBill: (files) => store.importBill(files),
    pickBill: async () => {
      const r = await dialog.showOpenDialog(pages.get('costs'), {
        title: 'Import Bill',
        filters: [{ name: 'Usage export', extensions: ['zip', 'csv'] }],
        properties: ['openFile', 'multiSelections'],
        defaultPath: app.getPath('downloads'),
      });
      return r.canceled ? [] : r.filePaths;
    },
    week: async (which) => ({ zoom: zoom(), ...(await store.week(which)) }),
    keepWeek: (draft) => store.keepWeek(draft),
    dropWeek: (which) => store.dropWeek(which),
    saveWeek: async ({ name, text }) => {
      const safe = String(name).replace(/[<>:"/\\|?*]/g, '-');
      const r = await dialog.showSaveDialog(pages.get('week'), { defaultPath: path.join(app.getPath('documents'), safe), filters: [{ name: 'Markdown', extensions: ['md'] }] });
      if (!r.canceled && r.filePath) fs.writeFileSync(r.filePath, String(text));
    },
    manual: () => ({ zoom: zoom(), pages: (readManual(path.join(__dirname, 'manual')) || { pages: [] }).pages }),
    removeQueued: ({ id, key }) => store.removeQueuedActive(id, key),
    resumeQueue: ({ key }) => store.resumeQueueActive(key),
    clearQueue: ({ key }) => store.clearQueueActive(key),
    compact: ({ key }) => store.compactActive(key),
    interrupt: ({ key }) => store.interruptActive(key),
    processOutput,
    stopProcess: ({ id, key }) => store.stopProcessActive(id, key),
    answer: ({ reqId, allow, always }) => store.answerActive(reqId, allow, always),
    answerQuestion: ({ reqId, answers }) => store.answerQuestionActive(reqId, answers),
    skipQuestion: ({ reqId }) => store.skipQuestionActive(reqId),
    setMode: ({ raw, key }) => store.setMode(raw, key),
    setEffort: ({ raw, key }) => store.setEffort(raw, key),
    setDefaultEffort: (raw) => store.setDefaultEffort(raw),
    setProvider: (id) => store.useProvider(id),
    setPref: ({ key, value }) => store.setPref(key, value),
    setDraft: ({ key, text }) => store.setDraft(key, text),
    refreshBalance: () => store.refreshBalance(),
    openPath,
    showInFolder: (p) => shell.showItemInFolder(String(p || '')),
    openExternal: (url) => {
      if (/^https?:\/\//i.test(String(url || ''))) shell.openExternal(String(url));
    },
    openTempImage: ({ data, mediaType, key }) => {
      try {
        const ext = mediaType === 'image/jpeg' ? '.jpg' : '.png';
        // Pictures from an incognito session go with it.
        const secret = store.withActive((s) => s.incognito, key);
        const file = path.join(secret ? secret.pictureFolder() : app.getPath('temp'), 'backroom-' + crypto.randomUUID() + ext);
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
    copyText: async (text) => {
      await clipboard.writeText(String(text || ''));
      return true;
    },
  };
}

const DEFAULT_WINDOW = { width: 1440, height: 920 };
let quitting = false;
let closed = false; // everything is saved, the app may go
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

// Quietly marks the taskbar button while the window is in the background: "!" when Backroom
// needs an answer, a tick when something is done.
function showAttention(kind) {
  if (!win || win.isDestroyed() || win.isFocused() || process.platform !== 'win32') return;
  const ask = kind === 'ask';
  const icon = nativeImage.createFromPath(path.join(__dirname, 'assets', ask ? 'badge-ask.png' : 'badge-done.png'));
  win.setOverlayIcon(icon, ask ? 'Backroom needs you' : 'Done');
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
            quit();
          },
        },
      ])
    );
    tray.on('click', () => showWindow());
  } catch {
    tray = null;
  }
}

const background = () => (nativeTheme.shouldUseDarkColors ? '#0B0E15' : '#FFFFFF');
// The window's own title bar (renderer/titlebar.js) with the buttons of Windows over its right end.
const TITLE_BAR = 40;
const titleBar = () => ({ color: '#00000000', symbolColor: nativeTheme.shouldUseDarkColors ? '#9BA6BC' : '#4A4A4F', height: TITLE_BAR });
const WEB = { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, nodeIntegration: false, sandbox: false };

// Pages stay ours: links open in the browser.
function keepOnOwnPages(w) {
  w.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https?:\/\//i.test(url)) shell.openExternal(url);
    return { action: 'deny' };
  });
  w.webContents.on('will-navigate', (e, url) => {
    if (!url.startsWith('file://')) e.preventDefault();
  });
}

// The windows beside the main one, by the name of their page in renderer/.
const pages = new Map();
const zoom = () => Number(prefs.get('textZoom')) || 1;

function openPage(name, title, size) {
  const known = pages.get(name);
  if (known) {
    if (known.isMinimized()) known.restore();
    known.focus();
    return;
  }
  const w = new BrowserWindow({ ...size, title, backgroundColor: background(), webPreferences: WEB });
  pages.set(name, w);
  w.setMenu(null);
  keepOnOwnPages(w);
  w.on('closed', () => pages.delete(name));
  w.loadFile(path.join(__dirname, 'renderer', name + '.html'));
}

function tellPage(name, command) {
  const w = pages.get(name);
  if (w) w.webContents.send('command', command);
}

const openManual = () => openPage('manual', 'Backroom Manual', { width: 980, height: 760, minWidth: 720, minHeight: 480 });
const openCosts = () => openPage('costs', 'Costs and Bill', { width: 880, height: 760, minWidth: 720, minHeight: 440 });

// Starts with the project the main window shows, also when it is already open.
function openWeek() {
  openPage('week', 'Weekly Report', { width: 780, height: 840, minWidth: 660, minHeight: 440 });
  tellPage('week', { name: 'project', id: store.page });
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
    backgroundColor: background(),
    titleBarStyle: 'hidden',
    titleBarOverlay: titleBar(),
    show: false,
    webPreferences: WEB,
  });
  win.once('ready-to-show', () => {
    if (!process.env.BACKROOM_CAPTURE) win.show();
  });
  keepOnOwnPages(win);
  win.webContents.on('render-process-gone', (_e, details) => crashLog('render-process-gone: ' + JSON.stringify(details)));
  win.webContents.on('unresponsive', () => crashLog('renderer unresponsive'));
  win.on('unresponsive', () => crashLog('window unresponsive'));
  win.webContents.on('did-fail-load', (_e, code, desc) => crashLog('did-fail-load: ' + code + ' ' + desc));
  if (process.env.BACKROOM_CAPTURE) {
    win.webContents.on('console-message', ({ level, message }) => {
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
  win.on('focus', () => win.setOverlayIcon(null, ''));
  win.on('closed', () => {
    win = null;
  });
  win.loadFile(path.join(__dirname, 'renderer', 'index.html'));
}

let menuProjects = null;

function buildMenu() {
  // Built again only when the projects in it changed.
  const projects = JSON.stringify(store.allProjects.slice(0, 9).map((p) => [p.id, p.name]));
  if (projects === menuProjects) return;
  menuProjects = projects;
  const template = [
    {
      label: 'File',
      submenu: [
        { label: 'New', accelerator: 'CmdOrCtrl+N', click: () => store.startNew(store.page) },
        { label: 'New Session in General', accelerator: 'CmdOrCtrl+Shift+N', click: () => store.newTask(GENERAL_ID) },
        { label: 'New Incognito Session in General', accelerator: 'CmdOrCtrl+Alt+N', click: () => store.newIncognito() },
        { type: 'separator' },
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
            quit();
          },
        },
      ],
    },
    {
      label: 'Project',
      submenu: [
        { label: 'Switch Project…', accelerator: 'CmdOrCtrl+Shift+P', click: () => sendCommand('switch-project') },
        { label: 'Add a Project Folder…', click: () => sendCommand('add-project') },
        { type: 'separator' },
        ...store.allProjects.slice(0, 9).map((p, i) => ({
          label: p.name.replaceAll('&', '&&'),
          accelerator: 'CmdOrCtrl+' + (i + 1),
          click: () => store.openProject(p.id),
        })),
      ],
    },
    {
      label: 'View',
      submenu: [
        { label: 'Zoom In', accelerator: 'CmdOrCtrl+=', click: () => setZoom('in') },
        { label: 'Zoom Out', accelerator: 'CmdOrCtrl+-', click: () => setZoom('out') },
        { label: 'Actual Size', accelerator: 'CmdOrCtrl+0', click: () => setZoom('reset') },
        { type: 'separator' },
        { label: 'Side Chat', accelerator: 'CmdOrCtrl+;', click: () => sendCommand('side-chat') },
        { label: 'Changes', accelerator: 'CmdOrCtrl+Shift+D', click: () => sendCommand('changes') },
        { label: 'Show or Hide Threads', accelerator: 'CmdOrCtrl+Alt+0', click: () => store.togglePanel() },
        { type: 'separator' },
        { label: 'Weekly Report', click: () => openWeek() },
        { label: 'Costs and Bill', click: () => openCosts() },
        ...(process.env.BACKROOM_CAPTURE ? [{ role: 'toggleDevTools' }] : []),
      ],
    },
    {
      label: 'Help',
      submenu: [
        { label: 'Backroom Manual', accelerator: 'F1', click: () => openManual() },
        { label: 'Backroom FAQ', click: () => sendCommand('open-faq') },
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
    if (store) showWindow();
  });

  app.whenReady().then(async () => {
    crashLog('start ' + require('./package.json').version + ' electron ' + process.versions.electron + ' pid ' + process.pid);
    // Light or dark follows Windows; tests can fix one.
    if (process.env.BACKROOM_THEME) nativeTheme.themeSource = process.env.BACKROOM_THEME;

    const home = process.env.BACKROOM_HOME || require('os').homedir();
    const configDir = process.env.BACKROOM_CONFIG_DIR || undefined;
    const paths = createPaths({ home, configDir });
    const prefsFile = path.join(app.getPath('userData'), 'prefs.json');
    prefs = new Prefs(prefsFile, process.env.BACKROOM_PREFS ? JSON.parse(process.env.BACKROOM_PREFS) : {});
    const keyStore = new providers.KeyStore(paths.configDir, keyCipher);
    await keyStore.open((service, err) => crashLog(`key ${service} cannot be read: ${err.message}`));

    const deps = {
      trashItem: async (file) => {
        await shell.trashItem(file);
      },
      claudePath: process.env.BACKROOM_CLAUDE_PATH || null,
      locale: app.getLocale(),
      readPicture,
    };
    store = new AppStore({ paths, prefs, keyStore, deps });
    const handlers = buildHandlers();

    const view = new SessionView({ send: (x) => safeSend('session', x) });
    const chatView = new SessionView({ send: (x) => safeSend('chat', x) });
    store.on('state', (x) => {
      buildMenu();
      safeSend('state', x);
    });
    store.on('session', (x) => view.push(x));
    store.on('chat', (x) => chatView.push(x));
    store.on('notice', (text) => safeSend('command', { name: 'notice', text }));
    store.on('attention', showAttention);
    store.turnLog.listeners.add(() => tellPage('costs', 'turns'));
    nativeTheme.on('updated', () => {
      if (!win || win.isDestroyed()) return;
      win.setBackgroundColor(background());
      win.setTitleBarOverlay(titleBar());
    });
    ipcMain.on('session-resend', () => view.resend());
    ipcMain.on('chat-resend', () => chatView.resend());
    ipcMain.on('renderer-error', (_e, msg) => crashLog('renderer-error: ' + String(msg || '')));
    ipcMain.handle('action', async (_e, name, payload) => {
      if (!Object.hasOwn(handlers, name)) throw new Error('Unknown action: ' + name);
      if (name === 'ready') {
        view.resend();
        chatView.resend();
      }
      return await handlers[name](payload);
    });
    store.launch();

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
  app.on('before-quit', (e) => {
    if (closed || !store) return;
    // Something outside the app wants it gone (Windows shutting down, or a capture): the
    // conversations still get their moment to save.
    e.preventDefault();
    quit(false);
  });
}

// `ask`: say what would be lost first.
async function quit(ask = true) {
  if (quitting) return;
  const n = store.workingCount;
  if (ask && n > 0) {
    showWindow();
    const r = await dialog.showMessageBox(win, {
      type: 'warning',
      message: n === 1 ? 'Claude is still working' : `Claude is still working in ${n} places`,
      detail: 'Quitting stops it. You can continue there next time, but the step it is in is lost.',
      buttons: ['Keep Working', 'Quit Anyway'],
      defaultId: 0,
      cancelId: 0,
    });
    if (r.response !== 1 || quitting) return;
  }
  quitting = true;
  crashLog('quit');
  if (boundsTimer) clearTimeout(boundsTimer);
  boundsTimer = null;
  saveWindowBounds();
  if (tray) tray.destroy();
  tray = null;
  try {
    await store.quit();
  } catch (err) {
    crashLog('quit failed: ' + (err && err.stack ? err.stack : String(err)));
  }
  removeAll();
  closed = true;
  app.quit();
}
