const express = require('express');
const multer = require('multer');
const path = require('path');
const fs = require('fs');
const fsp = fs.promises;

const PORT = Number(process.env.PORT || 3456);
const TARGET_URL = 'https://aifaceswap.io/';
const ALBUM_NAME = 'AIFaceSwap_Auto';
const MOBILE_UA =
  'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

const ROOT_DIR = __dirname;
const DATA_DIR = path.join(ROOT_DIR, 'data');
const UPLOAD_DIR = path.join(DATA_DIR, 'uploads');
const PRESET_DIR = path.join(DATA_DIR, 'face_presets');
const OUTPUT_DIR = path.join(ROOT_DIR, 'output', ALBUM_NAME);
const PREFS_FILE = path.join(DATA_DIR, 'prefs.json');
const PRESETS_FILE = path.join(PRESET_DIR, 'presets.json');
const GUEST_QUOTA_FILE = path.join(DATA_DIR, 'guest_quota.json');
const ACCOUNTS_VAULT_FILE = path.join(DATA_DIR, 'accounts_vault.json');
const BROWSER_PROFILE_DIR = path.join(DATA_DIR, 'browser_profile');
const DEFAULT_GUEST_DAILY_FREE = 3;

for (const dir of [DATA_DIR, UPLOAD_DIR, PRESET_DIR, OUTPUT_DIR]) {
  fs.mkdirSync(dir, { recursive: true });
}

// ---------------------------------------------------------------------------
// App State & Persistence
// ---------------------------------------------------------------------------
const defaultPrefs = {
  maxBatchLimit: 100, // 0 = không giới hạn
  concurrency: 1, // 1 | 2 ảnh xử lý cùng lúc (tự hạ về 1 nếu web báo bận)
  imageQualityMode: 'original', // original (giữ nguyên 100%) | balanced (tối đa 2048px, JPEG 92%)
  outputFormat: 'jpg', // jpg (chuyển .webp sang .jpg 96%) | original (giữ nguyên định dạng web)
  autoRetry: true,
  runInBackground: true,
  keepScreenOn: true,
  notifyOnDone: true,
  folderMode: 'defaultRoot', // defaultRoot | byDate | custom
  customFolderName: '',
  autoUseCredits: true,
  autoDailyCheckIn: true,
  autoSwitchAccount: true,
  lastPresetId: '',
};

function todayUtcStr() {
  return new Date().toISOString().slice(0, 10);
}

let prefs = { ...defaultPrefs };
let guestQuota = {
  dateUtc: todayUtcStr(),
  used: 0,
  limit: DEFAULT_GUEST_DAILY_FREE,
  exhausted: false,
};
let facePresets = [];
let sourceFace = null; // { path, name, presetId }
let targets = []; // [{ id, path, name, status, savedRelPath, savedUrl, errorMessage }]
let account = {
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
};
let savedAccounts = [];
let accountsVaultCache = null;
let vaultRestoredToBrowser = false;

let isRunning = false;
let cancelRequested = false;
let hitNeedLogin = false;
let statusLog = 'Sẵn sàng';
let runTotalCount = 0;
let runProcessedCount = 0;
let itemDurationMs = [];

const sseClients = new Set();

async function writeFileAtomically(targetPath, content) {
  const tmpPath = `${targetPath}.tmp`;
  try {
    await fsp.writeFile(tmpPath, content, 'utf8');
    await fsp.rename(tmpPath, targetPath);
  } catch (_) {
    await fsp.writeFile(targetPath, content, 'utf8');
  }
}

async function saveAccountsVault(vault) {
  if (!vault || typeof vault !== 'object') return;
  accountsVaultCache = vault;
  try {
    await writeFileAtomically(ACCOUNTS_VAULT_FILE, JSON.stringify(vault, null, 2));
  } catch (_) {}
}

function hydrateAccountsFromVault(vault) {
  if (!vault || !Array.isArray(vault.saved) || vault.saved.length === 0) return;
  const activeKey = String(vault.activeKey || '');
  const activeToken = String(vault.activeToken || '');
  const list = [];
  let act = null;
  for (const a of vault.saved) {
    if (!a || typeof a !== 'object') continue;
    const k = String(a.key || '');
    const tok = String(a.token || '');
    const isActive = Boolean(activeToken && ((activeKey && k === activeKey) || (tok && tok === activeToken)));
    const item = {
      key: k,
      name: String(a.name || ''),
      email: String(a.email || ''),
      planName: String(a.planName || 'free') || 'free',
      points: Number(a.points || 0) || 0,
      freePoints: Number(a.freePoints || 0) || 0,
      claimedPoints: Boolean(a.claimedPoints),
      claimedDays: Number(a.claimedDays || 0) || 0,
      canClaimPoints: Number(a.canClaimPoints || 0) || 0,
      isActive,
      expired: Boolean(a.expired),
    };
    list.push(item);
    if (isActive && !item.expired) {
      act = {
        key: item.key,
        loggedIn: true,
        name: item.name,
        email: item.email,
        planName: item.planName,
        points: item.points,
        freePoints: item.freePoints,
        claimedPoints: item.claimedPoints,
        claimedDays: item.claimedDays,
        canClaimPoints: item.canClaimPoints,
      };
    }
  }
  if (list.length > 0) {
    savedAccounts = list;
    if (act) account = act;
  }
}

function ensureGuestQuotaToday() {
  const today = todayUtcStr();
  if (guestQuota.dateUtc !== today) {
    guestQuota = {
      dateUtc: today,
      used: 0,
      limit: DEFAULT_GUEST_DAILY_FREE,
      exhausted: false,
    };
    saveGuestQuota().catch(() => {});
  }
}

function getGuestQuotaPublic() {
  ensureGuestQuotaToday();
  const remaining = guestQuota.exhausted
    ? 0
    : Math.max(0, Number(guestQuota.limit || DEFAULT_GUEST_DAILY_FREE) - Number(guestQuota.used || 0));
  return {
    dateUtc: guestQuota.dateUtc,
    used: Number(guestQuota.used || 0),
    limit: Number(guestQuota.limit || DEFAULT_GUEST_DAILY_FREE),
    remaining,
    exhausted: Boolean(guestQuota.exhausted || remaining <= 0),
  };
}

async function saveGuestQuota() {
  await writeFileAtomically(GUEST_QUOTA_FILE, JSON.stringify(guestQuota, null, 2));
}

function recordGuestSwapSuccess() {
  ensureGuestQuotaToday();
  guestQuota.used = Number(guestQuota.used || 0) + 1;
  if (guestQuota.used > guestQuota.limit) {
    guestQuota.limit = guestQuota.used;
  }
  guestQuota.exhausted = false;
  saveGuestQuota().catch(() => {});
}

function markGuestQuotaExhausted() {
  ensureGuestQuotaToday();
  guestQuota.exhausted = true;
  if (guestQuota.used > guestQuota.limit) {
    guestQuota.limit = guestQuota.used;
  }
  saveGuestQuota().catch(() => {});
}

function loadLocalData() {
  try {
    if (fs.existsSync(PREFS_FILE)) {
      const raw = JSON.parse(fs.readFileSync(PREFS_FILE, 'utf8'));
      prefs = { ...defaultPrefs, ...raw };
      prefs.concurrency = Math.max(1, Math.min(2, Number(prefs.concurrency || 1)));
    }
  } catch (_) {}

  try {
    if (fs.existsSync(ACCOUNTS_VAULT_FILE)) {
      const raw = JSON.parse(fs.readFileSync(ACCOUNTS_VAULT_FILE, 'utf8'));
      if (raw && typeof raw === 'object') {
        accountsVaultCache = raw;
        hydrateAccountsFromVault(raw);
      }
    }
  } catch (_) {}

  try {
    if (fs.existsSync(GUEST_QUOTA_FILE)) {
      const raw = JSON.parse(fs.readFileSync(GUEST_QUOTA_FILE, 'utf8'));
      if (raw && raw.dateUtc === todayUtcStr()) {
        guestQuota = {
          dateUtc: raw.dateUtc,
          used: Math.max(0, Number(raw.used || 0)),
          limit: Math.max(DEFAULT_GUEST_DAILY_FREE, Number(raw.limit || DEFAULT_GUEST_DAILY_FREE)),
          exhausted: Boolean(raw.exhausted),
        };
      }
    }
  } catch (_) {}

  try {
    if (fs.existsSync(PRESETS_FILE)) {
      const raw = JSON.parse(fs.readFileSync(PRESETS_FILE, 'utf8'));
      if (Array.isArray(raw)) {
        facePresets = raw.filter((p) => p && p.id && p.path && fs.existsSync(p.path));
      }
    }
  } catch (_) {}

  if (prefs.lastPresetId) {
    const found = facePresets.find((p) => p.id === prefs.lastPresetId);
    if (found) {
      sourceFace = { path: found.path, name: found.name, presetId: found.id };
    }
  }
}

async function savePrefs() {
  await writeFileAtomically(PREFS_FILE, JSON.stringify(prefs, null, 2));
}

async function savePresetsFile() {
  await writeFileAtomically(PRESETS_FILE, JSON.stringify(facePresets, null, 2));
}

