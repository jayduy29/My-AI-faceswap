const isStandaloneMode =
  location.hostname.endsWith('github.io') || location.protocol === 'file:';

let appState = null;
let galleryEntries = [];
const selectedGallery = new Set();
let gallerySelectionMode = false;
let selectedFolderFilter = null; // null = Tất cả, '' = Thư mục gốc, 'name' = subfolder
let wasRunningPrev = false;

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
    concurrency: 1,
    imageQualityMode: 'original',
    outputFormat: 'jpg',
    autoRetry: true,
    runInBackground: true,
    keepScreenOn: true,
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

const GUEST_QUOTA_KEY = 'fs_guest_quota_v1';
const DEFAULT_GUEST_DAILY_FREE = 3;
function todayUtcStr() {
  return new Date().toISOString().slice(0, 10);
}
function loadLocalGuestQuota() {
  const today = todayUtcStr();
  try {
    const raw = JSON.parse(localStorage.getItem(GUEST_QUOTA_KEY) || 'null');
    if (raw && raw.dateUtc === today) {
      return {
        dateUtc: today,
        used: Math.max(0, Number(raw.used || 0)),
        limit: Math.max(DEFAULT_GUEST_DAILY_FREE, Number(raw.limit || DEFAULT_GUEST_DAILY_FREE)),
        exhausted: Boolean(raw.exhausted),
      };
    }
  } catch (_) {}
  return { dateUtc: today, used: 0, limit: DEFAULT_GUEST_DAILY_FREE, exhausted: false };
}
let localGuestQuota = loadLocalGuestQuota();
function saveLocalGuestQuota() {
  try {
    localStorage.setItem(GUEST_QUOTA_KEY, JSON.stringify(localGuestQuota));
  } catch (_) {}
}
function getLocalGuestQuotaPublic() {
  const today = todayUtcStr();
  if (localGuestQuota.dateUtc !== today) {
    localGuestQuota = { dateUtc: today, used: 0, limit: DEFAULT_GUEST_DAILY_FREE, exhausted: false };
    saveLocalGuestQuota();
  }
  const remaining = localGuestQuota.exhausted
    ? 0
    : Math.max(0, Number(localGuestQuota.limit || DEFAULT_GUEST_DAILY_FREE) - Number(localGuestQuota.used || 0));
  return {
    dateUtc: localGuestQuota.dateUtc,
    used: Number(localGuestQuota.used || 0),
    limit: Number(localGuestQuota.limit || DEFAULT_GUEST_DAILY_FREE),
    remaining,
    exhausted: Boolean(localGuestQuota.exhausted || remaining <= 0),
  };
}
function recordLocalGuestSwapSuccess() {
  getLocalGuestQuotaPublic();
  localGuestQuota.used += 1;
  if (localGuestQuota.used > localGuestQuota.limit) localGuestQuota.limit = localGuestQuota.used;
  localGuestQuota.exhausted = false;
  saveLocalGuestQuota();
}
function markLocalGuestQuotaExhausted() {
  getLocalGuestQuotaPublic();
  localGuestQuota.exhausted = true;
  if (localGuestQuota.used > localGuestQuota.limit) localGuestQuota.limit = localGuestQuota.used;
  saveLocalGuestQuota();
}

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
      retryCount: t.retryCount || 0,
    })),
    account: localState.account,
    guestQuota: getLocalGuestQuotaPublic(),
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
      const wantJpeg = getActiveOutputFormat() !== 'original';
      if (wantJpeg) {
        blob = await convertBlobToJpeg(blob, 0.96);
      }
      const folder = effectiveLocalSubfolder();
      const mime = (blob.type || '').toLowerCase();
      const ext = wantJpeg
        ? 'jpg'
        : mime.includes('png')
        ? 'png'
        : mime.includes('webp')
        ? 'webp'
        : 'jpg';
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
    const maxRetries = localState.prefs.autoRetry ? 3 : 0;
    const taskQueue = indicesToRun.map((idx) => ({
      idx,
      retries: 0,
      readyAt: 0,
    }));
    indicesToRun.forEach((idx) => {
      localState.targets[idx].retryCount = 0;
    });

    while (taskQueue.length > 0 && !localState.cancelRequested && !hitLimit) {
      const nowMs = Date.now();
      const readyPos = taskQueue.findIndex((t) => t.readyAt <= nowMs);
      if (readyPos < 0) {
        let earliest = taskQueue[0];
        for (const t of taskQueue) {
          if (t.readyAt < earliest.readyAt) earliest = t;
        }
        const remMs = Math.max(0, earliest.readyAt - nowMs);
        localState.statusLog = `Đang chờ ${Math.max(1, Math.ceil(remMs / 1000))}s trước khi quay lại thử ảnh #${earliest.idx + 1}...`;
        emitLocalState();
        await bgSleep(Math.min(400, Math.max(100, remMs)));
        continue;
      }

      const [task] = taskQueue.splice(readyPos, 1);
      const i = task.idx;
      const itemStart = Date.now();
      localState.targets[i].status = 'processing';
      localState.targets[i].errorMessage = null;
      localState.targets[i].retryCount = task.retries;
      emitLocalState();

      if (lastSwapDoneAt > 0) {
        const elapsed = Date.now() - lastSwapDoneAt;
        if (elapsed < 3000) {
          await bgSleep(3000 - elapsed);
          if (localState.cancelRequested) break;
        }
      }

      localState.statusLog =
        task.retries > 0
          ? `Quay lại thử ảnh ${i + 1}/${localState.targets.length} (lần ${task.retries + 1}/${maxRetries + 1})...`
          : `Đang nạp ảnh ${i + 1}/${localState.targets.length}...`;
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
          localState.targets[i].status = 'waiting';
          taskQueue.unshift({ ...task, readyAt: 0 });
          continue;
        }
        const startErr = startRes?.message || 'Lỗi nạp ảnh';
        if (task.retries < maxRetries) {
          const nextRetries = task.retries + 1;
          taskQueue.push({ idx: i, retries: nextRetries, readyAt: Date.now() + 6000 });
          localState.targets[i].status = 'waiting';
          localState.targets[i].retryCount = nextRetries;
          localState.targets[i].errorMessage = startErr;
          localState.statusLog = `Ảnh #${i + 1} tạm lỗi (${startErr}) — qua ảnh tiếp theo, sẽ quay lại thử sau...`;
          emitLocalState();
          continue;
        }
        localState.targets[i].status = 'error';
        localState.targets[i].errorMessage = startErr;
        localState.runProcessedCount++;
        emitLocalState();
        continue;
      }

      needSourceUpload = false;
      const nextReady = taskQueue.find((t) => t.readyAt <= Date.now());
      if (nextReady) {
        prefetchedIdx = nextReady.idx;
        prefetched = blobToBase64(localState.targets[nextReady.idx].file);
      }

      localState.statusLog = `AI đang xử lý ảnh ${i + 1}/${localState.targets.length}...`;
      emitLocalState();

      const prevUrl = startRes.prevUrl || '';
      let sawTransition = !prevUrl;
      let resultUrl = null;
      let errMsg = null;
      let retryDelaySec = 0;

      for (let sec = 0; sec < 120; sec++) {
        await bgSleep(1000);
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
          if (st === 'NEED_LOGIN') {
            markLocalGuestQuotaExhausted();
            errMsg = 'Hết lượt khách miễn phí — hãy đăng nhập.';
          } else {
            callBridge('SYNC_ACCOUNT', { verifyWithServer: true }, 6000)
              .then(applyLocalAccountSync)
              .catch(() => {});
            errMsg = 'Hết credits.';
          }
          break;
        }
        if (st === 'PAGE_EXPIRED' || st === 'REQUEST_REPEATED' || st === 'OVERLOADED') {
          errMsg = poll.message || st;
          retryDelaySec = st === 'PAGE_EXPIRED' ? 4 : 8;
          needSourceUpload = true;
          break;
        }
        if (st === 'ERROR') {
          errMsg = poll.message || 'Lỗi từ aifaceswap.io';
          retryDelaySec = 6;
          break;
        }
        if (poll?.wrapperVisible === false) sawTransition = true;
        if (poll?.progress) {
          localState.statusLog = `Ảnh ${i + 1}/${localState.targets.length}: ${poll.progress}`;
          emitLocalState();
        }
      }

      if (localState.cancelRequested) {
        localState.targets[i].status = 'waiting';
        break;
      }
      if (errMsg === '__RETRY_SWITCHED__') {
        localState.targets[i].status = 'waiting';
        taskQueue.unshift({ ...task, readyAt: 0 });
        continue;
      }
      if (resultUrl) {
        lastSwapDoneAt = Date.now();
        localState.targets[i].retryCount = 0;
        if (!localState.account.loggedIn) {
          recordLocalGuestSwapSuccess();
          emitLocalState();
        } else {
          const prevTot = (localState.account.points || 0) + (localState.account.freePoints || 0);
          callBridge('SYNC_ACCOUNT', { verifyWithServer: true }, 6000)
            .then((sync) => {
              if (sync && sync.active) applyLocalAccountSync(sync);
            })
            .catch(() => {
              if (prevTot > 0) {
                if (localState.account.freePoints > 0) localState.account.freePoints--;
                else if (localState.account.points > 0) localState.account.points--;
                emitLocalState();
              }
            });
        }
        if (pendingSaves.length >= 3) await pendingSaves.shift();
        pendingSaves.push(downloadAndSave(i, resultUrl, itemStart));
        continue;
      }

      const finalErr = errMsg || 'Quá thời gian chờ (120s)';
      if (!hitLimit && task.retries < maxRetries) {
        const nextRetries = task.retries + 1;
        const delaySec = retryDelaySec || 8;
        taskQueue.push({
          idx: i,
          retries: nextRetries,
          readyAt: Date.now() + delaySec * 1000,
        });
        localState.targets[i].status = 'waiting';
        localState.targets[i].retryCount = nextRetries;
        localState.targets[i].errorMessage = finalErr;
        localState.statusLog = `Ảnh #${i + 1} tạm lỗi (${finalErr}) — qua ảnh tiếp theo, sẽ quay lại thử sau ~${delaySec}s...`;
        emitLocalState();
        continue;
      }

      localState.targets[i].status = 'error';
      localState.targets[i].errorMessage = finalErr;
      localState.statusLog = finalErr;
      localState.runProcessedCount++;
      emitLocalState();
      if (hitLimit) break;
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
// TOAST, CUSTOM MODALS, WAKE LOCK & COMPLETION NOTIFICATION
// ===========================================================================
function showToast(message, type = 'info', durationMs = 2800) {
  const container = $('toast-container');
  if (!container) return;
  const el = document.createElement('div');
  el.className = `toast toast-${type}`;
  el.textContent = message;
  container.appendChild(el);
  setTimeout(() => {
    el.style.opacity = '0';
    el.style.transition = 'opacity 0.2s';
    setTimeout(() => el.remove(), 220);
  }, durationMs);
}

