// Old Electron: writes a key the way Backroom 0.4/0.5 did.
const { app, safeStorage } = require('electron'); const fs = require('fs'); const path = require('path');
app.setPath('userData', process.env.T_USER);
app.whenReady().then(() => {
  const cfg = path.join(process.env.T_HOME, '.claude-ds'); fs.mkdirSync(path.join(cfg, 'projects'), { recursive: true });
  const proj = path.join(process.env.T_HOME, 'demo'); fs.mkdirSync(proj, { recursive: true });
  console.log('electron', process.versions.electron, 'available', safeStorage.isEncryptionAvailable());
  fs.writeFileSync(path.join(cfg, 'backroom-keys.json'), JSON.stringify({ svc: 'enc:' + safeStorage.encryptString('sample-key-42').toString('base64') }));
  fs.writeFileSync(path.join(cfg, 'backroom-projects.json'), JSON.stringify([{ id: '9BFA1C80-2054-4F2C-AA7B-790C8D2D789F', name: 'Demo', path: proj }]));
  fs.writeFileSync(path.join(cfg, 'backroom-providers.json'), JSON.stringify([{ id: 'P', name: 'P', baseURL: 'http://127.0.0.1:9', keychainService: 'svc', mainModel: 'm', proModel: 'm', fastModel: 'm' }]));
  setTimeout(() => app.quit(), 1500);
});
