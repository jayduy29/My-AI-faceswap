const isStandaloneMode =
  location.hostname.endsWith('github.io') || location.protocol === 'file:';

let appState = null;
let galleryEntries = [];
const selectedGallery = new Set();

const $ = (id) => document.getElementById(id);

function escapeHtml(s) {
  return String(s || '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function sanitizeFolderName(raw) {
  return String(raw || '')
    .trim()
    .replace(/[\\/:*?"<>|]+/g, '_')
    .replace(/\s+/g, '_')
    .replace(/^[._]+|[._]+$/g, '');
}

// ===========================================================================
// STANDALONE BROWSER ENGINE (100% Client-Side, ZERO Server Required)
// ===========================================================================
const IDB_NAME = 'faceswap_web_db_v1';
const PREFS_LS_KEY = 'faceswap_web_prefs_v1';
const TARGET_ORIGIN = 'https://aifaceswap.io';
const ALBUM_NAME = 'AIFaceSwap_Auto';

let idbPromise = null;
function openDb() {
  if (idbPromise) return idbPromise;
  idbPromise = new Promise((resolve, reject) => {
    const req = indexedDB.open(IDB_NAME, 1);
    req.onupgradeneeded = () => {
      const db = req.result;
      if (!db.objectStoreNames.contains('presets')) {
        db.createObjectStore('presets', { keyPath: 'id' });
      }
      if (!db.objectStoreNames.contains('gallery')) {
        db.createObjectStore('gallery', { keyPath: 'relPath' });
      }
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
  return idbPromise;
}

async function idbGetAll(storeName) {
  const db = await openDb();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(storeName, 'readonly');
    const req = tx.objectStore(storeName).getAll();
    req.onsuccess = () => resolve(req.result || []);
    req.onerror = () => reject(req.error);
  });
}

async function idbPut(storeName, value) {
  const db = await openDb();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(storeName, 'readwrite');
    tx.objectStore(storeName).put(value);
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error);
  });
}

async function idbDelete(storeName, key) {
  const db = await openDb();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(storeName, 'readwrite');
    tx.objectStore(storeName).delete(key);
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error);
  });
}

// Standalone in-memory state (uses ObjectURLs — zero base64 bloat in RAM)
const localState = {
  prefs: {
    maxBatchLimit: 100,
    concurrency: 3,
    autoRetry: true,
    notifyOnDone: true,
    folderMode: 'defaultRoot',
    customFolderName: '',
    autoUseCredits: true,
    autoDailyCheckIn: true,
    autoSwitchAccount: true,
    lastPresetId: '',
  },
  sourceFace: null, // { blob, name, url, presetId }
  facePresets: [], // [{ id, name, blob, url }]
  targets: [], // [{ id, file, name, originalUrl, status, savedUrl, savedRelPath, errorMessage }]
  account: {
    key: '',
    loggedIn: false,
    name: '',
    email: '',
    planName: 'free',
    points: 0,
    freePoints: 0,
    claimedPoints: false,
    claimedDays: 0,
    canClaimPoints: 0,
  },
  savedAccounts: [],
  isRunning: false,
  cancelRequested: false,
  hitNeedLogin: false,
  statusLog: 'Sẵn sàng (Chế độ trình duyệt độc lập — không cần máy chủ)',
  runTotalCount: 0,
  runProcessedCount: 0,
  itemDurationMs: [],
};

// Bridge to aifaceswap.io tab via postMessage
let workerWin = null;
let bridgeConnected = false;
const pendingBridgeCalls = new Map();
let bridgeSeq = 1;

function setBridgeUi(connected) {
  bridgeConnected = connected;
  $('bridge-dot').className = `dot ${connected ? 'dot-on' : 'dot-off'}`;
  $('bridge-label').textContent = connected
    ? 'aifaceswap.io: Đã kết nối'
    : 'Kết nối aifaceswap.io';
}

function callBridge(action, payload = {}, timeoutMs = 120000) {
  if (!workerWin || workerWin.closed || !bridgeConnected) {
    return Promise.reject(new Error('Chưa kết nối tab aifaceswap.io'));
  }
  const id = `req_${Date.now()}_${bridgeSeq++}`;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pendingBridgeCalls.delete(id);
      reject(new Error('Tab aifaceswap.io không phản hồi (quá thời gian chờ)'));
    }, timeoutMs);
    pendingBridgeCalls.set(id, { resolve, reject, timer });
    workerWin.postMessage({ __fsBridge: true, id, action, payload }, '*');
  });
}

window.addEventListener('message', (evt) => {
  const data = evt.data;
  if (!data || !data.__fsBridgeReply) return;

  if (data.type === 'HELLO') {
    workerWin = evt.source;
    setBridgeUi(true);
    $('modal-bridge').classList.add('hidden');
    if (data.sync) applyLocalAccountSync(data.sync);
    localState.statusLog = 'Đã kết nối trực tiếp tab aifaceswap.io — sẵn sàng chạy!';
    emitLocalState();
    return;
  }

  if (data.type === 'PROGRESS' && data.progress) {
    localState.statusLog = data.progress;
    emitLocalState();
    return;
  }

  const pending = pendingBridgeCalls.get(data.id);
  if (pending) {
    clearTimeout(pending.timer);
    pendingBridgeCalls.delete(data.id);
    if (data.error) pending.reject(new Error(data.error));
    else pending.resolve(data.result);
  }
});