let confirmCallback = null;
function showConfirmDialog({ title = 'Xác nhận', message = '', okText = 'Xác nhận', onConfirm }) {
  $('confirm-title').textContent = title;
  $('confirm-message').textContent = message;
  $('btn-confirm-ok').textContent = okText;
  confirmCallback = onConfirm;
  $('modal-confirm').classList.remove('hidden');
}

function showErrorDetailModal(title, message, canRetry = false) {
  $('error-detail-title').textContent = title || 'Chi tiết lỗi ảnh';
  $('error-detail-text').textContent = message || 'Không rõ lỗi';
  $('btn-error-retry').classList.toggle('hidden', !canRetry);
  $('modal-error-detail').classList.remove('hidden');
}

// Web Worker timer chống trình duyệt đóng băng setTimeout khi chuyển sang tab/app khác
let bgTimerWorker = null;
let bgTimerSeq = 1;
const bgTimerResolvers = new Map();
function ensureBgTimerWorker() {
  if (bgTimerWorker || typeof Worker === 'undefined') return bgTimerWorker;
  try {
    const code = `self.onmessage = (e) => { const { id, ms } = e.data; setTimeout(() => self.postMessage(id), ms); };`;
    const blob = new Blob([code], { type: 'application/javascript' });
    bgTimerWorker = new Worker(URL.createObjectURL(blob));
    bgTimerWorker.onmessage = (evt) => {
      const fn = bgTimerResolvers.get(evt.data);
      if (fn) {
        bgTimerResolvers.delete(evt.data);
        fn();
      }
    };
  } catch (_) {
    bgTimerWorker = null;
  }
  return bgTimerWorker;
}
function bgSleep(ms) {
  const useWorker =
    (appState?.prefs?.runInBackground !== false) &&
    (localState.prefs.runInBackground !== false);
  const w = useWorker ? ensureBgTimerWorker() : null;
  if (!w) return new Promise((r) => setTimeout(r, ms));
  return new Promise((resolve) => {
    const id = bgTimerSeq++;
    bgTimerResolvers.set(id, resolve);
    w.postMessage({ id, ms });
  });
}

let wakeLockSentinel = null;
async function syncWakeLock(shouldLock) {
  if (!('wakeLock' in navigator)) return;
  try {
    if (shouldLock && !wakeLockSentinel && document.visibilityState === 'visible') {
      wakeLockSentinel = await navigator.wakeLock.request('screen');
      wakeLockSentinel.addEventListener('release', () => {
        wakeLockSentinel = null;
      });
    } else if (!shouldLock && wakeLockSentinel) {
      await wakeLockSentinel.release();
      wakeLockSentinel = null;
    }
  } catch (_) {}
}

let serverEventSource = null;
function connectServerEvents() {
  if (isStandaloneMode) return;
  try {
    if (serverEventSource && serverEventSource.readyState !== EventSource.CLOSED) {
      return;
    }
    if (serverEventSource) {
      try {
        serverEventSource.close();
      } catch (_) {}
    }
    serverEventSource = new EventSource('/api/events');
    serverEventSource.onmessage = (evt) => {
      try {
        const st = JSON.parse(evt.data);
        renderState(st);
        if (!st.isRunning && st.completedCount > 0) loadGallery().catch(() => {});
      } catch (_) {}
    };
  } catch (_) {}
}

async function resyncServerStateNow() {
  if (isStandaloneMode) return;
  connectServerEvents();
  try {
    const st = await api('/api/state');
    if (st) {
      renderState(st);
      if (st.completedCount > 0) loadGallery().catch(() => {});
    }
  } catch (_) {}
}

document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'visible') {
    if (appState?.isRunning && appState?.prefs?.keepScreenOn) {
      syncWakeLock(true);
    }
    resyncServerStateNow();
  }
});
window.addEventListener('focus', () => {
  resyncServerStateNow();
});
window.addEventListener('pageshow', () => {
  resyncServerStateNow();
});

function playDoneNotification(doneCount, totalCount) {
  // Subtle pleasant chime via Web Audio API
  try {
    const AudioCtx = window.AudioContext || window.webkitAudioContext;
    if (AudioCtx) {
      const ctx = new AudioCtx();
      const now = ctx.currentTime;
      [523.25, 659.25, 783.99].forEach((freq, idx) => {
        const osc = ctx.createOscillator();
        const gain = ctx.createGain();
        osc.type = 'sine';
        osc.frequency.value = freq;
        gain.gain.setValueAtTime(0.001, now + idx * 0.1);
        gain.gain.exponentialRampToValueAtTime(0.08, now + idx * 0.1 + 0.02);
        gain.gain.exponentialRampToValueAtTime(0.001, now + idx * 0.1 + 0.25);
        osc.connect(gain);
        gain.connect(ctx.destination);
        osc.start(now + idx * 0.1);
        osc.stop(now + idx * 0.1 + 0.28);
      });
    }
  } catch (_) {}

  showToast(`Đã hoàn tất ghép ${doneCount}/${totalCount} ảnh!`, 'success', 4000);

  if ('Notification' in window && Notification.permission === 'granted') {
    try {
      new Notification('FaceSwap Auto', {
        body: `Đã hoàn tất ${doneCount}/${totalCount} ảnh kết quả!`,
      });
    } catch (_) {}
  }
}