function sanitizeFolderName(raw) {
  return String(raw || '')
    .trim()
    .replace(/[\\/:*?"<>|]+/g, '_')
    .replace(/\s+/g, '_')
    .replace(/^[._]+|[._]+$/g, '');
}

function effectiveSaveSubfolder() {
  if (prefs.folderMode === 'byDate') {
    const now = new Date();
    const y = now.getFullYear();
    const m = String(now.getMonth() + 1).padStart(2, '0');
    const d = String(now.getDate()).padStart(2, '0');
    return `${y}-${m}-${d}`;
  }
  if (prefs.folderMode === 'custom') {
    return sanitizeFolderName(prefs.customFolderName);
  }
  return '';
}

function effectiveSaveAlbumDisplay() {
  const sub = effectiveSaveSubfolder();
  return sub ? `${ALBUM_NAME}/${sub}` : ALBUM_NAME;
}

function detectImageFormat(buf) {
  if (
    buf.length >= 12 &&
    buf[0] === 0x52 &&
    buf[1] === 0x49 &&
    buf[2] === 0x46 &&
    buf[3] === 0x46 &&
    buf[8] === 0x57 &&
    buf[9] === 0x45 &&
    buf[10] === 0x42 &&
    buf[11] === 0x50
  ) {
    return { ext: 'webp', mime: 'image/webp' };
  }
  if (
    buf.length >= 4 &&
    buf[0] === 0x89 &&
    buf[1] === 0x50 &&
    buf[2] === 0x4e &&
    buf[3] === 0x47
  ) {
    return { ext: 'png', mime: 'image/png' };
  }
  return { ext: 'jpg', mime: 'image/jpeg' };
}

function formatEta() {
  if (runTotalCount <= 0) return '';
  const remaining = Math.max(0, Math.min(runTotalCount, runTotalCount - runProcessedCount));
  if (remaining === 0) return 'Sắp xong';
  if (itemDurationMs.length === 0) return 'Đang ước tính thời gian...';
  const avgMs =
    itemDurationMs.reduce((a, b) => a + b, 0) / itemDurationMs.length;
  const activeWorkers = Math.max(1, Math.min(Number(prefs.concurrency || 1), remaining));
  const estSec = Math.max(
    1,
    Math.min(36000, Math.round((avgMs * remaining) / activeWorkers / 1000))
  );
  if (estSec < 60) return `Còn ~${estSec}s`;
  const mins = Math.floor(estSec / 60);
  const secs = estSec % 60;
  return secs === 0 ? `Còn ~${mins}p` : `Còn ~${mins}p ${secs}s`;
}

function getPublicState() {
  const completedCount = targets.filter((t) => t.status === 'done').length;
  const errorCount = targets.filter((t) => t.status === 'error').length;
  return {
    prefs,
    albumDisplay: effectiveSaveAlbumDisplay(),
    sourceFace: sourceFace
      ? {
          name: sourceFace.name,
          presetId: sourceFace.presetId || null,
          url: `/api/file?p=${encodeURIComponent(sourceFace.path)}`,
        }
      : null,
    facePresets: facePresets.map((p) => ({
      id: p.id,
      name: p.name,
      url: `/api/file?p=${encodeURIComponent(p.path)}`,
    })),
    targets: targets.map((t) => ({
      id: t.id,
      name: t.name,
      status: t.status,
      originalUrl: `/api/file?p=${encodeURIComponent(t.path)}`,
      savedUrl: t.savedUrl || null,
      savedRelPath: t.savedRelPath || null,
      errorMessage: t.errorMessage || null,
      retryCount: t.retryCount || 0,
    })),
    account,
    guestQuota: getGuestQuotaPublic(),
    savedAccounts,
    isRunning,
    hitNeedLogin,
    statusLog,
    completedCount,
    errorCount,
    runTotalCount,
    runProcessedCount,
    eta: isRunning ? formatEta() : '',
  };
}

function broadcastState() {
  const payload = `data: ${JSON.stringify(getPublicState())}\n\n`;
  for (const res of sseClients) {
    try {
      res.write(payload);
    } catch (_) {
      sseClients.delete(res);
    }
  }
}

// ---------------------------------------------------------------------------
// Playwright Browser Engine (Mirrors Flutter InAppWebView automation)
// ---------------------------------------------------------------------------
let browserContext = null;
let browserPage = null;
let browserHeadless = true;

async function ensureBrowser({ headless = true } = {}) {
  let playwright;
  try {
    playwright = require('playwright');
  } catch (e) {
    throw new Error(
      'Chưa cài đặt Playwright. Hãy chạy "npm install && npx playwright install chromium" trong thư mục web_app.'
    );
  }

  if (browserContext && browserHeadless !== headless) {
    await browserContext.close().catch(() => {});
    browserContext = null;
    browserPage = null;
  }

  if (!browserContext) {
    browserHeadless = headless;
    browserContext = await playwright.chromium.launchPersistentContext(
      BROWSER_PROFILE_DIR,
      {
        headless,
        userAgent: MOBILE_UA,
        locale: 'vi-VN',
        viewport: { width: 430, height: 900 },
        args: [
          '--disable-blink-features=AutomationControlled',
          '--no-sandbox',
          '--disable-setuid-sandbox',
          '--disable-dev-shm-usage',
          '--disable-gpu',
          '--disable-extensions',
          '--disable-background-networking',
          '--disable-renderer-backgrounding',
          '--disable-backgrounding-occluded-windows',
        ],
      }
    );
    await browserContext.addInitScript(() => {
      Object.defineProperty(navigator, 'webdriver', { get: () => undefined });
      Object.defineProperty(navigator, 'languages', {
        get: () => ['vi-VN', 'vi', 'en-US', 'en'],
      });
      if (!window.chrome) window.chrome = { runtime: {} };

      // Cô lập currentTaskStatus theo từng tab để 3 tab song song không ghi đè task của nhau
      if (!window.__FS_TASK_ISOLATED__) {
        window.__FS_TASK_ISOLATED__ = true;
        const mem = new Map();
        const isTaskKey = (k) => {
          const s = String(k || '').toLowerCase();
          return s.includes('currenttaskstatus') || s.includes('taskstatus');
        };
        try {
          const proto = Storage.prototype;
          const origGet = proto.getItem;
          const origSet = proto.setItem;
          const origRemove = proto.removeItem;
          proto.getItem = function (key) {
            if (this === window.localStorage && isTaskKey(key)) {
              return mem.has(String(key)) ? mem.get(String(key)) : null;
            }
            return origGet.call(this, key);
          };
          proto.setItem = function (key, val) {
            if (this === window.localStorage && isTaskKey(key)) {
              mem.set(String(key), String(val));
              return;
            }
            return origSet.call(this, key, val);
          };
          proto.removeItem = function (key) {
            if (this === window.localStorage && isTaskKey(key)) {
              mem.delete(String(key));
              return;
            }
            return origRemove.call(this, key);
          };
        } catch (_) {}
      }
    });
    // Chặn quảng cáo, tracking, video, font và ảnh demo trang chủ để tải trang cực nhanh trên Render Free
    // (KHÔNG chặn API, JS, Cloudflare Turnstile hay ảnh kết quả từ CDN/blob)
    const blockedHosts = [
      'googletagmanager.com',
      'google-analytics.com',
      'googlesyndication.com',
      'doubleclick.net',
      'googleadservices.com',
      'connect.facebook.net',
      'clarity.ms',
      'hotjar.com',
      'adservice.google.',
      'youtube.com',
      'ytimg.com',
      'vimeo.com',
      'tiktok.com',
      'sentry.io',
      'intercom.io',
      'crisp.chat',
      'tawk.to',
    ];
    await browserContext.route('**/*', (route) => {
      const req = route.request();
      const resType = req.resourceType();
      const url = req.url().toLowerCase();
      if (resType === 'media' || resType === 'font') {
        return route.abort();
      }
      if (blockedHosts.some((h) => url.includes(h))) {
        return route.abort();
      }
      // Chặn các ảnh banner/mẫu minh họa tĩnh của trang chủ aifaceswap.io (giữ nguyên blob:, data:, và CDN ảnh kết quả)
      if (
        resType === 'image' &&
        url.includes('aifaceswap.io') &&
        !url.includes('imgurl=') &&
        (url.includes('/images/') ||
          url.includes('/img/') ||
          url.includes('/assets/') ||
          url.includes('/banner') ||
          url.includes('/demo') ||
          url.includes('/sample') ||
          url.includes('/static/'))
      ) {
        return route.abort();
      }
      return route.continue();
    });
    browserContext.on('close', () => {
      browserContext = null;
      browserPage = null;
    });
  }

  if (!browserPage || browserPage.isClosed()) {
    const pages = browserContext.pages();
    browserPage = pages.length > 0 ? pages[0] : await browserContext.newPage();
  }

  return browserPage;
}

let lastPageLoadAt = 0;

async function loadFreshPage(targetPage = null, { hardReset = false } = {}) {
  const page = targetPage || (await ensureBrowser({ headless: browserHeadless }));
  try {
    await page.evaluate(() => {
      Object.keys(localStorage).forEach((k) => {
        if (k.includes('currentTaskStatus')) localStorage.removeItem(k);
      });
      window.__fsLastCreditConfirmAt = 0;
      window.__fsOldPageStamp = 1;
    });
  } catch (_) {}

  if (hardReset) {
    try {
      await page.goto('about:blank', { waitUntil: 'commit', timeout: 5000 });
    } catch (_) {}
  }

  // Dùng domcontentloaded thay vì load để không bị kẹt 25s chờ ảnh/video trang trí trên Render Free
  let navOk = false;
  try {
    await page.goto(TARGET_URL, { waitUntil: 'domcontentloaded', timeout: 20000 });
    navOk = true;
  } catch (_) {}

  // Xác minh trang thật sự vừa tải mới (tránh kẹt lại DOM cũ mang token đã hết hạn khi goto lỗi/timeout)
  const stillStale = await page
    .evaluate(() => window.__fsOldPageStamp === 1)
    .catch(() => !navOk);
  if (stillStale) {
    try {
      await page.goto('about:blank', { waitUntil: 'commit', timeout: 5000 });
      await page.goto(TARGET_URL, { waitUntil: 'domcontentloaded', timeout: 22000 });
    } catch (_) {}
  }

  await page
    .waitForFunction(
      () =>
        Boolean(
          window.MYGLOBAL &&
            window.MYGLOBAL.verify_axios &&
            window.MYUtils &&
            window.CryptoJS &&
            window.crypto &&
            window.crypto.subtle &&
            typeof window.crypto.subtle.signx === 'function' &&
            (document.querySelector('#sourceImage input[type="file"]') ||
              document.querySelectorAll('#faceswap input[type="file"]').length >= 2)
        ),
      { timeout: 15000 }
    )
    .catch(() => {});

  // Đợi Fingerprint2 (MYUtils.userFP) tính xong trước khi cho bấm Start — nếu bấm khi fp còn rỗng,
  // aifaceswap.io sẽ trả về HTTP 601/641/642 ("The page has expired")!
  await page
    .waitForFunction(
      () =>
        Boolean(
          window.MYUtils &&
            window.MYUtils.userFP &&
            window.MYUtils.userFP !== '817ddfb1-ea6c-4e07-b37d-3aa9281e4fb7'
        ),
      { timeout: 6000 }
    )
    .catch(() => {});

  if (!targetPage || targetPage === browserPage) {
    lastPageLoadAt = Date.now();
  }
  await page.waitForTimeout(450);
  return page;
}

const ACCOUNT_JS_HELPERS = `
  const SAVED_KEY = 'faceswap_auto_saved_accounts_v1';
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  function getStore() {
    return (window.useUserStore && window.pinia)
      ? window.useUserStore(window.pinia)
      : null;
  }
  function accountKey(user, token) {
    const email = (user && user.email ? String(user.email) : '').trim().toLowerCase();
    if (email) return 'email:' + email;
    const uid = user && (user.id ?? user.uid ?? user.user_id);
    if (uid !== undefined && uid !== null && String(uid).trim() !== '') {
      return 'uid:' + String(uid).trim();
    }
    return 'tok:' + String(token || '').slice(0, 16);
  }
  function getClaimList(store) {
    if (store && store.globalConfig && Array.isArray(store.globalConfig.claim_points_list)) {
      return store.globalConfig.claim_points_list;
    }
    if (window.configData && Array.isArray(window.configData.claim_points_list)) {
      return window.configData.claim_points_list;
    }
    try {
      const cfg = window.CommonHistory ? window.CommonHistory.getItem('globalConfig') : null;
      if (cfg && Array.isArray(cfg.claim_points_list)) return cfg.claim_points_list;
    } catch (_) {}
    return null;
  }
  function calcCanClaim(u, claimList) {
    if (!u || typeof u !== 'object') return 0;
    if (!u.email && !u.name && !u.id && !u.uid && !u.user_id) return 0;
    const rawMax = u.max_free_points;
    const maxFree = (rawMax !== undefined && rawMax !== null) ? (Number(rawMax) || 0) : 150;
    const freePts = Number(u.free_points ?? 0) || 0;
    const remaining = maxFree - freePts;
    if (remaining <= 0) return 0;
    let dayIdx = u.claimed_points
      ? Number(u.claimed_days || 0)
      : (Number(u.claimed_days || 0) + 1);
    if (dayIdx < 1) dayIdx = 1;
    if (dayIdx > 4) dayIdx = 5;
    let dayReward = 15;
    if (Array.isArray(claimList) && claimList.length >= dayIdx) {
      dayReward = Number(claimList[dayIdx - 1] ?? 15) || 15;
    }
    return remaining > dayReward ? dayReward : remaining;
  }
  function loadSaved() {
    try {
      const raw = localStorage.getItem(SAVED_KEY);
      const arr = raw ? JSON.parse(raw) : [];
      return Array.isArray(arr) ? arr : [];
    } catch (_) {
      return [];
    }
  }
  function writeSaved(list) {
    try {
      localStorage.setItem(SAVED_KEY, JSON.stringify(list));
    } catch (_) {}
  }
  function upsertSaved(list, user, token, claimList, expired) {
    if (!token) return list;
    const key = accountKey(user, token);
    const prevIdx = list.findIndex((a) => a && (a.key === key || (a.token && a.token === token)));
    const prev = prevIdx >= 0 ? list[prevIdx] : {};
    const entry = {
      key,
      token,
      name: String((user && user.name) || prev.name || ''),
      email: String((user && user.email) || prev.email || ''),
      planName: String((user && user.plan_name) || prev.planName || 'free') || 'free',
      points: Number((user && user.points) ?? prev.points ?? 0) || 0,
      freePoints: Number((user && user.free_points) ?? prev.freePoints ?? 0) || 0,
      claimedPoints: Boolean(user && user.claimed_points !== undefined ? user.claimed_points : prev.claimedPoints),
      claimedDays: Number((user && user.claimed_days) ?? prev.claimedDays ?? 0) || 0,
      canClaimPoints: user ? calcCanClaim(user, claimList) : (Number(prev.canClaimPoints || 0) || 0),
      expired: Boolean(expired),
      updatedAt: Date.now()
    };
    const next = list.filter((_, idx) => idx !== prevIdx);
    next.unshift(entry);
    return next;
  }
  async function fetchVerifyToken(token) {
    try {
      const resp = await fetch('/api/account/verify_token', {
        method: 'GET',
        headers: {
          'Authorization': 'Bearer ' + token,
          'Accept': 'application/json'
        }
      });
      let json = null;
      try { json = await resp.json(); } catch (_) {}
      return { ok: resp.ok, status: resp.status, json };
    } catch (e) {
      return { ok: false, status: 0, error: String(e) };
    }
  }
  function buildSyncResult(store, token, user, list, claimList) {
    const activeKey = token ? accountKey(user, token) : '';
    const active = {
      key: activeKey,
      loggedIn: Boolean(token),
      name: String((user && user.name) || ''),
      email: String((user && user.email) || ''),
      planName: String((user && user.plan_name) || 'free') || 'free',
      points: Number((user && user.points) || 0) || 0,
      freePoints: Number((user && user.free_points) || 0) || 0,
      claimedPoints: Boolean(user && user.claimed_points),
      claimedDays: Number((user && user.claimed_days) || 0) || 0,
      canClaimPoints: store ? (Number(store.canClaimPoints || 0) || calcCanClaim(user, claimList)) : calcCanClaim(user, claimList)
    };
    const saved = list.map((acc) => ({
      key: String(acc.key || ''),
      name: String(acc.name || ''),
      email: String(acc.email || ''),
      planName: String(acc.planName || 'free') || 'free',
      points: Number(acc.points || 0) || 0,
      freePoints: Number(acc.freePoints || 0) || 0,
      claimedPoints: Boolean(acc.claimedPoints),
      claimedDays: Number(acc.claimedDays || 0) || 0,
      canClaimPoints: Number(acc.canClaimPoints || 0) || 0,
      isActive: Boolean(token && (acc.key === activeKey || (acc.token && acc.token === token))),
      expired: Boolean(acc.expired)
    }));
    const vault = {
      activeKey,
      activeToken: String(token || ''),
      activeUser: (token && user && typeof user === 'object' && Object.keys(user).length > 0) ? user : null,
      saved: list,
      updatedAt: Date.now()
    };
    return { active, saved, vault };
  }
`;

function applySyncPayload(payload, { allowOverwriteEmpty = false } = {}) {
  if (!payload || typeof payload !== 'object') return;
  if (payload.active && typeof payload.active === 'object') {
    account = {
      key: String(payload.active.key || ''),
      loggedIn: Boolean(payload.active.loggedIn),
      name: String(payload.active.name || ''),
      email: String(payload.active.email || ''),
      planName: String(payload.active.planName || 'free'),
      points: Number(payload.active.points || 0),
      freePoints: Number(payload.active.freePoints || 0),
      claimedPoints: Boolean(payload.active.claimedPoints),
      claimedDays: Number(payload.active.claimedDays || 0),
      canClaimPoints: Number(payload.active.canClaimPoints || 0),
    };
    if (account.loggedIn) hitNeedLogin = false;
  }
  if (Array.isArray(payload.saved)) {
    savedAccounts = payload.saved.map((a) => ({
      key: String(a.key || ''),
      name: String(a.name || ''),
      email: String(a.email || ''),
      planName: String(a.planName || 'free'),
      points: Number(a.points || 0),
      freePoints: Number(a.freePoints || 0),
      claimedPoints: Boolean(a.claimedPoints),
      claimedDays: Number(a.claimedDays || 0),
      canClaimPoints: Number(a.canClaimPoints || 0),
      isActive: Boolean(a.isActive),
      expired: Boolean(a.expired),
    }));
  }
  if (payload.vault && typeof payload.vault === 'object') {
    const incomingSaved = Array.isArray(payload.vault.saved) ? payload.vault.saved : [];
    const cachedSaved = (accountsVaultCache && Array.isArray(accountsVaultCache.saved)) ? accountsVaultCache.saved : [];
    const canWrite = allowOverwriteEmpty || vaultRestoredToBrowser || incomingSaved.length > 0 || cachedSaved.length === 0;
    if (canWrite) {
      saveAccountsVault(payload.vault).catch(() => {});
    }
  }
  broadcastState();
}

async function ensureOnTargetOrigin() {
  const page = await ensureBrowser({ headless: browserHeadless });
  const url = page.url();
  if (!url || !url.includes('aifaceswap.io')) {
    await loadFreshPage();
  }
  return page;
}

async function restoreAccountsVaultToBrowser({ overrideVault = null, forceSwitchActive = false, targetPage = null } = {}) {
  const vault = overrideVault || accountsVaultCache;
  if (!vault || ((!Array.isArray(vault.saved) || vault.saved.length === 0) && !vault.activeToken)) {
    vaultRestoredToBrowser = true;
    return null;
  }
  const page = targetPage || (await ensureOnTargetOrigin());
  const payload = await page.evaluate(
    new Function(
      'args',
      `return (async () => {
        const { vaultData, forceSwitchActive } = args;
        ${ACCOUNT_JS_HELPERS}
        for (let k = 0; k < 20; k++) {
          if (getStore() || window.CommonHistory) break;
          await sleep(250);
        }
        const store = getStore();
        const claimList = getClaimList(store);
        let list = loadSaved();
        const incoming = (vaultData && Array.isArray(vaultData.saved)) ? vaultData.saved : [];
        let changed = false;
        for (const item of incoming) {
          if (!item || !item.token) continue;
          const k = String(item.key || accountKey(item, item.token));
          const idx = list.findIndex((a) => a && (a.key === k || (a.token && a.token === item.token)));
          if (idx < 0) {
            list.push({
              key: k,
              token: String(item.token),
              name: String(item.name || ''),
              email: String(item.email || ''),
              planName: String(item.planName || 'free'),
              points: Number(item.points || 0) || 0,
              freePoints: Number(item.freePoints || 0) || 0,
              claimedPoints: Boolean(item.claimedPoints),
              claimedDays: Number(item.claimedDays || 0) || 0,
              canClaimPoints: Number(item.canClaimPoints || 0) || 0,
              expired: Boolean(item.expired),
              updatedAt: Number(item.updatedAt || Date.now()) || Date.now()
            });
            changed = true;
          } else {
            const cur = list[idx];
            if ((cur.expired && !item.expired) || (Number(item.updatedAt || 0) > Number(cur.updatedAt || 0))) {
              list[idx] = Object.assign({}, cur, item, { key: k, token: String(item.token) });
              changed = true;
            }
          }
        }
        if (changed) writeSaved(list);

        let token = (store && store.id_token) || (window.CommonHistory && window.CommonHistory.getItem('id_token')) || '';
        let user = (store && store.user && Object.keys(store.user).length > 0)
          ? store.user
          : ((window.CommonHistory && window.CommonHistory.getItem('user')) || null);
        const desiredToken = String((vaultData && vaultData.activeToken) || '');
        if (desiredToken && (!token || forceSwitchActive)) {
          const r = await fetchVerifyToken(desiredToken);
          if (r.ok && r.json && r.json.code == 200 && r.json.data) {
            const d = r.json.data;
            if (!d.api_token) d.api_token = desiredToken;
            if (store && typeof store.onSignIn === 'function') {
              store.onSignIn(r.json, 'verify_token');
            } else if (window.CommonHistory) {
              window.CommonHistory.setItem('id_token', d.api_token);
              window.CommonHistory.setItem('user', d);
            }
            token = d.api_token;
            user = d;
            list = upsertSaved(list, d, d.api_token, claimList, false);
            writeSaved(list);
          } else if (r.status === 0 && window.CommonHistory) {
            window.CommonHistory.setItem('id_token', desiredToken);
            if (vaultData.activeUser && typeof vaultData.activeUser === 'object') {
              window.CommonHistory.setItem('user', vaultData.activeUser);
              user = vaultData.activeUser;
            }
            token = desiredToken;
          }
        }
        return buildSyncResult(getStore(), token, user, list, claimList);
      })();`
    ),
    { vaultData: vault, forceSwitchActive }
  );
  vaultRestoredToBrowser = true;
  if (payload) applySyncPayload(payload);
  return payload;
}

async function refreshAccountState({ verifyWithServer = false, targetPage = null, allowOverwriteEmpty = false } = {}) {
  const page = targetPage || (await ensureOnTargetOrigin());
  if (!vaultRestoredToBrowser) {
    await restoreAccountsVaultToBrowser({ targetPage: page }).catch(() => {
      vaultRestoredToBrowser = true;
    });
  }
  const payload = await page.evaluate(
    new Function(
      'verifyWithServer',
      `return (async () => {
        ${ACCOUNT_JS_HELPERS}
        for (let k = 0; k < 20; k++) {
          if (getStore() || window.CommonHistory) break;
          await sleep(250);
        }
        const store = getStore();
        let token = (store && store.id_token) || (window.CommonHistory && window.CommonHistory.getItem('id_token')) || '';
        let user = (store && store.user && Object.keys(store.user).length > 0)
          ? store.user
          : ((window.CommonHistory && window.CommonHistory.getItem('user')) || null);
        const claimList = getClaimList(store);
        let list = loadSaved();
        if (verifyWithServer && token) {
          const r = await fetchVerifyToken(token);
          if (r.ok && r.json && r.json.code == 200 && r.json.data) {
            user = r.json.data;
            if (!user.api_token) user.api_token = token;
            if (store && typeof store.onSignIn === 'function') {
              store.onSignIn(r.json, 'verify_token');
            } else if (window.CommonHistory) {
              window.CommonHistory.setItem('user', user);
            }
            list = upsertSaved(list, user, token, claimList, false);
            writeSaved(list);
          } else if (r.status === 401) {
            list = upsertSaved(list, user, token, claimList, true);
            writeSaved(list);
          }
        } else if (token) {
          list = upsertSaved(list, user, token, claimList, false);
          writeSaved(list);
        }
        return buildSyncResult(store, token, user, list, claimList);
      })();`
    ),
    verifyWithServer
  );
  applySyncPayload(payload, { allowOverwriteEmpty });
  return payload;
}

async function syncCreditsAfterSwap(page) {
  if (!account.loggedIn) {
    recordGuestSwapSuccess();
    broadcastState();
    return;
  }
  const prevTotal = Number(account.points || 0) + Number(account.freePoints || 0);
  // Đọc ngay số credits mới nhất từ Pinia (trước khi trang bị reload) rồi xác thực từ server
  let verified = false;
  try {
    const syncRes = await Promise.race([
      refreshAccountState({ verifyWithServer: true, targetPage: page }),
      new Promise((r) => setTimeout(() => r(null), 4000)),
    ]);
    verified = Boolean(syncRes && syncRes.active && syncRes.active.loggedIn);
  } catch (_) {}
  const newTotal = Number(account.points || 0) + Number(account.freePoints || 0);
  // Nếu máy chủ trả về quá chậm (timeout), trừ lạc quan 1 credit để giao diện cập nhật ngay
  if (!verified && newTotal === prevTotal && prevTotal > 0) {
    if (account.freePoints > 0) {
      account.freePoints = Math.max(0, account.freePoints - 1);
    } else if (account.points > 0) {
      account.points = Math.max(0, account.points - 1);
    }
    const idx = savedAccounts.findIndex((a) => a.key && a.key === account.key);
    if (idx >= 0) {
      savedAccounts[idx].freePoints = account.freePoints;
      savedAccounts[idx].points = account.points;
    }
    broadcastState();
  }
}

async function checkAllSavedAccountsCredits() {
  const page = await ensureOnTargetOrigin();
  const payload = await page.evaluate(
    new Function(
      `return (async () => {
        ${ACCOUNT_JS_HELPERS}
        for (let k = 0; k < 20; k++) {
          if (getStore() || window.CommonHistory) break;
          await sleep(250);
        }
        const store = getStore();
        const activeToken = (store && store.id_token) || (window.CommonHistory && window.CommonHistory.getItem('id_token')) || '';
        let activeUser = (store && store.user) || (window.CommonHistory && window.CommonHistory.getItem('user')) || null;
        const claimList = getClaimList(store);
        let list = loadSaved();
        if (activeToken) {
          list = upsertSaved(list, activeUser, activeToken, claimList, false);
        }
        for (let i = 0; i < list.length; i++) {
          const acc = list[i];
          if (!acc || !acc.token) continue;
          const r = await fetchVerifyToken(acc.token);
          if (r.ok && r.json && r.json.code == 200 && r.json.data) {
            const d = r.json.data;
            acc.name = String(d.name || acc.name || '');
            acc.email = String(d.email || acc.email || '');
            acc.planName = String(d.plan_name || acc.planName || 'free') || 'free';
            acc.points = Number(d.points ?? 0) || 0;
            acc.freePoints = Number(d.free_points ?? 0) || 0;
            acc.claimedPoints = Boolean(d.claimed_points);
            acc.claimedDays = Number(d.claimed_days ?? 0) || 0;
            acc.canClaimPoints = calcCanClaim(d, claimList);
            acc.expired = false;
            acc.updatedAt = Date.now();
            if (activeToken && acc.token === activeToken) {
              activeUser = d;
              if (store && store.user) Object.assign(store.user, d);
              if (window.CommonHistory) window.CommonHistory.setItem('user', d);
            }
          } else if (r.status === 401) {
            acc.expired = true;
            acc.updatedAt = Date.now();
          }
        }
        writeSaved(list);
        return buildSyncResult(store, activeToken, activeUser, list, claimList);
      })();`
    )
  );
  applySyncPayload(payload);
  return payload;
}

async function switchSavedAccount(targetKey, { allowWhileRunning = false } = {}) {
  if (isRunning && !allowWhileRunning) {
    return {
      ok: false,
      message: 'Hãy dừng tiến trình tạo ảnh trước khi chuyển tài khoản.',
    };
  }
  const page = await ensureOnTargetOrigin();
  const res = await page.evaluate(
    new Function(
      'targetKey',
      `return (async () => {
        ${ACCOUNT_JS_HELPERS}
        for (let k = 0; k < 20; k++) {
          if (getStore() && window.CommonHistory) break;
          await sleep(250);
        }
        const store = getStore();
        let list = loadSaved();
        const idx = list.findIndex((a) => a.key === targetKey);
        if (idx < 0 || !list[idx].token) {
          return { ok: false, message: 'Không tìm thấy phiên tài khoản đã lưu.' };
        }
        const acc = list[idx];
        const r = await fetchVerifyToken(acc.token);
        if (r.status === 401) {
          acc.expired = true;
          acc.updatedAt = Date.now();
          writeSaved(list);
          return { ok: false, expired: true, message: 'Phiên tài khoản đã hết hạn, vui lòng đăng nhập lại.' };
        }
        if (r.status === 0) {
          return { ok: false, message: 'Không thể kết nối máy chủ để xác thực tài khoản.' };
        }
        if (!r.ok || !r.json || r.json.code != 200 || !r.json.data) {
          return { ok: false, message: (r.json && r.json.message) ? String(r.json.message) : 'Không thể chuyển tài khoản lúc này.' };
        }
        const d = r.json.data;
        if (!d.api_token) d.api_token = acc.token;
        if (store && typeof store.onSignIn === 'function') {
          store.onSignIn(r.json, 'verify_token');
        } else if (window.CommonHistory) {
          window.CommonHistory.setItem('id_token', d.api_token);
          window.CommonHistory.setItem('user', d);
        }
        const claimList = getClaimList(store);
        list = upsertSaved(list, d, d.api_token, claimList, false);
        writeSaved(list);
        return {
          ok: true,
          message: 'Đã chuyển sang tài khoản ' + String(d.name || d.email || 'tài khoản'),
          sync: buildSyncResult(getStore(), d.api_token, d, list, claimList)
        };
      })();`
    ),
    targetKey
  );
  if (res && res.ok && res.sync) {
    applySyncPayload(res.sync);
  }
  return res || { ok: false, message: 'Không thể chuyển tài khoản lúc này.' };
}

async function claimDailyCredits() {
  const page = await ensureOnTargetOrigin();
  const res = await page.evaluate(async () => {
    if (!window.MYGLOBAL || !window.MYGLOBAL.verify_axios) {
      return { ok: false, message: 'Trang web chưa sẵn sàng, hãy thử lại.' };
    }
    try {
      const r = await window.MYGLOBAL.verify_axios({
        url: '/api/profile/claim_points',
        method: 'post',
      });
      if (r && r.code == 200) {
        const store =
          window.useUserStore && window.pinia
            ? window.useUserStore(window.pinia)
            : null;
        if (store && store.user) {
          store.user.claimed_points = true;
          store.user.claimed_days = Number(store.user.claimed_days || 0) + 1;
          const add = Number(store.canClaimPoints || 0);
          if (add > 0) {
            store.user.free_points = Number(store.user.free_points || 0) + add;
          }
          if (window.CommonHistory) {
            window.CommonHistory.setItem('user', store.user);
          }
        }
        return { ok: true, message: 'Đã nhận điểm thưởng miễn phí hôm nay!' };
      }
      return {
        ok: false,
        message: (r && r.message) ? String(r.message) : 'Không thể nhận điểm lúc này',
      };
    } catch (err) {
      return {
        ok: false,
        message: (err && err.message) ? String(err.message) : 'Không thể nhận điểm lúc này',
      };
    }
  });
  if (res && res.ok) {
    await refreshAccountState({ verifyWithServer: true });
  }
  return res || { ok: false, message: 'Không thể nhận điểm lúc này' };
}

async function loginWithEmail(email, password) {
  for (let attempt = 0; attempt < 2; attempt++) {
    if (attempt > 0 || Date.now() - lastPageLoadAt > 5 * 60 * 1000) {
      await loadFreshPage();
    }
    const page = await ensureOnTargetOrigin();
    const res = await page.evaluate(
      new Function(
        'creds',
        `return (async () => {
          const { email, password } = creds;
          ${ACCOUNT_JS_HELPERS}
          for (let k = 0; k < 20; k++) {
            if (window.MYGLOBAL && window.MYGLOBAL.verify_axios) break;
            await sleep(250);
          }
          if (!window.MYGLOBAL || !window.MYGLOBAL.verify_axios) {
            return { ok: false, message: 'Trang web chưa sẵn sàng, hãy thử lại.' };
          }
          try {
            const r = await window.MYGLOBAL.verify_axios({
              url: '/api/account/login',
              method: 'post',
              data: { email, password }
            });
            if (r && r.code == 200 && r.data) {
              const store = getStore();
              if (store && typeof store.onSignIn === 'function') {
                store.onSignIn(r, 'email');
              } else if (window.CommonHistory && r.data.api_token) {
                window.CommonHistory.setItem('id_token', r.data.api_token);
                window.CommonHistory.setItem('user', r.data);
              }
              const token = r.data.api_token || (store && store.id_token) || '';
              const claimList = getClaimList(store);
              let list = loadSaved();
              if (token) {
                list = upsertSaved(list, r.data, token, claimList, false);
                writeSaved(list);
              }
              return {
                ok: true,
                message: 'Đăng nhập thành công!',
                sync: buildSyncResult(getStore(), token, r.data, list, claimList)
              };
            }
            return { ok: false, message: (r && r.message) ? String(r.message) : 'Sai email hoặc mật khẩu' };
          } catch (err) {
            return { ok: false, message: (err && err.message) ? String(err.message) : 'Lỗi đăng nhập' };
          }
        })();`
      ),
      { email, password }
    );
    if (res && res.ok && res.sync) {
      applySyncPayload(res.sync);
      return res;
    }
    const msgLower = String((res && res.message) || '').toLowerCase();
    if (
      attempt === 0 &&
      (msgLower.includes('page has expired') ||
        msgLower.includes('expired') ||
        msgLower.includes('csrf') ||
        msgLower.includes('request repeated'))
    ) {
      await new Promise((r) => setTimeout(r, 2000));
      continue;
    }
    return res || { ok: false, message: 'Lỗi đăng nhập' };
  }
  return { ok: false, message: 'Lỗi đăng nhập' };
}

async function logoutAccount() {
  const page = await ensureOnTargetOrigin();
  await page.evaluate(() => {
    try {
      if (window.useUserStore && window.pinia) {
        const store = window.useUserStore(window.pinia);
        if (store && typeof store.onSignOut === 'function') store.onSignOut();
      }
      if (window.CommonHistory) {
        window.CommonHistory.removeItem('id_token');
        window.CommonHistory.removeItem('user');
      }
    } catch (_) {}
  });
  vaultRestoredToBrowser = true;
  await refreshAccountState({ verifyWithServer: false, allowOverwriteEmpty: true });
}

async function removeSavedAccount(targetKey) {
  const page = await ensureOnTargetOrigin();
  const payload = await page.evaluate(
    new Function(
      'targetKey',
      `return (async () => {
        ${ACCOUNT_JS_HELPERS}
        const store = getStore();
        const token = (store && store.id_token) || (window.CommonHistory && window.CommonHistory.getItem('id_token')) || '';
        const user = (store && store.user) || (window.CommonHistory && window.CommonHistory.getItem('user')) || null;
        const claimList = getClaimList(store);
        const list = loadSaved().filter((a) => a.key !== targetKey);
        writeSaved(list);
        return buildSyncResult(store, token, user, list, claimList);
      })();`
    ),
    targetKey
  );
  vaultRestoredToBrowser = true;
  applySyncPayload(payload, { allowOverwriteEmpty: true });
  return payload;
}

async function tryAutoSwitchAccountForBatch(exhaustedKeys, stateRef) {
  if (!prefs.autoSwitchAccount || savedAccounts.length === 0) return false;
  if (account.key) exhaustedKeys.add(account.key);

  if (!stateRef.checkedAllOnce) {
    stateRef.checkedAllOnce = true;
    statusLog = 'Đang kiểm tra credits các tài khoản đã lưu...';
    broadcastState();
    await checkAllSavedAccountsCredits();
    if (cancelRequested) return false;
  }

  const candidates = savedAccounts
    .filter((a) => a.key && !a.expired && !exhaustedKeys.has(a.key))
    .sort((a, b) => {
      const scoreA =
        a.points +
        a.freePoints +
        (!a.claimedPoints && a.canClaimPoints > 0 ? a.canClaimPoints : 0);
      const scoreB =
        b.points +
        b.freePoints +
        (!b.claimedPoints && b.canClaimPoints > 0 ? b.canClaimPoints : 0);
      return scoreB - scoreA;
    });

  for (const cand of candidates) {
    if (cancelRequested) return false;
    const potential =
      cand.points +
      cand.freePoints +
      (!cand.claimedPoints && cand.canClaimPoints > 0 ? cand.canClaimPoints : 0);
    if (potential <= 0) {
      exhaustedKeys.add(cand.key);
      continue;
    }

    statusLog = `Tài khoản hiện tại hết lượt — đang chuyển sang ${cand.name || cand.email}...`;
    broadcastState();

    const sw = await switchSavedAccount(cand.key, { allowWhileRunning: true });
    if (cancelRequested) return false;
    if (!sw.ok) {
      exhaustedKeys.add(cand.key);
      continue;
    }

    if (prefs.autoDailyCheckIn && !account.claimedPoints && account.canClaimPoints > 0) {
      await claimDailyCredits();
      if (cancelRequested) return false;
    }

    const total = account.points + account.freePoints;
    if (total > 0) {
      statusLog = `Đã chuyển sang ${account.name || account.email} (${total} credits) — chạy tiếp...`;
      broadcastState();
      return true;
    }

    exhaustedKeys.add(cand.key);
  }
  return false;
}

// ---------------------------------------------------------------------------
// Swap Injection, Polling & Pipelined Batch Automation
// ---------------------------------------------------------------------------
async function prepareSwapInputs(page, { targetPath, sourcePath, forceUploadSource }) {
  // Wait for inputs
  for (let k = 0; k < 40; k++) {
    const ready = await page.evaluate(() => {
      const t = document.querySelector('#sourceImage input[type="file"]');
      const f = document.querySelector('#faceImage input[type="file"]');
      if (t && f) return true;
      return document.querySelectorAll('#faceswap input[type="file"]').length >= 2;
    });
    if (ready) break;
    await page.waitForTimeout(250);
  }

  const prevUrl = await page.evaluate(() => {
    const isVisible = (el) => {
      if (!el) return false;
      const st = window.getComputedStyle(el);
      return st.display !== 'none' && st.visibility !== 'hidden';
    };
    const oldSwalBtn = document.querySelector('.swal2-container .swal2-confirm');
    if (oldSwalBtn && isVisible(oldSwalBtn)) oldSwalBtn.click();

    const wrapper = document.querySelector('.result-wrapper');
    if (!isVisible(wrapper)) return '';
    const link = wrapper.querySelector('a[href*="imgurl="]');
    if (link) {
      try {
        const u = new URL(link.href);
        const imgUrl = u.searchParams.get('imgurl');
        if (imgUrl && imgUrl.startsWith('http')) return imgUrl;
      } catch (_) {}
    }
    const imgs = wrapper.querySelectorAll('.el-image img');
    for (const img of imgs) {
      const elImg = img.closest('.el-image');
      if (elImg && !isVisible(elImg)) continue;
      const src = img.src || '';
      if (src.startsWith('http') && !src.includes('face_b0736509')) return src;
    }
    return '';
  });

  // Clear old target image if present
  await page.evaluate(() => {
    const btn = document.querySelector('#sourceImage .badge-danger');
    if (btn) btn.click();
  });
  await page.waitForTimeout(150);

  const targetInput =
    (await page.$('#sourceImage input[type="file"]')) ||
    (await page.$$('#faceswap input[type="file"]'))[0];
  const faceInput =
    (await page.$('#faceImage input[type="file"]')) ||
    (await page.$$('#faceswap input[type="file"]'))[1];

  if (!targetInput || !faceInput) {
    return { ok: false, code: 'NO_INPUTS', message: 'Không tìm thấy ô chọn ảnh trên trang web' };
  }

  await targetInput.setInputFiles(targetPath);

  let targetReady = false;
  for (let k = 0; k < 45; k++) {
    if (await page.$('#source-Image')) {
      targetReady = true;
      break;
    }
    await page.waitForTimeout(150);
  }
  if (!targetReady) {
    return { ok: false, code: 'TARGET_PREVIEW_TIMEOUT', message: 'Web không nhận ảnh mục tiêu' };
  }

  const faceExists = Boolean(await page.$('#face-Image'));
  if (forceUploadSource || !faceExists) {
    await page.evaluate(() => {
      const btn = document.querySelector('#faceImage .badge-danger');
      if (btn) btn.click();
    });
    await page.waitForTimeout(150);
    await faceInput.setInputFiles(sourcePath);

    let faceReady = false;
    for (let k = 0; k < 45; k++) {
      if (await page.$('#face-Image')) {
        faceReady = true;
        break;
      }
      await page.waitForTimeout(150);
    }
    if (!faceReady) {
      return { ok: false, code: 'FACE_PREVIEW_TIMEOUT', message: 'Web không nhận ảnh khuôn mặt gốc' };
    }
  }

  return { ok: true, prevUrl };
}

async function clickStartSwap(page, prevUrl) {
  const clickRes = await page.evaluate(async () => {
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    for (let k = 0; k < 10; k++) {
      const boxes = document.querySelectorAll('#tooltip-container input.safe-notice-checkbox');
      if (boxes.length > 0) {
        if (!boxes[0].checked) {
          boxes[0].click();
          await sleep(100);
        }
        if (boxes.length > 1 && !boxes[1].checked) {
          boxes[1].click();
          await sleep(100);
        }
        break;
      }
      await sleep(150);
    }

    const findStartBtn = () => {
      const root = document.getElementById('faceswap') || document;
      const primaryBtns = Array.from(root.querySelectorAll('button.el-button--primary'));
      const swapBtn = primaryBtns.find((b) => (b.innerText || '').toLowerCase().includes('swap'));
      if (swapBtn) return swapBtn;
      const allBtns = Array.from(root.querySelectorAll('button'));
      return (
        allBtns.find((b) => {
          const t = (b.innerText || '').toLowerCase();
          return t.includes('start face swapping') || t.includes('swap') || t.includes('generate');
        }) || null
      );
    };

    let startBtn = null;
    for (let k = 0; k < 20; k++) {
      startBtn = findStartBtn();
      if (startBtn && !startBtn.disabled && !startBtn.classList.contains('is-disabled')) {
        break;
      }
      await sleep(200);
    }
    if (!startBtn) {
      return { ok: false, code: 'NO_BUTTON', message: 'Không tìm thấy nút Start face swapping' };
    }
    if (startBtn.disabled || startBtn.classList.contains('is-disabled')) {
      return { ok: false, code: 'BUTTON_DISABLED', message: 'Nút Start đang bị khóa' };
    }
    // Chờ Fingerprint2 + ký xác thực sẵn sàng để tránh gửi fp rỗng gây lỗi 601/641/642 (page has expired)
    for (let k = 0; k < 20; k++) {
      const fpReady = Boolean(
        window.MYUtils &&
          window.MYUtils.userFP &&
          window.MYUtils.userFP !== '817ddfb1-ea6c-4e07-b37d-3aa9281e4fb7' &&
          window.crypto &&
          window.crypto.subtle &&
          typeof window.crypto.subtle.signx === 'function'
      );
      if (fpReady) break;
      await sleep(200);
    }
    // Xóa các thông báo toast lỗi cũ còn sót trên DOM trước khi bấm Start
    document.querySelectorAll('.el-message').forEach((m) => m.remove());
    window.__fsLastCreditConfirmAt = 0;

    startBtn.scrollIntoView({ behavior: 'instant', block: 'center' });
    await sleep(120);
    startBtn.click();
    return { ok: true };
  });

  if (!clickRes.ok) return clickRes;
  return { ok: true, prevUrl };
}

async function pollSwapStatus(page, prevUrl, autoConfirmCredits) {
  let timer = null;
  try {
    return await Promise.race([
      page.evaluate(
        ({ prevUrl, autoConfirmCredits }) => {
          function isVisible(el) {
            if (!el) return false;
            const st = window.getComputedStyle(el);
            return st.display !== 'none' && st.visibility !== 'hidden';
          }

          function classifyTransient(text) {
            const lower = String(text || '').toLowerCase();
            if (
              lower.includes('page has expired') ||
              lower.includes('token mismatch') ||
              lower.includes('csrf') ||
              lower.includes('page expired')
            ) {
              return 'PAGE_EXPIRED';
            }
            if (
              lower.includes('request repeated') ||
              lower.includes('repeated request') ||
              lower.includes('request aborted') ||
              lower.includes('aborted') ||
              lower.includes('network error') ||
              lower.includes('timeout') ||
              lower.includes('too many request') ||
              lower.includes('frequently') ||
              lower.includes('please wait') ||
              lower.includes('in progress') ||
              lower.includes('already running') ||
              lower.includes('busy') ||
              lower.includes('overloaded') ||
              lower.includes('try again later')
            ) {
              return 'REQUEST_REPEATED';
            }
            return null;
          }

          const priceModal = document.getElementById('price-modal');
          if (priceModal && priceModal.classList.contains('show') && isVisible(priceModal)) {
            return { status: 'OUT_OF_CREDITS', message: 'Tài khoản đã hết credits.' };
          }
          const loginModal = document.getElementById('login-modal');
          if (loginModal && loginModal.classList.contains('show') && isVisible(loginModal)) {
            return { status: 'NEED_LOGIN', message: 'Cần đăng nhập tài khoản để tiếp tục.' };
          }

          const swalPopup = document.querySelector('.swal2-container .swal2-popup');
          if (isVisible(swalPopup)) {
            const title = (swalPopup.querySelector('.swal2-title')?.innerText || '').trim();
            const html = (swalPopup.querySelector('.swal2-html-container')?.innerText || '').trim();
            const combined = (title + (html ? ' - ' + html : '')).trim();
            const lower = combined.toLowerCase();
            const isLoggedIn = Boolean(
              (window.useUserStore && window.pinia && window.useUserStore(window.pinia).id_token) ||
                (window.CommonHistory && window.CommonHistory.getItem('id_token'))
            );
            const confirmBtn = swalPopup.querySelector('.swal2-confirm');
            const confirmText = (confirmBtn?.innerText || '').trim().toLowerCase();

            if (isLoggedIn && (lower.includes('consume your credits') || confirmText.includes('continue use'))) {
              if (autoConfirmCredits && confirmBtn) {
                const now = Date.now();
                if (!window.__fsLastCreditConfirmAt || now - window.__fsLastCreditConfirmAt > 4000) {
                  window.__fsLastCreditConfirmAt = now;
                  confirmBtn.click();
                }
                return { status: 'RUNNING', progress: 'Đang dùng credits tài khoản để tiếp tục...' };
              }
              return { status: 'CREDIT_CONFIRM', message: combined };
            }
            if (lower.includes('insufficient credit') || lower.includes('buy credit') || lower.includes('purchase credit')) {
              return { status: 'OUT_OF_CREDITS', message: combined };
            }
            if (lower.includes('daily limit') || lower.includes('free quota') || lower.includes('sign in') || lower.includes('login')) {
              return { status: isLoggedIn ? 'OUT_OF_CREDITS' : 'NEED_LOGIN', message: combined };
            }
            const transient = classifyTransient(combined);
            if (transient) {
              // Không bấm OK trên popup PAGE_EXPIRED vì site sẽ gọi window.location.reload() nền,
              // dễ đụng độ với loadFreshPage() của chúng ta gây "Request aborted" ở ảnh kế tiếp.
              if (confirmBtn && transient !== 'PAGE_EXPIRED') confirmBtn.click();
              return { status: transient, message: combined };
            }
            return { status: 'SWAL', message: combined };
          }

          const allToasts = document.querySelectorAll('.el-message');
          for (const toastEl of allToasts) {
            if (!isVisible(toastEl)) continue;
            const contentEl = toastEl.querySelector('.el-message__content') || toastEl;
            const msg = (contentEl.innerText || '').trim();
            if (!msg) continue;
            const lowerMsg = msg.toLowerCase();
            const isErrOrWarn =
              toastEl.classList.contains('el-message--error') ||
              toastEl.classList.contains('el-message--warning');
            const transient = classifyTransient(msg);
            if (transient) {
              toastEl.remove();
              return { status: transient, message: msg };
            }
            if (lowerMsg.includes('insufficient') || lowerMsg.includes('out of credit')) {
              toastEl.remove();
              return { status: 'OUT_OF_CREDITS', message: msg };
            }
            if (lowerMsg.includes('sign in') || lowerMsg.includes('please login')) {
              toastEl.remove();
              return { status: 'NEED_LOGIN', message: msg };
            }
            if (isErrOrWarn) {
              toastEl.remove();
              return { status: 'ERROR', message: msg };
            }
          }

          const wrapper = document.querySelector('.result-wrapper');
          const wrapperVisible = isVisible(wrapper);
          if (wrapperVisible) {
            let foundUrl = '';
            const link = wrapper.querySelector('a[href*="imgurl="]');
            if (link) {
              try {
                const u = new URL(link.href);
                const imgUrl = u.searchParams.get('imgurl');
                if (imgUrl && imgUrl.startsWith('http')) foundUrl = imgUrl;
              } catch (_) {}
            }
            if (!foundUrl) {
              const imgs = wrapper.querySelectorAll('.el-image img');
              for (const img of imgs) {
                const elImg = img.closest('.el-image');
                if (elImg && !isVisible(elImg)) continue;
                const src = img.src || '';
                if (src.startsWith('http') && !src.includes('face_b0736509')) {
                  foundUrl = src;
                  break;
                }
              }
            }
            if (foundUrl) {
              return { status: 'RESULT_VISIBLE', url: foundUrl, isNew: foundUrl !== prevUrl };
            }
          }

          let progress = '';
          const progressEl = document.querySelector('#faceswap p.text-center');
          if (progressEl && progressEl.offsetParent !== null) {
            progress = (progressEl.innerText || '').replace(/\s+/g, ' ').trim();
          }
          return { status: 'RUNNING', wrapperVisible, progress };
        },
        { prevUrl, autoConfirmCredits }
      ),
      new Promise((resolve) => {
        timer = setTimeout(() => resolve({ status: 'POLL_TIMEOUT', progress: '' }), 10000);
      }),
    ]);
  } catch (_) {
    return { status: 'POLL_TIMEOUT', progress: '' };
  } finally {
    if (timer) clearTimeout(timer);
  }
}

let fileSaveSeq = 0;
function makeUniqueFilename(index, ext, prefix = 'faceswap') {
  fileSaveSeq++;
  const now = new Date();
  const y = now.getFullYear();
  const mo = String(now.getMonth() + 1).padStart(2, '0');
  const d = String(now.getDate()).padStart(2, '0');
  const h = String(now.getHours()).padStart(2, '0');
  const mi = String(now.getMinutes()).padStart(2, '0');
  const s = String(now.getSeconds()).padStart(2, '0');
  const ms = String(now.getMilliseconds()).padStart(3, '0');
  const seq = String(fileSaveSeq).padStart(3, '0');
  const rand = Math.floor(Math.random() * 0x10000)
    .toString(16)
    .padStart(4, '0');
  const cleanExt = String(ext || 'jpg').replace(/^\./, '').toLowerCase();
  return `${prefix}_${y}${mo}${d}_${h}${mi}${s}_${ms}_${seq}_${rand}_${index}.${cleanExt}`;
}

const CRC32_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let k = 0; k < 8; k++) {
      c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[i] = c >>> 0;
  }
  return table;
})();

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) {
    c = CRC32_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

function buildZipBuffer(entries) {
  const localChunks = [];
  const centralChunks = [];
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
    const nameBuf = Buffer.from(item.name, 'utf8');
    const dataBuf = item.data;
    const crc = crc32(dataBuf);
    const size = dataBuf.length;

    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0x0800, 6); // UTF-8
    local.writeUInt16LE(0, 8); // STORE
    local.writeUInt16LE(dosTime, 10);
    local.writeUInt16LE(dosDate, 12);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(size, 18);
    local.writeUInt32LE(size, 22);
    local.writeUInt16LE(nameBuf.length, 26);
    local.writeUInt16LE(0, 28);
    localChunks.push(local, nameBuf, dataBuf);

    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(0x0800, 8);
    central.writeUInt16LE(0, 10);
    central.writeUInt16LE(dosTime, 12);
    central.writeUInt16LE(dosDate, 14);
    central.writeUInt32LE(crc, 16);
    central.writeUInt32LE(size, 20);
    central.writeUInt32LE(size, 24);
    central.writeUInt16LE(nameBuf.length, 28);
    central.writeUInt16LE(0, 30);
    central.writeUInt16LE(0, 32);
    central.writeUInt16LE(0, 34);
    central.writeUInt16LE(0, 36);
    central.writeUInt32LE(0, 38);
    central.writeUInt32LE(offset, 42);
    centralChunks.push(central, nameBuf);

    offset += 30 + nameBuf.length + size;
  }

  const centralDir = Buffer.concat(centralChunks);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(0, 4);
  eocd.writeUInt16LE(0, 6);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(centralDir.length, 12);
  eocd.writeUInt32LE(offset, 16);
  eocd.writeUInt16LE(0, 20);

  return Buffer.concat([...localChunks, centralDir, eocd]);
}