function buildBridgeScriptCode() {
  const appOrigin = location.origin;
  return `// ==UserScript==
// @name         FaceSwap Auto — GitHub Pages Bridge
// @namespace    https://jayduy29.github.io/My-AI-faceswap/
// @version      1.0.0
// @description  Kết nối trực tiếp tab aifaceswap.io với trang FaceSwap Auto (không cần máy chủ)
// @match        https://aifaceswap.io/*
// @grant        none
// ==/UserScript==

(function () {
  if (window.__FS_BRIDGE_ACTIVE__) {
    if (window.opener) window.opener.postMessage({ __fsBridgeReply: true, type: 'HELLO' }, '*');
    return;
  }
  window.__FS_BRIDGE_ACTIVE__ = true;
  const SAVED_KEY = 'faceswap_auto_saved_accounts_v1';
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  let parentWin = window.opener || null;

  function getStore() {
    return (window.useUserStore && window.pinia) ? window.useUserStore(window.pinia) : null;
  }
  function accountKey(u, tok) {
    const email = (u && u.email ? String(u.email) : '').trim().toLowerCase();
    if (email) return 'email:' + email;
    const uid = u && (u.id ?? u.uid ?? u.user_id);
    if (uid !== undefined && uid !== null && String(uid).trim() !== '') return 'uid:' + String(uid).trim();
    return 'tok:' + String(tok || '').slice(0, 16);
  }
  function loadSaved() {
    try { const a = JSON.parse(localStorage.getItem(SAVED_KEY) || '[]'); return Array.isArray(a) ? a : []; } catch (_) { return []; }
  }
  function writeSaved(l) { try { localStorage.setItem(SAVED_KEY, JSON.stringify(l)); } catch (_) {} }
  function upsertSaved(list, user, token, expired) {
    if (!token) return list;
    const key = accountKey(user, token);
    const idx = list.findIndex((a) => a && (a.key === key || (a.token && a.token === token)));
    const prev = idx >= 0 ? list[idx] : {};
    const entry = {
      key, token,
      name: String((user && user.name) || prev.name || ''),
      email: String((user && user.email) || prev.email || ''),
      planName: String((user && user.plan_name) || prev.planName || 'free') || 'free',
      points: Number((user && user.points) ?? prev.points ?? 0) || 0,
      freePoints: Number((user && user.free_points) ?? prev.freePoints ?? 0) || 0,
      claimedPoints: Boolean(user && user.claimed_points !== undefined ? user.claimed_points : prev.claimedPoints),
      claimedDays: Number((user && user.claimed_days) ?? prev.claimedDays ?? 0) || 0,
      canClaimPoints: Number(prev.canClaimPoints || 0) || 0,
      expired: Boolean(expired),
      updatedAt: Date.now()
    };
    const next = list.filter((_, i) => i !== idx);
    next.unshift(entry);
    return next;
  }
  async function verifyToken(token) {
    try {
      const r = await fetch('/api/account/verify_token', { headers: { Authorization: 'Bearer ' + token, Accept: 'application/json' } });
      const json = await r.json().catch(() => null);
      return { ok: r.ok, status: r.status, json };
    } catch (e) { return { ok: false, status: 0, error: String(e) }; }
  }
  function buildSync(store, token, user, list) {
    const activeKey = token ? accountKey(user, token) : '';
    return {
      active: {
        key: activeKey, loggedIn: Boolean(token),
        name: String((user && user.name) || ''), email: String((user && user.email) || ''),
        planName: String((user && user.plan_name) || 'free') || 'free',
        points: Number((user && user.points) || 0) || 0,
        freePoints: Number((user && user.free_points) || 0) || 0,
        claimedPoints: Boolean(user && user.claimed_points),
        claimedDays: Number((user && user.claimed_days) || 0) || 0,
        canClaimPoints: Number((store && store.canClaimPoints) || 0) || 0
      },
      saved: list.map((a) => ({
        key: String(a.key || ''), name: String(a.name || ''), email: String(a.email || ''),
        planName: String(a.planName || 'free') || 'free',
        points: Number(a.points || 0) || 0, freePoints: Number(a.freePoints || 0) || 0,
        claimedPoints: Boolean(a.claimedPoints), claimedDays: Number(a.claimedDays || 0) || 0,
        canClaimPoints: Number(a.canClaimPoints || 0) || 0,
        isActive: Boolean(token && (a.key === activeKey || a.token === token)),
        expired: Boolean(a.expired)
      }))
    };
  }
  function isVisible(el) {
    if (!el) return false;
    const st = getComputedStyle(el);
    return st.display !== 'none' && st.visibility !== 'hidden';
  }
  function getResultUrl() {
    const w = document.querySelector('.result-wrapper');
    if (!isVisible(w)) return '';
    const link = w.querySelector('a[href*="imgurl="]');
    if (link) {
      try { const u = new URL(link.href).searchParams.get('imgurl'); if (u && u.startsWith('http')) return u; } catch (_) {}
    }
    for (const img of w.querySelectorAll('.el-image img')) {
      const elImg = img.closest('.el-image');
      if (elImg && !isVisible(elImg)) continue;
      if (img.src && img.src.startsWith('http') && !img.src.includes('face_b0736509')) return img.src;
    }
    return '';
  }
  function setFileInput(input, file) {
    const dt = new DataTransfer();
    dt.items.add(file);
    input.files = dt.files;
    input.dispatchEvent(new Event('change', { bubbles: true }));
  }
  function b64ToFile(b64, name, mime) {
    const bin = atob(b64);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    return new File([bytes], name, { type: mime });
  }

  async function handleAction(action, payload) {
    if (action === 'SYNC_ACCOUNT') {
      const store = getStore();
      let token = (store && store.id_token) || (window.CommonHistory && window.CommonHistory.getItem('id_token')) || '';
      let user = (store && store.user) || (window.CommonHistory && window.CommonHistory.getItem('user')) || null;
      let list = loadSaved();
      if (payload.verifyWithServer && token) {
        const r = await verifyToken(token);
        if (r.ok && r.json && r.json.code == 200 && r.json.data) {
          user = r.json.data;
          if (!user.api_token) user.api_token = token;
          if (store && typeof store.onSignIn === 'function') store.onSignIn(r.json, 'verify_token');
          list = upsertSaved(list, user, token, false);
          writeSaved(list);
        }
      } else if (token) {
        list = upsertSaved(list, user, token, false);
        writeSaved(list);
      }
      return buildSync(store, token, user, list);
    }

    if (action === 'CHECK_ALL') {
      const store = getStore();
      const token = (store && store.id_token) || (window.CommonHistory && window.CommonHistory.getItem('id_token')) || '';
      let user = (store && store.user) || (window.CommonHistory && window.CommonHistory.getItem('user')) || null;
      let list = loadSaved();
      if (token) list = upsertSaved(list, user, token, false);
      for (const acc of list) {
        if (!acc.token) continue;
        const r = await verifyToken(acc.token);
        if (r.ok && r.json && r.json.code == 200 && r.json.data) {
          const d = r.json.data;
          acc.name = String(d.name || acc.name || '');
          acc.email = String(d.email || acc.email || '');
          acc.points = Number(d.points ?? 0) || 0;
          acc.freePoints = Number(d.free_points ?? 0) || 0;
          acc.claimedPoints = Boolean(d.claimed_points);
          acc.expired = false;
        } else if (r.status === 401) {
          acc.expired = true;
        }
      }
      writeSaved(list);
      return buildSync(store, token, user, list);
    }

    if (action === 'SWITCH_ACCOUNT') {
      const store = getStore();
      let list = loadSaved();
      const acc = list.find((a) => a.key === payload.key);
      if (!acc || !acc.token) return { ok: false, message: 'Không tìm thấy tài khoản đã lưu.' };
      const r = await verifyToken(acc.token);
      if (!r.ok || !r.json || r.json.code != 200 || !r.json.data) {
        if (r.status === 401) { acc.expired = true; writeSaved(list); }
        return { ok: false, message: 'Phiên tài khoản đã hết hạn.' };
      }
      const d = r.json.data;
      if (!d.api_token) d.api_token = acc.token;
      if (store && typeof store.onSignIn === 'function') store.onSignIn(r.json, 'verify_token');
      else if (window.CommonHistory) {
        window.CommonHistory.setItem('id_token', d.api_token);
        window.CommonHistory.setItem('user', d);
      }
      list = upsertSaved(list, d, d.api_token, false);
      writeSaved(list);
      return { ok: true, message: 'Đã chuyển tài khoản', sync: buildSync(getStore(), d.api_token, d, list) };
    }

    if (action === 'CLAIM_CREDITS') {
      if (!window.MYGLOBAL || !window.MYGLOBAL.verify_axios) return { ok: false, message: 'Trang chưa sẵn sàng' };
      const r = await window.MYGLOBAL.verify_axios({ url: '/api/profile/claim_points', method: 'post' });
      return { ok: Boolean(r && r.code == 200), message: (r && r.message) || 'Đã điểm danh' };
    }

    if (action === 'LOGIN_EMAIL') {
      if (!window.MYGLOBAL || !window.MYGLOBAL.verify_axios) return { ok: false, message: 'Trang chưa sẵn sàng' };
      const r = await window.MYGLOBAL.verify_axios({ url: '/api/account/login', method: 'post', data: payload });
      if (r && r.code == 200 && r.data) {
        const store = getStore();
        if (store && typeof store.onSignIn === 'function') store.onSignIn(r, 'email');
        const tok = r.data.api_token || (store && store.id_token) || '';
        const list = upsertSaved(loadSaved(), r.data, tok, false);
        writeSaved(list);
        return { ok: true, message: 'Đăng nhập thành công!', sync: buildSync(getStore(), tok, r.data, list) };
      }
      return { ok: false, message: (r && r.message) || 'Sai email hoặc mật khẩu' };
    }

    if (action === 'LOGOUT') {
      const store = getStore();
      if (store && typeof store.onSignOut === 'function') store.onSignOut();
      if (window.CommonHistory) {
        window.CommonHistory.removeItem('id_token');
        window.CommonHistory.removeItem('user');
      }
      return buildSync(getStore(), '', null, loadSaved());
    }

    if (action === 'REMOVE_ACCOUNT') {
      const list = loadSaved().filter((a) => a.key !== payload.key);
      writeSaved(list);
      const store = getStore();
      const tok = (store && store.id_token) || '';
      const u = (store && store.user) || null;
      return buildSync(store, tok, u, list);
    }

    if (action === 'START_SWAP') {
      const targetInput = document.querySelector('#sourceImage input[type="file"]') || document.querySelectorAll('#faceswap input[type="file"]')[0];
      const faceInput = document.querySelector('#faceImage input[type="file"]') || document.querySelectorAll('#faceswap input[type="file"]')[1];
      if (!targetInput || !faceInput) return { ok: false, code: 'NO_INPUTS', message: 'Không tìm thấy ô chọn ảnh' };
      const oldSwal = document.querySelector('.swal2-container .swal2-confirm');
      if (oldSwal && isVisible(oldSwal)) { oldSwal.click(); await sleep(250); }
      const prevUrl = getResultUrl();
      const clearSrc = document.querySelector('#sourceImage .badge-danger');
      if (clearSrc && isVisible(clearSrc)) { clearSrc.click(); await sleep(250); }
      setFileInput(targetInput, b64ToFile(payload.targetB64, payload.targetName, payload.targetMime));
      for (let k = 0; k < 32; k++) { if (document.getElementById('source-Image')) break; await sleep(250); }
      if (payload.forceUploadSource || !document.getElementById('face-Image')) {
        if (!payload.sourceB64) return { ok: false, code: 'NEED_SOURCE_REUPLOAD', message: 'Cần nạp lại mặt gốc' };
        const clearFace = document.querySelector('#faceImage .badge-danger');
        if (clearFace && isVisible(clearFace)) { clearFace.click(); await sleep(250); }
        setFileInput(faceInput, b64ToFile(payload.sourceB64, payload.sourceName, payload.sourceMime));
        for (let k = 0; k < 32; k++) { if (document.getElementById('face-Image')) break; await sleep(250); }
      }
      const boxes = document.querySelectorAll('#tooltip-container input.safe-notice-checkbox');
      for (const b of boxes) { if (!b.checked) { b.click(); await sleep(150); } }
      const root = document.getElementById('faceswap') || document;
      const btn = Array.from(root.querySelectorAll('button')).find((b) => (b.innerText || '').toLowerCase().includes('swap'));
      if (!btn || btn.disabled) return { ok: false, code: 'NO_BUTTON', message: 'Nút Start chưa sẵn sàng' };
      btn.click();
      return { ok: true, prevUrl };
    }

    if (action === 'POLL_SWAP') {
      const priceModal = document.getElementById('price-modal');
      if (priceModal && priceModal.classList.contains('show') && isVisible(priceModal)) return { status: 'OUT_OF_CREDITS' };
      const loginModal = document.getElementById('login-modal');
      if (loginModal && loginModal.classList.contains('show') && isVisible(loginModal)) return { status: 'NEED_LOGIN' };
      const swal = document.querySelector('.swal2-container .swal2-popup');
      if (isVisible(swal)) {
        const text = ((swal.querySelector('.swal2-title')?.innerText || '') + ' ' + (swal.querySelector('.swal2-html-container')?.innerText || '')).toLowerCase();
        const confirmBtn = swal.querySelector('.swal2-confirm');
        const isLoggedIn = Boolean((getStore() && getStore().id_token) || (window.CommonHistory && window.CommonHistory.getItem('id_token')));
        if (isLoggedIn && text.includes('consume your credits') && payload.autoConfirmCredits && confirmBtn) {
          confirmBtn.click();
          return { status: 'RUNNING', progress: 'Đang dùng credits...' };
        }
        if (text.includes('insufficient') || text.includes('buy credit')) return { status: 'OUT_OF_CREDITS' };
        if (text.includes('daily limit') || text.includes('free quota') || text.includes('sign in')) return { status: isLoggedIn ? 'OUT_OF_CREDITS' : 'NEED_LOGIN' };
        if (text.includes('overloaded')) return { status: 'OVERLOADED' };
        return { status: 'ERROR', message: text };
      }
      const found = getResultUrl();
      if (found) return { status: 'RESULT_VISIBLE', url: found, isNew: found !== payload.prevUrl };
      const p = document.querySelector('#faceswap p.text-center');
      return { status: 'RUNNING', wrapperVisible: isVisible(document.querySelector('.result-wrapper')), progress: p ? p.innerText.trim() : '' };
    }

    if (action === 'FETCH_IMAGE_B64') {
      const r = await fetch(payload.url);
      const blob = await r.blob();
      const buf = new Uint8Array(await blob.arrayBuffer());
      let bin = '';
      for (let i = 0; i < buf.length; i += 8192) bin += String.fromCharCode(...buf.subarray(i, i + 8192));
      return { b64: btoa(bin), mime: blob.type || 'image/jpeg' };
    }
    return { ok: false, message: 'Unknown action' };
  }

  window.addEventListener('message', async (evt) => {
    const d = evt.data;
    if (!d || !d.__fsBridge) return;
    parentWin = evt.source;
    try {
      const result = await handleAction(d.action, d.payload || {});
      parentWin.postMessage({ __fsBridgeReply: true, id: d.id, result }, '*');
    } catch (err) {
      parentWin.postMessage({ __fsBridgeReply: true, id: d.id, error: String(err) }, '*');
    }
  });

  if (parentWin) {
    parentWin.postMessage({ __fsBridgeReply: true, type: 'HELLO' }, '*');
  }
  console.log('[FaceSwap Auto Bridge] Đã kết nối với ${appOrigin}');
})();
`;
}