// ===========================================================================
// SHARED RENDERING (Identical UI for both Standalone & Local Server)
// ===========================================================================
function renderState(st) {
  const prevRunning = wasRunningPrev;
  wasRunningPrev = Boolean(st.isRunning);
  appState = st;
  const prefs = st.prefs || {};
  const hasLimit = prefs.maxBatchLimit > 0;

  // Cập nhật tiêu đề tab theo tiến độ để theo dõi dễ dàng khi chuyển tab/ứng dụng
  if (st.isRunning) {
    document.title = `(${st.completedCount}/${st.targets.length}) Đang ghép • FaceSwap Auto`;
  } else if (prevRunning && st.completedCount > 0) {
    document.title = `✓ Xong ${st.completedCount}/${st.targets.length} • FaceSwap Auto`;
  } else {
    document.title = 'FaceSwap Auto — Web';
  }

  // Wake lock & completion notification
  syncWakeLock(Boolean(st.isRunning && prefs.keepScreenOn !== false));
  if (prevRunning && !st.isRunning && prefs.notifyOnDone !== false && st.completedCount > 0) {
    playDoneNotification(st.completedCount, st.targets.length);
  }

  const acc = st.account || {};
  const gq = st.guestQuota || getLocalGuestQuotaPublic();
  const totalCredits = (acc.points || 0) + (acc.freePoints || 0);
  if (acc.loggedIn) {
    $('account-chip-label').textContent = `${acc.name || acc.email || 'Tài khoản'} · ${totalCredits} cr`;
    $('btn-account').title = `Credits: ${totalCredits} (Trả phí: ${acc.points || 0}, Miễn phí: ${acc.freePoints || 0})`;
  } else {
    $('account-chip-label').textContent = gq.exhausted
      ? 'Đăng nhập · 0 Free'
      : `Đăng nhập · Free ${gq.remaining}`;
    $('btn-account').title = `Chế độ khách: còn ~${gq.remaining}/${gq.limit} lượt miễn phí hôm nay (00:00 UTC làm mới). Bấm để đăng nhập.`;
  }
  $('btn-account').classList.toggle('logged-in', Boolean(acc.loggedIn));

  if (st.sourceFace && st.sourceFace.url) {
    $('face-preview').src = st.sourceFace.url;
    $('face-preview').classList.remove('hidden');
    $('btn-face-zoom').classList.remove('hidden');
    $('face-placeholder').classList.add('hidden');
    $('btn-save-preset').disabled = st.isRunning;
  } else {
    $('face-preview').classList.add('hidden');
    $('btn-face-zoom').classList.add('hidden');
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
  const pct =
    st.runTotalCount > 0
      ? Math.min(100, Math.round((st.runProcessedCount / st.runTotalCount) * 100))
      : st.targets.length > 0
      ? Math.round((st.completedCount / st.targets.length) * 100)
      : 0;
  $('progress-fill').style.width = `${pct}%`;

  const showProgressMeta = st.runTotalCount > 0 && (st.isRunning || st.runProcessedCount > 0);
  $('progress-meta').classList.toggle('hidden', !showProgressMeta);
  if (showProgressMeta) {
    $('progress-label').textContent = `Tiến độ: ${st.runProcessedCount}/${st.runTotalCount} (${pct}%)`;
  }
  if (st.isRunning && st.eta) {
    $('status-eta').textContent = st.eta;
    $('status-eta').classList.remove('hidden');
  } else {
    $('status-eta').classList.add('hidden');
  }

  const remaining = st.targets.filter((t) => t.status !== 'done').length;
  const canStart = Boolean(st.sourceFace && st.targets.length > 0 && !st.isRunning);
  $('btn-start').disabled = !canStart;
  $('btn-start').textContent =
    st.targets.length === 0
      ? 'Bắt đầu ghép ảnh'
      : st.completedCount > 0 && remaining > 0
      ? `Chạy tiếp ${remaining} ảnh còn lại`
      : `Chạy tự động ${st.targets.length} ảnh`;
  $('btn-start').classList.toggle('hidden', st.isRunning);
  $('btn-stop').textContent = `Dừng lại (${st.completedCount}/${st.targets.length})`;
  $('btn-stop').classList.toggle('hidden', !st.isRunning);

  $('btn-need-login').classList.toggle(
    'hidden',
    !(st.hitNeedLogin && !acc.loggedIn && !st.isRunning)
  );

  $('btn-retry-errors').textContent = `Chạy lại ${st.errorCount} ảnh lỗi`;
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

    // Tạo danh sách tất cả ảnh trong batch (kể cả ảnh lỗi / chờ thử) để bấm vào xem hình & vuốt qua lại mượt
    const allTargetItems = st.targets.map((item, idx) => {
      const isDone = item.status === 'done' && Boolean(item.savedUrl);
      const retries = Number(item.retryCount || 0);
      if (isDone) {
        return {
          url: item.savedUrl,
          beforeUrl: item.originalUrl,
          title: `Ảnh kết quả #${idx + 1}`,
          subtitle: item.name || '',
          relPath: item.savedRelPath || null,
          idx: idx + 1,
          canDownload: true,
          canShare: true,
          canDelete: false,
          canRetry: false,
          targetId: item.id,
          canRemoveTarget: !st.isRunning,
          statusKind: 'done',
          statusBanner: '',
        };
      }
      if (item.status === 'error') {
        return {
          url: item.originalUrl,
          beforeUrl: null,
          title: `Ảnh lỗi #${idx + 1}`,
          subtitle: item.name || '',
          relPath: null,
          idx: idx + 1,
          canDownload: false,
          canShare: false,
          canDelete: false,
          canRetry: Boolean(!st.isRunning && st.sourceFace),
          targetId: item.id,
          canRemoveTarget: !st.isRunning,
          statusKind: 'error',
          statusBanner: `⚠ Lỗi: ${item.errorMessage || 'Không rõ nguyên nhân khi xử lý ảnh.'}`,
        };
      }
      if (item.status === 'waiting' && retries > 0) {
        return {
          url: item.originalUrl,
          beforeUrl: null,
          title: `Ảnh #${idx + 1} • Chờ thử (${retries})`,
          subtitle: item.name || '',
          relPath: null,
          idx: idx + 1,
          canDownload: false,
          canShare: false,
          canDelete: false,
          canRetry: false,
          targetId: item.id,
          canRemoveTarget: !st.isRunning,
          statusKind: 'retry',
          statusBanner: `🔄 Chờ thử lại (lần ${retries}): ${
            item.errorMessage || 'Ảnh tạm lỗi, hệ thống sẽ tự quay lại thử sau các ảnh kế tiếp.'
          }`,
        };
      }
      return {
        url: item.originalUrl,
        beforeUrl: null,
        title: `Ảnh mục tiêu #${idx + 1}`,
        subtitle: item.name || '',
        relPath: null,
        idx: idx + 1,
        canDownload: false,
        canShare: false,
        canDelete: false,
        canRetry: false,
        targetId: item.id,
        canRemoveTarget: !st.isRunning,
        statusKind: 'info',
        statusBanner:
          item.status === 'processing'
            ? retries > 0
              ? `⏳ Đang thử lại ảnh #${idx + 1} (lần ${retries})...`
              : `⏳ Đang ghép ảnh #${idx + 1}...`
            : '🕒 Đang chờ xử lý',
      };
    });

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
      } else {
        const retries = Number(t.retryCount || 0);
        const ov = document.createElement('div');
        const ovClass =
          t.status === 'error'
            ? 'badge-error'
            : t.status === 'waiting' && retries > 0
            ? 'badge-retry'
            : '';
        ov.className = `thumb-overlay ${ovClass}`;
        if (t.status === 'processing') {
          ov.innerHTML = `<div class="mini-spinner"></div><span>${
            retries > 0 ? `Thử lại ${retries}` : 'Đang ghép'
          }</span>`;
        } else if (t.status === 'error') {
          ov.innerHTML = '<span style="font-size:18px">⚠</span><span>Lỗi</span>';
          if (t.errorMessage) card.title = `Lỗi: ${t.errorMessage}`;
        } else if (retries > 0) {
          ov.innerHTML = `<span style="font-size:16px">🔄</span><span>Chờ thử (${retries})</span>`;
          if (t.errorMessage) {
            card.title = `Lần trước tạm lỗi: ${t.errorMessage}`;
          }
        } else {
          ov.innerHTML = '<span style="font-size:15px;opacity:.75">🕒</span><span>Chờ</span>';
        }
        card.appendChild(ov);
      }

      card.onclick = () => openLightbox(allTargetItems, idx);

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
  const activeConc = Math.max(1, Math.min(2, Number(prefs.concurrency || 1)));
  document.querySelectorAll('#concurrency-chips .chip').forEach((btn) => {
    btn.classList.toggle('active', Number(btn.dataset.concurrency) === activeConc);
  });
  const activeQuality = prefs.imageQualityMode === 'balanced' ? 'balanced' : 'original';
  document.querySelectorAll('#quality-chips .chip').forEach((btn) => {
    btn.classList.toggle('active', btn.dataset.quality === activeQuality);
  });
  const activeOutFmt = prefs.outputFormat === 'original' ? 'original' : 'jpg';
  document.querySelectorAll('#output-format-chips .chip').forEach((btn) => {
    btn.classList.toggle('active', btn.dataset.outfmt === activeOutFmt);
  });
  document.querySelectorAll('#folder-chips .chip').forEach((btn) => {
    btn.classList.toggle('active', btn.dataset.folder === prefs.folderMode);
  });
  $('pref-auto-retry').checked = Boolean(prefs.autoRetry);
  $('pref-run-in-background').checked = prefs.runInBackground !== false;
  $('pref-keep-screen-on').checked = prefs.keepScreenOn !== false;
  $('pref-notify-done').checked = prefs.notifyOnDone !== false;
  const customInput = $('pref-custom-folder');
  customInput.classList.toggle('hidden', prefs.folderMode !== 'custom');
  if (document.activeElement !== customInput) {
    customInput.value = prefs.customFolderName || '';
  }
  $('settings-folder-preview').textContent = st.albumDisplay || 'AIFaceSwap_Auto';
}

