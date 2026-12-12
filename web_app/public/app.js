let appState = null;
let galleryEntries = [];
const selectedGallery = new Set();
let eventSource = null;
let serverConnected = false;

const $ = (id) => document.getElementById(id);

const isStaticHost =
  location.hostname.endsWith('github.io') || location.protocol === 'file:';

function getBackendUrl() {
  const saved = (localStorage.getItem('faceswap_backend_url') || '').trim();
  if (saved) return saved.replace(/\/+$/, '');
  return isStaticHost ? 'http://localhost:3456' : location.origin;
}

function setBackendUrl(url) {
  const clean = String(url || '').trim().replace(/\/+$/, '');
  if (clean) localStorage.setItem('faceswap_backend_url', clean);
  else localStorage.removeItem('faceswap_backend_url');
}

function resolveUrl(p) {
  if (!p) return '';
  if (/^https?:\/\//i.test(p)) return p;
  return `${getBackendUrl()}${p.startsWith('/') ? p : '/' + p}`;
}

function setServerUi(connected) {
  serverConnected = connected;
  $('server-dot').className = `dot ${connected ? 'dot-on' : 'dot-off'}`;
  $('server-label').textContent = connected ? 'Đã kết nối' : 'Chưa kết nối';
  if (connected) {
    $('server-banner').classList.add('hidden');
  } else if (isStaticHost) {
    $('server-banner').classList.remove('hidden');
  }
}

async function api(url, opts = {}) {
  const res = await fetch(resolveUrl(url), opts);
  const data = await res.json().catch(() => ({}));
  if (!res.ok && !data.message && !data.error) {
    throw new Error(`HTTP ${res.status}`);
  }
  return data;
}

// ---------------------------------------------------------------------------
// Rendering
// ---------------------------------------------------------------------------
function renderState(st) {
  appState = st;
  const prefs = st.prefs || {};
  const hasLimit = prefs.maxBatchLimit > 0;

  // Account chip
  const acc = st.account || {};
  const totalCredits = (acc.points || 0) + (acc.freePoints || 0);
  $('account-chip-label').textContent = acc.loggedIn
    ? `${acc.name || acc.email || 'Tài khoản'} (${totalCredits} cr)`
    : 'Đăng nhập';

  // Source face
  if (st.sourceFace && st.sourceFace.url) {
    $('face-preview').src = resolveUrl(st.sourceFace.url);
    $('face-preview').classList.remove('hidden');
    $('face-placeholder').classList.add('hidden');
    $('btn-save-preset').disabled = st.isRunning;
  } else {
    $('face-preview').classList.add('hidden');
    $('face-placeholder').classList.remove('hidden');
    $('btn-save-preset').disabled = true;
  }

  // Presets
  const presets = st.facePresets || [];
  if (presets.length > 0) {
    $('presets-wrap').classList.remove('hidden');
    const list = $('presets-list');
    list.innerHTML = '';
    presets.forEach((p) => {
      const chip = document.createElement('div');
      chip.className = `preset-chip ${st.sourceFace?.presetId === p.id ? 'active' : ''}`;
      chip.innerHTML = `<img src="${resolveUrl(p.url)}" alt="" /><span>${escapeHtml(p.name)}</span>`;
      chip.onclick = () => !st.isRunning && api(`/api/presets/${p.id}/select`, { method: 'POST' });

      const del = document.createElement('button');
      del.className = 'preset-del';
      del.textContent = '✕';
      del.title = 'Xóa mẫu';
      del.onclick = (e) => {
        e.stopPropagation();
        if (!st.isRunning) api(`/api/presets/${p.id}`, { method: 'DELETE' });
      };
      chip.appendChild(del);
      list.appendChild(chip);
    });
  } else {
    $('presets-wrap').classList.add('hidden');
  }

  // Status & Progress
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

  // Action buttons
  const canStart = Boolean(st.sourceFace && st.targets.length > 0 && !st.isRunning);
  $('btn-start').disabled = !canStart;
  $('btn-start').classList.toggle('hidden', st.isRunning);
  $('btn-stop').classList.toggle('hidden', !st.isRunning);
  $('btn-retry-errors').classList.toggle('hidden', st.isRunning || st.errorCount === 0);

  // Target header
  const limitLabel = hasLimit ? `${st.targets.length}/${prefs.maxBatchLimit}` : `${st.targets.length}`;
  $('target-count-label').textContent = limitLabel;
  $('album-display').textContent = st.albumDisplay || 'AIFaceSwap_Auto';
  $('btn-clear-targets').classList.toggle('hidden', st.targets.length === 0 || st.isRunning);
  $('lbl-append-targets').classList.toggle(
    'hidden',
    st.targets.length === 0 || st.isRunning || (hasLimit && st.targets.length >= prefs.maxBatchLimit)
  );

  // Targets Grid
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
      const imgSrc = resolveUrl(t.status === 'done' && t.savedUrl ? t.savedUrl : t.originalUrl);
      card.innerHTML = `<img src="${imgSrc}" loading="lazy" alt="" />`;

      if (t.status === 'done' && t.savedUrl) {
        const badge = document.createElement('div');
        badge.className = 'badge-done';
        badge.textContent = '✓';
        card.appendChild(badge);
        card.onclick = () =>
          openPreview(resolveUrl(t.savedUrl), resolveUrl(t.originalUrl), `Ảnh kết quả #${idx + 1}`);
      } else {
        const ov = document.createElement('div');
        ov.className = `thumb-overlay ${t.status === 'error' ? 'badge-error' : ''}`;
        ov.textContent =
          t.status === 'processing'
            ? 'Đang ghép...'
            : t.status === 'error'
            ? 'Lỗi'
            : 'Chờ';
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
          api(`/api/targets/${t.id}`, { method: 'DELETE' });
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
        const r = await api('/api/account/switch', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ key: a.key }),
        });
        showAccMsg(r.message || (r.ok ? 'Đã chuyển tài khoản' : 'Lỗi'));
      };
      actions.appendChild(sw);
    }
    const del = document.createElement('button');
    del.className = 'btn-text danger';
    del.textContent = 'Xóa';
    del.onclick = () => api(`/api/account/${encodeURIComponent(a.key)}`, { method: 'DELETE' });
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