function effectiveLocalSubfolder() {
  if (localState.prefs.folderMode === 'byDate') {
    const now = new Date();
    return `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
  }
  if (localState.prefs.folderMode === 'custom') {
    return sanitizeFolderName(localState.prefs.customFolderName);
  }
  return '';
}

function effectiveLocalAlbumDisplay() {
  const sub = effectiveLocalSubfolder();
  return sub ? `${ALBUM_NAME}/${sub}` : ALBUM_NAME;
}

function formatLocalEta() {
  if (localState.runTotalCount <= 0) return '';
  const rem = Math.max(0, localState.runTotalCount - localState.runProcessedCount);
  if (rem === 0) return 'Sắp xong';
  if (localState.itemDurationMs.length === 0) return 'Đang ước tính...';
  const avg = localState.itemDurationMs.reduce((a, b) => a + b, 0) / localState.itemDurationMs.length;
  const sec = Math.max(1, Math.round((avg * rem) / 1000));
  if (sec < 60) return `Còn ~${sec}s`;
  const m = Math.floor(sec / 60);
  const s = sec % 60;
  return s === 0 ? `Còn ~${m}p` : `Còn ~${m}p ${s}s`;
}

function buildLocalPublicState() {
  return {
    prefs: localState.prefs,
    albumDisplay: effectiveLocalAlbumDisplay(),
    sourceFace: localState.sourceFace
      ? {
          name: localState.sourceFace.name,
          presetId: localState.sourceFace.presetId || null,
          url: localState.sourceFace.url,
        }
      : null,
    facePresets: localState.facePresets.map((p) => ({
      id: p.id,
      name: p.name,
      url: p.url,
    })),
    targets: localState.targets.map((t) => ({
      id: t.id,
      name: t.name,
      status: t.status,
      originalUrl: t.originalUrl,
      savedUrl: t.savedUrl || null,
      savedRelPath: t.savedRelPath || null,
      errorMessage: t.errorMessage || null,
    })),
    account: localState.account,
    savedAccounts: localState.savedAccounts,
    isRunning: localState.isRunning,
    hitNeedLogin: localState.hitNeedLogin,
    statusLog: localState.statusLog,
    completedCount: localState.targets.filter((t) => t.status === 'done').length,
    errorCount: localState.targets.filter((t) => t.status === 'error').length,
    runTotalCount: localState.runTotalCount,
    runProcessedCount: localState.runProcessedCount,
    eta: localState.isRunning ? formatLocalEta() : '',
  };
}

function emitLocalState() {
  renderState(buildLocalPublicState());
}

function applyLocalAccountSync(sync) {
  if (!sync) return;
  if (sync.active) localState.account = { ...localState.account, ...sync.active };
  if (Array.isArray(sync.saved)) localState.savedAccounts = sync.saved;
  emitLocalState();
}

function blobToBase64(blob) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => {
      const s = String(reader.result || '');
      const idx = s.indexOf(',');
      resolve(idx >= 0 ? s.slice(idx + 1) : s);
    };
    reader.onerror = () => reject(reader.error);
    reader.readAsDataURL(blob);
  });
}

function base64ToBlob(b64, mime = 'image/jpeg') {
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return new Blob([bytes], { type: mime });
}

async function initStandalone() {
  $('btn-bridge').classList.remove('hidden');
  setBridgeUi(false);

  try {
    const raw = JSON.parse(localStorage.getItem(PREFS_LS_KEY) || '{}');
    localState.prefs = { ...localState.prefs, ...raw };
  } catch (_) {}

  try {
    const savedPresets = await idbGetAll('presets');
    localState.facePresets = savedPresets
      .sort((a, b) => (b.createdAt || 0) - (a.createdAt || 0))
      .map((p) => ({
        id: p.id,
        name: p.name,
        blob: p.blob,
        url: URL.createObjectURL(p.blob),
      }));
    if (localState.prefs.lastPresetId) {
      const found = localState.facePresets.find((p) => p.id === localState.prefs.lastPresetId);
      if (found) {
        localState.sourceFace = {
          blob: found.blob,
          name: found.name,
          url: found.url,
          presetId: found.id,
        };
      }
    }
  } catch (_) {}

  emitLocalState();
  await loadGallery();
}

async function runStandaloneBatch(retryErrorsOnly = false) {
  if (localState.isRunning || !localState.sourceFace || localState.targets.length === 0) return;

  if (!bridgeConnected || !workerWin || workerWin.closed) {
    setBridgeUi(false);
    $('modal-bridge').classList.remove('hidden');
    return;
  }

  const indicesToRun = [];
  if (retryErrorsOnly) {
    localState.targets.forEach((t, idx) => {
      if (t.status === 'error') {
        t.status = 'waiting';
        t.errorMessage = null;
        indicesToRun.push(idx);
      }
    });
  } else {
    const allDone = localState.targets.every((t) => t.status === 'done');
    if (allDone) {
      localState.targets.forEach((t) => {
        t.status = 'waiting';
        t.savedUrl = null;
        t.savedRelPath = null;
        t.errorMessage = null;
      });
    }
    localState.targets.forEach((t, idx) => {
      if (t.status !== 'done') indicesToRun.push(idx);
    });
  }
  if (indicesToRun.length === 0) return;

  localState.isRunning = true;
  localState.cancelRequested = false;
  localState.runTotalCount = indicesToRun.length;
  localState.runProcessedCount = 0;
  localState.itemDurationMs = [];
  localState.statusLog = 'Đang chuẩn bị ảnh khuôn mặt gốc...';
  emitLocalState();

  const sourceB64 = await blobToBase64(localState.sourceFace.blob);
  const sourceMime = localState.sourceFace.blob.type || 'image/jpeg';
  let needSourceUpload = true;
  let hitLimit = false;
  const exhaustedKeys = new Set();
  const pendingSaves = [];

  const downloadAndSave = async (idx, url, itemStart) => {
    try {
      let blob;
      try {
        const resp = await fetch(url);
        if (resp.ok) blob = await resp.blob();
      } catch (_) {}
      if (!blob) {
        const fetched = await callBridge('FETCH_IMAGE_B64', { url });
        blob = base64ToBlob(fetched.b64, fetched.mime);
      }
      const folder = effectiveLocalSubfolder();
      const ext = (blob.type || '').includes('png') ? 'png' : 'jpg';
      const name = `faceswap_${Date.now()}_${idx + 1}.${ext}`;
      const relPath = folder ? `${folder}/${name}` : name;
      await idbPut('gallery', { relPath, name, folder, blob, mtimeMs: Date.now() });
      const objUrl = URL.createObjectURL(blob);
      localState.targets[idx].savedUrl = objUrl;
      localState.targets[idx].savedRelPath = relPath;
      localState.targets[idx].status = 'done';
      localState.itemDurationMs.push(Date.now() - itemStart);
      localState.runProcessedCount++;
      emitLocalState();
    } catch (e) {
      localState.targets[idx].status = 'error';
      localState.targets[idx].errorMessage = `Lỗi tải ảnh: ${e.message}`;
      localState.runProcessedCount++;
      emitLocalState();
    }
  };

  try {
    let prefetched = null;
    let prefetchedIdx = -1;
    let lastSwapDoneAt = 0;
    const maxAttempts = localState.prefs.autoRetry ? 3 : 1;

    for (let pos = 0; pos < indicesToRun.length; pos++) {
      const i = indicesToRun[pos];
      if (localState.cancelRequested) break;
      const itemStart = Date.now();
      localState.targets[i].status = 'processing';
      localState.targets[i].errorMessage = null;
      emitLocalState();

      let itemDispatched = false;
      let finalErr = null;

      for (let attempt = 0; attempt < maxAttempts; attempt++) {
        if (localState.cancelRequested) break;
        if (lastSwapDoneAt > 0) {
          const elapsed = Date.now() - lastSwapDoneAt;
          if (elapsed < 2500) {
            await new Promise((r) => setTimeout(r, 2500 - elapsed));
            if (localState.cancelRequested) break;
          }
        }

        localState.statusLog = `Đang nạp ảnh ${i + 1}/${localState.targets.length}...`;
        emitLocalState();

        const targetB64 =
          prefetchedIdx === i && prefetched
            ? await prefetched
            : await blobToBase64(localState.targets[i].file);
        prefetched = null;
        prefetchedIdx = -1;

        const startRes = await callBridge('START_SWAP', {
          targetB64,
          targetName: `target_${i}_${Date.now()}.jpg`,
          targetMime: localState.targets[i].file.type || 'image/jpeg',
          sourceB64: needSourceUpload ? sourceB64 : '',
          sourceName: `source_${Date.now()}.jpg`,
          sourceMime,
          forceUploadSource: needSourceUpload,
        });

        if (!startRes || !startRes.ok) {
          if (startRes && startRes.code === 'NEED_SOURCE_REUPLOAD') {
            needSourceUpload = true;
            attempt--;
            continue;
          }
          finalErr = startRes?.message || 'Lỗi nạp ảnh';
          if (attempt + 1 < maxAttempts) {
            await new Promise((r) => setTimeout(r, 4000));
            continue;
          }
          break;
        }

        needSourceUpload = false;
        if (pos + 1 < indicesToRun.length) {
          const nextIdx = indicesToRun[pos + 1];
          prefetchedIdx = nextIdx;
          prefetched = blobToBase64(localState.targets[nextIdx].file);
        }

        localState.statusLog = `AI đang xử lý ảnh ${i + 1}/${localState.targets.length}...`;
        emitLocalState();

        const prevUrl = startRes.prevUrl || '';
        let sawTransition = !prevUrl;
        let resultUrl = null;
        let errMsg = null;
        let retryDelaySec = 0;

        for (let sec = 0; sec < 90; sec++) {
          await new Promise((r) => setTimeout(r, 1000));
          if (localState.cancelRequested) break;
          const poll = await callBridge('POLL_SWAP', {
            prevUrl,
            autoConfirmCredits: localState.prefs.autoUseCredits,
          });
          const st = poll?.status || 'RUNNING';
          if (st === 'RESULT_VISIBLE' && poll.url && (poll.isNew || sawTransition)) {
            resultUrl = poll.url;
            break;
          }
          if (st === 'OUT_OF_CREDITS' || st === 'NEED_LOGIN') {
            if (localState.prefs.autoSwitchAccount && localState.savedAccounts.length > 0) {
              if (localState.account.key) exhaustedKeys.add(localState.account.key);
              const syncAll = await callBridge('CHECK_ALL');
              applyLocalAccountSync(syncAll);
              const cand = localState.savedAccounts.find(
                (a) => !a.expired && !exhaustedKeys.has(a.key) && (a.points + a.freePoints > 0 || !a.claimedPoints)
              );
              if (cand) {
                const sw = await callBridge('SWITCH_ACCOUNT', { key: cand.key });
                if (sw && sw.ok) {
                  if (sw.sync) applyLocalAccountSync(sw.sync);
                  needSourceUpload = true;
                  errMsg = '__RETRY_SWITCHED__';
                  break;
                }
              }
            }
            hitLimit = true;
            errMsg = st === 'NEED_LOGIN' ? 'Hết lượt khách miễn phí — hãy đăng nhập.' : 'Hết credits.';
            break;
          }
          if (st === 'PAGE_EXPIRED' || st === 'REQUEST_REPEATED' || st === 'OVERLOADED') {
            errMsg = poll.message || st;
            retryDelaySec = st === 'PAGE_EXPIRED' ? 4 : 7;
            needSourceUpload = true;
            break;
          }
          if (st === 'ERROR') {
            errMsg = poll.message || 'Lỗi từ aifaceswap.io';
            retryDelaySec = 4;
            break;
          }
          if (poll?.wrapperVisible === false) sawTransition = true;
          if (poll?.progress) {
            localState.statusLog = `Ảnh ${i + 1}/${localState.targets.length}: ${poll.progress}`;
            emitLocalState();
          }
        }

        if (localState.cancelRequested) break;
        if (errMsg === '__RETRY_SWITCHED__') {
          attempt--;
          continue;
        }
        if (resultUrl) {
          lastSwapDoneAt = Date.now();
          if (pendingSaves.length >= 3) await pendingSaves.shift();
          pendingSaves.push(downloadAndSave(i, resultUrl, itemStart));
          itemDispatched = true;
          break;
        }
        finalErr = errMsg || 'Quá thời gian chờ (90s)';
        if (hitLimit) break;
        if (retryDelaySec > 0 && attempt + 1 < maxAttempts) {
          localState.statusLog = `${finalErr} — thử lại sau ${retryDelaySec}s...`;
          emitLocalState();
          await new Promise((r) => setTimeout(r, retryDelaySec * 1000));
          continue;
        }
        break;
      }

      if (localState.cancelRequested) break;
      if (!itemDispatched) {
        localState.targets[i].status = 'error';
        localState.targets[i].errorMessage = finalErr || 'Lỗi không rõ';
        localState.statusLog = localState.targets[i].errorMessage;
        localState.runProcessedCount++;
        emitLocalState();
        if (hitLimit) break;
      }
    }

    if (pendingSaves.length > 0) {
      localState.statusLog = `Đang hoàn tất tải & lưu ${pendingSaves.length} ảnh cuối...`;
      emitLocalState();
      await Promise.all(pendingSaves);
    }
  } catch (e) {
    localState.statusLog = `Lỗi: ${e.message}`;
  } finally {
    localState.isRunning = false;
    const done = localState.targets.filter((t) => t.status === 'done').length;
    if (!hitLimit && !localState.statusLog.startsWith('Lỗi:')) {
      localState.statusLog = localState.cancelRequested
        ? `Đã dừng (${done}/${localState.targets.length} ảnh)`
        : `Hoàn tất ${done}/${localState.targets.length} ảnh`;
    }
    emitLocalState();
    await loadGallery();
  }
}

// ===========================================================================
// SERVER MODE API HELPER (used automatically when running node server.js)
// ===========================================================================
async function api(url, opts = {}) {
  const res = await fetch(url, opts);
  const data = await res.json().catch(() => ({}));
  if (!res.ok && !data.message && !data.error) {
    throw new Error(`HTTP ${res.status}`);
  }
  return data;
}

// ===========================================================================
// SHARED RENDERING (Identical UI for both Standalone & Local Server)
// ===========================================================================
function renderState(st) {
  appState = st;
  const prefs = st.prefs || {};
  const hasLimit = prefs.maxBatchLimit > 0;

  const acc = st.account || {};
  const totalCredits = (acc.points || 0) + (acc.freePoints || 0);
  $('account-chip-label').textContent = acc.loggedIn
    ? `${acc.name || acc.email || 'Tài khoản'} (${totalCredits} cr)`
    : 'Đăng nhập';

  if (st.sourceFace && st.sourceFace.url) {
    $('face-preview').src = st.sourceFace.url;
    $('face-preview').classList.remove('hidden');
    $('face-placeholder').classList.add('hidden');
    $('btn-save-preset').disabled = st.isRunning;
  } else {
    $('face-preview').classList.add('hidden');
    $('face-placeholder').classList.remove('hidden');
    $('btn-save-preset').disabled = true;
  }

  const presets = st.facePresets || [];
  if (presets.length > 0) {
    $('presets-wrap').classList.remove('hidden');
    const list = $('presets-list');
    list.innerHTML = '';
    presets.forEach((p) => {
      const chip = document.createElement('div');
      chip.className = `preset-chip ${st.sourceFace?.presetId === p.id ? 'active' : ''}`;
      chip.innerHTML = `<img src="${p.url}" alt="" /><span>${escapeHtml(p.name)}</span>`;
      chip.onclick = () => !st.isRunning && selectPreset(p.id);

      const del = document.createElement('button');
      del.className = 'preset-del';
      del.textContent = '✕';
      del.title = 'Xóa mẫu';
      del.onclick = (e) => {
        e.stopPropagation();
        if (!st.isRunning) deletePreset(p.id);
      };
      chip.appendChild(del);
      list.appendChild(chip);
    });
  } else {
    $('presets-wrap').classList.add('hidden');
  }

  $('status-log').textContent = st.statusLog || 'Sẵn sàng';
  if (st.isRunning && st.eta) {
    $('status-eta').textContent = st.eta;
    $('status-eta').classList.remove('hidden');
  } else {
    $('status-eta').classList.add('hidden');
  }
  const pct =
    st.runTotalCount > 0
      ? Math.min(100, Math.round((st.runProcessedCount / st.runTotalCount) * 100))
      : st.targets.length > 0
      ? Math.round((st.completedCount / st.targets.length) * 100)
      : 0;
  $('progress-fill').style.width = `${pct}%`;

  const canStart = Boolean(st.sourceFace && st.targets.length > 0 && !st.isRunning);
  $('btn-start').disabled = !canStart;
  $('btn-start').classList.toggle('hidden', st.isRunning);
  $('btn-stop').classList.toggle('hidden', !st.isRunning);
  $('btn-retry-errors').classList.toggle('hidden', st.isRunning || st.errorCount === 0);
  $('batch-done-count').textContent = st.completedCount || 0;
  $('btn-download-batch').classList.toggle('hidden', st.isRunning || !st.completedCount);

  const limitLabel = hasLimit ? `${st.targets.length}/${prefs.maxBatchLimit}` : `${st.targets.length}`;
  $('target-count-label').textContent = limitLabel;
  $('album-display').textContent = st.albumDisplay || 'AIFaceSwap_Auto';
  $('btn-clear-targets').classList.toggle('hidden', st.targets.length === 0 || st.isRunning);
  $('lbl-append-targets').classList.toggle(
    'hidden',
    st.targets.length === 0 || st.isRunning || (hasLimit && st.targets.length >= prefs.maxBatchLimit)
  );

  if (st.targets.length === 0) {
    $('targets-empty').classList.remove('hidden');
    $('targets-grid').classList.add('hidden');
  } else {
    $('targets-empty').classList.add('hidden');
    $('targets-grid').classList.remove('hidden');
    const grid = $('targets-grid');
    grid.innerHTML = '';
    st.targets.forEach((t, idx) => {
      const card = document.createElement('div');
      card.className = 'thumb-card';
      const imgSrc = t.status === 'done' && t.savedUrl ? t.savedUrl : t.originalUrl;
      card.innerHTML = `<img src="${imgSrc}" loading="lazy" alt="" />`;

      if (t.status === 'done' && t.savedUrl) {
        const badge = document.createElement('div');
        badge.className = 'badge-done';
        badge.textContent = '✓';
        card.appendChild(badge);

        const dl = document.createElement('button');
        dl.className = 'badge-download';
        dl.textContent = '⬇';
        dl.title = `Tải ảnh #${idx + 1} (tên file không trùng)`;
        dl.onclick = (e) => {
          e.stopPropagation();
          downloadSingleResult({
            url: t.savedUrl,
            relPath: t.savedRelPath,
            idx: idx + 1,
          });
        };
        card.appendChild(dl);

        card.onclick = () =>
          openPreview(t.savedUrl, t.originalUrl, `Ảnh kết quả #${idx + 1}`, {
            relPath: t.savedRelPath,
            idx: idx + 1,
          });
      } else {
        const ov = document.createElement('div');
        ov.className = `thumb-overlay ${t.status === 'error' ? 'badge-error' : ''}`;
        ov.textContent =
          t.status === 'processing' ? 'Đang ghép...' : t.status === 'error' ? 'Lỗi' : 'Chờ';
        card.appendChild(ov);
        if (t.status === 'error' && t.errorMessage) {
          card.onclick = () => alert(`Chi tiết lỗi ảnh #${idx + 1}:\n${t.errorMessage}`);
        }
      }

      if (!st.isRunning) {
        const rm = document.createElement('button');
        rm.className = 'badge-remove';
        rm.textContent = '✕';
        rm.onclick = (e) => {
          e.stopPropagation();
          removeTarget(t.id);
        };
        card.appendChild(rm);
      }
      grid.appendChild(card);
    });
  }

  renderSettingsModal(st);
  renderAccountModal(st);
}