function renderAccountModal(st) {
  const acc = st.account || {};
  const gq = st.guestQuota || getLocalGuestQuotaPublic();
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
    $('account-summary').innerHTML = `
      <strong>Chế độ Khách (chưa đăng nhập)</strong>
      <div>Lượt miễn phí hôm nay: <b style="color:${gq.remaining > 0 ? '#6ee7b7' : '#fca5a5'}">${gq.remaining}/${gq.limit}</b> <span style="color:#9ca3af">(đã dùng ${gq.used}, tự làm mới 00:00 UTC)</span></div>
      <div style="color:#9ca3af;font-size:12px;margin-top:4px">Đăng nhập tài khoản aifaceswap.io để nhận thêm +30 credits miễn phí mỗi ngày.</div>
    `;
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
async function compressImageFile(file) {
  if (!file || !file.type || !file.type.startsWith('image/')) return file;
  const mode =
    (appState?.prefs?.imageQualityMode || localState.prefs.imageQualityMode || 'original') === 'balanced'
      ? 'balanced'
      : 'original';
  const supportedMime =
    file.type === 'image/jpeg' ||
    file.type === 'image/jpg' ||
    file.type === 'image/png' ||
    file.type === 'image/webp';
  const MAX_SITE_BYTES = 19 * 1024 * 1024;
  const MAX_SITE_DIM = 8000;

  try {
    const bitmap = await createImageBitmap(file);
    const { width, height } = bitmap;
    const maxEdge = Math.max(width, height);

    if (mode === 'original') {
      // Giữ nguyên 100% file gốc nếu nằm trong giới hạn của aifaceswap.io (<= 8000px, <= 19MB, JPG/PNG/WebP)
      if (supportedMime && maxEdge <= MAX_SITE_DIM && file.size <= MAX_SITE_BYTES) {
        bitmap.close();
        return file;
      }
      const scale = Math.min(1, MAX_SITE_DIM / maxEdge);
      const targetW = Math.max(1, Math.round(width * scale));
      const targetH = Math.max(1, Math.round(height * scale));
      const canvas = document.createElement('canvas');
      canvas.width = targetW;
      canvas.height = targetH;
      const ctx = canvas.getContext('2d');
      ctx.imageSmoothingEnabled = true;
      ctx.imageSmoothingQuality = 'high';
      ctx.drawImage(bitmap, 0, 0, targetW, targetH);
      bitmap.close();
      const blob = await new Promise((resolve) =>
        canvas.toBlob(resolve, 'image/jpeg', 0.96)
      );
      if (!blob || blob.size === 0) return file;
      const baseName = (file.name || 'image').replace(/\.[^.]+$/, '');
      return new File([blob], `${baseName}.jpg`, { type: 'image/jpeg' });
    }

    // Chế độ Nén nhẹ (balanced): tối đa 2048px, JPEG 92%
    const maxDim = 2048;
    if (supportedMime && maxEdge <= maxDim && file.size <= 1500 * 1024) {
      bitmap.close();
      return file;
    }
    const scale = Math.min(1, maxDim / maxEdge);
    const targetW = Math.max(1, Math.round(width * scale));
    const targetH = Math.max(1, Math.round(height * scale));
    const canvas = document.createElement('canvas');
    canvas.width = targetW;
    canvas.height = targetH;
    const ctx = canvas.getContext('2d');
    ctx.imageSmoothingEnabled = true;
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(bitmap, 0, 0, targetW, targetH);
    bitmap.close();
    const blob = await new Promise((resolve) =>
      canvas.toBlob(resolve, 'image/jpeg', 0.92)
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

function openPresetNameModal() {
  if (!appState?.sourceFace || appState.isRunning) return;
  const defaultName = `Mẫu #${(appState?.facePresets?.length || 0) + 1}`;
  const input = $('preset-name-input');
  input.value = defaultName;
  $('modal-preset-name').classList.remove('hidden');
  setTimeout(() => {
    input.focus();
    input.select();
  }, 40);
}

async function saveCurrentPresetWithName(rawName) {
  const cleanName =
    String(rawName || '').trim() || `Mẫu #${(appState?.facePresets?.length || 0) + 1}`;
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
    showToast(`Đã lưu khuôn mặt mẫu "${cleanName}"`, 'success');
    return;
  }
  await api('/api/presets', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ name: cleanName }),
  });
  showToast(`Đã lưu khuôn mặt mẫu "${cleanName}"`, 'success');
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

function getActiveOutputFormat() {
  return (appState?.prefs?.outputFormat || localState.prefs.outputFormat || 'jpg') === 'original'
    ? 'original'
    : 'jpg';
}

async function convertBlobToJpeg(blob, quality = 0.96) {
  if (!blob) return blob;
  const t = (blob.type || '').toLowerCase();
  if (t === 'image/jpeg' || t === 'image/jpg') {
    return blob;
  }
  try {
    const bmp = await createImageBitmap(blob);
    const canvas = document.createElement('canvas');
    canvas.width = bmp.width;
    canvas.height = bmp.height;
    const ctx = canvas.getContext('2d');
    ctx.fillStyle = '#FFFFFF';
    ctx.fillRect(0, 0, canvas.width, canvas.height);
    ctx.drawImage(bmp, 0, 0);
    bmp.close();
    const out = await new Promise((resolve) => canvas.toBlob(resolve, 'image/jpeg', quality));
    if (out && out.size > 0) return out;
  } catch (_) {}
  return blob;
}

async function downloadSingleResult({ url, relPath, idx = 1 }) {
  const wantJpeg = getActiveOutputFormat() !== 'original';
  if (!isStandaloneMode && relPath) {
    const a = document.createElement('a');
    a.href = `/api/download?relPath=${encodeURIComponent(relPath)}&idx=${encodeURIComponent(idx)}&t=${Date.now()}`;
    a.download = makeUniqueDownloadName(idx, wantJpeg ? 'jpg' : guessExtFromName(relPath));
    document.body.appendChild(a);
    a.click();
    a.remove();
    showToast('Đang tải ảnh về máy...', 'success', 2000);
    return;
  }
  if (!url) return;
  try {
    const resp = await fetch(url);
    let blob = await resp.blob();
    if (wantJpeg) {
      blob = await convertBlobToJpeg(blob, 0.96);
    }
    const ext = wantJpeg
      ? 'jpg'
      : (blob.type || '').includes('png')
      ? 'png'
      : (blob.type || '').includes('webp')
      ? 'webp'
      : guessExtFromName(relPath || url);
    triggerBlobDownload(blob, makeUniqueDownloadName(idx, ext));
    showToast('Đã tải ảnh về máy!', 'success', 2000);
  } catch (e) {
    showToast(`Không thể tải ảnh: ${e.message}`, 'error');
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
      const wantJpeg = getActiveOutputFormat() !== 'original';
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
        showToast('Không có ảnh kết quả nào để tải.', 'error');
        return;
      }
      const zipEntries = [];
      for (let i = 0; i < list.length; i++) {
        const r = list[i];
        const outBlob = wantJpeg ? await convertBlobToJpeg(r.blob, 0.96) : r.blob;
        const bytes = new Uint8Array(await outBlob.arrayBuffer());
        const ext = wantJpeg ? 'jpg' : guessExtFromName(r.name);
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
      showToast(`Đã tải file ZIP gồm ${zipEntries.length} ảnh!`, 'success');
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
    showToast('Đã tải file ZIP tất cả ảnh!', 'success');
  } catch (e) {
    showToast(`Lỗi tải tất cả ảnh: ${e.message}`, 'error');
  } finally {
    if (btn) {
      btn.disabled = false;
      btn.textContent = prevText;
    }
  }
}

async function shareImageItems(items, btn = null) {
  if (!items || items.length === 0) return;
  const prevText = btn ? btn.textContent : '';
  if (btn) {
    btn.disabled = true;
    btn.textContent = 'Đang chuẩn bị...';
  }
  try {
    const wantJpeg = getActiveOutputFormat() !== 'original';
    const slice = items.slice(0, 10);
    const files = [];
    for (let i = 0; i < slice.length; i++) {
      const item = slice[i];
      const resp = await fetch(item.url);
      if (!resp.ok) continue;
      let blob = await resp.blob();
      if (wantJpeg) {
        blob = await convertBlobToJpeg(blob, 0.96);
      }
      const mime = wantJpeg
        ? 'image/jpeg'
        : blob.type && blob.type.startsWith('image/')
        ? blob.type
        : 'image/jpeg';
      const ext = wantJpeg
        ? 'jpg'
        : mime.includes('png')
        ? 'png'
        : mime.includes('webp')
        ? 'webp'
        : 'jpg';
      const fname = makeUniqueDownloadName(item.idx || i + 1, ext);
      files.push(new File([blob], fname, { type: mime }));
    }
    if (files.length === 0) {
      showToast('Không thể đọc dữ liệu ảnh để chia sẻ.', 'error');
      return;
    }
    if (navigator.share && (!navigator.canShare || navigator.canShare({ files }))) {
      await navigator.share({
        files,
        title: 'FaceSwap Auto',
      });
      return;
    }
    // Fallback on browsers without Web Share file support
    if (files.length === 1) {
      triggerBlobDownload(files[0], files[0].name);
      showToast('Trình duyệt chưa hỗ trợ chia sẻ trực tiếp — đã tải ảnh về máy!', 'info', 3500);
    } else {
      const zipEntries = [];
      for (const f of files) {
        zipEntries.push({ name: f.name, bytes: new Uint8Array(await f.arrayBuffer()) });
      }
      triggerBlobDownload(
        buildClientZipBlob(zipEntries),
        makeUniqueDownloadName(zipEntries.length, 'zip', 'faceswap_share')
      );
      showToast('Trình duyệt chưa hỗ trợ chia sẻ nhiều ảnh — đã tải file ZIP!', 'info', 3500);
    }
  } catch (e) {
    if (e && e.name === 'AbortError') return;
    showToast(`Không thể chia sẻ: ${e.message}`, 'error');
  } finally {
    if (btn) {
      btn.disabled = false;
      btn.textContent = prevText;
    }
  }
}

async function deleteGalleryRelPaths(relPaths) {
  if (!relPaths || relPaths.length === 0) return;
  if (isStandaloneMode) {
    for (const rel of relPaths) await idbDelete('gallery', rel);
  } else {
    await api('/api/gallery/delete', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ relPaths }),
    });
  }
  relPaths.forEach((r) => selectedGallery.delete(r));
  await loadGallery();
}

// ===========================================================================
// GALLERY (FOLDER CHIPS + LONG-PRESS SELECTION MODE + SWIPEABLE LIGHTBOX)
// ===========================================================================
function getVisibleGalleryEntries() {
  if (selectedFolderFilter === null) return galleryEntries;
  return galleryEntries.filter((e) => (e.folder || '') === selectedFolderFilter);
}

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
  if ($('mobile-gallery-count')) {
    $('mobile-gallery-count').textContent = galleryEntries.length;
  }

  // Clean up stale selections
  const validSet = new Set(galleryEntries.map((e) => e.relPath));
  for (const rel of [...selectedGallery]) {
    if (!validSet.has(rel)) selectedGallery.delete(rel);
  }
  if (galleryEntries.length === 0) {
    gallerySelectionMode = false;
    selectedGallery.clear();
  }

  renderGalleryFolderChips();
  renderGalleryGrid();
}

function renderGalleryFolderChips() {
  const wrap = $('gallery-folder-chips');
  if (!wrap) return;
  const folderSet = new Set(galleryEntries.map((e) => e.folder || ''));
  const sortedFolders = [...folderSet].sort((a, b) => {
    if (a === '' && b !== '') return -1;
    if (a !== '' && b === '') return 1;
    return b.localeCompare(a);
  });

  if (selectedFolderFilter !== null && !folderSet.has(selectedFolderFilter)) {
    selectedFolderFilter = null;
  }

  if (sortedFolders.length <= 1) {
    wrap.classList.add('hidden');
    wrap.innerHTML = '';
    return;
  }

  wrap.classList.remove('hidden');
  wrap.innerHTML = '';

  const makeChip = (label, value) => {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = `folder-chip ${selectedFolderFilter === value ? 'active' : ''}`;
    btn.textContent = label;
    btn.onclick = () => {
      selectedFolderFilter = value;
      renderGalleryFolderChips();
      renderGalleryGrid();
    };
    return btn;
  };

  wrap.appendChild(makeChip('Tất cả', null));
  sortedFolders.forEach((folder) => {
    wrap.appendChild(makeChip(folder === '' ? 'Thư mục gốc' : folder, folder));
  });
}

function updateGallerySelectionUI(visible) {
  const visibleCount = visible.length;
  const selCount = selectedGallery.size;
  $('gallery-visible-count').textContent = visibleCount;
  $('selected-header-count').textContent = selCount;
  $('selected-download-count').textContent = selCount;
  $('selected-count').textContent = selCount;

  $('gallery-header-normal').classList.toggle('hidden', gallerySelectionMode);
  $('gallery-header-select').classList.toggle('hidden', !gallerySelectionMode);
  $('gallery-selection-bar').classList.toggle('hidden', !gallerySelectionMode);

  $('btn-gallery-download-all').classList.toggle('hidden', visibleCount === 0);
  $('btn-gallery-select-mode').classList.toggle('hidden', galleryEntries.length === 0);

  const allVisibleSelected =
    visibleCount > 0 && visible.every((e) => selectedGallery.has(e.relPath));
  $('btn-gallery-select-all').textContent = allVisibleSelected ? 'Bỏ chọn hết' : 'Chọn tất cả';

  $('btn-gallery-download-selected').disabled = selCount === 0;
  $('btn-gallery-share-selected').disabled = selCount === 0;
  $('btn-gallery-delete-selected').disabled = selCount === 0;
}