// ---------------------------------------------------------------------------
// Gallery
// ---------------------------------------------------------------------------
async function loadGallery() {
  const data = await api('/api/gallery');
  galleryEntries = data.entries || [];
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

function renderGalleryGrid() {
  const filter = $('gallery-folder-filter').value;
  const visible = filter
    ? galleryEntries.filter((e) => e.folder === filter)
    : galleryEntries;

  $('selected-count').textContent = selectedGallery.size;
  $('btn-gallery-delete-selected').classList.toggle('hidden', selectedGallery.size === 0);

  if (visible.length === 0) {
    $('gallery-empty').classList.remove('hidden');
    $('gallery-grid').classList.add('hidden');
    return;
  }
  $('gallery-empty').classList.add('hidden');
  $('gallery-grid').classList.remove('hidden');

  const grid = $('gallery-grid');
  grid.innerHTML = '';
  visible.forEach((entry) => {
    const fullUrl = resolveUrl(entry.url);
    const card = document.createElement('div');
    card.className = 'thumb-card';
    card.innerHTML = `<img src="${fullUrl}" loading="lazy" alt="${escapeHtml(entry.name)}" />`;
    card.onclick = () => openPreview(fullUrl, null, entry.name);

    const chk = document.createElement('input');
    chk.type = 'checkbox';
    chk.className = 'gallery-check';
    chk.checked = selectedGallery.has(entry.relPath);
    chk.onclick = (e) => {
      e.stopPropagation();
      if (chk.checked) selectedGallery.add(entry.relPath);
      else selectedGallery.delete(entry.relPath);
      $('selected-count').textContent = selectedGallery.size;
      $('btn-gallery-delete-selected').classList.toggle('hidden', selectedGallery.size === 0);
    };
    card.appendChild(chk);
    grid.appendChild(card);
  });
}

// ---------------------------------------------------------------------------
// Preview & Before/After Modal
// ---------------------------------------------------------------------------
function openPreview(afterUrl, beforeUrl, title) {
  $('preview-title').textContent = title || 'Xem ảnh';
  $('preview-img').src = afterUrl;
  $('btn-preview-download').href = afterUrl;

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

function escapeHtml(s) {
  return String(s || '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

// ---------------------------------------------------------------------------
// Uploads & Events
// ---------------------------------------------------------------------------
async function uploadFaceFile(file) {
  const fd = new FormData();
  fd.append('face', file);
  await api('/api/source-face', { method: 'POST', body: fd });
}

async function uploadTargetFiles(files, append) {
  if (!files || files.length === 0) return;
  const fd = new FormData();
  fd.append('append', append ? 'true' : 'false');
  for (const f of files) fd.append('targets', f);
  await api('/api/targets', { method: 'POST', body: fd });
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

// Tabs
document.querySelectorAll('.tab').forEach((btn) => {
  btn.onclick = () => {
    document.querySelectorAll('.tab').forEach((b) => b.classList.remove('active'));
    document.querySelectorAll('.tab-panel').forEach((p) => p.classList.remove('active'));
    btn.classList.add('active');
    $(`tab-${btn.dataset.tab}`).classList.add('active');
    if (btn.dataset.tab === 'gallery') loadGallery();
  };
});

// Modals
$('btn-settings').onclick = () => $('modal-settings').classList.remove('hidden');
$('btn-folder-hint').onclick = () => $('modal-settings').classList.remove('hidden');
$('btn-account').onclick = () => $('modal-account').classList.remove('hidden');
document.querySelectorAll('.modal-close').forEach((btn) => {
  btn.onclick = () => $(btn.dataset.close).classList.add('hidden');
});
document.querySelectorAll('.modal').forEach((m) => {
  m.addEventListener('click', (e) => {
    if (e.target === m) m.classList.add('hidden');
  });
});

// Face & Targets upload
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

// Presets & Batch buttons
$('btn-save-preset').onclick = async () => {
  const name = prompt('Đặt tên khuôn mặt mẫu:', `Mẫu #${(appState?.facePresets?.length || 0) + 1}`);
  if (name === null) return;
  await api('/api/presets', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ name }),
  });
};
$('btn-clear-targets').onclick = () => api('/api/targets', { method: 'DELETE' });
$('btn-start').onclick = () =>
  api('/api/batch/start', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ retryErrorsOnly: false }),
  });