function renderSettingsModal(st) {
  const prefs = st.prefs || {};
  document.querySelectorAll('#limit-chips .chip').forEach((btn) => {
    btn.classList.toggle('active', Number(btn.dataset.limit) === Number(prefs.maxBatchLimit));
  });
  const activeConc = Number(prefs.concurrency || 3);
  document.querySelectorAll('#concurrency-chips .chip').forEach((btn) => {
    btn.classList.toggle('active', Number(btn.dataset.concurrency) === activeConc);
  });
  document.querySelectorAll('#folder-chips .chip').forEach((btn) => {
    btn.classList.toggle('active', btn.dataset.folder === prefs.folderMode);
  });
  $('pref-auto-retry').checked = Boolean(prefs.autoRetry);
  const customInput = $('pref-custom-folder');
  customInput.classList.toggle('hidden', prefs.folderMode !== 'custom');
  if (document.activeElement !== customInput) {
    customInput.value = prefs.customFolderName || '';
  }
  $('settings-folder-preview').textContent = st.albumDisplay || 'AIFaceSwap_Auto';
}

function renderAccountModal(st) {
  const acc = st.account || {};
  const prefs = st.prefs || {};
  const totalCredits = (acc.points || 0) + (acc.freePoints || 0);

  if (acc.loggedIn) {
    $('account-summary').innerHTML = `
      <strong>${escapeHtml(acc.name || acc.email || 'Tài khoản')}</strong>
      ${acc.email ? `<div style="color:#9ca3af">${escapeHtml(acc.email)}</div>` : ''}
      <div>Gói: <b>${escapeHtml(acc.planName)}</b> • Credits: <b>${totalCredits}</b> (Trả phí: ${acc.points}, Miễn phí: ${acc.freePoints})</div>
    `;
    $('btn-acc-logout').classList.remove('hidden');
    $('btn-acc-claim').classList.toggle('hidden', acc.claimedPoints || acc.canClaimPoints <= 0);
    $('btn-acc-claim').textContent = `Nhận +${acc.canClaimPoints} điểm hôm nay`;
  } else {
    $('account-summary').textContent = 'Chưa đăng nhập tài khoản aifaceswap.io';
    $('btn-acc-logout').classList.add('hidden');
    $('btn-acc-claim').classList.add('hidden');
  }

  $('pref-auto-credits').checked = Boolean(prefs.autoUseCredits);
  $('pref-auto-checkin').checked = Boolean(prefs.autoDailyCheckIn);
  $('pref-auto-switch').checked = Boolean(prefs.autoSwitchAccount);

  const list = $('saved-accounts-list');
  const saved = st.savedAccounts || [];
  if (saved.length === 0) {
    list.innerHTML = '<div style="color:#9ca3af;font-size:12px">Chưa có tài khoản đã lưu</div>';
    return;
  }
  list.innerHTML = '';
  saved.forEach((a) => {
    const row = document.createElement('div');
    row.className = `saved-acc-item ${a.isActive ? 'active' : ''}`;
    const total = (a.points || 0) + (a.freePoints || 0);
    row.innerHTML = `
      <div>
        <div><b>${escapeHtml(a.name || a.email || a.key)}</b> ${a.isActive ? '• Đang dùng' : ''} ${a.expired ? '• Hết hạn' : ''}</div>
        <div style="color:#9ca3af;font-size:12px">${total} credits${!a.claimedPoints && a.canClaimPoints > 0 ? ` (+${a.canClaimPoints} có thể nhận)` : ''}</div>
      </div>
    `;
    const actions = document.createElement('div');
    actions.className = 'row-gap';
    if (!a.isActive) {
      const sw = document.createElement('button');
      sw.className = 'btn-secondary';
      sw.textContent = 'Chuyển';
      sw.disabled = st.isRunning;
      sw.onclick = async () => {
        showAccMsg('Đang chuyển tài khoản...');
        try {
          const r = isStandaloneMode
            ? await callBridge('SWITCH_ACCOUNT', { key: a.key })
            : await api('/api/account/switch', {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({ key: a.key }),
              });
          if (isStandaloneMode && r.sync) applyLocalAccountSync(r.sync);
          showAccMsg(r.message || (r.ok ? 'Đã chuyển tài khoản' : 'Lỗi'));
        } catch (e) {
          showAccMsg(e.message);
        }
      };
      actions.appendChild(sw);
    }
    const del = document.createElement('button');
    del.className = 'btn-text danger';
    del.textContent = 'Xóa';
    del.onclick = async () => {
      if (isStandaloneMode) {
        const sync = await callBridge('REMOVE_ACCOUNT', { key: a.key }).catch(() => null);
        if (sync) applyLocalAccountSync(sync);
      } else {
        await api(`/api/account/${encodeURIComponent(a.key)}`, { method: 'DELETE' });
      }
    };
    actions.appendChild(del);
    row.appendChild(actions);
    list.appendChild(row);
  });
}