function exitGallerySelectionMode() {
  gallerySelectionMode = false;
  selectedGallery.clear();
  renderGalleryGrid();
}

function renderGalleryGrid() {
  const visible = getVisibleGalleryEntries();
  updateGallerySelectionUI(visible);

  if (visible.length === 0) {
    $('gallery-empty').classList.remove('hidden');
    $('gallery-grid').classList.add('hidden');
    return;
  }
  $('gallery-empty').classList.add('hidden');
  $('gallery-grid').classList.remove('hidden');

  const lbList = visible.map((entry, idx) => ({
    url: entry.url,
    beforeUrl: null,
    title: entry.name || `Bộ sưu tập #${idx + 1}`,
    subtitle: entry.folder ? `Thư mục: ${entry.folder}` : '',
    relPath: entry.relPath,
    idx: idx + 1,
    canDelete: true,
  }));

  const grid = $('gallery-grid');
  grid.innerHTML = '';
  visible.forEach((entry, idx) => {
    const isSelected = selectedGallery.has(entry.relPath);
    const card = document.createElement('div');
    card.className = `thumb-card ${isSelected ? 'selected' : ''}`;
    card.innerHTML = `<img src="${entry.url}" loading="lazy" alt="${escapeHtml(entry.name)}" />`;

    // Long-press to enter selection mode (synced with Flutter onLongPress)
    let pressTimer = null;
    let pressStartX = 0;
    let pressStartY = 0;
    let longPressed = false;

    const cancelPress = () => {
      if (pressTimer) {
        clearTimeout(pressTimer);
        pressTimer = null;
      }
    };

    card.addEventListener('pointerdown', (e) => {
      if (e.button !== 0 && e.pointerType === 'mouse') return;
      longPressed = false;
      pressStartX = e.clientX;
      pressStartY = e.clientY;
      pressTimer = setTimeout(() => {
        longPressed = true;
        if (navigator.vibrate) navigator.vibrate(15);
        gallerySelectionMode = true;
        selectedGallery.add(entry.relPath);
        renderGalleryGrid();
      }, 450);
    });
    card.addEventListener('pointermove', (e) => {
      if (!pressTimer) return;
      if (Math.hypot(e.clientX - pressStartX, e.clientY - pressStartY) > 10) {
        cancelPress();
      }
    });
    card.addEventListener('pointerup', cancelPress);
    card.addEventListener('pointercancel', cancelPress);
    card.addEventListener('pointerleave', cancelPress);

    card.onclick = () => {
      if (longPressed) {
        longPressed = false;
        return;
      }
      if (gallerySelectionMode) {
        if (selectedGallery.has(entry.relPath)) selectedGallery.delete(entry.relPath);
        else selectedGallery.add(entry.relPath);
        renderGalleryGrid();
      } else {
        openLightbox(lbList, idx);
      }
    };

    if (gallerySelectionMode) {
      const circle = document.createElement('div');
      circle.className = 'select-circle';
      circle.textContent = isSelected ? '✓' : '';
      card.appendChild(circle);
    } else {
      const dl = document.createElement('button');
      dl.type = 'button';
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
    }

    grid.appendChild(card);
  });
}

// ===========================================================================
// LIGHTBOX: SWIPE LEFT/RIGHT + PINCH/DOUBLE-TAP/WHEEL ZOOM + COMPARE + SHARE
// ===========================================================================
const lb = {
  open: false,
  items: [],
  pos: 0,
  compareMode: false,
  compareFrac: 0.5,
  scale: 1,
  tx: 0,
  ty: 0,
  swipeDx: 0,
  sliding: false,
  pendingPos: null,
  slideTimer: null,
  preloadedUrls: new Set(),
  pointers: new Map(),
  dragMode: null, // 'pan' | 'swipe' | 'pinch' | null
  dragStartX: 0,
  dragStartY: 0,
  dragStartTx: 0,
  dragStartTy: 0,
  dragStartTime: 0,
  pinchStartDist: 0,
  pinchStartScale: 1,
  pinchStartTx: 0,
  pinchStartTy: 0,
  pinchStartMidX: 0,
  pinchStartMidY: 0,
  lastTapTime: 0,
  lastTapX: 0,
  lastTapY: 0,
  hintTimer: null,
};

function clampVal(v, min, max) {
  return Math.max(min, Math.min(max, v));
}

function getStageCenter() {
  const rect = $('preview-single').getBoundingClientRect();
  return {
    rect,
    cx: rect.left + rect.width / 2,
    cy: rect.top + rect.height / 2,
  };
}

function clampPan(tx, ty, scale) {
  if (scale <= 1.005) return { tx: 0, ty: 0 };
  const stage = $('preview-single');
  const img = $('preview-img');
  const stageW = stage.clientWidth || 1;
  const stageH = stage.clientHeight || 1;
  const imgRect = img.getBoundingClientRect();
  const baseW = imgRect.width > 0 ? imgRect.width / lb.scale : stageW;
  const baseH = imgRect.height > 0 ? imgRect.height / lb.scale : stageH;
  const maxTx = Math.max(0, (baseW * scale - stageW) / 2);
  const maxTy = Math.max(0, (baseH * scale - stageH) / 2);
  return {
    tx: clampVal(tx, -maxTx, maxTx),
    ty: clampVal(ty, -maxTy, maxTy),
  };
}

function applyTrackTransform(dx, animate = false) {
  const track = $('preview-track');
  if (!track) return;
  track.classList.toggle('sliding', animate);
  track.style.transform = `translate3d(${dx}px, 0, 0)`;
}

function applyLightboxTransform(animate = false) {
  const layer = $('preview-transform-layer');
  layer.classList.toggle('animating', animate);
  layer.style.transform = `translate3d(${lb.tx}px, ${lb.ty}px, 0) scale(${lb.scale})`;
  const pct = Math.round(lb.scale * 100);
  $('zoom-pct').textContent = `${pct}%`;
  $('btn-zoom-reset').classList.toggle('hidden', lb.scale <= 1.02);
  $('preview-single').style.cursor = lb.scale > 1.02 ? 'grab' : 'default';
}

function resetLightboxZoom(animate = false) {
  lb.scale = 1;
  lb.tx = 0;
  lb.ty = 0;
  lb.swipeDx = 0;
  applyLightboxTransform(animate);
  applyTrackTransform(0, animate);
}

function zoomLightboxTo(newScale, clientX = null, clientY = null, animate = true) {
  const targetScale = clampVal(newScale, 1, 4);
  if (targetScale <= 1.01) {
    resetLightboxZoom(animate);
    return;
  }
  const { cx, cy } = getStageCenter();
  const ox = clientX !== null ? clientX - cx : 0;
  const oy = clientY !== null ? clientY - cy : 0;
  const ratio = targetScale / lb.scale;
  const rawTx = ox - (ox - lb.tx) * ratio;
  const rawTy = oy - (oy - lb.ty) * ratio;
  const clamped = clampPan(rawTx, rawTy, targetScale);
  lb.scale = targetScale;
  lb.tx = clamped.tx;
  lb.ty = clamped.ty;
  lb.swipeDx = 0;
  applyTrackTransform(0, false);
  applyLightboxTransform(animate);
}

function updateCompareSplit(frac) {
  lb.compareFrac = clampVal(frac, 0.02, 0.98);
  const pct = lb.compareFrac * 100;
  $('compare-after-wrap').style.clipPath = `inset(0 ${100 - pct}% 0 0)`;
  $('compare-divider').style.left = `${pct}%`;
  $('compare-handle').style.left = `${pct}%`;
}

function setLightboxMode(compare) {
  const item = lb.items[lb.pos];
  const hasCompare = Boolean(item && item.beforeUrl);
  lb.compareMode = Boolean(compare && hasCompare);
  $('btn-mode-zoom').classList.toggle('active', !lb.compareMode);
  $('btn-mode-compare').classList.toggle('active', lb.compareMode);
  $('preview-single').classList.toggle('hidden', lb.compareMode);
  $('preview-compare').classList.toggle('hidden', !lb.compareMode);
  resetLightboxZoom(false);
  if (lb.compareMode) {
    $('compare-before').src = item.beforeUrl;
    $('compare-after').src = item.url;
    updateCompareSplit(lb.compareFrac);
  }
}

function preloadLightboxNeighbors() {
  for (const offset of [-2, -1, 1, 2]) {
    const idx = lb.pos + offset;
    if (idx >= 0 && idx < lb.items.length) {
      const u = lb.items[idx]?.url;
      if (u && !lb.preloadedUrls.has(u)) {
        lb.preloadedUrls.add(u);
        const preloadImg = new Image();
        preloadImg.decoding = 'async';
        preloadImg.src = u;
        if (typeof preloadImg.decode === 'function') {
          preloadImg.decode().catch(() => {});
        }
      }
    }
  }
}