async function convertBufferToJpeg(buf, quality = 0.96) {
  const fmt = detectImageFormat(buf);
  if (fmt.ext === 'jpg') {
    return { buf, ext: 'jpg', mime: 'image/jpeg' };
  }
  try {
    const page = await ensureBrowser({ headless: browserHeadless });
    const b64In = buf.toString('base64');
    const b64Out = await page.evaluate(
      async ({ b64, mime, q }) => {
        const bin = atob(b64);
        const arr = new Uint8Array(bin.length);
        for (let i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
        const srcBlob = new Blob([arr], { type: mime || 'image/webp' });
        const bmp = await createImageBitmap(srcBlob);
        const canvas = document.createElement('canvas');
        canvas.width = bmp.width;
        canvas.height = bmp.height;
        const ctx = canvas.getContext('2d');
        ctx.fillStyle = '#FFFFFF';
        ctx.fillRect(0, 0, canvas.width, canvas.height);
        ctx.drawImage(bmp, 0, 0);
        bmp.close();
        const outBlob = await new Promise((resolve) =>
          canvas.toBlob(resolve, 'image/jpeg', q)
        );
        if (!outBlob || outBlob.size === 0) return null;
        const ab = await outBlob.arrayBuffer();
        const bytes = new Uint8Array(ab);
        let outBin = '';
        const chunk = 0x8000;
        for (let i = 0; i < bytes.length; i += chunk) {
          outBin += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
        }
        return btoa(outBin);
      },
      { b64: b64In, mime: fmt.mime, q: quality }
    );
    if (b64Out) {
      const outBuf = Buffer.from(b64Out, 'base64');
      if (outBuf.length > 0) {
        return { buf: outBuf, ext: 'jpg', mime: 'image/jpeg' };
      }
    }
  } catch (_) {}
  return { buf, ext: fmt.ext, mime: fmt.mime };
}

async function saveOutputBuffer(buf, index) {
  let outBuf = buf;
  let fmt = detectImageFormat(buf);
  if (prefs.outputFormat !== 'original' && fmt.ext !== 'jpg') {
    const converted = await convertBufferToJpeg(buf, 0.96);
    outBuf = converted.buf;
    fmt = { ext: converted.ext, mime: converted.mime };
  }
  const sub = effectiveSaveSubfolder();
  const targetDir = sub ? path.join(OUTPUT_DIR, sub) : OUTPUT_DIR;
  await fsp.mkdir(targetDir, { recursive: true });
  let filename = makeUniqueFilename(index, fmt.ext);
  let fullPath = path.join(targetDir, filename);
  while (fs.existsSync(fullPath)) {
    filename = makeUniqueFilename(index, fmt.ext);
    fullPath = path.join(targetDir, filename);
  }
  await fsp.writeFile(fullPath, outBuf);
  const relPath = sub ? `${sub}/${filename}` : filename;
  return {
    fullPath,
    relPath,
    url: `/output/${relPath.split('/').map(encodeURIComponent).join('/')}`,
  };
}

async function startBatchAutomation({ retryErrorsOnly = false } = {}) {
  if (isRunning || !sourceFace || targets.length === 0) return;

  const indicesToRun = [];
  if (retryErrorsOnly) {
    targets.forEach((t, idx) => {
      if (t.status === 'error') {
        t.status = 'waiting';
        t.errorMessage = null;
        t.retryCount = 0;
        indicesToRun.push(idx);
      }
    });
  } else {
    const allDone = targets.every((t) => t.status === 'done');
    if (allDone) {
      targets.forEach((t) => {
        t.status = 'waiting';
        t.savedUrl = null;
        t.savedRelPath = null;
        t.errorMessage = null;
        t.retryCount = 0;
      });
    } else {
      targets.forEach((t) => {
        if (t.status === 'error' || t.status === 'processing') {
          t.status = 'waiting';
          t.errorMessage = null;
        }
        if (t.status !== 'done') t.retryCount = 0;
      });
    }
    targets.forEach((t, idx) => {
      if (t.status !== 'done') indicesToRun.push(idx);
    });
  }

  if (indicesToRun.length === 0) return;

  isRunning = true;
  cancelRequested = false;
  hitNeedLogin = false;
  runTotalCount = indicesToRun.length;
  runProcessedCount = 0;
  itemDurationMs = [];
  statusLog = 'Đang khởi động trình duyệt tự động...';
  broadcastState();

  let hitLimitOrAuth = false;
  let limitMessage = null;
  const exhaustedAccountKeys = new Set();
  const accountCheckRef = { checkedAllOnce: false };
  let accountSwitchPromise = null;
  const pendingSaves = [];
  const concurrency = Math.max(1, Math.min(2, Number(prefs.concurrency || 1), indicesToRun.length));

  const isPermanentImageError = (msg) => {
    const l = String(msg || '').toLowerCase();
    return (
      l.includes('no face') ||
      l.includes('face not') ||
      l.includes('cannot detect') ||
      l.includes('nsfw') ||
      l.includes('porn') ||
      l.includes('illegal') ||
      l.includes('violat') ||
      l.includes('inappropriate')
    );
  };

  // Cơ chế thông minh chống "request repeated":
  // - Giãn cách thích ứng (adaptiveGapMs) + jitter ngẫu nhiên giữa các lần bấm Start
  // - Khi gặp request repeated/overloaded: tự tăng giãn cách + đẩy cooldown chung
  // - Nếu đang chạy 2 luồng mà gặp >= 2 lần request repeated: tự động hạ về 1 luồng ổn định
  // - Sau 2 ảnh liên tiếp thành công sạch: từ từ giảm giãn cách về mức cơ bản
  const baseGapMs = concurrency > 1 ? 5500 : 3000;
  let adaptiveGapMs = baseGapMs;
  let repeatedHits = 0;
  let cleanStreak = 0;
  let downshiftedToSingle = false;

  let submitQueueTail = Promise.resolve();
  let lastSubmitAt = 0;
  let submitCooldownUntil = 0;
  const runInSubmitSlot = (fn) => {
    const next = submitQueueTail.then(async () => {
      if (cancelRequested || hitLimitOrAuth) return null;
      const now = Date.now();
      const jitterMs = lastSubmitAt > 0 ? 600 + Math.floor(Math.random() * 1200) : 0;
      const requiredGap = adaptiveGapMs + jitterMs;
      let waitMs = 0;
      if (lastSubmitAt > 0 && now - lastSubmitAt < requiredGap) {
        waitMs = Math.max(waitMs, requiredGap - (now - lastSubmitAt));
      }
      if (submitCooldownUntil > now) {
        waitMs = Math.max(waitMs, submitCooldownUntil - now);
      }
      while (waitMs > 0 && !cancelRequested && !hitLimitOrAuth) {
        const step = Math.min(waitMs, 400);
        await new Promise((r) => setTimeout(r, step));
        waitMs -= step;
      }
      if (cancelRequested || hitLimitOrAuth) return null;
      let timer = null;
      try {
        const res = await Promise.race([
          fn(),
          new Promise((resolve) => {
            timer = setTimeout(
              () =>
                resolve({
                  ok: false,
                  code: 'JS_TIMEOUT',
                  message: 'Trình duyệt không phản hồi khi bấm Start (timeout 30s)',
                }),
              30000
            );
          }),
        ]);
        lastSubmitAt = Date.now();
        return res;
      } finally {
        if (timer) clearTimeout(timer);
      }
    });
    submitQueueTail = next.catch(() => {});
    return next;
  };

  const trySharedAccountSwitch = async () => {
    if (!accountSwitchPromise) {
      accountSwitchPromise = tryAutoSwitchAccountForBatch(
        exhaustedAccountKeys,
        accountCheckRef
      ).finally(() => {
        accountSwitchPromise = null;
      });
    }
    return accountSwitchPromise;
  };

  const downloadAndSave = async (itemIdx, resultImgUrl, itemStart) => {
    let dlErr = null;
    for (let dlTry = 0; dlTry < 2; dlTry++) {
      try {
        const resp = await fetch(resultImgUrl, {
          headers: { Referer: TARGET_URL, 'User-Agent': MOBILE_UA },
          signal: AbortSignal.timeout(30000),
        });
        if (resp.ok) {
          const arrBuf = await resp.arrayBuffer();
          const buf = Buffer.from(arrBuf);
          if (buf.length > 0) {
            const saved = await saveOutputBuffer(buf, itemIdx + 1);
            targets[itemIdx].savedUrl = saved.url;
            targets[itemIdx].savedRelPath = saved.relPath;
            targets[itemIdx].status = 'done';
            targets[itemIdx].errorMessage = null;
            itemDurationMs.push(Date.now() - itemStart);
            runProcessedCount++;
            broadcastState();
            return;
          }
        }
        dlErr = `Tải ảnh kết quả thất bại (HTTP ${resp.status})`;
      } catch (e) {
        dlErr = `Lỗi tải ảnh kết quả: ${e.message}`;
      }
      if (dlTry === 0) await new Promise((r) => setTimeout(r, 2000));
    }
    targets[itemIdx].status = 'error';
    targets[itemIdx].errorMessage = dlErr || 'Tải ảnh kết quả thất bại';
    runProcessedCount++;
    broadcastState();
  };

  const extraPages = [];
  try {
    const primaryPage = await ensureBrowser({ headless: browserHeadless });
    const workerPages = [primaryPage];
    for (let w = 1; w < concurrency; w++) {
      const p = await browserContext.newPage();
      extraPages.push(p);
      workerPages.push(p);
    }

    const maxRetries = prefs.autoRetry ? 3 : 0;
    const taskQueue = indicesToRun.map((idx) => ({
      idx,
      retries: 0,
      expiredRetries: 0,
      readyAt: 0,
    }));
    const activeItems = new Set();
    const claimedResultUrls = new Set();

    const updateActiveStatus = (fallbackMsg) => {
      if (activeItems.size > 1) {
        const nums = [...activeItems].sort((a, b) => a - b).map((n) => `#${n + 1}`).join(', ');
        statusLog = `Đang xử lý song song ${activeItems.size} ảnh (${nums})...`;
      } else if (fallbackMsg) {
        statusLog = fallbackMsg;
      }
      broadcastState();
    };

    const runWorker = async (workerIdx, page) => {
      let needPageReload = true;
      let needHardReset = false;
      let needSourceUpload = true;

      while (!cancelRequested && !hitLimitOrAuth) {
        // Nếu hệ thống tự hạ về 1 luồng ổn định vì web giới hạn tần suất, luồng phụ tự dừng gọn
        if (workerIdx > 0 && downshiftedToSingle) break;
        if (taskQueue.length === 0) break;

        // Lấy ảnh đầu tiên trong hàng đợi đã hết thời gian chờ (ưu tiên ảnh chưa chạy qua trước, ảnh hoãn nằm cuối hàng đợi)
        const nowMs = Date.now();
        const readyPos = taskQueue.findIndex((t) => t.readyAt <= nowMs);
        if (readyPos < 0) {
          let earliest = taskQueue[0];
          for (const t of taskQueue) {
            if (t.readyAt < earliest.readyAt) earliest = t;
          }
          const remMs = Math.max(0, earliest.readyAt - nowMs);
          if (activeItems.size === 0) {
            const remSec = Math.max(1, Math.ceil(remMs / 1000));
            statusLog = `Đang chờ ${remSec}s trước khi quay lại thử ảnh #${earliest.idx + 1}...`;
            broadcastState();
          }
          await new Promise((r) => setTimeout(r, Math.min(400, Math.max(100, remMs))));
          continue;
        }

        const [task] = taskQueue.splice(readyPos, 1);
        const i = task.idx;
        const itemStart = Date.now();
        const totalRetriesSoFar = task.retries + task.expiredRetries;
        const isRetryPass = totalRetriesSoFar > 0;
        const labelPrefix =
          totalRetriesSoFar > 0
            ? `Quay lại thử ảnh ${i + 1}/${targets.length} (lần ${totalRetriesSoFar + 1})`
            : `ảnh ${i + 1}/${targets.length}`;

        let itemDispatched = false;
        let shouldRetry = false;
        let instantRequeue = false;
        let freeExpiredRetry = false;
        let customDelaySec = 0;
        let attemptError = null;

        activeItems.add(i);
        targets[i].status = 'processing';
        targets[i].errorMessage = null;
        targets[i].retryCount = totalRetriesSoFar;
        updateActiveStatus(
          totalRetriesSoFar > 0
            ? `Đang ${labelPrefix.toLowerCase()}...`
            : `Đang chuẩn bị ảnh ${i + 1}/${targets.length}...`
        );

        try {
          if (needPageReload) {
            updateActiveStatus(`Đang tải trang aifaceswap.io cho ${labelPrefix}...`);
            await loadFreshPage(page, { hardReset: isRetryPass || needHardReset });
            if (!cancelRequested && !hitLimitOrAuth) {
              needPageReload = false;
              needHardReset = false;
              needSourceUpload = true;
            }
          }

          if (!cancelRequested && !hitLimitOrAuth) {
            updateActiveStatus(`Đang nạp ${labelPrefix} lên web...`);

            // Nạp file mục tiêu & mặt gốc song song ngoài khóa để luồng 2 không phải chờ luồng 1
            const prepRes = await prepareSwapInputs(page, {
              targetPath: targets[i].path,
              sourcePath: sourceFace.path,
              forceUploadSource: needSourceUpload,
            });

            if (prepRes && !cancelRequested && !hitLimitOrAuth) {
              if (!prepRes.ok) {
                attemptError = `${prepRes.code || 'ERR'}: ${prepRes.message || 'Không rõ lỗi'}`;
                needPageReload = true;
                needHardReset = true;
                shouldRetry = true;
                customDelaySec = 5;
              } else {
                needSourceUpload = false;
                const startRes = await runInSubmitSlot(() => clickStartSwap(page, prepRes.prevUrl));

                if (startRes && !cancelRequested && !hitLimitOrAuth) {
                  if (!startRes.ok) {
                    attemptError = `${startRes.code || 'ERR'}: ${startRes.message || 'Không rõ lỗi'}`;
                    needPageReload = true;
                    needHardReset = true;
                    shouldRetry = true;
                    customDelaySec = 5;
                  } else {
                    const prevUrl = String(startRes.prevUrl || '');
                    updateActiveStatus(`AI đang xử lý ${labelPrefix}...`);

                    let resultImgUrl = null;
                    let pollError = null;
                    let sawTransition = prevUrl.length === 0;
                    let consecutiveTimeouts = 0;

                    for (let sec = 0; sec < 120; sec++) {
                      await new Promise((r) => setTimeout(r, 1000));
                      if (cancelRequested || hitLimitOrAuth) break;

                      const poll = await pollSwapStatus(page, prevUrl, prefs.autoUseCredits);
                      const st = String(poll.status || 'RUNNING');

                      if (st === 'POLL_TIMEOUT') {
                        consecutiveTimeouts++;
                        if (consecutiveTimeouts >= 3) {
                          pollError = 'Tab trình duyệt tạm không phản hồi';
                          needPageReload = true;
                          needHardReset = true;
                          needSourceUpload = true;
                          shouldRetry = true;
                          customDelaySec = 5;
                          break;
                        }
                        continue;
                      }
                      consecutiveTimeouts = 0;

                      if (st === 'NEED_LOGIN' || st === 'OUT_OF_CREDITS') {
                        const switched = await trySharedAccountSwitch();
                        if (cancelRequested) break;
                        if (switched) {
                          needPageReload = true;
                          needHardReset = true;
                          needSourceUpload = true;
                          instantRequeue = true;
                          break;
                        }
                        if (st === 'NEED_LOGIN') {
                          pollError = 'Hết lượt khách miễn phí. Hãy đăng nhập tài khoản để tiếp tục.';
                          hitNeedLogin = true;
                          markGuestQuotaExhausted();
                        } else {
                          pollError =
                            prefs.autoSwitchAccount && savedAccounts.length > 1
                              ? 'Tất cả tài khoản đã lưu đều hết credits.'
                              : 'Tài khoản đã hết credits. Mở mục Tài khoản để nhận điểm hoặc chuyển tài khoản.';
                          hitNeedLogin = false;
                          refreshAccountState({ verifyWithServer: true, targetPage: page }).catch(() => {});
                        }
                        hitLimitOrAuth = true;
                        limitMessage = pollError;
                        break;
                      } else if (st === 'CREDIT_CONFIRM') {
                        pollError =
                          'Đã hết lượt miễn phí hôm nay. Bật "Tự động dùng Credits" trong mục Tài khoản.';
                        hitLimitOrAuth = true;
                        limitMessage = pollError;
                        break;
                      } else if (st === 'PAGE_EXPIRED') {
                        pollError = 'Phiên trang đã hết hạn (page has expired)';
                        needPageReload = true;
                        needHardReset = true;
                        needSourceUpload = true;
                        shouldRetry = true;
                        customDelaySec = 4;
                        if (task.expiredRetries < 2) {
                          freeExpiredRetry = true;
                        }
                        break;
                      } else if (st === 'REQUEST_REPEATED' || st === 'OVERLOADED') {
                        repeatedHits++;
                        cleanStreak = 0;
                        adaptiveGapMs = Math.min(16000, adaptiveGapMs + 3000);
                        submitCooldownUntil = Date.now() + adaptiveGapMs + 1500;
                        if (concurrency > 1 && repeatedHits >= 2 && !downshiftedToSingle) {
                          downshiftedToSingle = true;
                          pollError =
                            'Web đang giới hạn tần suất (request repeated) — tự hạ về 1 luồng ổn định';
                        } else {
                          pollError = `Web tạm bận (${poll.message || 'request repeated'})`;
                        }
                        needPageReload = true;
                        needHardReset = true;
                        needSourceUpload = true;
                        shouldRetry = true;
                        customDelaySec = Math.max(8, Math.round(adaptiveGapMs / 1000) + 2);
                        break;
                      } else if (st === 'SWAL' || st === 'ERROR') {
                        pollError = String(poll.message || 'Lỗi từ trang web');
                        needPageReload = true;
                        needHardReset = true;
                        if (!isPermanentImageError(pollError)) {
                          shouldRetry = true;
                          customDelaySec = 6;
                        }
                        break;
                      } else if (st === 'RESULT_VISIBLE') {
                        const foundUrl = String(poll.url || '');
                        if (foundUrl && (poll.isNew || sawTransition) && !claimedResultUrls.has(foundUrl)) {
                          claimedResultUrls.add(foundUrl);
                          resultImgUrl = foundUrl;
                          break;
                        }
                      } else {
                        if (poll.wrapperVisible === false) sawTransition = true;
                        if (poll.progress && activeItems.size <= 1) {
                          statusLog = `Ảnh ${i + 1}/${targets.length}: ${poll.progress}`;
                          broadcastState();
                        }
                      }
                    }

                    if (!cancelRequested && !hitLimitOrAuth) {
                      if (resultImgUrl) {
                        cleanStreak++;
                        if (cleanStreak >= 2 && adaptiveGapMs > baseGapMs) {
                          adaptiveGapMs = Math.max(baseGapMs, adaptiveGapMs - 1500);
                          cleanStreak = 0;
                        }
                        // Trừ / đồng bộ credits (hoặc lượt miễn phí khách) ngay sau mỗi ảnh thành công trước khi reload trang
                        await syncCreditsAfterSwap(page);
                        // aifaceswap.io dùng token/Turnstile dùng 1 lần — luôn tải lại trang cho ảnh sau
                        needPageReload = true;
                        needSourceUpload = true;
                        targets[i].retryCount = 0;
                        const saveTask = downloadAndSave(i, resultImgUrl, itemStart);
                        pendingSaves.push(saveTask);
                        itemDispatched = true;
                      } else if (pollError) {
                        attemptError = pollError;
                      } else if (!instantRequeue) {
                        attemptError = `Quá thời gian chờ (120s) ở ảnh ${i + 1}`;
                        needPageReload = true;
                        needHardReset = true;
                        shouldRetry = true;
                        customDelaySec = 6;
                      }
                    } else if (hitLimitOrAuth) {
                      attemptError = pollError || limitMessage;
                    }
                  }
                }
              }
            }
          }
        } catch (e) {
          if (!cancelRequested && !hitLimitOrAuth) {
            attemptError = `Lỗi ngoại lệ: ${e.message}`;
            needPageReload = true;
            needHardReset = true;
            shouldRetry = true;
            customDelaySec = 6;
          }
        }

        activeItems.delete(i);

        if (cancelRequested) {
          if (!itemDispatched && targets[i].status === 'processing') {
            targets[i].status = 'waiting';
          }
          break;
        }

        if (itemDispatched) {
          continue;
        }

        if (instantRequeue && !hitLimitOrAuth) {
          targets[i].status = 'waiting';
          taskQueue.unshift({ ...task, readyAt: 0 });
          broadcastState();
          continue;
        }

        // Cơ chế hoãn xoay vòng (Deferred Round-Robin):
        // Không đứng thử đi thử lại 1 ảnh — đưa ảnh về cuối hàng đợi kèm thời gian nghỉ và chạy ngay ảnh tiếp theo!
        const canRequeue =
          !hitLimitOrAuth &&
          shouldRetry &&
          (freeExpiredRetry || task.retries < maxRetries);

        if (canRequeue) {
          const nextRetries = freeExpiredRetry ? task.retries : task.retries + 1;
          const nextExpired = freeExpiredRetry ? task.expiredRetries + 1 : task.expiredRetries;
          const delaySec = customDelaySec || (nextRetries <= 1 ? 6 : 10);
          taskQueue.push({
            idx: i,
            retries: nextRetries,
            expiredRetries: nextExpired,
            readyAt: Date.now() + delaySec * 1000,
          });
          targets[i].status = 'waiting';
          targets[i].retryCount = nextRetries + nextExpired;
          targets[i].errorMessage = attemptError || null;
          const hasOtherReady = taskQueue.some((t) => t.idx !== i && t.readyAt <= Date.now());
          updateActiveStatus(
            hasOtherReady
              ? `Ảnh #${i + 1} tạm lỗi (${attemptError || 'web bận'}) — chuyển qua ảnh tiếp theo, sẽ quay lại thử sau ~${delaySec}s...`
              : `Ảnh #${i + 1} tạm lỗi (${attemptError || 'web bận'}) — sẽ thử lại sau ~${delaySec}s...`
          );
          continue;
        }

        if (hitLimitOrAuth && !attemptError) {
          targets[i].status = 'waiting';
        } else {
          targets[i].status = 'error';
          targets[i].errorMessage = attemptError || 'Lỗi không rõ nguyên nhân';
          if (!hitLimitOrAuth) runProcessedCount++;
        }
        broadcastState();
        if (hitLimitOrAuth) break;
      }
    };

    statusLog =
      concurrency > 1
        ? `Khởi chạy ${concurrency} luồng xử lý song song cho ${indicesToRun.length} ảnh...`
        : `Bắt đầu xử lý ${indicesToRun.length} ảnh...`;
    broadcastState();

    await Promise.all(workerPages.map((p, idx) => runWorker(idx, p)));

    if (pendingSaves.length > 0) {
      statusLog = `Đang hoàn tất tải & lưu ảnh cuối...`;
      broadcastState();
      await Promise.all(pendingSaves);
    }
    if (hitLimitOrAuth && limitMessage) {
      statusLog = limitMessage;
    }
  } catch (e) {
    statusLog = `Lỗi: ${e.message}`;
  } finally {
    for (const ep of extraPages) {
      await ep.close().catch(() => {});
    }
    isRunning = false;
    const done = targets.filter((t) => t.status === 'done').length;
    if (!hitLimitOrAuth && !statusLog.startsWith('Lỗi:')) {
      statusLog = cancelRequested
        ? `Đã dừng (${done}/${targets.length} ảnh)`
        : `Hoàn tất ${done}/${targets.length} ảnh`;
    }
    broadcastState();
  }
}

// ---------------------------------------------------------------------------
// Gallery Scanner
// ---------------------------------------------------------------------------
async function listGalleryImages() {
  const entries = [];
  async function walk(dir, relFolder) {
    let items;
    try {
      items = await fsp.readdir(dir, { withFileTypes: true });
    } catch (_) {
      return;
    }
    for (const item of items) {
      const full = path.join(dir, item.name);
      if (item.isDirectory()) {
        const nextFolder = relFolder ? `${relFolder}/${item.name}` : item.name;
        await walk(full, nextFolder);
      } else if (/\.(png|jpe?g|webp)$/i.test(item.name)) {
        const st = await fsp.stat(full).catch(() => null);
        const relPath = relFolder ? `${relFolder}/${item.name}` : item.name;
        entries.push({
          relPath,
          name: item.name,
          folder: relFolder,
          mtimeMs: st ? st.mtimeMs : 0,
          url: `/output/${relPath.split('/').map(encodeURIComponent).join('/')}`,
        });
      }
    }
  }
  await walk(OUTPUT_DIR, '');
  entries.sort((a, b) => b.mtimeMs - a.mtimeMs);
  return entries;
}

// ---------------------------------------------------------------------------
// Express App & Routes
// ---------------------------------------------------------------------------
loadLocalData();

const app = express();
app.use((req, res, next) => {
  res.setHeader('Access-Control-Allow-Origin', '*');
  res.setHeader('Access-Control-Allow-Methods', 'GET,POST,DELETE,OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type');
  res.setHeader('Access-Control-Allow-Private-Network', 'true');
  if (req.method === 'OPTIONS') return res.status(204).end();
  next();
});
app.use(express.json({ limit: '25mb' }));
app.use(express.static(path.join(ROOT_DIR, 'public')));
app.use('/output', express.static(OUTPUT_DIR));

const storage = multer.diskStorage({
  destination: (_req, _file, cb) => cb(null, UPLOAD_DIR),
  filename: (_req, file, cb) => {
    const ext = path.extname(file.originalname || '.jpg') || '.jpg';
    cb(null, `${Date.now()}_${Math.random().toString(36).slice(2, 8)}${ext}`);
  },
});
const upload = multer({ storage, limits: { fileSize: 25 * 1024 * 1024 } });

app.get('/api/events', (req, res) => {
  res.setHeader('Content-Type', 'text/event-stream');
  res.setHeader('Cache-Control', 'no-cache');
  res.setHeader('Connection', 'keep-alive');
  res.setHeader('X-Accel-Buffering', 'no');
  res.flushHeaders();
  sseClients.add(res);
  res.write(`data: ${JSON.stringify(getPublicState())}\n\n`);
  const heartbeat = setInterval(() => {
    try {
      res.write(': ping\n\n');
    } catch (_) {
      clearInterval(heartbeat);
      sseClients.delete(res);
    }
  }, 20000);
  req.on('close', () => {
    clearInterval(heartbeat);
    sseClients.delete(res);
  });
});

app.get('/api/state', (_req, res) => res.json(getPublicState()));

app.get('/api/file', (req, res) => {
  const filePath = String(req.query.p || '');
  const resolved = path.resolve(filePath);
  if (!resolved.startsWith(DATA_DIR) && !resolved.startsWith(OUTPUT_DIR)) {
    return res.status(403).end();
  }
  if (!fs.existsSync(resolved)) return res.status(404).end();
  res.sendFile(resolved);
});

app.post('/api/source-face', upload.single('face'), (req, res) => {
  if (isRunning) return res.status(409).json({ error: 'Đang chạy batch' });
  if (!req.file) return res.status(400).json({ error: 'Chưa chọn ảnh khuôn mặt' });
  sourceFace = {
    path: req.file.path,
    name: req.file.originalname || 'source.jpg',
    presetId: null,
  };
  prefs.lastPresetId = '';
  savePrefs().catch(() => {});
  broadcastState();
  res.json({ ok: true });
});

app.post('/api/presets', async (req, res) => {
  if (isRunning || !sourceFace) {
    return res.status(400).json({ error: 'Chưa có ảnh khuôn mặt để lưu mẫu' });
  }
  const cleanName = String(req.body.name || '').trim() || `Mẫu #${facePresets.length + 1}`;
  const bytes = await fsp.readFile(sourceFace.path);
  const fmt = detectImageFormat(bytes);
  const id = `preset_${Date.now()}`;
  const outPath = path.join(PRESET_DIR, `${id}.${fmt.ext}`);
  await fsp.writeFile(outPath, bytes);
  const preset = { id, name: cleanName, path: outPath };
  facePresets = [preset, ...facePresets];
  sourceFace = { path: outPath, name: cleanName, presetId: id };
  prefs.lastPresetId = id;
  await Promise.all([savePresetsFile(), savePrefs()]);
  broadcastState();
  res.json({ ok: true, preset });
});

app.post('/api/presets/:id/select', async (req, res) => {
  if (isRunning) return res.status(409).json({ error: 'Đang chạy batch' });
  const preset = facePresets.find((p) => p.id === req.params.id);
  if (!preset) return res.status(404).json({ error: 'Không tìm thấy mẫu' });
  sourceFace = { path: preset.path, name: preset.name, presetId: preset.id };
  prefs.lastPresetId = preset.id;
  await savePrefs();
  broadcastState();
  res.json({ ok: true });
});

app.delete('/api/presets/:id', async (req, res) => {
  const idx = facePresets.findIndex((p) => p.id === req.params.id);
  if (idx < 0) return res.status(404).json({ error: 'Không tìm thấy mẫu' });
  const [removed] = facePresets.splice(idx, 1);
  await fsp.unlink(removed.path).catch(() => {});
  if (sourceFace && sourceFace.presetId === removed.id) {
    sourceFace.presetId = null;
    prefs.lastPresetId = '';
    await savePrefs();
  }
  await savePresetsFile();
  broadcastState();
  res.json({ ok: true });
});

app.post('/api/targets', upload.array('targets'), (req, res) => {
  if (isRunning) return res.status(409).json({ error: 'Đang chạy batch' });
  const append = req.body.append === 'true';
  const files = req.files || [];
  const hasLimit = prefs.maxBatchLimit > 0;
  const remaining = hasLimit
    ? append
      ? Math.max(0, prefs.maxBatchLimit - targets.length)
      : prefs.maxBatchLimit
    : files.length;

  const picked = hasLimit ? files.slice(0, remaining) : files;
  const newItems = picked.map((f) => ({
    id: `t_${Date.now()}_${Math.random().toString(36).slice(2, 7)}`,
    path: f.path,
    name: f.originalname || path.basename(f.path),
    status: 'waiting',
    savedUrl: null,
    savedRelPath: null,
    errorMessage: null,
  }));

  if (append) {
    targets = [...targets, ...newItems];
    const limitTxt = hasLimit ? `/${prefs.maxBatchLimit}` : '';
    statusLog = `Đã thêm ${newItems.length} ảnh (${targets.length}${limitTxt})`;
  } else {
    targets = newItems;
    runTotalCount = 0;
    runProcessedCount = 0;
    itemDurationMs = [];
    statusLog = `Đã chọn ${targets.length} ảnh — sẵn sàng chạy`;
  }
  broadcastState();
  res.json({ ok: true, added: newItems.length, total: targets.length });
});

app.delete('/api/targets/:id', (req, res) => {
  if (isRunning) return res.status(409).json({ error: 'Đang chạy batch' });
  targets = targets.filter((t) => t.id !== req.params.id);
  runTotalCount = 0;
  runProcessedCount = 0;
  itemDurationMs = [];
  if (targets.length === 0) {
    statusLog = 'Sẵn sàng';
  }
  broadcastState();
  res.json({ ok: true });
});

app.delete('/api/targets', (_req, res) => {
  if (isRunning) return res.status(409).json({ error: 'Đang chạy batch' });
  targets = [];
  runTotalCount = 0;
  runProcessedCount = 0;
  itemDurationMs = [];
  statusLog = 'Sẵn sàng';
  broadcastState();
  res.json({ ok: true });
});

app.post('/api/batch/start', (req, res) => {
  if (isRunning) return res.status(409).json({ error: 'Đang chạy batch' });
  if (!sourceFace || targets.length === 0) {
    return res.status(400).json({ error: 'Cần chọn ảnh khuôn mặt gốc và ít nhất 1 ảnh mục tiêu' });
  }
  const retryErrorsOnly = Boolean(req.body && req.body.retryErrorsOnly);
  startBatchAutomation({ retryErrorsOnly }).catch(() => {});
  res.json({ ok: true });
});

app.post('/api/batch/stop', (_req, res) => {
  cancelRequested = true;
  statusLog = 'Đang dừng tiến trình...';
  broadcastState();
  res.json({ ok: true });
});

app.post('/api/prefs', async (req, res) => {
  const b = req.body || {};
  if (typeof b.maxBatchLimit === 'number' && b.maxBatchLimit >= 0) {
    prefs.maxBatchLimit = Math.floor(b.maxBatchLimit);
  }
  if (typeof b.concurrency === 'number' && b.concurrency >= 1) {
    prefs.concurrency = Math.min(2, Math.floor(b.concurrency));
  }
  if (['original', 'balanced'].includes(b.imageQualityMode)) {
    prefs.imageQualityMode = b.imageQualityMode;
  }
  if (['jpg', 'original'].includes(b.outputFormat)) {
    prefs.outputFormat = b.outputFormat;
  }
  if (typeof b.autoRetry === 'boolean') prefs.autoRetry = b.autoRetry;
  if (typeof b.runInBackground === 'boolean') prefs.runInBackground = b.runInBackground;
  if (typeof b.keepScreenOn === 'boolean') prefs.keepScreenOn = b.keepScreenOn;
  if (typeof b.notifyOnDone === 'boolean') prefs.notifyOnDone = b.notifyOnDone;
  if (['defaultRoot', 'byDate', 'custom'].includes(b.folderMode)) {
    prefs.folderMode = b.folderMode;
  }
  if (typeof b.customFolderName === 'string') {
    prefs.customFolderName = b.customFolderName;
  }
  if (typeof b.autoUseCredits === 'boolean') prefs.autoUseCredits = b.autoUseCredits;
  if (typeof b.autoDailyCheckIn === 'boolean') prefs.autoDailyCheckIn = b.autoDailyCheckIn;
  if (typeof b.autoSwitchAccount === 'boolean') prefs.autoSwitchAccount = b.autoSwitchAccount;
  await savePrefs();
  broadcastState();
  res.json({ ok: true, prefs });
});

app.post('/api/account/refresh', async (req, res) => {
  try {
    const data = await refreshAccountState({ verifyWithServer: Boolean(req.body?.verifyWithServer) });
    res.json({ ok: true, data });
  } catch (e) {
    res.status(500).json({ ok: false, message: e.message });
  }
});

app.post('/api/account/check-all', async (_req, res) => {
  try {
    const data = await checkAllSavedAccountsCredits();
    res.json({ ok: true, data });
  } catch (e) {
    res.status(500).json({ ok: false, message: e.message });
  }
});

app.post('/api/account/login', async (req, res) => {
  try {
    const { email, password } = req.body || {};
    const r = await loginWithEmail(String(email || '').trim(), String(password || ''));
    res.json(r);
  } catch (e) {
    res.status(500).json({ ok: false, message: e.message });
  }
});

app.post('/api/account/open-browser', async (_req, res) => {
  try {
    const page = await ensureBrowser({ headless: false });
    await page.goto(TARGET_URL, { waitUntil: 'domcontentloaded', timeout: 30000 });
    res.json({
      ok: true,
      message: 'Đã mở cửa sổ trình duyệt aifaceswap.io. Hãy đăng nhập xong rồi bấm "Làm mới" trên web app.',
    });
  } catch (e) {
    res.status(500).json({ ok: false, message: e.message });
  }
});

app.post('/api/account/switch', async (req, res) => {
  try {
    const r = await switchSavedAccount(String(req.body?.key || ''));
    res.json(r);
  } catch (e) {
    res.status(500).json({ ok: false, message: e.message });
  }
});

app.post('/api/account/claim', async (_req, res) => {
  try {
    const r = await claimDailyCredits();
    res.json(r);
  } catch (e) {
    res.status(500).json({ ok: false, message: e.message });
  }
});

app.post('/api/account/logout', async (_req, res) => {
  try {
    await logoutAccount();
    res.json({ ok: true });
  } catch (e) {
    res.status(500).json({ ok: false, message: e.message });
  }
});

app.delete('/api/account/:key', async (req, res) => {
  try {
    await removeSavedAccount(decodeURIComponent(req.params.key));
    res.json({ ok: true });
  } catch (e) {
    res.status(500).json({ ok: false, message: e.message });
  }
});

app.get('/api/backup/export', async (_req, res) => {
  try {
    try {
      if (browserPage && !browserPage.isClosed()) {
        await refreshAccountState({ verifyWithServer: false });
      }
    } catch (_) {}
    const vault = accountsVaultCache || { activeKey: '', activeToken: '', activeUser: null, saved: [] };
    const backup = {
      format: 'faceswap_auto_backup_v1',
      exportedAt: new Date().toISOString(),
      appVersion: '2.14',
      prefs: { ...prefs },
      accountsVault: {
        activeKey: String(vault.activeKey || ''),
        activeToken: String(vault.activeToken || ''),
        activeUser: vault.activeUser || null,
        saved: Array.isArray(vault.saved) ? vault.saved : [],
      },
    };
    res.setHeader('Cache-Control', 'no-store');
    res.json({ ok: true, backup });
  } catch (e) {
    res.status(500).json({ ok: false, message: e.message });
  }
});

app.post('/api/backup/import', async (req, res) => {
  if (isRunning) {
    return res.status(409).json({ ok: false, message: 'Hãy dừng tiến trình ghép ảnh trước khi khôi phục.' });
  }
  try {
    const body = req.body && typeof req.body === 'object' ? req.body : {};
    const backup = body.backup && typeof body.backup === 'object' ? body.backup : body;
    const rawPrefs = backup.prefs;
    const rawVault = backup.accountsVault;
    if ((!rawPrefs || typeof rawPrefs !== 'object') && (!rawVault || typeof rawVault !== 'object')) {
      return res.status(400).json({ ok: false, message: 'Tệp sao lưu không hợp lệ.' });
    }
    if (rawPrefs && typeof rawPrefs === 'object') {
      if (typeof rawPrefs.maxBatchLimit === 'number' && rawPrefs.maxBatchLimit >= 0) {
        prefs.maxBatchLimit = Math.floor(rawPrefs.maxBatchLimit);
      }
      if (typeof rawPrefs.concurrency === 'number' && rawPrefs.concurrency >= 1) {
        prefs.concurrency = Math.min(2, Math.floor(rawPrefs.concurrency));
      }
      if (['original', 'balanced'].includes(rawPrefs.imageQualityMode)) {
        prefs.imageQualityMode = rawPrefs.imageQualityMode;
      }
      if (['jpg', 'original'].includes(rawPrefs.outputFormat)) {
        prefs.outputFormat = rawPrefs.outputFormat;
      }
      if (typeof rawPrefs.autoRetry === 'boolean') prefs.autoRetry = rawPrefs.autoRetry;
      if (typeof rawPrefs.runInBackground === 'boolean') prefs.runInBackground = rawPrefs.runInBackground;
      if (typeof rawPrefs.keepScreenOn === 'boolean') prefs.keepScreenOn = rawPrefs.keepScreenOn;
      if (typeof rawPrefs.notifyOnDone === 'boolean') prefs.notifyOnDone = rawPrefs.notifyOnDone;
      if (['defaultRoot', 'byDate', 'custom'].includes(rawPrefs.folderMode)) {
        prefs.folderMode = rawPrefs.folderMode;
      }
      if (typeof rawPrefs.customFolderName === 'string') {
        prefs.customFolderName = rawPrefs.customFolderName;
      }
      if (typeof rawPrefs.autoUseCredits === 'boolean') prefs.autoUseCredits = rawPrefs.autoUseCredits;
      if (typeof rawPrefs.autoDailyCheckIn === 'boolean') prefs.autoDailyCheckIn = rawPrefs.autoDailyCheckIn;
      if (typeof rawPrefs.autoSwitchAccount === 'boolean') prefs.autoSwitchAccount = rawPrefs.autoSwitchAccount;
      await savePrefs();
    }
    let restoredCount = 0;
    if (rawVault && typeof rawVault === 'object') {
      restoredCount = Array.isArray(rawVault.saved) ? rawVault.saved.length : 0;
      await saveAccountsVault(rawVault);
      hydrateAccountsFromVault(rawVault);
      try {
        await restoreAccountsVaultToBrowser({ overrideVault: rawVault, forceSwitchActive: true });
        await refreshAccountState({ verifyWithServer: true });
      } catch (_) {}
    }
    broadcastState();
    res.json({
      ok: true,
      message: `Đã khôi phục ${restoredCount} tài khoản và toàn bộ cài đặt!`,
    });
  } catch (e) {
    res.status(500).json({ ok: false, message: e.message });
  }
});

app.get('/api/gallery', async (_req, res) => {
  const entries = await listGalleryImages();
  res.json({ entries });
});

app.post('/api/gallery/delete', async (req, res) => {
  const relPaths = Array.isArray(req.body?.relPaths) ? req.body.relPaths : [];
  for (const rel of relPaths) {
    const resolved = path.resolve(OUTPUT_DIR, String(rel));
    if (resolved.startsWith(OUTPUT_DIR)) {
      await fsp.unlink(resolved).catch(() => {});
    }
  }
  res.json({ ok: true });
});

app.get('/api/download', async (req, res) => {
  const rel = String(req.query.relPath || '');
  const idx = Number(req.query.idx || 1) || 1;
  const resolved = path.resolve(OUTPUT_DIR, rel);
  if (!rel || !resolved.startsWith(OUTPUT_DIR) || !fs.existsSync(resolved)) {
    return res.status(404).json({ error: 'Không tìm thấy ảnh' });
  }
  const origExt = (path.extname(resolved).replace(/^\./, '') || 'jpg').toLowerCase();
  if (prefs.outputFormat !== 'original' && origExt !== 'jpg' && origExt !== 'jpeg') {
    try {
      const rawBuf = await fsp.readFile(resolved);
      const conv = await convertBufferToJpeg(rawBuf, 0.96);
      const uniqueName = makeUniqueFilename(idx, conv.ext);
      res.setHeader('Content-Type', conv.mime);
      res.setHeader('Content-Disposition', `attachment; filename="${uniqueName}"`);
      res.setHeader('Cache-Control', 'no-store');
      return res.send(conv.buf);
    } catch (_) {}
  }
  const uniqueName = makeUniqueFilename(idx, origExt);
  res.setHeader('Content-Disposition', `attachment; filename="${uniqueName}"`);
  res.setHeader('Cache-Control', 'no-store');
  res.sendFile(resolved);
});

app.post('/api/download-zip', async (req, res) => {
  try {
    const scope = String(req.body?.scope || '');
    let relPaths = Array.isArray(req.body?.relPaths) ? req.body.relPaths : [];

    if (relPaths.length === 0 && scope === 'batch') {
      relPaths = targets
        .filter((t) => t.status === 'done' && t.savedRelPath)
        .map((t) => t.savedRelPath);
    } else if (relPaths.length === 0 && scope === 'gallery') {
      const folderFilter = String(req.body?.folder || '');
      const all = await listGalleryImages();
      relPaths = all
        .filter((e) => !folderFilter || e.folder === folderFilter)
        .map((e) => e.relPath);
    }

    const zipEntries = [];
    for (let i = 0; i < relPaths.length; i++) {
      const rel = String(relPaths[i] || '');
      const resolved = path.resolve(OUTPUT_DIR, rel);
      if (!rel || !resolved.startsWith(OUTPUT_DIR) || !fs.existsSync(resolved)) {
        continue;
      }
      let data = await fsp.readFile(resolved);
      if (data.length === 0) continue;
      let ext = (path.extname(resolved).replace(/^\./, '') || 'jpg').toLowerCase();
      if (prefs.outputFormat !== 'original' && ext !== 'jpg' && ext !== 'jpeg') {
        const conv = await convertBufferToJpeg(data, 0.96);
        data = conv.buf;
        ext = conv.ext;
      }
      zipEntries.push({
        name: makeUniqueFilename(i + 1, ext),
        data,
      });
    }

    if (zipEntries.length === 0) {
      return res.status(404).json({ error: 'Không có ảnh kết quả nào để tải' });
    }

    const zipBuf = buildZipBuffer(zipEntries);
    const zipName = makeUniqueFilename(zipEntries.length, 'zip', 'faceswap_all');
    res.setHeader('Content-Type', 'application/zip');
    res.setHeader('Content-Disposition', `attachment; filename="${zipName}"`);
    res.setHeader('Cache-Control', 'no-store');
    res.send(zipBuf);
  } catch (e) {
    res.status(500).json({ error: e.message });
  }
});

app.listen(PORT, () => {
  console.log(`My-AI-faceswap Web đang chạy tại http://localhost:${PORT}`);
});