function showAccMsg(msg) {
  const el = $('account-msg');
  el.textContent = msg;
  el.classList.remove('hidden');
}

// ===========================================================================
// UNIFIED ACTIONS (Standalone vs Local Server)
// ===========================================================================
async function compressImageFile(file, maxDim = 1600, quality = 0.88) {
  if (!file || !file.type || !file.type.startsWith('image/')) return file;
  try {
    const bitmap = await createImageBitmap(file);
    let { width, height } = bitmap;
    if (width <= maxDim && height <= maxDim && file.size <= 900 * 1024) {
      bitmap.close();
      return file;
    }
    const scale = Math.min(1, maxDim / Math.max(width, height));
    const targetW = Math.max(1, Math.round(width * scale));
    const targetH = Math.max(1, Math.round(height * scale));
    const canvas = document.createElement('canvas');
    canvas.width = targetW;
    canvas.height = targetH;
    const ctx = canvas.getContext('2d');
    ctx.drawImage(bitmap, 0, 0, targetW, targetH);
    bitmap.close();
    const blob = await new Promise((resolve) =>
      canvas.toBlob(resolve, 'image/jpeg', quality)
    );
    if (!blob || blob.size === 0) return file;
    const baseName = (file.name || 'image').replace(/\.[^.]+$/, '');
    return new File([blob], `${baseName}.jpg`, { type: 'image/jpeg' });
  } catch (_) {
    return file;
  }
}

async function uploadFaceFile(file) {
  if (!file) return;
  const compressed = await compressImageFile(file);
  if (isStandaloneMode) {
    if (localState.isRunning) return;
    if (localState.sourceFace && !localState.sourceFace.presetId) {
      URL.revokeObjectURL(localState.sourceFace.url);
    }
    localState.sourceFace = {
      blob: compressed,
      name: compressed.name || 'source.jpg',
      url: URL.createObjectURL(compressed),
      presetId: null,
    };
    localState.prefs.lastPresetId = '';
    localStorage.setItem(PREFS_LS_KEY, JSON.stringify(localState.prefs));
    emitLocalState();
    return;
  }
  const fd = new FormData();
  fd.append('face', compressed);
  await api('/api/source-face', { method: 'POST', body: fd });
}