function syncCarouselSlideImages() {
  const cur = lb.items[lb.pos];
  const prev = lb.pos > 0 ? lb.items[lb.pos - 1] : null;
  const next = lb.pos < lb.items.length - 1 ? lb.items[lb.pos + 1] : null;

  const curImg = $('preview-img');
  if (cur && cur.url && curImg.getAttribute('data-src') !== cur.url) {
    curImg.setAttribute('data-src', cur.url);
    curImg.src = cur.url;
  }

  const prevSlide = $('preview-slide-prev');
  const prevImg = $('preview-img-prev');
  if (prev && prev.url) {
    prevSlide.classList.remove('hidden');
    if (prevImg.getAttribute('data-src') !== prev.url) {
      prevImg.setAttribute('data-src', prev.url);
      prevImg.src = prev.url;
    }
  } else {
    prevSlide.classList.add('hidden');
  }

  const nextSlide = $('preview-slide-next');
  const nextImg = $('preview-img-next');
  if (next && next.url) {
    nextSlide.classList.remove('hidden');
    if (nextImg.getAttribute('data-src') !== next.url) {
      nextImg.setAttribute('data-src', next.url);
      nextImg.src = next.url;
    }
  } else {
    nextSlide.classList.add('hidden');
  }
}

function renderLightboxCurrent() {
  const item = lb.items[lb.pos];
  if (!item) return;

  const hasMultiple = lb.items.length > 1;
  $('preview-title').textContent = item.title || 'Xem ảnh';
  $('preview-counter').textContent = `${lb.pos + 1}/${lb.items.length}`;
  $('preview-counter').classList.toggle('hidden', !hasMultiple);

  if (item.subtitle) {
    $('preview-subtitle').textContent = item.subtitle;
    $('preview-subtitle').classList.remove('hidden');
  } else {
    $('preview-subtitle').classList.add('hidden');
  }

  const banner = $('preview-status-banner');
  if (item.statusBanner) {
    banner.textContent = item.statusBanner;
    banner.className = `preview-status-banner ${
      item.statusKind === 'error'
        ? 'is-error'
        : item.statusKind === 'retry'
        ? 'is-retry'
        : 'is-info'
    }`;
  } else {
    banner.className = 'preview-status-banner hidden';
    banner.textContent = '';
  }

  $('btn-preview-prev').classList.toggle('hidden', !hasMultiple);
  $('btn-preview-next').classList.toggle('hidden', !hasMultiple);
  $('btn-stage-prev').classList.toggle('hidden', !hasMultiple);
  $('btn-stage-next').classList.toggle('hidden', !hasMultiple);
  $('btn-preview-prev').disabled = lb.pos <= 0;
  $('btn-stage-prev').disabled = lb.pos <= 0;
  $('btn-preview-next').disabled = lb.pos >= lb.items.length - 1;
  $('btn-stage-next').disabled = lb.pos >= lb.items.length - 1;

  const hasCompare = Boolean(item.beforeUrl);
  $('preview-mode-bar').classList.toggle('hidden', !hasCompare);
  if (!hasCompare) lb.compareMode = false;

  syncCarouselSlideImages();
  setLightboxMode(lb.compareMode);

  const allowDownload = item.canDownload !== false;
  const allowShare = item.canShare !== false;
  const allowRetry = Boolean(item.canRetry);
  const allowDelete = Boolean(item.canDelete || item.canRemoveTarget);
  $('btn-preview-retry').classList.toggle('hidden', !allowRetry);
  $('btn-preview-download').classList.toggle('hidden', !allowDownload);
  $('btn-preview-share').classList.toggle('hidden', !allowShare);
  $('btn-preview-delete').classList.toggle('hidden', !allowDelete);
  $('btn-preview-delete').textContent = item.canRemoveTarget ? '🗑 Xóa khỏi DS' : '🗑 Xóa';

  $('preview-gesture-hint').textContent = hasMultiple
    ? 'Vuốt trái/phải đổi ảnh • Chụm 2 ngón hoặc chạm đúp để zoom'
    : 'Chụm 2 ngón, cuộn chuột hoặc chạm đúp để zoom';

  preloadLightboxNeighbors();
}

function commitPendingSlide() {
  if (!lb.sliding || lb.pendingPos === null) return;
  const targetPos = lb.pendingPos;
  clearTimeout(lb.slideTimer);
  lb.slideTimer = null;
  lb.sliding = false;
  lb.pendingPos = null;
  lb.pos = clampVal(targetPos, 0, lb.items.length - 1);
  lb.swipeDx = 0;
  applyTrackTransform(0, false);
  resetLightboxZoom(false);
  renderLightboxCurrent();
}

function goToLightboxPos(nextPos, { animate = true } = {}) {
  if (!lb.open) return;
  if (lb.sliding) commitPendingSlide();
  if (nextPos < 0 || nextPos >= lb.items.length || nextPos === lb.pos) return;

  const delta = nextPos - lb.pos;
  if (animate && !lb.compareMode && Math.abs(delta) === 1) {
    const stageW = $('preview-single').clientWidth || 360;
    const step = stageW + 16;
    const targetDx = delta > 0 ? -step : step;
    lb.sliding = true;
    lb.pendingPos = nextPos;
    // Đảm bảo điểm xuất phát đã được sơn trước khi bật CSS transition
    if (lb.swipeDx === 0) {
      applyTrackTransform(0, false);
      void $('preview-track').offsetWidth;
    }
    applyTrackTransform(targetDx, true);
    const track = $('preview-track');
    const onDone = (evt) => {
      if (evt && evt.target !== track) return;
      track.removeEventListener('transitionend', onDone);
      commitPendingSlide();
    };
    track.addEventListener('transitionend', onDone);
    clearTimeout(lb.slideTimer);
    lb.slideTimer = setTimeout(() => {
      track.removeEventListener('transitionend', onDone);
      commitPendingSlide();
    }, 300);
    return;
  }

  lb.pos = nextPos;
  lb.swipeDx = 0;
  resetLightboxZoom(false);
  renderLightboxCurrent();
}

function openLightbox(items, startPos = 0) {
  if (!items || items.length === 0) return;
  clearTimeout(lb.slideTimer);
  lb.sliding = false;
  lb.pendingPos = null;
  lb.items = items.slice();
  lb.pos = clampVal(startPos, 0, lb.items.length - 1);
  lb.compareMode = false;
  lb.compareFrac = 0.5;
  lb.open = true;
  lb.pointers.clear();
  lb.dragMode = null;
  lb.preloadedUrls.clear();
  $('preview-img').removeAttribute('data-src');
  $('preview-img-prev').removeAttribute('data-src');
  $('preview-img-next').removeAttribute('data-src');

  renderLightboxCurrent();
  $('modal-preview').classList.remove('hidden');
  document.body.style.overflow = 'hidden';

  // Auto-fade gesture hint after 3.2s
  const hint = $('preview-gesture-hint');
  hint.classList.remove('faded');
  clearTimeout(lb.hintTimer);
  lb.hintTimer = setTimeout(() => hint.classList.add('faded'), 3200);
}

function closeLightbox() {
  clearTimeout(lb.slideTimer);
  lb.sliding = false;
  lb.pendingPos = null;
  lb.open = false;
  lb.pointers.clear();
  lb.dragMode = null;
  $('modal-preview').classList.add('hidden');
  document.body.style.overflow = '';
}