$('btn-retry-errors').onclick = () =>
  api('/api/batch/start', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ retryErrorsOnly: true }),
  });
$('btn-stop').onclick = () => api('/api/batch/stop', { method: 'POST' });

// Settings bindings
async function savePrefsPatch(patch) {
  await api('/api/prefs', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(patch),
  });
}
document.querySelectorAll('#limit-chips .chip').forEach((btn) => {
  btn.onclick = () => savePrefsPatch({ maxBatchLimit: Number(btn.dataset.limit) });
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
  const r = await api('/api/account/refresh', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ verifyWithServer: true }),
  });
  showAccMsg(r.ok ? 'Đã đồng bộ tài khoản.' : r.message || 'Lỗi đồng bộ');
};
$('btn-acc-check-all').onclick = async () => {
  showAccMsg('Đang kiểm tra credits tất cả tài khoản...');
  const r = await api('/api/account/check-all', { method: 'POST' });
  showAccMsg(r.ok ? 'Đã cập nhật credits tất cả tài khoản.' : r.message || 'Lỗi kiểm tra');
};
$('btn-acc-claim').onclick = async () => {
  showAccMsg('Đang điểm danh nhận điểm...');
  const r = await api('/api/account/claim', { method: 'POST' });
  showAccMsg(r.message || (r.ok ? 'Đã nhận điểm!' : 'Không thể nhận điểm'));
};
$('btn-acc-browser').onclick = async () => {
  showAccMsg('Đang mở cửa sổ trình duyệt...');
  const r = await api('/api/account/open-browser', { method: 'POST' });
  showAccMsg(r.message || 'Đã mở trình duyệt');
};
$('btn-acc-logout').onclick = async () => {
  await api('/api/account/logout', { method: 'POST' });
  showAccMsg('Đã đăng xuất tài khoản hiện tại.');
};
$('form-email-login').onsubmit = async (e) => {
  e.preventDefault();
  showAccMsg('Đang đăng nhập...');
  const r = await api('/api/account/login', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      email: $('login-email').value,
      password: $('login-password').value,
    }),
  });
  showAccMsg(r.message || (r.ok ? 'Đăng nhập thành công!' : 'Lỗi đăng nhập'));
  if (r.ok) $('login-password').value = '';
};

// Gallery actions
$('gallery-folder-filter').onchange = renderGalleryGrid;
$('btn-gallery-refresh').onclick = loadGallery;
$('btn-gallery-delete-selected').onclick = async () => {
  if (selectedGallery.size === 0) return;
  await api('/api/gallery/delete', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ relPaths: [...selectedGallery] }),
  });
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

// Server connection UI & live SSE stream
$('input-server-url').value = getBackendUrl();
$('btn-server').onclick = () => $('server-banner').classList.toggle('hidden');
$('btn-server-connect').onclick = () => {
  setBackendUrl($('input-server-url').value);
  connectEventSource();
  loadGallery().catch(() => {});
};

function connectEventSource() {
  if (eventSource) {
    eventSource.close();
    eventSource = null;
  }
  setServerUi(false);
  try {
    eventSource = new EventSource(resolveUrl('/api/events'));
    eventSource.onopen = () => {
      setServerUi(true);
      loadGallery().catch(() => {});
    };
    eventSource.onmessage = (evt) => {
      try {
        setServerUi(true);
        const st = JSON.parse(evt.data);
        renderState(st);
        if (!st.isRunning && st.completedCount > 0) {
          loadGallery().catch(() => {});
        }
      } catch (_) {}
    };
    eventSource.onerror = () => {
      setServerUi(false);
    };
  } catch (_) {
    setServerUi(false);
  }
}

connectEventSource();
loadGallery().catch(() => {});