async function saveCurrentPreset() {
  const name = prompt('Đặt tên khuôn mặt mẫu:', `Mẫu #${(appState?.facePresets?.length || 0) + 1}`);
  if (name === null) return;
  const cleanName = name.trim() || `Mẫu #${(appState?.facePresets?.length || 0) + 1}`;
  if (isStandaloneMode) {
    if (!localState.sourceFace) return;
    const id = `preset_${Date.now()}`;
    const blob = localState.sourceFace.blob;
    await idbPut('presets', { id, name: cleanName, blob, createdAt: Date.now() });
    const url = URL.createObjectURL(blob);
    localState.facePresets = [{ id, name: cleanName, blob, url }, ...localState.facePresets];
    localState.sourceFace = { blob, name: cleanName, url, presetId: id };
    localState.prefs.lastPresetId = id;
    localStorage.setItem(PREFS_LS_KEY, JSON.stringify(localState.prefs));
    emitLocalState();
    return;
  }
  await api('/api/presets', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ name: cleanName }),
  });
}

async function selectPreset(id) {
  if (isStandaloneMode) {
    const p = localState.facePresets.find((x) => x.id === id);
    if (!p) return;
    localState.sourceFace = { blob: p.blob, name: p.name, url: p.url, presetId: p.id };
    localState.prefs.lastPresetId = p.id;
    localStorage.setItem(PREFS_LS_KEY, JSON.stringify(localState.prefs));
    emitLocalState();
    return;
  }
  await api(`/api/presets/${id}/select`, { method: 'POST' });
}

async function deletePreset(id) {
  if (isStandaloneMode) {
    const found = localState.facePresets.find((x) => x.id === id);
    if (found) URL.revokeObjectURL(found.url);
    localState.facePresets = localState.facePresets.filter((x) => x.id !== id);
    if (localState.sourceFace?.presetId === id) {
      localState.sourceFace.presetId = null;
      localState.prefs.lastPresetId = '';
      localStorage.setItem(PREFS_LS_KEY, JSON.stringify(localState.prefs));
    }
    await idbDelete('presets', id);
    emitLocalState();
    return;
  }
  await api(`/api/presets/${id}`, { method: 'DELETE' });
}

async function uploadTargetFiles(files, append) {
  if (!files || files.length === 0) return;
  const rawArr = Array.from(files);
  const compressedArr = [];
  $('status-log').textContent = `Đang tối ưu ${rawArr.length} ảnh trước khi tải lên...`;
  for (const f of rawArr) {
    compressedArr.push(await compressImageFile(f));
  }
  if (isStandaloneMode) {
    if (localState.isRunning) return;
    const hasLimit = localState.prefs.maxBatchLimit > 0;
    const remaining = hasLimit
      ? append
        ? Math.max(0, localState.prefs.maxBatchLimit - localState.targets.length)
        : localState.prefs.maxBatchLimit
      : compressedArr.length;
    const picked = hasLimit ? compressedArr.slice(0, remaining) : compressedArr;
    const items = picked.map((f) => ({
      id: `t_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`,
      file: f,
      name: f.name || 'image.jpg',
      originalUrl: URL.createObjectURL(f),
      status: 'waiting',
      savedUrl: null,
      savedRelPath: null,
      errorMessage: null,
    }));
    if (append) {
      localState.targets = [...localState.targets, ...items];
      const limitTxt = hasLimit ? `/${localState.prefs.maxBatchLimit}` : '';
      localState.statusLog = `Đã thêm ${items.length} ảnh (${localState.targets.length}${limitTxt})`;
    } else {
      localState.targets.forEach((t) => URL.revokeObjectURL(t.originalUrl));
      localState.targets = items;
      localState.runTotalCount = 0;
      localState.runProcessedCount = 0;
      localState.itemDurationMs = [];
      localState.statusLog = `Đã chọn ${localState.targets.length} ảnh — sẵn sàng chạy`;
    }
    emitLocalState();
    return;
  }
  // Gửi theo từng lô nhỏ 15 ảnh để tránh giới hạn timeout/kích thước request khi chọn 50-100+ ảnh
  const chunkSize = 15;
  for (let start = 0; start < compressedArr.length; start += chunkSize) {
    const chunk = compressedArr.slice(start, start + chunkSize);
    const fd = new FormData();
    fd.append('append', append || start > 0 ? 'true' : 'false');
    for (const f of chunk) fd.append('targets', f);
    await api('/api/targets', { method: 'POST', body: fd });
  }
}

async function removeTarget(id) {
  if (isStandaloneMode) {
    const found = localState.targets.find((t) => t.id === id);
    if (found) URL.revokeObjectURL(found.originalUrl);
    localState.targets = localState.targets.filter((t) => t.id !== id);
    if (localState.targets.length === 0) localState.statusLog = 'Sẵn sàng';
    emitLocalState();
    return;
  }
  await api(`/api/targets/${id}`, { method: 'DELETE' });
}

async function clearAllTargets() {
  if (isStandaloneMode) {
    localState.targets.forEach((t) => URL.revokeObjectURL(t.originalUrl));
    localState.targets = [];
    localState.runTotalCount = 0;
    localState.runProcessedCount = 0;
    localState.itemDurationMs = [];
    localState.statusLog = 'Sẵn sàng';
    emitLocalState();
    return;
  }
  await api('/api/targets', { method: 'DELETE' });
}

async function savePrefsPatch(patch) {
  if (isStandaloneMode) {
    localState.prefs = { ...localState.prefs, ...patch };
    localStorage.setItem(PREFS_LS_KEY, JSON.stringify(localState.prefs));
    emitLocalState();
    return;
  }
  await api('/api/prefs', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(patch),
  });
}

// ===========================================================================
// COLLISION-FREE DOWNLOADS (SINGLE + ZIP ALL — SERVER & STANDALONE)
// ===========================================================================
let clientDownloadSeq = 0;
function makeUniqueDownloadName(index = 1, ext = 'jpg', prefix = 'faceswap') {
  clientDownloadSeq++;
  const now = new Date();
  const y = now.getFullYear();
  const mo = String(now.getMonth() + 1).padStart(2, '0');
  const d = String(now.getDate()).padStart(2, '0');
  const h = String(now.getHours()).padStart(2, '0');
  const mi = String(now.getMinutes()).padStart(2, '0');
  const s = String(now.getSeconds()).padStart(2, '0');
  const ms = String(now.getMilliseconds()).padStart(3, '0');
  const seq = String(clientDownloadSeq).padStart(3, '0');
  const rand = Math.floor(Math.random() * 0x10000)
    .toString(16)
    .padStart(4, '0');
  const cleanExt = String(ext || 'jpg').replace(/^\./, '').toLowerCase();
  return `${prefix}_${y}${mo}${d}_${h}${mi}${s}_${ms}_${seq}_${rand}_${index}.${cleanExt}`;
}

function guessExtFromName(name) {
  const m = String(name || '').match(/\.([a-zA-Z0-9]{2,5})$/);
  return m ? m[1].toLowerCase() : 'jpg';
}

function triggerBlobDownload(blob, filename) {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 10000);
}

const CLIENT_CRC32_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    table[i] = c >>> 0;
  }
  return table;
})();