// Gesture Wiring for Zoom / Pan / Pinch / Double-Tap / Smooth 3-Slide Swipe
(function wireLightboxGestures() {
  const stage = $('preview-single');

  stage.addEventListener('pointerdown', (e) => {
    if (e.target.closest('button')) return;
    if (e.pointerType === 'mouse' && e.button !== 0) return;
    if (lb.sliding) commitPendingSlide();
    stage.setPointerCapture(e.pointerId);
    lb.pointers.set(e.pointerId, { x: e.clientX, y: e.clientY });

    if (lb.pointers.size === 2) {
      const pts = [...lb.pointers.values()];
      lb.dragMode = 'pinch';
      lb.swipeDx = 0;
      applyTrackTransform(0, false);
      lb.pinchStartDist = Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y) || 1;
      lb.pinchStartScale = lb.scale;
      lb.pinchStartTx = lb.tx;
      lb.pinchStartTy = lb.ty;
      lb.pinchStartMidX = (pts[0].x + pts[1].x) / 2;
      lb.pinchStartMidY = (pts[0].y + pts[1].y) / 2;
    } else if (lb.pointers.size === 1) {
      lb.dragMode = null;
      lb.dragStartX = e.clientX;
      lb.dragStartY = e.clientY;
      lb.dragStartTx = lb.tx;
      lb.dragStartTy = lb.ty;
      lb.dragStartTime = Date.now();
    }
  });

  stage.addEventListener('pointermove', (e) => {
    if (!lb.pointers.has(e.pointerId)) return;
    lb.pointers.set(e.pointerId, { x: e.clientX, y: e.clientY });

    if (lb.pointers.size === 2 && lb.dragMode === 'pinch') {
      const pts = [...lb.pointers.values()];
      const curDist = Math.hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y) || 1;
      const curMidX = (pts[0].x + pts[1].x) / 2;
      const curMidY = (pts[0].y + pts[1].y) / 2;
      const { cx, cy } = getStageCenter();

      const nextScale = clampVal(
        lb.pinchStartScale * (curDist / lb.pinchStartDist),
        1,
        4
      );
      const startOx = lb.pinchStartMidX - cx;
      const startOy = lb.pinchStartMidY - cy;
      const curOx = curMidX - cx;
      const curOy = curMidY - cy;
      const ratio = nextScale / lb.pinchStartScale;
      const rawTx = curOx - (startOx - lb.pinchStartTx) * ratio;
      const rawTy = curOy - (startOy - lb.pinchStartTy) * ratio;
      const clamped = clampPan(rawTx, rawTy, nextScale);
      lb.scale = nextScale;
      lb.tx = clamped.tx;
      lb.ty = clamped.ty;
      lb.swipeDx = 0;
      applyLightboxTransform(false);
      return;
    }

    if (lb.pointers.size === 1) {
      const dx = e.clientX - lb.dragStartX;
      const dy = e.clientY - lb.dragStartY;

      if (lb.scale > 1.02) {
        if (!lb.dragMode && Math.hypot(dx, dy) > 4) lb.dragMode = 'pan';
        if (lb.dragMode === 'pan') {
          const clamped = clampPan(lb.dragStartTx + dx, lb.dragStartTy + dy, lb.scale);
          lb.tx = clamped.tx;
          lb.ty = clamped.ty;
          applyLightboxTransform(false);
        }
      } else if (lb.items.length > 1) {
        if (!lb.dragMode && Math.abs(dx) > 6 && Math.abs(dx) > Math.abs(dy) * 0.95) {
          lb.dragMode = 'swipe';
        }
        if (lb.dragMode === 'swipe') {
          const atLeftEdge = lb.pos === 0 && dx > 0;
          const atRightEdge = lb.pos === lb.items.length - 1 && dx < 0;
          lb.swipeDx = atLeftEdge || atRightEdge ? dx * 0.28 : dx;
          applyTrackTransform(lb.swipeDx, false);
        }
      }
    }
  });

  const handlePointerEnd = (e) => {
    if (!lb.pointers.has(e.pointerId)) return;
    lb.pointers.delete(e.pointerId);

    // If finishing a pinch down to 1 finger, smoothly transition to pan
    if (lb.dragMode === 'pinch' && lb.pointers.size === 1) {
      const remainingPt = [...lb.pointers.values()][0];
      lb.dragMode = lb.scale > 1.02 ? 'pan' : null;
      lb.dragStartX = remainingPt.x;
      lb.dragStartY = remainingPt.y;
      lb.dragStartTx = lb.tx;
      lb.dragStartTy = lb.ty;
      return;
    }

    if (lb.pointers.size === 0) {
      const elapsed = Date.now() - lb.dragStartTime;
      const moved = Math.hypot(e.clientX - lb.dragStartX, e.clientY - lb.dragStartY);

      if (lb.dragMode === 'swipe') {
        const velocity = Math.abs(lb.swipeDx) / Math.max(1, elapsed);
        const stageW = stage.clientWidth || 360;
        const distThreshold = Math.min(85, stageW * 0.18);
        const shouldSwitch =
          Math.abs(lb.swipeDx) > distThreshold ||
          (Math.abs(lb.swipeDx) > 20 && velocity > 0.26);
        if (shouldSwitch && lb.swipeDx < 0 && lb.pos < lb.items.length - 1) {
          goToLightboxPos(lb.pos + 1, { animate: true });
        } else if (shouldSwitch && lb.swipeDx > 0 && lb.pos > 0) {
          goToLightboxPos(lb.pos - 1, { animate: true });
        } else {
          lb.swipeDx = 0;
          applyTrackTransform(0, true);
        }
      } else if (lb.dragMode === null && moved < 12 && elapsed < 280) {
        // Double-tap / double-click zoom toggle (1x <-> 2.5x at tapped point)
        const now = Date.now();
        if (
          now - lb.lastTapTime < 310 &&
          Math.hypot(e.clientX - lb.lastTapX, e.clientY - lb.lastTapY) < 42
        ) {
          lb.lastTapTime = 0;
          if (lb.scale > 1.05) {
            resetLightboxZoom(true);
          } else {
            zoomLightboxTo(2.5, e.clientX, e.clientY, true);
          }
        } else {
          lb.lastTapTime = now;
          lb.lastTapX = e.clientX;
          lb.lastTapY = e.clientY;
        }
      } else if (lb.scale <= 1.02) {
        resetLightboxZoom(true);
      }

      lb.dragMode = null;
    }
  };

  stage.addEventListener('pointerup', handlePointerEnd);
  stage.addEventListener('pointercancel', handlePointerEnd);

  // Desktop mouse wheel zoom centered on cursor
  stage.addEventListener(
    'wheel',
    (e) => {
      e.preventDefault();
      const factor = e.deltaY < 0 ? 1.2 : 1 / 1.2;
      zoomLightboxTo(lb.scale * factor, e.clientX, e.clientY, false);
    },
    { passive: false }
  );

  // Interactive Before/After Compare Drag (direct touch/mouse on image)
  const compareStage = $('preview-compare');
  let compareDragging = false;
  const updateFromClientX = (clientX) => {
    const rect = compareStage.getBoundingClientRect();
    if (rect.width <= 0) return;
    updateCompareSplit((clientX - rect.left) / rect.width);
  };
  compareStage.addEventListener('pointerdown', (e) => {
    compareDragging = true;
    compareStage.setPointerCapture(e.pointerId);
    updateFromClientX(e.clientX);
  });
  compareStage.addEventListener('pointermove', (e) => {
    if (!compareDragging) return;
    updateFromClientX(e.clientX);
  });
  const endCompare = () => {
    compareDragging = false;
  };
  compareStage.addEventListener('pointerup', endCompare);
  compareStage.addEventListener('pointercancel', endCompare);
})();

// Lightbox Buttons
$('btn-preview-prev').onclick = () => goToLightboxPos(lb.pos - 1, { animate: true });
$('btn-stage-prev').onclick = () => goToLightboxPos(lb.pos - 1, { animate: true });
$('btn-preview-next').onclick = () => goToLightboxPos(lb.pos + 1, { animate: true });
$('btn-stage-next').onclick = () => goToLightboxPos(lb.pos + 1, { animate: true });
$('btn-mode-zoom').onclick = () => setLightboxMode(false);
$('btn-mode-compare').onclick = () => setLightboxMode(true);
$('btn-zoom-in').onclick = () => zoomLightboxTo(lb.scale + 0.5, null, null, true);
$('btn-zoom-out').onclick = () => zoomLightboxTo(lb.scale - 0.5, null, null, true);
$('btn-zoom-reset').onclick = () => resetLightboxZoom(true);

$('btn-preview-retry').onclick = () => {
  closeLightbox();
  $('btn-retry-errors').click();
};
$('btn-preview-download').onclick = () => {
  const item = lb.items[lb.pos];
  if (item) downloadSingleResult(item);
};
$('btn-preview-share').onclick = () => {
  const item = lb.items[lb.pos];
  if (item) shareImageItems([item], $('btn-preview-share'));
};
$('btn-preview-delete').onclick = () => {
  const item = lb.items[lb.pos];
  if (!item) return;
  if (item.canRemoveTarget && item.targetId) {
    removeTarget(item.targetId);
    lb.items.splice(lb.pos, 1);
    showToast('Đã xóa ảnh khỏi danh sách.', 'info', 1800);
    if (lb.items.length === 0) {
      closeLightbox();
    } else {
      lb.pos = clampVal(lb.pos, 0, lb.items.length - 1);
      resetLightboxZoom(false);
      renderLightboxCurrent();
    }
    return;
  }
  if (!item.canDelete || !item.relPath) return;
  showConfirmDialog({
    title: 'Xóa ảnh này?',
    message: `Ảnh "${item.title}" sẽ bị xóa khỏi bộ sưu tập.`,
    okText: 'Xóa',
    onConfirm: async () => {
      await deleteGalleryRelPaths([item.relPath]);
      lb.items.splice(lb.pos, 1);
      showToast('Đã xóa ảnh khỏi bộ sưu tập.', 'success', 2000);
      if (lb.items.length === 0) {
        closeLightbox();
      } else {
        lb.pos = clampVal(lb.pos, 0, lb.items.length - 1);
        resetLightboxZoom(false);
        renderLightboxCurrent();
      }
    },
  });
};

// Keyboard Shortcuts (ArrowLeft / ArrowRight / Escape / + / - / 0)
document.addEventListener('keydown', (e) => {
  if (!lb.open) {
    if (e.key === 'Escape') {
      document.querySelectorAll('.modal:not(.hidden)').forEach((m) => m.classList.add('hidden'));
    }
    return;
  }
  if (e.key === 'Escape') {
    closeLightbox();
  } else if (e.key === 'ArrowLeft') {
    e.preventDefault();
    goToLightboxPos(lb.pos - 1);
  } else if (e.key === 'ArrowRight') {
    e.preventDefault();
    goToLightboxPos(lb.pos + 1);
  } else if (!lb.compareMode && (e.key === '+' || e.key === '=')) {
    e.preventDefault();
    zoomLightboxTo(lb.scale + 0.5, null, null, true);
  } else if (!lb.compareMode && e.key === '-') {
    e.preventDefault();
    zoomLightboxTo(lb.scale - 0.5, null, null, true);
  } else if (!lb.compareMode && e.key === '0') {
    e.preventDefault();
    resetLightboxZoom(true);
  }
});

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
// EVENT BINDINGS (DESKTOP + MOBILE SYNC)
// ===========================================================================
function switchMainTab(tabName) {
  document.querySelectorAll('.tab, .bottom-nav-btn').forEach((b) => {
    b.classList.toggle('active', b.dataset.tab === tabName);
  });
  document.querySelectorAll('.tab-panel').forEach((p) => p.classList.remove('active'));
  $(`tab-${tabName}`).classList.add('active');
  if (tabName === 'gallery') loadGallery();
}

document.querySelectorAll('.tab, .bottom-nav-btn').forEach((btn) => {
  btn.onclick = () => switchMainTab(btn.dataset.tab);
});

$('btn-settings').onclick = () => $('modal-settings').classList.remove('hidden');
$('btn-folder-hint').onclick = () => $('modal-settings').classList.remove('hidden');
$('btn-account').onclick = () => $('modal-account').classList.remove('hidden');
$('btn-need-login').onclick = () => $('modal-account').classList.remove('hidden');
$('btn-bridge').onclick = () => $('modal-bridge').classList.remove('hidden');

document.querySelectorAll('.modal-close').forEach((btn) => {
  btn.onclick = () => {
    if (btn.dataset.close === 'modal-preview') closeLightbox();
    else $(btn.dataset.close).classList.add('hidden');
  };
});
document.querySelectorAll('.modal').forEach((m) => {
  m.addEventListener('click', (e) => {
    if (e.target === m) {
      if (m.id === 'modal-preview') closeLightbox();
      else m.classList.add('hidden');
    }
  });
});

