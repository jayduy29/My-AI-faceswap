// FaceSwap Auto — Zero-Server Browser Bridge
// Loaded on https://aifaceswap.io/ via Bookmarklet or Tampermonkey Userscript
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
    return window.useUserStore && window.pinia ? window.useUserStore(window.pinia) : null;
  }
  function accountKey(u, tok) {
    const email = (u && u.email ? String(u.email) : '').trim().toLowerCase();
    if (email) return 'email:' + email;
    const uid = u && (u.id ?? u.uid ?? u.user_id);
    if (uid !== undefined && uid !== null && String(uid).trim() !== '') return 'uid:' + String(uid).trim();
    return 'tok:' + String(tok || '').slice(0, 16);
  }
  function loadSaved() {
    try {
      const a = JSON.parse(localStorage.getItem(SAVED_KEY) || '[]');
      return Array.isArray(a) ? a : [];
    } catch (_) {
      return [];
    }
  }
  function writeSaved(l) {
    try {
      localStorage.setItem(SAVED_KEY, JSON.stringify(l));
    } catch (_) {}
  }
  function upsertSaved(list, user, token, expired) {
    if (!token) return list;
    const key = accountKey(user, token);
    const idx = list.findIndex((a) => a && (a.key === key || (a.token && a.token === token)));
    const prev = idx >= 0 ? list[idx] : {};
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
      canClaimPoints: Number(prev.canClaimPoints || 0) || 0,
      expired: Boolean(expired),
      updatedAt: Date.now(),
    };
    const next = list.filter((_, i) => i !== idx);
    next.unshift(entry);
    return next;
  }
  async function verifyToken(token) {
    try {
      const r = await fetch('/api/account/verify_token', {
        headers: { Authorization: 'Bearer ' + token, Accept: 'application/json' },
      });
      const json = await r.json().catch(() => null);
      return { ok: r.ok, status: r.status, json };
    } catch (e) {
      return { ok: false, status: 0, error: String(e) };
    }
  }
  function buildSync(store, token, user, list) {
    const activeKey = token ? accountKey(user, token) : '';
    return {
      active: {
        key: activeKey,
        loggedIn: Boolean(token),
        name: String((user && user.name) || ''),
        email: String((user && user.email) || ''),
        planName: String((user && user.plan_name) || 'free') || 'free',
        points: Number((user && user.points) || 0) || 0,
        freePoints: Number((user && user.free_points) || 0) || 0,
        claimedPoints: Boolean(user && user.claimed_points),
        claimedDays: Number((user && user.claimed_days) || 0) || 0,
        canClaimPoints: Number((store && store.canClaimPoints) || 0) || 0,
      },
      saved: list.map((a) => ({
        key: String(a.key || ''),
        name: String(a.name || ''),
        email: String(a.email || ''),
        planName: String(a.planName || 'free') || 'free',
        points: Number(a.points || 0) || 0,
        freePoints: Number(a.freePoints || 0) || 0,
        claimedPoints: Boolean(a.claimedPoints),
        claimedDays: Number(a.claimedDays || 0) || 0,
        canClaimPoints: Number(a.canClaimPoints || 0) || 0,
        isActive: Boolean(token && (a.key === activeKey || a.token === token)),
        expired: Boolean(a.expired),
      })),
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
      try {
        const u = new URL(link.href).searchParams.get('imgurl');
        if (u && u.startsWith('http')) return u;
      } catch (_) {}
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
        if (r.status === 401) {
          acc.expired = true;
          writeSaved(list);
        }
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

    if (action === 'EXPORT_VAULT') {
      const store = getStore();
      const token = (store && store.id_token) || (window.CommonHistory && window.CommonHistory.getItem('id_token')) || '';
      const user = (store && store.user && Object.keys(store.user).length > 0)
        ? store.user
        : ((window.CommonHistory && window.CommonHistory.getItem('user')) || null);
      let list = loadSaved();
      if (token) {
        list = upsertSaved(list, user, token, false);
        writeSaved(list);
      }
      const activeKey = token ? accountKey(user, token) : '';
      return {
        activeKey,
        activeToken: String(token || ''),
        activeUser: (token && user && typeof user === 'object') ? user : null,
        saved: list,
      };
    }

    if (action === 'IMPORT_VAULT') {
      const vault = (payload && payload.vault) || {};
      const store = getStore();
      let list = loadSaved();
      const incoming = Array.isArray(vault.saved) ? vault.saved : [];
      for (const item of incoming) {
        if (!item || !item.token) continue;
        const k = String(item.key || accountKey(item, item.token));
        const idx = list.findIndex((a) => a && (a.key === k || a.token === item.token));
        if (idx < 0) list.push(Object.assign({}, item, { key: k, token: String(item.token) }));
        else if ((list[idx].expired && !item.expired) || (Number(item.updatedAt || 0) > Number(list[idx].updatedAt || 0))) {
          list[idx] = Object.assign({}, list[idx], item, { key: k, token: String(item.token) });
        }
      }
      writeSaved(list);
      let token = (store && store.id_token) || (window.CommonHistory && window.CommonHistory.getItem('id_token')) || '';
      let user = (store && store.user) || (window.CommonHistory && window.CommonHistory.getItem('user')) || null;
      const desiredToken = String(vault.activeToken || '');
      if (desiredToken) {
        const r = await verifyToken(desiredToken);
        if (r.ok && r.json && r.json.code == 200 && r.json.data) {
          const d = r.json.data;
          if (!d.api_token) d.api_token = desiredToken;
          if (store && typeof store.onSignIn === 'function') store.onSignIn(r.json, 'verify_token');
          else if (window.CommonHistory) {
            window.CommonHistory.setItem('id_token', d.api_token);
            window.CommonHistory.setItem('user', d);
          }
          token = d.api_token;
          user = d;
          list = upsertSaved(list, d, d.api_token, false);
          writeSaved(list);
        }
      }
      return buildSync(getStore(), token, user, list);
    }

    if (action === 'START_SWAP') {
      const targetInput =
        document.querySelector('#sourceImage input[type="file"]') ||
        document.querySelectorAll('#faceswap input[type="file"]')[0];
      const faceInput =
        document.querySelector('#faceImage input[type="file"]') ||
        document.querySelectorAll('#faceswap input[type="file"]')[1];
      if (!targetInput || !faceInput) return { ok: false, code: 'NO_INPUTS', message: 'Không tìm thấy ô chọn ảnh' };
      const oldSwal = document.querySelector('.swal2-container .swal2-confirm');
      if (oldSwal && isVisible(oldSwal)) {
        oldSwal.click();
        await sleep(250);
      }
      const prevUrl = getResultUrl();
      const clearSrc = document.querySelector('#sourceImage .badge-danger');
      if (clearSrc && isVisible(clearSrc)) {
        clearSrc.click();
        await sleep(250);
      }
      setFileInput(targetInput, b64ToFile(payload.targetB64, payload.targetName, payload.targetMime));
      for (let k = 0; k < 32; k++) {
        if (document.getElementById('source-Image')) break;
        await sleep(250);
      }
      if (payload.forceUploadSource || !document.getElementById('face-Image')) {
        if (!payload.sourceB64) return { ok: false, code: 'NEED_SOURCE_REUPLOAD', message: 'Cần nạp lại mặt gốc' };
        const clearFace = document.querySelector('#faceImage .badge-danger');
        if (clearFace && isVisible(clearFace)) {
          clearFace.click();
          await sleep(250);
        }
        setFileInput(faceInput, b64ToFile(payload.sourceB64, payload.sourceName, payload.sourceMime));
        for (let k = 0; k < 32; k++) {
          if (document.getElementById('face-Image')) break;
          await sleep(250);
        }
      }
      const boxes = document.querySelectorAll('#tooltip-container input.safe-notice-checkbox');
      for (const b of boxes) {
        if (!b.checked) {
          b.click();
          await sleep(150);
        }
      }
      const root = document.getElementById('faceswap') || document;
      const btn = Array.from(root.querySelectorAll('button')).find((b) =>
        (b.innerText || '').toLowerCase().includes('swap')
      );
      if (!btn || btn.disabled) return { ok: false, code: 'NO_BUTTON', message: 'Nút Start chưa sẵn sàng' };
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
      document.querySelectorAll('.el-message').forEach((m) => m.remove());
      window.__fsLastCreditConfirmAt = 0;
      btn.click();
      return { ok: true, prevUrl };
    }

    if (action === 'POLL_SWAP') {
      const classifyTransient = (raw) => {
        const lower = String(raw || '').toLowerCase();
        if (lower.includes('page has expired') || lower.includes('token mismatch') || lower.includes('csrf') || lower.includes('page expired')) {
          return 'PAGE_EXPIRED';
        }
        if (lower.includes('request repeated') || lower.includes('repeated request') || lower.includes('request aborted') || lower.includes('aborted') || lower.includes('network error') || lower.includes('timeout') || lower.includes('too many request') || lower.includes('frequently') || lower.includes('please wait') || lower.includes('busy') || lower.includes('overloaded')) {
          return 'REQUEST_REPEATED';
        }
        return null;
      };
      const priceModal = document.getElementById('price-modal');
      if (priceModal && priceModal.classList.contains('show') && isVisible(priceModal))
        return { status: 'OUT_OF_CREDITS' };
      const loginModal = document.getElementById('login-modal');
      if (loginModal && loginModal.classList.contains('show') && isVisible(loginModal))
        return { status: 'NEED_LOGIN' };
      const swal = document.querySelector('.swal2-container .swal2-popup');
      if (isVisible(swal)) {
        const text = (
          (swal.querySelector('.swal2-title')?.innerText || '') +
          ' ' +
          (swal.querySelector('.swal2-html-container')?.innerText || '')
        ).toLowerCase();
        const confirmBtn = swal.querySelector('.swal2-confirm');
        const isLoggedIn = Boolean(
          (getStore() && getStore().id_token) || (window.CommonHistory && window.CommonHistory.getItem('id_token'))
        );
        if (isLoggedIn && text.includes('consume your credits') && payload.autoConfirmCredits && confirmBtn) {
          const now = Date.now();
          if (!window.__fsLastCreditConfirmAt || now - window.__fsLastCreditConfirmAt > 4000) {
            window.__fsLastCreditConfirmAt = now;
            confirmBtn.click();
          }
          return { status: 'RUNNING', progress: 'Đang dùng credits...' };
        }
        if (text.includes('insufficient') || text.includes('buy credit')) return { status: 'OUT_OF_CREDITS' };
        if (text.includes('daily limit') || text.includes('free quota') || text.includes('sign in'))
          return { status: isLoggedIn ? 'OUT_OF_CREDITS' : 'NEED_LOGIN' };
        const transient = classifyTransient(text);
        if (transient) {
          if (confirmBtn && transient !== 'PAGE_EXPIRED') confirmBtn.click();
          return { status: transient, message: text };
        }
        return { status: 'ERROR', message: text };
      }
      const errToast = document.querySelector('.el-message--error .el-message__content');
      if (errToast && isVisible(errToast.closest('.el-message'))) {
        const msg = (errToast.innerText || '').trim();
        if (msg) {
          const transient = classifyTransient(msg);
          if (transient) {
            errToast.closest('.el-message')?.remove();
            return { status: transient, message: msg };
          }
          return { status: 'ERROR', message: msg };
        }
      }
      const found = getResultUrl();
      if (found) return { status: 'RESULT_VISIBLE', url: found, isNew: found !== payload.prevUrl };
      const p = document.querySelector('#faceswap p.text-center');
      return {
        status: 'RUNNING',
        wrapperVisible: isVisible(document.querySelector('.result-wrapper')),
        progress: p ? p.innerText.trim() : '',
      };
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
  const toast = document.createElement('div');
  toast.textContent = '✓ FaceSwap Auto đã kết nối! Quay lại tab kia để chạy.';
  toast.style.cssText =
    'position:fixed;top:14px;left:50%;transform:translateX(-50%);z-index:999999;background:#6c5ce7;color:#fff;padding:10px 16px;border-radius:10px;font:600 13px sans-serif;box-shadow:0 4px 16px rgba(0,0,0,.4)';
  document.body.appendChild(toast);
  setTimeout(() => toast.remove(), 4000);
})();