function clientCrc32(bytes) {
  let c = 0xffffffff;
  for (let i = 0; i < bytes.length; i++) {
    c = CLIENT_CRC32_TABLE[(c ^ bytes[i]) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

function buildClientZipBlob(entries) {
  const enc = new TextEncoder();
  const localParts = [];
  const centralParts = [];
  let offset = 0;
  const now = new Date();
  const dosTime =
    ((now.getHours() & 0x1f) << 11) |
    ((now.getMinutes() & 0x3f) << 5) |
    ((now.getSeconds() >> 1) & 0x1f);
  const dosDate =
    (((Math.max(1980, now.getFullYear()) - 1980) & 0x7f) << 9) |
    (((now.getMonth() + 1) & 0x0f) << 5) |
    (now.getDate() & 0x1f);

  for (const item of entries) {
    const nameBytes = enc.encode(item.name);
    const dataBytes = item.bytes;
    const crc = clientCrc32(dataBytes);
    const size = dataBytes.length;

    const lh = new ArrayBuffer(30);
    const lv = new DataView(lh);
    lv.setUint32(0, 0x04034b50, true);
    lv.setUint16(4, 20, true);
    lv.setUint16(6, 0x0800, true);
    lv.setUint16(8, 0, true);
    lv.setUint16(10, dosTime, true);
    lv.setUint16(12, dosDate, true);
    lv.setUint32(14, crc, true);
    lv.setUint32(18, size, true);
    lv.setUint32(22, size, true);
    lv.setUint16(26, nameBytes.length, true);
    lv.setUint16(28, 0, true);
    localParts.push(new Uint8Array(lh), nameBytes, dataBytes);

    const ch = new ArrayBuffer(46);
    const cv = new DataView(ch);
    cv.setUint32(0, 0x02014b50, true);
    cv.setUint16(4, 20, true);
    cv.setUint16(6, 20, true);
    cv.setUint16(8, 0x0800, true);
    cv.setUint16(10, 0, true);
    cv.setUint16(12, dosTime, true);
    cv.setUint16(14, dosDate, true);
    cv.setUint32(16, crc, true);
    cv.setUint32(20, size, true);
    cv.setUint32(24, size, true);
    cv.setUint16(28, nameBytes.length, true);
    cv.setUint32(42, offset, true);
    centralParts.push(new Uint8Array(ch), nameBytes);

    offset += 30 + nameBytes.length + size;
  }

  let centralSize = 0;
  for (const p of centralParts) centralSize += p.length;
  const eocd = new ArrayBuffer(22);
  const ev = new DataView(eocd);
  ev.setUint32(0, 0x06054b50, true);
  ev.setUint16(8, entries.length, true);
  ev.setUint16(10, entries.length, true);
  ev.setUint32(12, centralSize, true);
  ev.setUint32(16, offset, true);

  return new Blob([...localParts, ...centralParts, new Uint8Array(eocd)], {
    type: 'application/zip',
  });
}

async function downloadSingleResult({ url, relPath, idx = 1 }) {
  if (!isStandaloneMode && relPath) {
    const a = document.createElement('a');
    a.href = `/api/download?relPath=${encodeURIComponent(relPath)}&idx=${encodeURIComponent(idx)}&t=${Date.now()}`;
    a.download = makeUniqueDownloadName(idx, guessExtFromName(relPath));
    document.body.appendChild(a);
    a.click();
    a.remove();
    return;
  }
  if (!url) return;
  try {
    const resp = await fetch(url);
    const blob = await resp.blob();
    const ext = (blob.type || '').includes('png')
      ? 'png'
      : (blob.type || '').includes('webp')
      ? 'webp'
      : guessExtFromName(relPath || url);
    triggerBlobDownload(blob, makeUniqueDownloadName(idx, ext));
  } catch (e) {
    alert(`Không thể tải ảnh: ${e.message}`);
  }
}

async function downloadZipResults({ scope, relPaths = [], folder = '', btn = null }) {
  const prevText = btn ? btn.textContent : '';
  if (btn) {
    btn.disabled = true;
    btn.textContent = 'Đang nén file tải về...';
  }
  try {
    if (isStandaloneMode) {
      const rows = await idbGetAll('gallery');
      let list = [];
      if (relPaths.length > 0) {
        const wanted = new Set(relPaths);
        list = rows.filter((r) => wanted.has(r.relPath));
      } else if (scope === 'batch') {
        const wanted = new Set(
          localState.targets
            .filter((t) => t.status === 'done' && t.savedRelPath)
            .map((t) => t.savedRelPath)
        );
        list = rows.filter((r) => wanted.has(r.relPath));
      } else {
        list = rows.filter((r) => !folder || (r.folder || '') === folder);
      }
      if (list.length === 0) {
        alert('Không có ảnh kết quả nào để tải.');
        return;
      }
      const zipEntries = [];
      for (let i = 0; i < list.length; i++) {
        const r = list[i];
        const bytes = new Uint8Array(await r.blob.arrayBuffer());
        const ext = guessExtFromName(r.name);
        zipEntries.push({
          name: makeUniqueDownloadName(i + 1, ext),
          bytes,
        });
      }
      const zipBlob = buildClientZipBlob(zipEntries);
      triggerBlobDownload(
        zipBlob,
        makeUniqueDownloadName(zipEntries.length, 'zip', 'faceswap_all')
      );
      return;
    }

    const resp = await fetch('/api/download-zip', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ scope, relPaths, folder }),
    });
    if (!resp.ok) {
      const err = await resp.json().catch(() => ({}));
      throw new Error(err.error || `HTTP ${resp.status}`);
    }
    const blob = await resp.blob();
    const cd = resp.headers.get('content-disposition') || '';
    const match = cd.match(/filename="([^"]+)"/i);
    const filename =
      (match && match[1]) ||
      makeUniqueDownloadName(relPaths.length || 1, 'zip', 'faceswap_all');
    triggerBlobDownload(blob, filename);
  } catch (e) {
    alert(`Lỗi tải tất cả ảnh: ${e.message}`);
  } finally {
    if (btn) {
      btn.disabled = false;
      btn.textContent = prevText;
    }
  }
}

// ===========================================================================
// GALLERY
// ===========================================================================
async function loadGallery() {
  if (isStandaloneMode) {
    galleryEntries.forEach((e) => {
      if (e.url && e.url.startsWith('blob:')) URL.revokeObjectURL(e.url);
    });
    const rows = await idbGetAll('gallery');
    rows.sort((a, b) => (b.mtimeMs || 0) - (a.mtimeMs || 0));
    galleryEntries = rows.map((r) => ({
      relPath: r.relPath,
      name: r.name,
      folder: r.folder || '',
      url: URL.createObjectURL(r.blob),
    }));
  } else {
    const data = await api('/api/gallery');
    galleryEntries = data.entries || [];
  }

  $('gallery-count').textContent = galleryEntries.length;
  const folders = [...new Set(galleryEntries.map((e) => e.folder).filter(Boolean))];
  const sel = $('gallery-folder-filter');
  const prev = sel.value;
  sel.innerHTML = '<option value="">Tất cả thư mục</option>';
  folders.forEach((f) => {
    const opt = document.createElement('option');
    opt.value = f;
    opt.textContent = f;
    sel.appendChild(opt);
  });
  if (folders.includes(prev)) sel.value = prev;
  renderGalleryGrid();
}

function updateGallerySelectionButtons(visibleCount) {
  $('selected-count').textContent = selectedGallery.size;
  $('selected-download-count').textContent = selectedGallery.size;
  $('gallery-visible-count').textContent = visibleCount;
  $('btn-gallery-delete-selected').classList.toggle('hidden', selectedGallery.size === 0);
  $('btn-gallery-download-selected').classList.toggle('hidden', selectedGallery.size === 0);
  $('btn-gallery-download-all').classList.toggle('hidden', visibleCount === 0);
}

function renderGalleryGrid() {
  const filter = $('gallery-folder-filter').value;
  const visible = filter ? galleryEntries.filter((e) => e.folder === filter) : galleryEntries;

  updateGallerySelectionButtons(visible.length);

  if (visible.length === 0) {
    $('gallery-empty').classList.remove('hidden');
    $('gallery-grid').classList.add('hidden');
    return;
  }
  $('gallery-empty').classList.add('hidden');
  $('gallery-grid').classList.remove('hidden');

  const grid = $('gallery-grid');
  grid.innerHTML = '';
  visible.forEach((entry, idx) => {
    const card = document.createElement('div');
    card.className = 'thumb-card';
    card.innerHTML = `<img src="${entry.url}" loading="lazy" alt="${escapeHtml(entry.name)}" />`;
    card.onclick = () =>
      openPreview(entry.url, null, entry.name, {
        relPath: entry.relPath,
        idx: idx + 1,
      });

    const chk = document.createElement('input');
    chk.type = 'checkbox';
    chk.className = 'gallery-check';
    chk.checked = selectedGallery.has(entry.relPath);
    chk.onclick = (e) => {
      e.stopPropagation();
      if (chk.checked) selectedGallery.add(entry.relPath);
      else selectedGallery.delete(entry.relPath);
      updateGallerySelectionButtons(visible.length);
    };
    card.appendChild(chk);

    const dl = document.createElement('button');
    dl.className = 'badge-download';
    dl.textContent = '⬇';
    dl.title = 'Tải ảnh này (tên file không trùng)';
    dl.onclick = (e) => {
      e.stopPropagation();
      downloadSingleResult({
        url: entry.url,
        relPath: entry.relPath,
        idx: idx + 1,
      });
    };
    card.appendChild(dl);

    grid.appendChild(card);
  });
}

// ===========================================================================
// PREVIEW & BEFORE/AFTER MODAL
// ===========================================================================
let currentPreviewMeta = null;

function openPreview(afterUrl, beforeUrl, title, meta = null) {
  currentPreviewMeta = { url: afterUrl, relPath: meta?.relPath || null, idx: meta?.idx || 1 };
  $('preview-title').textContent = title || 'Xem ảnh';
  $('preview-img').src = afterUrl;
  $('btn-preview-download').href = '#';
  $('btn-preview-download').onclick = (e) => {
    e.preventDefault();
    if (currentPreviewMeta) downloadSingleResult(currentPreviewMeta);
  };

  const hasCompare = Boolean(beforeUrl);
  $('btn-compare-toggle').classList.toggle('hidden', !hasCompare);
  $('preview-single').classList.remove('hidden');
  $('preview-compare').classList.add('hidden');
  $('btn-compare-toggle').textContent = 'So sánh Trước/Sau';

  if (hasCompare) {
    $('compare-after').src = afterUrl;
    $('compare-before').src = beforeUrl;
    $('compare-slider').value = 50;
    $('compare-before-wrap').style.clipPath = 'inset(0 50% 0 0)';
  }
  $('modal-preview').classList.remove('hidden');
}

function wireDropzone(el, onDropFiles) {
  el.addEventListener('dragover', (e) => {
    e.preventDefault();
    el.classList.add('dragover');
  });
  el.addEventListener('dragleave', () => el.classList.remove('dragover'));
  el.addEventListener('drop', (e) => {
    e.preventDefault();
    el.classList.remove('dragover');
    if (e.dataTransfer?.files?.length) onDropFiles(e.dataTransfer.files);
  });
}

// ===========================================================================
// EVENT BINDINGS
// ===========================================================================
document.querySelectorAll('.tab').forEach((btn) => {
  btn.onclick = () => {
    document.querySelectorAll('.tab').forEach((b) => b.classList.remove('active'));
    document.querySelectorAll('.tab-panel').forEach((p) => p.classList.remove('active'));
    btn.classList.add('active');
    $(`tab-${btn.dataset.tab}`).classList.add('active');
    if (btn.dataset.tab === 'gallery') loadGallery();
  };
});

$('btn-settings').onclick = () => $('modal-settings').classList.remove('hidden');
$('btn-folder-hint').onclick = () => $('modal-settings').classList.remove('hidden');
$('btn-account').onclick = () => $('modal-account').classList.remove('hidden');
$('btn-bridge').onclick = () => $('modal-bridge').classList.remove('hidden');
document.querySelectorAll('.modal-close').forEach((btn) => {
  btn.onclick = () => $(btn.dataset.close).classList.add('hidden');
});
document.querySelectorAll('.modal').forEach((m) => {
  m.addEventListener('click', (e) => {
    if (e.target === m) m.classList.add('hidden');
  });
});