// Confirm modal
$('btn-confirm-cancel').onclick = () => {
  confirmCallback = null;
  $('modal-confirm').classList.add('hidden');
};
$('btn-confirm-ok').onclick = async () => {
  const fn = confirmCallback;
  confirmCallback = null;
  $('modal-confirm').classList.add('hidden');
  if (typeof fn === 'function') await fn();
};

// Preset name modal
$('form-preset-name').onsubmit = async (e) => {
  e.preventDefault();
  const val = $('preset-name-input').value;
  $('modal-preset-name').classList.add('hidden');
  await saveCurrentPresetWithName(val);
};

// Error detail modal retry button
$('btn-error-retry').onclick = () => {
  $('modal-error-detail').classList.add('hidden');
  $('btn-retry-errors').click();
};

// Face card tap to choose face + zoom button to inspect face
$('face-dropzone').onclick = (e) => {
  if (e.target.closest('#btn-face-zoom')) return;
  if (appState?.isRunning) return;
  $('input-face').click();
};
$('btn-face-zoom').onclick = (e) => {
  e.stopPropagation();
  if (!appState?.sourceFace?.url) return;
  openLightbox(
    [
      {
        url: appState.sourceFace.url,
        beforeUrl: null,
        title: appState.sourceFace.name || 'Khuôn mặt gốc',
        subtitle: 'Ảnh khuôn mặt gốc',
        relPath: null,
        idx: 1,
        canDelete: false,
      },
    ],
    0
  );
};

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
$('btn-save-preset').onclick = openPresetNameModal;
$('btn-clear-targets').onclick = () => {
  if (!appState?.targets?.length) return;
  showConfirmDialog({
    title: 'Xóa danh sách ảnh?',
    message: `Xóa toàn bộ ${appState.targets.length} ảnh khỏi danh sách chờ (ảnh đã lưu trong Bộ sưu tập sẽ không bị xóa).`,
    okText: 'Xóa hết',
    onConfirm: clearAllTargets,
  });
};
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
document.querySelectorAll('#quality-chips .chip').forEach((btn) => {
  btn.onclick = () => savePrefsPatch({ imageQualityMode: btn.dataset.quality });
});
document.querySelectorAll('#output-format-chips .chip').forEach((btn) => {
  btn.onclick = () => savePrefsPatch({ outputFormat: btn.dataset.outfmt });
});
document.querySelectorAll('#folder-chips .chip').forEach((btn) => {
  btn.onclick = () => savePrefsPatch({ folderMode: btn.dataset.folder });
});
$('pref-auto-retry').onchange = (e) => savePrefsPatch({ autoRetry: e.target.checked });
$('pref-run-in-background').onchange = (e) => {
  savePrefsPatch({ runInBackground: e.target.checked });
  if (e.target.checked && 'Notification' in window && Notification.permission === 'default') {
    Notification.requestPermission().catch(() => {});
  }
};
$('pref-keep-screen-on').onchange = (e) => savePrefsPatch({ keepScreenOn: e.target.checked });
$('pref-notify-done').onchange = (e) => {
  savePrefsPatch({ notifyOnDone: e.target.checked });
  if (e.target.checked && 'Notification' in window && Notification.permission === 'default') {
    Notification.requestPermission().catch(() => {});
  }
};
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

function showSettingsBackupMsg(text) {
  const el = $('settings-backup-msg');
  if (!el) return;
  if (!text) {
    el.classList.add('hidden');
    el.textContent = '';
  } else {
    el.textContent = text;
    el.classList.remove('hidden');
  }
}

async function exportWebBackup(sourceModal) {
  const notify = (m) => (sourceModal === 'settings' ? showSettingsBackupMsg(m) : showAccMsg(m));
  notify('Đang xuất bản sao lưu...');
  try {
    let backupObj;
    if (isStandaloneMode) {
      let vault = { activeKey: '', activeToken: '', activeUser: null, saved: [] };
      if (bridgeConnected) {
        try {
          vault = await callBridge('EXPORT_VAULT');
        } catch (_) {}
      }
      backupObj = {
        format: 'faceswap_auto_backup_v1',
        exportedAt: new Date().toISOString(),
        appVersion: '2.14',
        prefs: { ...localState.prefs },
        accountsVault: vault,
      };
    } else {
      const r = await api('/api/backup/export');
      if (!r || !r.ok || !r.backup) {
        throw new Error((r && r.message) || 'Không thể xuất sao lưu');
      }
      backupObj = r.backup;
    }
    const now = new Date();
    const pad = (n) => String(n).padStart(2, '0');
    const ts = `${now.getFullYear()}${pad(now.getMonth() + 1)}${pad(now.getDate())}_${pad(now.getHours())}${pad(now.getMinutes())}`;
    const filename = `faceswap_backup_${ts}.json`;
    const blob = new Blob([JSON.stringify(backupObj, null, 2)], { type: 'application/json' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = filename;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1500);
    const accCount = Array.isArray(backupObj?.accountsVault?.saved) ? backupObj.accountsVault.saved.length : 0;
    notify(`Đã sao lưu ${accCount} tài khoản và toàn bộ cài đặt (${filename})!`);
  } catch (e) {
    notify(e.message || 'Lỗi xuất sao lưu');
  }
}

let pendingBackupImportModal = 'account';
function triggerWebBackupImport(sourceModal) {
  pendingBackupImportModal = sourceModal;
  const input = $('input-backup-file');
  if (input) {
    input.value = '';
    input.click();
  }
}

async function importWebBackupFile(file) {
  if (!file) return;
  const notify = (m) => (pendingBackupImportModal === 'settings' ? showSettingsBackupMsg(m) : showAccMsg(m));
  notify('Đang khôi phục bản sao lưu...');
  try {
    const text = await file.text();
    const parsed = JSON.parse(text);
    if (!parsed || typeof parsed !== 'object' || (!parsed.prefs && !parsed.accountsVault)) {
      throw new Error('Tệp này không phải bản sao lưu của FaceSwap Auto.');
    }
    if (isStandaloneMode) {
      if (parsed.prefs && typeof parsed.prefs === 'object') {
        await savePrefsPatch(parsed.prefs);
      }
      let accCount = 0;
      if (parsed.accountsVault && typeof parsed.accountsVault === 'object') {
        accCount = Array.isArray(parsed.accountsVault.saved) ? parsed.accountsVault.saved.length : 0;
        if (bridgeConnected) {
          const sync = await callBridge('IMPORT_VAULT', { vault: parsed.accountsVault });
          applyLocalAccountSync(sync);
        } else {
          notify('Đã khôi phục cài đặt. Hãy kết nối tab aifaceswap.io rồi bấm Khôi phục lại để nạp danh sách tài khoản.');
          return;
        }
      }
      notify(`Đã khôi phục ${accCount} tài khoản và toàn bộ cài đặt!`);
    } else {
      const r = await api('/api/backup/import', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ backup: parsed }),
      });
      notify((r && r.message) || 'Đã khôi phục sao lưu thành công!');
    }
  } catch (e) {
    notify(e.message || 'Tệp sao lưu không hợp lệ');
  }
}

$('btn-settings-export-backup').onclick = () => exportWebBackup('settings');
$('btn-settings-import-backup').onclick = () => triggerWebBackupImport('settings');
$('btn-acc-export-backup').onclick = () => exportWebBackup('account');
$('btn-acc-import-backup').onclick = () => triggerWebBackupImport('account');
$('input-backup-file').onchange = (e) => {
  const f = e.target.files && e.target.files[0];
  if (f) importWebBackupFile(f);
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

// Gallery & Batch download / selection actions
$('btn-download-batch').onclick = () =>
  downloadZipResults({ scope: 'batch', btn: $('btn-download-batch') });
$('btn-gallery-download-all').onclick = () => {
  const visible = getVisibleGalleryEntries();
  if (visible.length === 0) return;
  downloadZipResults({
    scope: 'gallery',
    relPaths: visible.map((e) => e.relPath),
    btn: $('btn-gallery-download-all'),
  });
};
$('btn-gallery-select-mode').onclick = () => {
  gallerySelectionMode = true;
  renderGalleryGrid();
};
$('btn-gallery-exit-select').onclick = exitGallerySelectionMode;
$('btn-gallery-select-all').onclick = () => {
  const visible = getVisibleGalleryEntries();
  const allSelected = visible.length > 0 && visible.every((e) => selectedGallery.has(e.relPath));
  if (allSelected) {
    visible.forEach((e) => selectedGallery.delete(e.relPath));
  } else {
    visible.forEach((e) => selectedGallery.add(e.relPath));
  }
  renderGalleryGrid();
};
$('btn-gallery-download-selected').onclick = () => {
  if (selectedGallery.size === 0) return;
  downloadZipResults({
    relPaths: [...selectedGallery],
    btn: $('btn-gallery-download-selected'),
  });
};
$('btn-gallery-share-selected').onclick = () => {
  if (selectedGallery.size === 0) return;
  const items = galleryEntries
    .filter((e) => selectedGallery.has(e.relPath))
    .map((e, i) => ({ url: e.url, relPath: e.relPath, idx: i + 1 }));
  shareImageItems(items, $('btn-gallery-share-selected'));
};
$('btn-gallery-refresh').onclick = loadGallery;
$('btn-gallery-delete-selected').onclick = () => {
  if (selectedGallery.size === 0) return;
  const count = selectedGallery.size;
  showConfirmDialog({
    title: `Xóa ${count} ảnh đã chọn?`,
    message: `Bạn có chắc muốn xóa ${count} ảnh khỏi Bộ sưu tập? Hành động này không thể hoàn tác.`,
    okText: `Xóa (${count})`,
    onConfirm: async () => {
      await deleteGalleryRelPaths([...selectedGallery]);
      exitGallerySelectionMode();
      showToast(`Đã xóa ${count} ảnh.`, 'success');
    },
  });
};

// ===========================================================================
// BOOT
// ===========================================================================
if (isStandaloneMode) {
  initStandalone();
} else {
  connectServerEvents();
  loadGallery().catch(() => {});
}