// Zero-server bridge modal buttons
$('btn-copy-bookmarklet').onclick = async () => {
  const base = location.href.replace(/[#?].*$/, '').replace(/\/[^/]*$/, '/');
  const code = `javascript:(()=>{const s=document.createElement('script');s.src='${base}bridge.js?t='+Date.now();document.head.appendChild(s);})();`;
  try {
    await navigator.clipboard.writeText(code);
  } catch (_) {
    prompt('Sao chép đoạn mã Bookmarklet này:', code);
  }
  const msg = $('bridge-modal-msg');
  msg.textContent = 'Đã sao chép Bookmarklet! Hãy dán vào ô URL của 1 dấu trang tên "FS" trong Samsung Internet.';
  msg.classList.remove('hidden');
};
$('btn-open-target-tab').onclick = () => {
  workerWin = window.open(TARGET_ORIGIN, 'aifaceswap_worker');
  const msg = $('bridge-modal-msg');
  msg.textContent = 'Đã mở tab aifaceswap.io. Ở tab đó hãy gõ "FS" trên thanh địa chỉ và chạm dấu trang FS!';
  msg.classList.remove('hidden');
};
$('btn-copy-bridge').onclick = async () => {
  await navigator.clipboard.writeText(buildBridgeScriptCode());
  const msg = $('bridge-modal-msg');
  msg.textContent = 'Đã sao chép Bridge Script! Hãy dán vào Console (F12) ở tab aifaceswap.io rồi nhấn Enter.';
  msg.classList.remove('hidden');
};
$('btn-download-userscript').onclick = () => {
  const blob = new Blob([buildBridgeScriptCode()], { type: 'text/javascript;charset=utf-8' });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = 'faceswap-auto-bridge.user.js';
  a.click();
};

// Uploads
$('input-face').onchange = (e) => {
  if (e.target.files?.[0]) uploadFaceFile(e.target.files[0]);
  e.target.value = '';
};
$('input-targets').onchange = (e) => {
  uploadTargetFiles(e.target.files, false);
  e.target.value = '';
};
$('input-targets-append').onchange = (e) => {
  uploadTargetFiles(e.target.files, true);
  e.target.value = '';
};
wireDropzone($('face-dropzone'), (files) => uploadFaceFile(files[0]));
wireDropzone($('targets-dropzone'), (files) =>
  uploadTargetFiles(files, Boolean(appState && appState.targets.length > 0))
);

// Presets & Batch
$('btn-save-preset').onclick = saveCurrentPreset;
$('btn-clear-targets').onclick = clearAllTargets;
$('btn-start').onclick = () => {
  if (isStandaloneMode) runStandaloneBatch(false);
  else
    api('/api/batch/start', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ retryErrorsOnly: false }),
    });
};
$('btn-retry-errors').onclick = () => {
  if (isStandaloneMode) runStandaloneBatch(true);
  else
    api('/api/batch/start', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ retryErrorsOnly: true }),
    });
};
$('btn-stop').onclick = () => {
  if (isStandaloneMode) {
    localState.cancelRequested = true;
    localState.statusLog = 'Đang dừng tiến trình...';
    emitLocalState();
  } else {
    api('/api/batch/stop', { method: 'POST' });
  }
};

// Settings
document.querySelectorAll('#limit-chips .chip').forEach((btn) => {
  btn.onclick = () => savePrefsPatch({ maxBatchLimit: Number(btn.dataset.limit) });
});
document.querySelectorAll('#concurrency-chips .chip').forEach((btn) => {
  btn.onclick = () => savePrefsPatch({ concurrency: Number(btn.dataset.concurrency) });
});
document.querySelectorAll('#folder-chips .chip').forEach((btn) => {
  btn.onclick = () => savePrefsPatch({ folderMode: btn.dataset.folder });
});
$('pref-auto-retry').onchange = (e) => savePrefsPatch({ autoRetry: e.target.checked });
$('pref-custom-folder').oninput = (e) => savePrefsPatch({ customFolderName: e.target.value });
$('pref-auto-credits').onchange = (e) => savePrefsPatch({ autoUseCredits: e.target.checked });
$('pref-auto-checkin').onchange = (e) => savePrefsPatch({ autoDailyCheckIn: e.target.checked });
$('pref-auto-switch').onchange = (e) => savePrefsPatch({ autoSwitchAccount: e.target.checked });

// Account actions
$('btn-acc-refresh').onclick = async () => {
  showAccMsg('Đang làm mới tài khoản...');
  try {
    if (isStandaloneMode) {
      const sync = await callBridge('SYNC_ACCOUNT', { verifyWithServer: true });
      applyLocalAccountSync(sync);
      showAccMsg('Đã đồng bộ tài khoản từ tab aifaceswap.io.');
    } else {
      const r = await api('/api/account/refresh', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ verifyWithServer: true }),
      });
      showAccMsg(r.ok ? 'Đã đồng bộ tài khoản.' : r.message || 'Lỗi đồng bộ');
    }
  } catch (e) {
    showAccMsg(e.message);
  }
};
$('btn-acc-check-all').onclick = async () => {
  showAccMsg('Đang kiểm tra credits tất cả tài khoản...');
  try {
    if (isStandaloneMode) {
      const sync = await callBridge('CHECK_ALL');
      applyLocalAccountSync(sync);
      showAccMsg('Đã cập nhật credits tất cả tài khoản.');
    } else {
      const r = await api('/api/account/check-all', { method: 'POST' });
      showAccMsg(r.ok ? 'Đã cập nhật credits tất cả tài khoản.' : r.message || 'Lỗi kiểm tra');
    }
  } catch (e) {
    showAccMsg(e.message);
  }
};
$('btn-acc-claim').onclick = async () => {
  showAccMsg('Đang điểm danh nhận điểm...');
  try {
    const r = isStandaloneMode
      ? await callBridge('CLAIM_CREDITS')
      : await api('/api/account/claim', { method: 'POST' });
    showAccMsg(r.message || (r.ok ? 'Đã nhận điểm!' : 'Không thể nhận điểm'));
  } catch (e) {
    showAccMsg(e.message);
  }
};
$('btn-acc-browser').onclick = async () => {
  if (isStandaloneMode) {
    workerWin = window.open(TARGET_ORIGIN, 'aifaceswap_worker');
    showAccMsg('Đã mở tab aifaceswap.io để đăng nhập Google.');
    return;
  }
  showAccMsg('Đang mở cửa sổ trình duyệt...');
  const r = await api('/api/account/open-browser', { method: 'POST' });
  showAccMsg(r.message || 'Đã mở trình duyệt');
};
$('btn-acc-logout').onclick = async () => {
  try {
    if (isStandaloneMode) {
      const sync = await callBridge('LOGOUT');
      applyLocalAccountSync(sync);
    } else {
      await api('/api/account/logout', { method: 'POST' });
    }
    showAccMsg('Đã đăng xuất tài khoản hiện tại.');
  } catch (e) {
    showAccMsg(e.message);
  }
};
$('form-email-login').onsubmit = async (e) => {
  e.preventDefault();
  showAccMsg('Đang đăng nhập...');
  try {
    const payload = { email: $('login-email').value, password: $('login-password').value };
    const r = isStandaloneMode
      ? await callBridge('LOGIN_EMAIL', payload)
      : await api('/api/account/login', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(payload),
        });
    if (isStandaloneMode && r.sync) applyLocalAccountSync(r.sync);
    showAccMsg(r.message || (r.ok ? 'Đăng nhập thành công!' : 'Lỗi đăng nhập'));
    if (r.ok) $('login-password').value = '';
  } catch (err) {
    showAccMsg(err.message);
  }
};

// Gallery & Batch download actions
$('btn-download-batch').onclick = () =>
  downloadZipResults({ scope: 'batch', btn: $('btn-download-batch') });
$('btn-gallery-download-all').onclick = () =>
  downloadZipResults({
    scope: 'gallery',
    folder: $('gallery-folder-filter').value,
    btn: $('btn-gallery-download-all'),
  });
$('btn-gallery-download-selected').onclick = () => {
  if (selectedGallery.size === 0) return;
  downloadZipResults({
    relPaths: [...selectedGallery],
    btn: $('btn-gallery-download-selected'),
  });
};
$('gallery-folder-filter').onchange = renderGalleryGrid;
$('btn-gallery-refresh').onclick = loadGallery;
$('btn-gallery-delete-selected').onclick = async () => {
  if (selectedGallery.size === 0) return;
  if (isStandaloneMode) {
    for (const rel of selectedGallery) await idbDelete('gallery', rel);
  } else {
    await api('/api/gallery/delete', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ relPaths: [...selectedGallery] }),
    });
  }
  selectedGallery.clear();
  loadGallery();
};

// Compare toggle & slider
$('btn-compare-toggle').onclick = () => {
  const isCompare = !$('preview-compare').classList.contains('hidden');
  $('preview-compare').classList.toggle('hidden', isCompare);
  $('preview-single').classList.toggle('hidden', !isCompare);
  $('btn-compare-toggle').textContent = isCompare ? 'So sánh Trước/Sau' : 'Xem kết quả';
};
$('compare-slider').oninput = (e) => {
  const rightPct = 100 - Number(e.target.value);
  $('compare-before-wrap').style.clipPath = `inset(0 ${rightPct}% 0 0)`;
};

// ===========================================================================
// BOOT
// ===========================================================================
if (isStandaloneMode) {
  initStandalone();
} else {
  const es = new EventSource('/api/events');
  es.onmessage = (evt) => {
    try {
      const st = JSON.parse(evt.data);
      renderState(st);
      if (!st.isRunning && st.completedCount > 0) loadGallery().catch(() => {});
    } catch (_) {}
  };
  loadGallery().catch(() => {});
}
