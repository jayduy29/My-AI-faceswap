import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:image_picker/image_picker.dart';
import 'package:http/http.dart' as http;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AutoFaceSwapWebApp());
}

class AutoFaceSwapWebApp extends StatelessWidget {
  const AutoFaceSwapWebApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F1115),
        colorScheme: const ColorScheme.dark(primary: Color(0xFF6C5CE7)),
      ),
      home: const WebAutoSwapScreen(),
    );
  }
}

enum ItemStatus { waiting, processing, done, error }

class BatchItem {
  final File file;
  ItemStatus status;
  Uint8List? resultBytes;
  String? errorMessage;

  BatchItem({
    required this.file,
    this.status = ItemStatus.waiting,
    this.resultBytes,
    this.errorMessage,
  });
}

class _ImageFormat {
  final String ext;
  final String mime;
  const _ImageFormat(this.ext, this.mime);
}

class GalleryEntry {
  final String uri;
  final String name;
  const GalleryEntry({required this.uri, required this.name});
}

class AccountInfo {
  final String key;
  final bool loggedIn;
  final String name;
  final String email;
  final String planName;
  final int points;
  final int freePoints;
  final bool claimedPoints;
  final int claimedDays;
  final int canClaimPoints;

  const AccountInfo({
    this.key = '',
    this.loggedIn = false,
    this.name = '',
    this.email = '',
    this.planName = 'free',
    this.points = 0,
    this.freePoints = 0,
    this.claimedPoints = false,
    this.claimedDays = 0,
    this.canClaimPoints = 0,
  });

  int get totalCredits => points + freePoints;
  String get displayName =>
      name.isNotEmpty ? name : (email.isNotEmpty ? email : 'Tài khoản');

  factory AccountInfo.fromMap(Map<String, dynamic> map) {
    int parseInt(dynamic v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v) ?? 0;
      return 0;
    }

    final rawPlan = (map['planName'] ?? 'free').toString();
    return AccountInfo(
      key: (map['key'] ?? '').toString(),
      loggedIn: map['loggedIn'] == true,
      name: (map['name'] ?? '').toString(),
      email: (map['email'] ?? '').toString(),
      planName: rawPlan.isEmpty ? 'free' : rawPlan,
      points: parseInt(map['points']),
      freePoints: parseInt(map['freePoints']),
      claimedPoints: map['claimedPoints'] == true,
      claimedDays: parseInt(map['claimedDays']),
      canClaimPoints: parseInt(map['canClaimPoints']),
    );
  }
}

class SavedAccountInfo {
  final String key;
  final String name;
  final String email;
  final String planName;
  final int points;
  final int freePoints;
  final bool claimedPoints;
  final int claimedDays;
  final int canClaimPoints;
  final bool isActive;
  final bool expired;

  const SavedAccountInfo({
    required this.key,
    this.name = '',
    this.email = '',
    this.planName = 'free',
    this.points = 0,
    this.freePoints = 0,
    this.claimedPoints = false,
    this.claimedDays = 0,
    this.canClaimPoints = 0,
    this.isActive = false,
    this.expired = false,
  });

  int get totalCredits => points + freePoints;
  String get displayName =>
      name.isNotEmpty ? name : (email.isNotEmpty ? email : 'Tài khoản');

  factory SavedAccountInfo.fromMap(Map<String, dynamic> map) {
    int parseInt(dynamic v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v) ?? 0;
      return 0;
    }

    final rawPlan = (map['planName'] ?? 'free').toString();
    return SavedAccountInfo(
      key: (map['key'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      email: (map['email'] ?? '').toString(),
      planName: rawPlan.isEmpty ? 'free' : rawPlan,
      points: parseInt(map['points']),
      freePoints: parseInt(map['freePoints']),
      claimedPoints: map['claimedPoints'] == true,
      claimedDays: parseInt(map['claimedDays']),
      canClaimPoints: parseInt(map['canClaimPoints']),
      isActive: map['isActive'] == true,
      expired: map['expired'] == true,
    );
  }
}

class _AccountSyncResult {
  final AccountInfo active;
  final List<SavedAccountInfo> saved;
  const _AccountSyncResult({
    required this.active,
    required this.saved,
  });
}

class WebAutoSwapScreen extends StatefulWidget {
  const WebAutoSwapScreen({super.key});

  @override
  State<WebAutoSwapScreen> createState() => _WebAutoSwapScreenState();
}

class _WebAutoSwapScreenState extends State<WebAutoSwapScreen>
    with WidgetsBindingObserver {
  static const String _targetUrl = 'https://aifaceswap.io/';
  static const String _albumName = 'AIFaceSwap_Auto';
  static const String _prefsStorageKey = 'faceswap_auto_prefs_v1';
  static const String _mobileUserAgent =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
  static const MethodChannel _galleryChannel =
      MethodChannel('com.jayduy.faceswap/gallery');

  final ImagePicker _picker = ImagePicker();
  InAppWebViewController? _webController;
  Completer<void>? _pageLoadCompleter;

  File? _sourceFace;
  List<BatchItem> _targets = [];
  List<GalleryEntry> _galleryEntries = [];
  final Map<String, Uint8List> _thumbCache = {};
  final Set<String> _thumbLoading = {};
  bool _isRunning = false;
  bool _isLoadingGallery = false;
  bool _showWebDebug = false;
  int _currentTab = 0;
  int _completedCount = 0;
  String _statusLog = 'Sẵn sàng';

  AccountInfo _account = const AccountInfo();
  List<SavedAccountInfo> _savedAccounts = [];
  bool _isRefreshingAccount = false;
  bool _isSyncingStartup = false;
  bool _isLoginWebMode = false;
  bool _hitNeedLogin = false;
  bool _autoUseCredits = true;
  bool _autoDailyCheckIn = true;
  bool _prefsLoaded = false;
  String _lastAutoCheckInUtcDate = '';
  Timer? _loginWatchTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initGallery();
  }

  @override
  void dispose() {
    _loginWatchTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadAppGallery();
      unawaited(_runStartupSyncAndAutoCheckIn());
    }
  }

  Future<void> _initGallery() async {
    try {
      await _galleryChannel.invokeMethod<bool>('requestReadPermission');
    } catch (_) {}
    await _loadAppGallery();
  }

  Future<void> _loadAppGallery() async {
    if (_isLoadingGallery) return;
    _isLoadingGallery = true;
    try {
      final List<dynamic>? rawList = await _galleryChannel.invokeMethod<List<dynamic>>(
        'listGalleryImages',
        {'album': _albumName},
      );
      final List<GalleryEntry> next = [];
      if (rawList != null) {
        for (final item in rawList) {
          if (item is Map) {
            final uri = (item['uri'] ?? '').toString();
            final name = (item['name'] ?? '').toString();
            if (uri.isNotEmpty) {
              next.add(GalleryEntry(uri: uri, name: name));
            }
          }
        }
      }
      final validUris = next.map((e) => e.uri).toSet();
      _thumbCache.removeWhere((key, _) => !validUris.contains(key));
      _thumbLoading.removeWhere((key) => !validUris.contains(key));
      if (mounted) {
        setState(() => _galleryEntries = next);
      }
    } catch (_) {
      // Fallback đọc trực tiếp thư mục nếu ngoài MediaStore
      try {
        final dir = Directory('/storage/emulated/0/Pictures/$_albumName');
        if (await dir.exists()) {
          final files = dir.listSync().whereType<File>().toList()
            ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
          final next = files
              .map((f) => GalleryEntry(
                    uri: f.path,
                    name: f.path.split(Platform.pathSeparator).last,
                  ))
              .toList();
          if (mounted) {
            setState(() => _galleryEntries = next);
          }
        }
      } catch (_) {}
    } finally {
      _isLoadingGallery = false;
    }
  }

  Future<void> _ensureThumbnail(String uri) async {
    if (_thumbCache.containsKey(uri) || _thumbLoading.contains(uri)) return;
    _thumbLoading.add(uri);
    try {
      final Uint8List? bytes = await _galleryChannel.invokeMethod<Uint8List>(
        'getThumbnail',
        {'uri': uri, 'size': 320},
      );
      if (!mounted) return;
      if (bytes != null && bytes.isNotEmpty) {
        setState(() {
          _thumbCache[uri] = bytes;
        });
      } else {
        // Ảnh đã bị di chuyển hoặc xóa khỏi thư mục -> đồng bộ lại danh sách
        _loadAppGallery();
      }
    } catch (_) {
    } finally {
      _thumbLoading.remove(uri);
    }
  }

  Future<Uint8List?> _readGalleryImageBytes(String uri) async {
    try {
      return await _galleryChannel.invokeMethod<Uint8List>(
        'readImageBytes',
        {'uri': uri},
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _downloadGalleryEntry(GalleryEntry entry, int index) async {
    try {
      final bytes = await _readGalleryImageBytes(entry.uri);
      if (bytes == null || bytes.isEmpty) {
        await _loadAppGallery();
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Ảnh không còn trong thư mục AIFaceSwap_Auto'),
            ),
          );
        return;
      }
      await _saveImageToGallery(bytes, index + 1);
      await _loadAppGallery();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content:
                Text('Đã lưu bản sao ảnh #${index + 1} vào Pictures/$_albumName'),
            duration: const Duration(seconds: 2),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Lỗi tải ảnh: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
    }
  }

  Future<void> _deleteGalleryEntry(GalleryEntry entry) async {
    try {
      await _galleryChannel.invokeMethod<bool>(
        'deleteGalleryImage',
        {'uri': entry.uri},
      );
    } catch (_) {}
    _thumbCache.remove(entry.uri);
    await _loadAppGallery();
  }

  _ImageFormat _detectImageFormat(Uint8List bytes) {
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return const _ImageFormat('webp', 'image/webp');
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return const _ImageFormat('png', 'image/png');
    }
    return const _ImageFormat('jpg', 'image/jpeg');
  }

  Future<void> _saveImageToGallery(Uint8List bytes, int index) async {
    final format = _detectImageFormat(bytes);
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final filename = 'faceswap_${timestamp}_$index.${format.ext}';

    try {
      await _galleryChannel.invokeMethod('saveImage', {
        'bytes': bytes,
        'filename': filename,
        'mimeType': format.mime,
        'album': 'AIFaceSwap_Auto',
      });
      return;
    } catch (_) {
      // Fallback nếu chạy ngoài Android hoặc kênh native chưa sẵn sàng
    }

    try {
      final dir = Directory('/storage/emulated/0/Pictures/AIFaceSwap_Auto');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final file = File('${dir.path}/$filename');
      await file.writeAsBytes(bytes);
    } catch (_) {
      final fallbackDir = Directory('/storage/emulated/0/Download');
      if (!await fallbackDir.exists()) {
        await fallbackDir.create(recursive: true);
      }
      final file = File('${fallbackDir.path}/$filename');
      await file.writeAsBytes(bytes);
    }
  }

  Future<void> _pickSourceFace() async {
    if (_isRunning) return;
    final XFile? picked = await _picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 1600,
      maxHeight: 1600,
      imageQuality: 88,
    );
    if (picked != null) {
      setState(() => _sourceFace = File(picked.path));
    }
  }

  Future<void> _pickTargets() async {
    if (_isRunning) return;
    final List<XFile> pickedList = await _picker.pickMultiImage(
      limit: 20,
      maxWidth: 1600,
      maxHeight: 1600,
      imageQuality: 88,
    );
    if (pickedList.isNotEmpty) {
      setState(() {
        _targets = pickedList
            .take(20)
            .map((x) => BatchItem(file: File(x.path)))
            .toList();
        _completedCount = 0;
        _statusLog = 'Đã chọn ${_targets.length} ảnh — sẵn sàng chạy';
      });
    }
  }

  Future<void> _loadFreshPage() async {
    if (_webController == null) return;

    // Xóa trạng thái task treo cũ trong localStorage (nếu có) trước khi tải lại
    try {
      await _webController!.evaluateJavascript(source: """
        (function() {
          try {
            Object.keys(localStorage).forEach(function(k) {
              if (k.includes('currentTaskStatus')) localStorage.removeItem(k);
            });
          } catch (_) {}
        })();
      """);
    } catch (_) {}

    _pageLoadCompleter = Completer<void>();
    await _webController!.loadUrl(
      urlRequest: URLRequest(url: WebUri(_targetUrl)),
    );

    try {
      await _pageLoadCompleter!.future.timeout(const Duration(seconds: 20));
    } catch (_) {
      // Hết timeout onLoadStop vẫn thử chờ DOM mount bên dưới
    }
    await Future.delayed(const Duration(milliseconds: 1200));
  }

  static const String _accountJsHelpers = r"""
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
        if (!raw) return [];
        const parsed = JSON.parse(raw);
        return Array.isArray(parsed) ? parsed : [];
      } catch (_) {
        return [];
      }
    }
    function writeSaved(list) {
      try {
        localStorage.setItem(SAVED_KEY, JSON.stringify(list));
      } catch (_) {}
    }
    function upsertSaved(list, user, token, claimList, expiredFlag) {
      if (!token) return list;
      const u = user || {};
      const key = accountKey(u, token);
      const idx = list.findIndex((a) =>
        a.key === key || (a.token && a.token === token)
      );
      const prev = idx >= 0 ? list[idx] : {};
      const entry = {
        key: key,
        token: String(token),
        name: String(u.name || prev.name || ''),
        email: String(u.email || prev.email || ''),
        planName: String(u.plan_name || prev.planName || 'free'),
        points: Number(u.points ?? prev.points ?? 0) || 0,
        freePoints: Number(u.free_points ?? prev.freePoints ?? 0) || 0,
        claimedPoints: Boolean(u.claimed_points),
        claimedDays: Number(u.claimed_days || 0) || 0,
        canClaimPoints: calcCanClaim(u, claimList),
        expired: Boolean(expiredFlag),
        updatedAt: Date.now()
      };
      if (idx >= 0) {
        list[idx] = entry;
      } else {
        list.push(entry);
      }
      return list;
    }
    async function fetchVerifyToken(token) {
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), 6000);
      try {
        const themeEl = document.getElementById('theme-version');
        const themeVer = themeEl ? (themeEl.getAttribute('data-kt-theme-version') || '') : '';
        const headers = {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          'Authorization': 'Bearer ' + token,
          'X-code': String(Date.now())
        };
        if (themeVer) headers['theme-version'] = themeVer;
        const resp = await window.fetch('/api/verify_token', {
          method: 'POST',
          credentials: 'same-origin',
          headers: headers,
          signal: ctrl.signal
        });
        if (resp.status === 401) {
          return { status: 401, ok: false, json: null };
        }
        let json = null;
        try { json = await resp.json(); } catch (_) {}
        return { status: resp.status, ok: resp.ok, json: json };
      } catch (err) {
        return { status: 0, ok: false, json: null, error: String(err) };
      } finally {
        clearTimeout(timer);
      }
    }
    function buildSyncResult(store, token, user, list, claimList) {
      const u = user || {};
      const activeKey = token ? accountKey(u, token) : '';
      const points = Number(store ? (store.points ?? u.points ?? 0) : (u.points ?? 0)) || 0;
      const freePoints = Number(store ? (store.free_points ?? u.free_points ?? 0) : (u.free_points ?? 0)) || 0;
      const canClaim = token
        ? (Number(store ? (store.canClaimPoints ?? calcCanClaim(u, claimList)) : calcCanClaim(u, claimList)) || 0)
        : 0;
      const active = {
        key: activeKey,
        loggedIn: Boolean(token),
        name: String(u.name || ''),
        email: String(u.email || ''),
        planName: String(u.plan_name || 'free'),
        points: points,
        freePoints: freePoints,
        claimedPoints: Boolean(u.claimed_points),
        claimedDays: Number(u.claimed_days || 0) || 0,
        canClaimPoints: canClaim
      };
      const saved = list.map((acc) => ({
        key: String(acc.key || ''),
        name: String(acc.name || ''),
        email: String(acc.email || ''),
        planName: String(acc.planName || 'free'),
        points: Number(acc.points || 0) || 0,
        freePoints: Number(acc.freePoints || 0) || 0,
        claimedPoints: Boolean(acc.claimedPoints),
        claimedDays: Number(acc.claimedDays || 0) || 0,
        canClaimPoints: Number(acc.canClaimPoints || 0) || 0,
        isActive: Boolean(token && (acc.key === activeKey || (acc.token && acc.token === token))),
        expired: Boolean(acc.expired)
      }));
      return { active: active, saved: saved };
    }
  """;

  Future<void> _loadAccountPrefs() async {
    if (_webController == null) return;
    try {
      final raw = await _webController!.evaluateJavascript(
        source: "localStorage.getItem('$_prefsStorageKey') || ''",
      );
      if (!mounted) return;
      if (raw is String && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          setState(() {
            if (decoded.containsKey('autoUseCredits')) {
              _autoUseCredits = decoded['autoUseCredits'] == true;
            }
            if (decoded.containsKey('autoDailyCheckIn')) {
              _autoDailyCheckIn = decoded['autoDailyCheckIn'] != false;
            }
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _saveAccountPrefs() async {
    if (_webController == null) return;
    try {
      final payload = jsonEncode({
        'autoUseCredits': _autoUseCredits,
        'autoDailyCheckIn': _autoDailyCheckIn,
      });
      await _webController!.evaluateJavascript(
        source:
            "try { localStorage.setItem('$_prefsStorageKey', ${jsonEncode(payload)}); } catch (_) {}",
      );
    } catch (_) {}
  }

  _AccountSyncResult _applySyncPayload(Map<String, dynamic> payload) {
    final rawActive = payload['active'];
    final nextActive = rawActive is Map<String, dynamic>
        ? AccountInfo.fromMap(rawActive)
        : (rawActive is Map
            ? AccountInfo.fromMap(Map<String, dynamic>.from(rawActive))
            : const AccountInfo());
    final rawSaved = payload['saved'];
    final List<SavedAccountInfo> nextSaved = [];
    if (rawSaved is List) {
      for (final item in rawSaved) {
        if (item is Map<String, dynamic>) {
          nextSaved.add(SavedAccountInfo.fromMap(item));
        } else if (item is Map) {
          nextSaved.add(
              SavedAccountInfo.fromMap(Map<String, dynamic>.from(item)));
        }
      }
    }
    if (mounted) {
      setState(() {
        _account = nextActive;
        _savedAccounts = nextSaved;
        if (nextActive.loggedIn) {
          _hitNeedLogin = false;
        }
      });
    }
    return _AccountSyncResult(active: nextActive, saved: nextSaved);
  }

  Future<_AccountSyncResult> _refreshAccountState({
    bool verifyWithServer = false,
  }) async {
    if (_webController == null || _isRefreshingAccount) {
      return _AccountSyncResult(active: _account, saved: _savedAccounts);
    }
    _isRefreshingAccount = true;
    try {
      const String jsBody = _accountJsHelpers +
          r"""
        if (document.readyState !== 'complete') {
          for (let k = 0; k < 6; k++) {
            if (document.readyState === 'complete') break;
            await sleep(250);
          }
        }
        let store = getStore();
        let token = (store && store.id_token) ||
          (window.CommonHistory && window.CommonHistory.getItem('id_token')) ||
          '';
        if (verifyWithServer && token) {
          const r = await fetchVerifyToken(token);
          if (r.ok && r.json && r.json.code == 200 && r.json.data) {
            if (!r.json.data.api_token) r.json.data.api_token = token;
            if (store && typeof store.onSignIn === 'function') {
              store.onSignIn(r.json, 'verify_token');
            } else if (window.CommonHistory) {
              window.CommonHistory.setItem('id_token', r.json.data.api_token);
              window.CommonHistory.setItem('user', r.json.data);
            }
          } else if (r.status === 401) {
            const expiredUser = (store && store.user && Object.keys(store.user).length > 0)
              ? store.user
              : ((window.CommonHistory && window.CommonHistory.getItem('user')) || {});
            let list = loadSaved();
            list = upsertSaved(list, expiredUser, token, getClaimList(store), true);
            writeSaved(list);
            if (store && typeof store.onSignOut === 'function') {
              store.onSignOut();
            } else if (window.CommonHistory) {
              window.CommonHistory.removeItem('id_token');
              window.CommonHistory.removeItem('user');
            }
          }
          store = getStore();
          token = (store && store.id_token) ||
            (window.CommonHistory && window.CommonHistory.getItem('id_token')) ||
            '';
        }
        const user = (store && store.user && Object.keys(store.user).length > 0)
          ? store.user
          : ((window.CommonHistory && window.CommonHistory.getItem('user')) || {});
        const claimList = getClaimList(store);
        let list = loadSaved();
        if (token) {
          list = upsertSaved(list, user, token, claimList, false);
          writeSaved(list);
        }
        return JSON.stringify(buildSyncResult(store, token, user, list, claimList));
      """;
      final CallAsyncJavaScriptResult? res =
          await _webController!.callAsyncJavaScript(
        functionBody: jsBody,
        arguments: {'verifyWithServer': verifyWithServer},
      );
      if (!mounted || res == null || res.error != null) {
        return _AccountSyncResult(active: _account, saved: _savedAccounts);
      }
      if (res.value is String) {
        final decoded = jsonDecode(res.value as String);
        if (decoded is Map<String, dynamic>) {
          return _applySyncPayload(decoded);
        }
      }
    } catch (_) {
    } finally {
      _isRefreshingAccount = false;
    }
    return _AccountSyncResult(active: _account, saved: _savedAccounts);
  }

  Future<_AccountSyncResult> _checkAllSavedAccountsCredits() async {
    if (_webController == null) {
      return _AccountSyncResult(active: _account, saved: _savedAccounts);
    }
    try {
      const String jsBody = _accountJsHelpers +
          r"""
        let store = getStore();
        let activeToken = (store && store.id_token) ||
          (window.CommonHistory && window.CommonHistory.getItem('id_token')) ||
          '';
        let activeUser = (store && store.user && Object.keys(store.user).length > 0)
          ? store.user
          : ((window.CommonHistory && window.CommonHistory.getItem('user')) || {});
        const claimList = getClaimList(store);
        let list = loadSaved();
        if (activeToken) {
          list = upsertSaved(list, activeUser, activeToken, claimList, false);
        }
        const activeKey = activeToken ? accountKey(activeUser, activeToken) : '';

        for (let idx = 0; idx < list.length; idx++) {
          const acc = list[idx];
          if (!acc || !acc.token) continue;
          const origToken = acc.token;
          const r = await fetchVerifyToken(origToken);
          if (r.status === 401) {
            acc.expired = true;
            acc.updatedAt = Date.now();
          } else if (r.ok && r.json && r.json.code == 200 && r.json.data) {
            const d = r.json.data;
            if (!d.api_token) d.api_token = origToken;
            const newKey = accountKey(d, d.api_token);
            acc.key = newKey;
            acc.token = String(d.api_token);
            acc.name = String(d.name || acc.name || '');
            acc.email = String(d.email || acc.email || '');
            acc.planName = String(d.plan_name || acc.planName || 'free');
            acc.points = Number(d.points ?? acc.points ?? 0) || 0;
            acc.freePoints = Number(d.free_points ?? acc.freePoints ?? 0) || 0;
            acc.claimedPoints = Boolean(d.claimed_points);
            acc.claimedDays = Number(d.claimed_days || 0) || 0;
            acc.canClaimPoints = calcCanClaim(d, claimList);
            acc.expired = false;
            acc.updatedAt = Date.now();
            if (activeToken && (origToken === activeToken || newKey === activeKey)) {
              if (store && typeof store.onSignIn === 'function') {
                store.onSignIn(r.json, 'verify_token');
              } else if (window.CommonHistory) {
                window.CommonHistory.setItem('id_token', d.api_token);
                window.CommonHistory.setItem('user', d);
              }
              activeToken = d.api_token;
              activeUser = d;
            }
          }
          if (idx < list.length - 1) {
            await sleep(200);
          }
        }
        writeSaved(list);
        store = getStore();
        return JSON.stringify(buildSyncResult(store, activeToken, activeUser, list, claimList));
      """;
      final CallAsyncJavaScriptResult? res =
          await _webController!.callAsyncJavaScript(functionBody: jsBody);
      if (mounted && res != null && res.error == null && res.value is String) {
        final decoded = jsonDecode(res.value as String);
        if (decoded is Map<String, dynamic>) {
          return _applySyncPayload(decoded);
        }
      }
    } catch (_) {}
    return _AccountSyncResult(active: _account, saved: _savedAccounts);
  }

  Future<Map<String, dynamic>> _switchSavedAccount(String targetKey) async {
    if (_isRunning) {
      return {
        'ok': false,
        'message': 'Hãy dừng tiến trình tạo ảnh trước khi chuyển tài khoản.',
      };
    }
    if (_webController == null) {
      return {'ok': false, 'message': 'WebView chưa sẵn sàng'};
    }
    try {
      final currentUrl = await _webController!.getUrl();
      if (currentUrl == null || !currentUrl.host.contains('aifaceswap.io')) {
        await _loadFreshPage();
      }
      const String jsBody = _accountJsHelpers +
          r"""
        for (let k = 0; k < 20; k++) {
          if (getStore() && window.CommonHistory) break;
          await sleep(250);
        }
        const store = getStore();
        let list = loadSaved();
        const idx = list.findIndex((a) => a.key === targetKey);
        if (idx < 0 || !list[idx].token) {
          return JSON.stringify({
            ok: false,
            message: 'Không tìm thấy phiên tài khoản đã lưu.'
          });
        }
        const acc = list[idx];
        const r = await fetchVerifyToken(acc.token);
        if (r.status === 401) {
          acc.expired = true;
          acc.updatedAt = Date.now();
          writeSaved(list);
          return JSON.stringify({
            ok: false,
            expired: true,
            message: 'Phiên tài khoản đã hết hạn, vui lòng đăng nhập lại.'
          });
        }
        if (r.status === 0) {
          return JSON.stringify({
            ok: false,
            message: 'Không thể kết nối máy chủ để xác thực tài khoản.'
          });
        }
        if (!r.ok || !r.json || r.json.code != 200 || !r.json.data) {
          return JSON.stringify({
            ok: false,
            message: (r.json && r.json.message)
              ? String(r.json.message)
              : 'Không thể chuyển tài khoản lúc này.'
          });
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
        const label = String(d.name || d.email || 'tài khoản');
        return JSON.stringify({
          ok: true,
          message: 'Đã chuyển sang tài khoản ' + label,
          sync: buildSyncResult(getStore(), d.api_token, d, list, claimList)
        });
      """;
      final CallAsyncJavaScriptResult? res =
          await _webController!.callAsyncJavaScript(
        functionBody: jsBody,
        arguments: {'targetKey': targetKey},
      );
      if (res != null && res.value is String) {
        final decoded = jsonDecode(res.value as String);
        if (decoded is Map<String, dynamic>) {
          if (decoded['ok'] == true && decoded['sync'] is Map) {
            _applySyncPayload(Map<String, dynamic>.from(decoded['sync'] as Map));
            if (mounted) {
              setState(() {
                _hitNeedLogin = false;
                _statusLog =
                    'Đang dùng tài khoản ${_account.displayName} (${_account.totalCredits} credits)';
              });
            }
          } else {
            await _refreshAccountState(verifyWithServer: false);
          }
          return decoded;
        }
      }
    } catch (e) {
      return {'ok': false, 'message': 'Lỗi chuyển tài khoản: $e'};
    }
    return {'ok': false, 'message': 'Không thể chuyển tài khoản lúc này'};
  }

  Future<_AccountSyncResult> _removeSavedAccount(String targetKey) async {
    if (_webController == null ||
        (_isRunning && targetKey == _account.key)) {
      return _AccountSyncResult(active: _account, saved: _savedAccounts);
    }
    try {
      const String jsBody = _accountJsHelpers +
          r"""
        const store = getStore();
        let token = (store && store.id_token) ||
          (window.CommonHistory && window.CommonHistory.getItem('id_token')) ||
          '';
        let user = (store && store.user && Object.keys(store.user).length > 0)
          ? store.user
          : ((window.CommonHistory && window.CommonHistory.getItem('user')) || {});
        const activeKey = token ? accountKey(user, token) : '';
        const list = loadSaved().filter((a) => a.key !== targetKey);
        writeSaved(list);
        if (activeKey && targetKey === activeKey) {
          if (store && typeof store.onSignOut === 'function') {
            store.onSignOut();
          }
          if (window.CommonHistory) {
            window.CommonHistory.removeItem('id_token');
            window.CommonHistory.removeItem('user');
          }
          token = '';
          user = {};
        }
        return JSON.stringify(
          buildSyncResult(getStore(), token, user, list, getClaimList(getStore()))
        );
      """;
      final CallAsyncJavaScriptResult? res =
          await _webController!.callAsyncJavaScript(
        functionBody: jsBody,
        arguments: {'targetKey': targetKey},
      );
      if (mounted && res != null && res.error == null && res.value is String) {
        final decoded = jsonDecode(res.value as String);
        if (decoded is Map<String, dynamic>) {
          return _applySyncPayload(decoded);
        }
      }
    } catch (_) {}
    return _AccountSyncResult(active: _account, saved: _savedAccounts);
  }

  Future<void> _startAddGoogleAccount() async {
    if (_isRunning) return;
    await _refreshAccountState(verifyWithServer: false);
    if (_webController != null) {
      try {
        await _webController!.evaluateJavascript(source: """
          (function() {
            try {
              if (window.useUserStore && window.pinia) {
                const store = window.useUserStore(window.pinia);
                if (store && typeof store.onSignOut === 'function') {
                  store.onSignOut();
                }
              }
              if (window.CommonHistory) {
                window.CommonHistory.removeItem('id_token');
                window.CommonHistory.removeItem('user');
              }
            } catch (_) {}
          })();
        """);
      } catch (_) {}
    }
    await _refreshAccountState(verifyWithServer: false);
    await _openWebLoginFlow(openModal: true);
  }

  Future<void> _runStartupSyncAndAutoCheckIn() async {
    if (_webController == null || _isRunning || _isSyncingStartup) return;
    _isSyncingStartup = true;
    try {
      if (!_prefsLoaded) {
        await _loadAccountPrefs();
        _prefsLoaded = true;
      }
      final String todayUtc =
          DateTime.now().toUtc().toIso8601String().substring(0, 10);
      await _refreshAccountState(verifyWithServer: true);
      if (!mounted || _isRunning) return;

      if (_autoDailyCheckIn &&
          _account.loggedIn &&
          !_account.claimedPoints &&
          _account.canClaimPoints > 0 &&
          _lastAutoCheckInUtcDate != todayUtc) {
        _lastAutoCheckInUtcDate = todayUtc;
        final res = await _claimDailyCredits();
        if (!mounted) return;
        if (res['ok'] == true) {
          setState(() {
            if (!_isRunning) {
              _statusLog =
                  'Đã tự động điểm danh hôm nay — ${_account.displayName} (${_account.totalCredits} credits)';
            }
          });
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: Text(
                  'Điểm danh hằng ngày: Đã tự động nhận credits cho ${_account.displayName} (tổng ${_account.totalCredits} credits)!',
                ),
                backgroundColor: Colors.green.shade700,
                duration: const Duration(seconds: 3),
              ),
            );
        }
      }
    } finally {
      _isSyncingStartup = false;
    }
  }

  Future<Map<String, dynamic>> _loginWithEmail(
      String email, String password) async {
    if (_webController == null) {
      return {'ok': false, 'message': 'WebView chưa sẵn sàng'};
    }
    try {
      final currentUrl = await _webController!.getUrl();
      if (currentUrl == null || !currentUrl.host.contains('aifaceswap.io')) {
        await _loadFreshPage();
      } else {
        final hasBridge = await _webController!.evaluateJavascript(
          source: 'Boolean(window.MYGLOBAL)',
        );
        if (hasBridge != true) {
          await _loadFreshPage();
        }
      }

      const String jsBody = r"""
        const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
        for (let k = 0; k < 20; k++) {
          if (window.MYGLOBAL && window.useUserStore && window.pinia) break;
          await sleep(500);
        }
        if (!window.MYGLOBAL || !window.useUserStore || !window.pinia) {
          return JSON.stringify({
            ok: false,
            message: 'Trang web chưa tải xong, vui lòng thử lại.'
          });
        }
        try {
          const res = await window.MYGLOBAL.verify_axios({
            method: 'post',
            url: '/api/login_by_email',
            headers: { Accept: 'application/json' },
            data: { email: email, password: password }
          });
          if (res && res.code == 200) {
            const store = window.useUserStore(window.pinia);
            if (store && typeof store.onSignIn === 'function') {
              store.onSignIn(res, 'login_by_email');
            }
            return JSON.stringify({
              ok: true,
              message: 'Đăng nhập thành công!'
            });
          }
          return JSON.stringify({
            ok: false,
            message: (res && res.message)
              ? String(res.message)
              : 'Email hoặc mật khẩu không đúng'
          });
        } catch (err) {
          const msg = (err && err.response && err.response.data && err.response.data.message)
            ? String(err.response.data.message)
            : (err && err.message ? String(err.message) : 'Không thể kết nối máy chủ');
          return JSON.stringify({ ok: false, message: msg });
        }
      """;
      final CallAsyncJavaScriptResult? res =
          await _webController!.callAsyncJavaScript(
        functionBody: jsBody,
        arguments: {
          'email': email.trim(),
          'password': password,
        },
      );
      if (res == null) {
        return {'ok': false, 'message': 'WebView không phản hồi'};
      }
      if (res.error != null) {
        return {'ok': false, 'message': res.error!};
      }
      if (res.value is String) {
        final decoded = jsonDecode(res.value as String);
        if (decoded is Map<String, dynamic>) {
          if (decoded['ok'] == true) {
            await _refreshAccountState();
            if (mounted) {
              setState(() {
                _hitNeedLogin = false;
                _statusLog =
                    'Đã đăng nhập (${_account.displayName}) — sẵn sàng chạy tiếp!';
              });
            }
          }
          return decoded;
        }
      }
    } catch (e) {
      return {'ok': false, 'message': 'Lỗi đăng nhập: $e'};
    }
    return {'ok': false, 'message': 'Không thể đăng nhập lúc này'};
  }

  Future<void> _triggerWebLoginModal() async {
    if (_webController == null) return;
    try {
      await _webController!.callAsyncJavaScript(functionBody: r"""
        const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
        for (let k = 0; k < 20; k++) {
          if (window.useUserStore && window.pinia) break;
          await sleep(250);
        }
        try {
          if (window.Swal && typeof window.Swal.close === 'function') {
            window.Swal.close();
          } else {
            const cancelBtn = document.querySelector('.swal2-container .swal2-cancel');
            if (cancelBtn) cancelBtn.click();
          }
        } catch (_) {}
        await sleep(150);
        let opened = false;
        try {
          if (window.useUserStore && window.pinia) {
            const store = window.useUserStore(window.pinia);
            if (store && typeof store.verifyLogin === 'function') {
              store.verifyLogin();
              opened = true;
            }
          }
        } catch (_) {}
        if (!opened) {
          const loginBtn = document.querySelector('#kt_header_user_menu_toggle .btn');
          if (loginBtn) loginBtn.click();
        }
        return true;
      """);
    } catch (_) {}
  }

  Future<void> _openWebLoginFlow({bool openModal = true}) async {
    _loginWatchTimer?.cancel();
    _loginWatchTimer = null;
    if (!mounted) return;
    setState(() {
      _isLoginWebMode = true;
      _showWebDebug = true;
    });

    final currentUrl = await _webController?.getUrl();
    if (currentUrl == null || !currentUrl.host.contains('aifaceswap.io')) {
      await _loadFreshPage();
    }
    if (!mounted || !_isLoginWebMode) return;

    if (openModal) {
      await _triggerWebLoginModal();
    }

    _loginWatchTimer =
        Timer.periodic(const Duration(milliseconds: 1500), (_) async {
      if (!mounted || !_isLoginWebMode) {
        _loginWatchTimer?.cancel();
        _loginWatchTimer = null;
        return;
      }
      await _refreshAccountState();
      if (!mounted || !_isLoginWebMode) return;
      if (_account.loggedIn) {
        _loginWatchTimer?.cancel();
        _loginWatchTimer = null;
        setState(() {
          _isLoginWebMode = false;
          _showWebDebug = false;
          _hitNeedLogin = false;
          _statusLog =
              'Đã đăng nhập: ${_account.displayName} (${_account.totalCredits} credits)';
        });
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                'Đăng nhập thành công: ${_account.displayName} (${_account.totalCredits} credits)',
              ),
              backgroundColor: Colors.green.shade700,
              duration: const Duration(seconds: 3),
            ),
          );
      }
    });
  }

  void _exitWebMode() {
    _loginWatchTimer?.cancel();
    _loginWatchTimer = null;
    setState(() {
      _showWebDebug = false;
      _isLoginWebMode = false;
    });
    _refreshAccountState(verifyWithServer: true);
  }

  Future<Map<String, dynamic>> _claimDailyCredits() async {
    if (_webController == null) {
      return {'ok': false, 'message': 'WebView chưa sẵn sàng'};
    }
    try {
      final CallAsyncJavaScriptResult? res =
          await _webController!.callAsyncJavaScript(functionBody: r"""
        if (!window.MYGLOBAL || !window.MYGLOBAL.verify_axios) {
          return JSON.stringify({
            ok: false,
            message: 'Trang web chưa sẵn sàng, hãy thử lại.'
          });
        }
        try {
          const r = await window.MYGLOBAL.verify_axios({
            url: '/api/profile/claim_points',
            method: 'post'
          });
          if (r && r.code == 200) {
            const store = (window.useUserStore && window.pinia)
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
            return JSON.stringify({
              ok: true,
              message: 'Đã nhận điểm thưởng miễn phí hôm nay!'
            });
          }
          return JSON.stringify({
            ok: false,
            message: (r && r.message) ? String(r.message) : 'Không thể nhận điểm lúc này'
          });
        } catch (err) {
          return JSON.stringify({
            ok: false,
            message: (err && err.message) ? String(err.message) : 'Không thể nhận điểm lúc này'
          });
        }
      """);
      if (res != null && res.value is String) {
        final decoded = jsonDecode(res.value as String);
        if (decoded is Map<String, dynamic>) {
          if (decoded['ok'] == true) {
            await _refreshAccountState(verifyWithServer: true);
          }
          return decoded;
        }
      }
    } catch (e) {
      return {'ok': false, 'message': 'Lỗi kết nối: $e'};
    }
    return {'ok': false, 'message': 'Không thể nhận điểm lúc này'};
  }

  Future<void> _logoutAccount() async {
    if (_webController != null) {
      try {
        await _webController!.evaluateJavascript(source: """
          (function() {
            try {
              if (window.useUserStore && window.pinia) {
                const store = window.useUserStore(window.pinia);
                if (store && typeof store.onSignOut === 'function') {
                  store.onSignOut();
                }
              }
              if (window.CommonHistory) {
                window.CommonHistory.removeItem('id_token');
                window.CommonHistory.removeItem('user');
              }
            } catch (_) {}
          })();
        """);
      } catch (_) {}
    }
    await _refreshAccountState(verifyWithServer: false);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Đã đăng xuất tài khoản hiện tại'),
          duration: Duration(seconds: 2),
        ),
      );
  }

  void _showAccountSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF161920),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _AccountBottomSheet(
        initialAccount: _account,
        initialSavedAccounts: _savedAccounts,
        autoUseCredits: _autoUseCredits,
        autoDailyCheckIn: _autoDailyCheckIn,
        isBatchRunning: _isRunning,
        onRefreshAccount: _refreshAccountState,
        onCheckAllCredits: _checkAllSavedAccountsCredits,
        onSwitchAccount: _switchSavedAccount,
        onRemoveAccount: _removeSavedAccount,
        onEmailLogin: _loginWithEmail,
        onGoogleLogin: () => _openWebLoginFlow(openModal: true),
        onAddGoogleAccount: _startAddGoogleAccount,
        onClaimCredits: _claimDailyCredits,
        onLogout: _logoutAccount,
        onOpenWeb: () {
          setState(() {
            _isLoginWebMode = false;
            _showWebDebug = true;
          });
        },
        onToggleAutoCredits: (val) {
          setState(() => _autoUseCredits = val);
          unawaited(_saveAccountPrefs());
        },
        onToggleAutoDailyCheckIn: (val) {
          setState(() => _autoDailyCheckIn = val);
          unawaited(_saveAccountPrefs());
        },
      ),
    );
  }

  Future<Map<String, dynamic>> _injectAndStartSwap({
    required String targetB64,
    required String targetName,
    required String targetMime,
    required String sourceB64,
    required String sourceName,
    required String sourceMime,
    required bool forceUploadSource,
  }) async {
    const String jsBody = """
      const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

      function base64ToFile(b64, name, mime) {
        const bin = atob(b64);
        const bytes = new Uint8Array(bin.length);
        for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
        return new File([bytes], name, { type: mime });
      }

      function setFileInput(inputEl, file) {
        const dt = new DataTransfer();
        dt.items.add(file);
        inputEl.files = dt.files;
        inputEl.dispatchEvent(new Event('change', { bubbles: true }));
      }

      function isVisible(el) {
        if (!el) return false;
        const st = window.getComputedStyle(el);
        return st.display !== 'none' && st.visibility !== 'hidden';
      }

      function getResultUrl() {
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
          if (src.startsWith('http') && !src.includes('face_b0736509')) {
            return src;
          }
        }
        return '';
      }

      function findStartBtn() {
        const root = document.getElementById('faceswap') || document;
        const primaryBtns = Array.from(root.querySelectorAll('button.el-button--primary'));
        const swapBtn = primaryBtns.find((b) => (b.innerText || '').toLowerCase().includes('swap'));
        if (swapBtn) return swapBtn;
        const allBtns = Array.from(root.querySelectorAll('button'));
        return allBtns.find((b) => {
          const t = (b.innerText || '').toLowerCase();
          return t.includes('start face swapping') || t.includes('swap') || t.includes('generate');
        }) || null;
      }

      try {
        // 1. Chờ Vue mount đủ 2 ô upload #sourceImage và #faceImage (tối đa 15s)
        let targetInput = null;
        let faceInput = null;
        for (let k = 0; k < 30; k++) {
          targetInput = document.querySelector('#sourceImage input[type="file"]');
          faceInput = document.querySelector('#faceImage input[type="file"]');
          if (!targetInput || !faceInput) {
            const allInputs = document.querySelectorAll('#faceswap input[type="file"]');
            if (allInputs.length >= 2) {
              targetInput = allInputs[0];
              faceInput = allInputs[1];
            }
          }
          if (targetInput && faceInput) break;
          await sleep(500);
        }

        if (!targetInput || !faceInput) {
          return JSON.stringify({ ok: false, code: 'NO_INPUTS', message: 'Không tìm thấy ô chọn ảnh trên trang web' });
        }

        // Đóng thông báo Swal cũ (nếu có) trước khi chạy ảnh mới
        const oldSwalBtn = document.querySelector('.swal2-container .swal2-confirm');
        if (oldSwalBtn && isVisible(oldSwalBtn)) {
          oldSwalBtn.click();
          await sleep(250);
        }

        const prevUrl = getResultUrl();

        // 2. Xóa ảnh gốc (Original image) cũ nếu đang có
        const clearSourceBtn = document.querySelector('#sourceImage .badge-danger');
        if (clearSourceBtn && isVisible(clearSourceBtn)) {
          clearSourceBtn.click();
          await sleep(250);
        }

        // Nạp ảnh mục tiêu (Original image -> #sourceImage)
        const targetFile = base64ToFile(targetB64, targetName, targetMime);
        setFileInput(targetInput, targetFile);

        // Chờ preview ảnh mục tiêu (#source-Image) hiển thị (tối đa 8s)
        let targetReady = false;
        for (let k = 0; k < 32; k++) {
          if (document.getElementById('source-Image')) {
            targetReady = true;
            break;
          }
          await sleep(250);
        }
        if (!targetReady) {
          return JSON.stringify({ ok: false, code: 'TARGET_PREVIEW_TIMEOUT', message: 'Web không nhận ảnh mục tiêu' });
        }

        // 3. Nạp ảnh khuôn mặt (#faceImage) nếu chưa có hoặc cần nạp lại
        if (forceUploadSource || !document.getElementById('face-Image')) {
          const clearFaceBtn = document.querySelector('#faceImage .badge-danger');
          if (clearFaceBtn && isVisible(clearFaceBtn)) {
            clearFaceBtn.click();
            await sleep(250);
          }
          const faceFile = base64ToFile(sourceB64, sourceName, sourceMime);
          setFileInput(faceInput, faceFile);

          let faceReady = false;
          for (let k = 0; k < 32; k++) {
            if (document.getElementById('face-Image')) {
              faceReady = true;
              break;
            }
            await sleep(250);
          }
          if (!faceReady) {
            return JSON.stringify({ ok: false, code: 'FACE_PREVIEW_TIMEOUT', message: 'Web không nhận ảnh khuôn mặt gốc' });
          }
        }

        // 4. Tích ô xác nhận điều khoản bắt buộc (#tooltip-container .safe-notice-checkbox)
        for (let k = 0; k < 10; k++) {
          const boxes = document.querySelectorAll('#tooltip-container input.safe-notice-checkbox');
          if (boxes.length > 0) {
            if (!boxes[0].checked) {
              boxes[0].click();
              await sleep(150);
            }
            if (boxes.length > 1 && !boxes[1].checked) {
              boxes[1].click();
              await sleep(150);
            }
            break;
          }
          await sleep(200);
        }

        // 5. Chờ nút Start face swapping sẵn sàng và bấm
        let startBtn = null;
        for (let k = 0; k < 20; k++) {
          startBtn = findStartBtn();
          if (startBtn && !startBtn.disabled && !startBtn.classList.contains('is-disabled')) {
            break;
          }
          await sleep(250);
        }

        if (!startBtn) {
          return JSON.stringify({ ok: false, code: 'NO_BUTTON', message: 'Không tìm thấy nút Start face swapping' });
        }
        if (startBtn.disabled || startBtn.classList.contains('is-disabled')) {
          return JSON.stringify({ ok: false, code: 'BUTTON_DISABLED', message: 'Nút Start đang bị khóa' });
        }

        startBtn.scrollIntoView({ behavior: 'instant', block: 'center' });
        await sleep(150);
        startBtn.click();

        return JSON.stringify({ ok: true, prevUrl: prevUrl });
      } catch (err) {
        return JSON.stringify({ ok: false, code: 'JS_ERROR', message: String(err) });
      }
    """;

    final CallAsyncJavaScriptResult? res =
        await _webController!.callAsyncJavaScript(
      functionBody: jsBody,
      arguments: {
        'targetB64': targetB64,
        'targetName': targetName,
        'targetMime': targetMime,
        'sourceB64': sourceB64,
        'sourceName': sourceName,
        'sourceMime': sourceMime,
        'forceUploadSource': forceUploadSource,
      },
    );

    if (res == null) {
      return {'ok': false, 'code': 'NULL_RESULT', 'message': 'WebView không phản hồi'};
    }
    if (res.error != null) {
      return {'ok': false, 'code': 'BRIDGE_ERROR', 'message': res.error!};
    }
    if (res.value is String) {
      try {
        final decoded = jsonDecode(res.value as String);
        if (decoded is Map<String, dynamic>) return decoded;
      } catch (_) {}
    }
    return {
      'ok': false,
      'code': 'UNEXPECTED',
      'message': 'Phản hồi lạ: ${res.value}',
    };
  }

  Future<Map<String, dynamic>> _pollSwapStatus(
    String prevUrl, {
    required bool autoConfirmCredits,
  }) async {
    final String safePrevUrl = jsonEncode(prevUrl);
    final String safeAutoConfirm = autoConfirmCredits ? 'true' : 'false';
    final dynamic raw = await _webController!.evaluateJavascript(source: """
      (function() {
        const prevUrl = $safePrevUrl;
        const autoConfirmCredits = $safeAutoConfirm;
        function isVisible(el) {
          if (!el) return false;
          const st = window.getComputedStyle(el);
          return st.display !== 'none' && st.visibility !== 'hidden';
        }

        // 0. Kiểm tra modal nạp credits hoặc modal yêu cầu đăng nhập
        const priceModal = document.getElementById('price-modal');
        if (priceModal && priceModal.classList.contains('show') && isVisible(priceModal)) {
          return JSON.stringify({
            status: 'OUT_OF_CREDITS',
            message: 'Tài khoản đã hết credits.'
          });
        }
        const loginModal = document.getElementById('login-modal');
        if (loginModal && loginModal.classList.contains('show') && isVisible(loginModal)) {
          return JSON.stringify({
            status: 'NEED_LOGIN',
            message: 'Cần đăng nhập tài khoản để tiếp tục.'
          });
        }

        // 1. Kiểm tra popup SweetAlert2 (Hết lượt / Dùng credits / Quá tải / Lỗi)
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
              confirmBtn.click();
              return JSON.stringify({
                status: 'RUNNING',
                progress: 'Đang dùng credits tài khoản để tiếp tục...'
              });
            }
            return JSON.stringify({ status: 'CREDIT_CONFIRM', message: combined });
          }
          if (lower.includes('insufficient credit') || lower.includes('buy credit') || lower.includes('purchase credit')) {
            return JSON.stringify({ status: 'OUT_OF_CREDITS', message: combined });
          }
          if (lower.includes('daily limit') || lower.includes('free quota') || lower.includes('sign in') || lower.includes('login')) {
            return JSON.stringify({
              status: isLoggedIn ? 'OUT_OF_CREDITS' : 'NEED_LOGIN',
              message: combined
            });
          }
          if (lower.includes('overloaded')) {
            return JSON.stringify({ status: 'OVERLOADED', message: combined });
          }
          return JSON.stringify({ status: 'SWAL', message: combined });
        }

        // 2. Kiểm tra thông báo lỗi nổi của ElementPlus
        const errToast = document.querySelector('.el-message--error .el-message__content');
        if (errToast && isVisible(errToast.closest('.el-message'))) {
          const msg = (errToast.innerText || '').trim();
          if (msg) return JSON.stringify({ status: 'ERROR', message: msg });
        }

        // 3. Kiểm tra ảnh kết quả trong .result-wrapper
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
            return JSON.stringify({
              status: 'RESULT_VISIBLE',
              url: foundUrl,
              isNew: foundUrl !== prevUrl
            });
          }
        }

        // 4. Đọc tiến độ Uploading / Queue / Swapping
        let progress = '';
        const progressEl = document.querySelector('#faceswap p.text-center');
        if (progressEl && progressEl.offsetParent !== null) {
          progress = (progressEl.innerText || '').replace(/\\s+/g, ' ').trim();
        }
        return JSON.stringify({
          status: 'RUNNING',
          wrapperVisible: wrapperVisible,
          progress: progress
        });
      })();
    """);

    if (raw is String) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) return decoded;
      } catch (_) {}
    }
    return {'status': 'RUNNING', 'progress': ''};
  }

  Future<void> _startBatchAutomation() async {
    if (_sourceFace == null ||
        _targets.isEmpty ||
        _webController == null ||
        _isRunning) {
      return;
    }

    // Nếu tất cả ảnh đã xong thì reset để chạy lại từ đầu; ngược lại chỉ chạy các ảnh chưa xong/lỗi
    final bool allDone = _targets.every((item) => item.status == ItemStatus.done);
    if (allDone) {
      setState(() {
        for (final item in _targets) {
          item.status = ItemStatus.waiting;
          item.resultBytes = null;
          item.errorMessage = null;
        }
        _completedCount = 0;
      });
    } else {
      setState(() {
        for (final item in _targets) {
          if (item.status == ItemStatus.error || item.status == ItemStatus.processing) {
            item.status = ItemStatus.waiting;
            item.errorMessage = null;
          }
        }
        _completedCount =
            _targets.where((item) => item.status == ItemStatus.done).length;
      });
    }

    setState(() {
      _isRunning = true;
      _hitNeedLogin = false;
      _statusLog = 'Đang chuẩn bị ảnh khuôn mặt gốc...';
    });

    final Uint8List sourceBytes = await _sourceFace!.readAsBytes();
    final _ImageFormat sourceFmt = _detectImageFormat(sourceBytes);
    final String sourceBase64 = base64Encode(sourceBytes);

    bool needPageReload = true;
    bool needSourceUpload = true;
    bool hitLimitOrAuth = false;

    for (int i = 0; i < _targets.length; i++) {
      if (!mounted || !_isRunning) break;
      if (_targets[i].status == ItemStatus.done) continue;

      setState(() {
        _targets[i].status = ItemStatus.processing;
        _targets[i].errorMessage = null;
        _statusLog = needPageReload
            ? 'Đang tải trang aifaceswap.io cho ảnh ${i + 1}/${_targets.length}...'
            : 'Đang chuẩn bị ảnh ${i + 1}/${_targets.length}...';
      });

      try {
        if (needPageReload) {
          await _loadFreshPage();
          if (!mounted || !_isRunning) break;
          needPageReload = false;
          needSourceUpload = true;
        }

        final Uint8List targetBytes = await _targets[i].file.readAsBytes();
        final _ImageFormat targetFmt = _detectImageFormat(targetBytes);
        final String targetBase64 = base64Encode(targetBytes);

        setState(() => _statusLog = 'Đang nạp ảnh ${i + 1}/${_targets.length} lên web...');

        final Map<String, dynamic> startRes = await _injectAndStartSwap(
          targetB64: targetBase64,
          targetName: 'target_$i.${targetFmt.ext}',
          targetMime: targetFmt.mime,
          sourceB64: sourceBase64,
          sourceName: 'source.${sourceFmt.ext}',
          sourceMime: sourceFmt.mime,
          forceUploadSource: needSourceUpload,
        );

        if (!mounted || !_isRunning) break;

        if (startRes['ok'] != true) {
          final String errMsg =
              '${startRes['code'] ?? 'ERR'}: ${startRes['message'] ?? 'Không rõ lỗi'}';
          setState(() {
            _targets[i].status = ItemStatus.error;
            _targets[i].errorMessage = errMsg;
            _statusLog = 'Lỗi ở ảnh ${i + 1}: $errMsg';
          });
          needPageReload = true;
          continue;
        }

        needSourceUpload = false;
        final String prevUrl = (startRes['prevUrl'] ?? '').toString();

        setState(() => _statusLog = 'AI đang xử lý ảnh ${i + 1}/${_targets.length}...');

        String? resultImgUrl;
        String? pollError;
        bool sawTransition = prevUrl.isEmpty;

        for (int sec = 0; sec < 90; sec++) {
          await Future.delayed(const Duration(seconds: 1));
          if (!mounted || !_isRunning) break;

          final Map<String, dynamic> poll = await _pollSwapStatus(
            prevUrl,
            autoConfirmCredits: _autoUseCredits,
          );
          final String status = (poll['status'] ?? 'RUNNING').toString();

          if (status == 'NEED_LOGIN') {
            pollError =
                'Hết lượt khách miễn phí. Hãy đăng nhập tài khoản ngay trong app để tiếp tục.';
            hitLimitOrAuth = true;
            if (mounted) {
              setState(() => _hitNeedLogin = true);
            }
            break;
          } else if (status == 'OUT_OF_CREDITS') {
            pollError =
                'Tài khoản đã hết credits. Mở mục Tài khoản ở góc trên để nhận điểm hằng ngày hoặc nạp thêm.';
            hitLimitOrAuth = true;
            if (mounted) {
              setState(() => _hitNeedLogin = false);
            }
            unawaited(_refreshAccountState(verifyWithServer: true));
            break;
          } else if (status == 'CREDIT_CONFIRM') {
            pollError =
                'Đã hết lượt miễn phí hôm nay. Bật "Tự động dùng Credits" trong mục Tài khoản để chạy tiếp bằng điểm của bạn.';
            hitLimitOrAuth = true;
            break;
          } else if (status == 'OVERLOADED') {
            pollError = 'Trang web đang quá tải, vui lòng thử lại sau.';
            needPageReload = true;
            break;
          } else if (status == 'SWAL' || status == 'ERROR') {
            pollError = (poll['message'] ?? 'Lỗi từ trang web').toString();
            needPageReload = true;
            break;
          } else if (status == 'RESULT_VISIBLE') {
            final String foundUrl = (poll['url'] ?? '').toString();
            final bool isNew = poll['isNew'] == true;
            if (foundUrl.isNotEmpty && (isNew || sawTransition)) {
              resultImgUrl = foundUrl;
              break;
            }
          } else {
            if (poll['wrapperVisible'] == false) {
              sawTransition = true;
            }
            final String progress = (poll['progress'] ?? '').toString();
            if (progress.isNotEmpty && mounted) {
              setState(() =>
                  _statusLog = 'Ảnh ${i + 1}/${_targets.length}: $progress');
            }
          }
        }

        if (!mounted || !_isRunning) break;

        if (hitLimitOrAuth) {
          setState(() {
            _targets[i].status = ItemStatus.error;
            _targets[i].errorMessage = pollError;
            _statusLog = pollError!;
          });
          break;
        }

        if (resultImgUrl != null) {
          setState(() => _statusLog = 'Đang tải & lưu ảnh ${i + 1}/${_targets.length}...');
          final response = await http.get(
            Uri.parse(resultImgUrl),
            headers: const {
              'Referer': _targetUrl,
              'User-Agent': _mobileUserAgent,
            },
          ).timeout(const Duration(seconds: 30));

          if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
            await _saveImageToGallery(response.bodyBytes, i + 1);
            await _loadAppGallery();
            setState(() {
              _targets[i].resultBytes = response.bodyBytes;
              _targets[i].status = ItemStatus.done;
              _completedCount = _targets
                  .where((item) => item.status == ItemStatus.done)
                  .length;
              _statusLog =
                  'Đã lưu ảnh ${i + 1}/${_targets.length} vào Pictures/AIFaceSwap_Auto!';
            });
            unawaited(_refreshAccountState());
          } else {
            setState(() {
              _targets[i].status = ItemStatus.error;
              _targets[i].errorMessage =
                  'Tải ảnh kết quả thất bại (HTTP ${response.statusCode})';
              _statusLog = _targets[i].errorMessage!;
            });
          }
        } else {
          final String err =
              pollError ?? 'Quá thời gian chờ (90s) ở ảnh ${i + 1}';
          setState(() {
            _targets[i].status = ItemStatus.error;
            _targets[i].errorMessage = err;
            _statusLog = err;
          });
          needPageReload = true;
        }
      } catch (e) {
        if (!mounted) break;
        setState(() {
          _targets[i].status = ItemStatus.error;
          _targets[i].errorMessage = 'Lỗi ngoại lệ: $e';
          _statusLog = 'Lỗi ở ảnh ${i + 1}: $e';
        });
        needPageReload = true;
      }
    }

    if (mounted) {
      setState(() {
        _isRunning = false;
        if (!hitLimitOrAuth) {
          _statusLog = 'Hoàn tất $_completedCount/${_targets.length} ảnh';
        }
      });
    }
  }

  Future<void> _downloadSingleImage(BatchItem item, int index) async {
    final bytes = item.resultBytes;
    if (bytes == null) return;
    try {
      await _saveImageToGallery(bytes, index + 1);
      await _loadAppGallery();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Đã tải ảnh #${index + 1} vào Thư viện (AIFaceSwap_Auto)'),
            duration: const Duration(seconds: 2),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Lỗi tải ảnh #${index + 1}: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
    }
  }

  void _showItemDialog(BatchItem item, int index) {
    if (item.resultBytes != null) {
      showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          backgroundColor: const Color(0xFF1A1D24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('Ảnh kết quả #${index + 1}',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(ctx).pop(),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: InteractiveViewer(
                  child: Image.memory(item.resultBytes!, fit: BoxFit.contain),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                child: SizedBox(
                  width: double.infinity,
                  height: 44,
                  child: ElevatedButton.icon(
                    onPressed: () => _downloadSingleImage(item, index),
                    icon: const Icon(Icons.download, color: Colors.white),
                    label: const Text(
                      'Tải ảnh về máy',
                      style: TextStyle(
                          color: Colors.white, fontWeight: FontWeight.w600),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF6C5CE7),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    } else if (item.errorMessage != null) {
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1A1D24),
          title: Text('Chi tiết lỗi ảnh #${index + 1}'),
          content: Text(item.errorMessage!),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Đóng'),
            ),
          ],
        ),
      );
    }
  }

  void _showGalleryDialog(GalleryEntry entry, int index) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFF1A1D24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      entry.name.isNotEmpty ? entry.name : 'Bộ sưu tập #${index + 1}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
            ),
            Flexible(
              child: FutureBuilder<Uint8List?>(
                future: _readGalleryImageBytes(entry.uri),
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const SizedBox(
                      height: 220,
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  final bytes = snapshot.data;
                  if (bytes == null || bytes.isEmpty) {
                    return const SizedBox(
                      height: 160,
                      child: Center(
                        child: Text(
                          'Ảnh đã bị dời đi hoặc xóa khỏi thư mục',
                          style: TextStyle(color: Colors.white54),
                        ),
                      ),
                    );
                  }
                  return InteractiveViewer(
                    child: Image.memory(bytes, fit: BoxFit.contain),
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 44,
                      child: ElevatedButton.icon(
                        onPressed: () => _downloadGalleryEntry(entry, index),
                        icon: const Icon(Icons.download, color: Colors.white),
                        label: const Text(
                          'Lưu bản sao',
                          style: TextStyle(
                              color: Colors.white, fontWeight: FontWeight.w600),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF6C5CE7),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    height: 44,
                    child: OutlinedButton(
                      onPressed: () async {
                        Navigator.of(ctx).pop();
                        await _deleteGalleryEntry(entry);
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.redAccent,
                        side: const BorderSide(color: Colors.redAccent),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Icon(Icons.delete_outline),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGalleryTab() {
    return Container(
      color: const Color(0xFF0F1115),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Bộ sưu tập (${_galleryEntries.length} ảnh)',
                    style: const TextStyle(
                        fontWeight: FontWeight.w600, fontSize: 16),
                  ),
                  const Text(
                    'Đồng bộ trực tiếp thư mục Pictures/$_albumName',
                    style: TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                ],
              ),
              IconButton(
                onPressed: _loadAppGallery,
                tooltip: 'Làm mới danh sách',
                icon: const Icon(Icons.refresh, color: Colors.white70),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadAppGallery,
              child: _galleryEntries.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: [
                        Container(
                          height: 360,
                          decoration: BoxDecoration(
                            color: const Color(0xFF1A1D24),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: const Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.collections_outlined,
                                    size: 48, color: Colors.white24),
                                SizedBox(height: 10),
                                Text(
                                  'Chưa có ảnh nào trong Pictures/AIFaceSwap_Auto',
                                  style: TextStyle(color: Colors.white54),
                                ),
                                SizedBox(height: 4),
                                Text(
                                  'Kéo xuống để làm mới nếu bạn vừa thay đổi thư mục',
                                  style: TextStyle(
                                      color: Colors.white38, fontSize: 12),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    )
                  : GridView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 3,
                        crossAxisSpacing: 8,
                        mainAxisSpacing: 8,
                      ),
                      itemCount: _galleryEntries.length,
                      itemBuilder: (context, index) {
                        final entry = _galleryEntries[index];
                        final thumbBytes = _thumbCache[entry.uri];
                        if (thumbBytes == null) {
                          _ensureThumbnail(entry.uri);
                        }
                        return GestureDetector(
                          onTap: () => _showGalleryDialog(entry, index),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                thumbBytes != null
                                    ? Image.memory(
                                        thumbBytes,
                                        fit: BoxFit.cover,
                                      )
                                    : Container(
                                        color: const Color(0xFF1A1D24),
                                        child: const Center(
                                          child: SizedBox(
                                            width: 20,
                                            height: 20,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white38,
                                            ),
                                          ),
                                        ),
                                      ),
                                Positioned(
                                  right: 6,
                                  bottom: 6,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () =>
                                        _downloadGalleryEntry(entry, index),
                                    child: Container(
                                      padding: const EdgeInsets.all(6),
                                      decoration: const BoxDecoration(
                                        color: Color(0xEB6C5CE7),
                                        shape: BoxShape.circle,
                                        boxShadow: [
                                          BoxShadow(
                                            color: Colors.black45,
                                            blurRadius: 4,
                                          ),
                                        ],
                                      ),
                                      child: const Icon(
                                        Icons.download,
                                        color: Colors.white,
                                        size: 16,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final int remaining =
        _targets.where((item) => item.status != ItemStatus.done).length;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Image.asset('assets/app_logo.png', fit: BoxFit.contain),
            ),
            const SizedBox(width: 10),
            const Flexible(
              child: Text(
                'FaceSwap Auto 20',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
            child: InkWell(
              onTap: _showAccountSheet,
              borderRadius: BorderRadius.circular(20),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: _account.loggedIn
                      ? const Color(0x2A2ECC71)
                      : const Color(0xFF1E222B),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: _account.loggedIn
                        ? const Color(0x9969F0AE)
                        : Colors.white24,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: _account.loggedIn
                      ? [
                          const Icon(Icons.account_circle,
                              size: 16, color: Colors.greenAccent),
                          const SizedBox(width: 5),
                          const Icon(Icons.monetization_on,
                              size: 14, color: Colors.amberAccent),
                          const SizedBox(width: 3),
                          Text(
                            '${_account.totalCredits}',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                        ]
                      : const [
                          Icon(Icons.login, size: 15, color: Colors.white),
                          SizedBox(width: 5),
                          Text(
                            'Đăng nhập',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ],
                ),
              ),
            ),
          ),
          IconButton(
            icon: Icon(_showWebDebug ? Icons.visibility_off : Icons.web),
            tooltip: _showWebDebug
                ? 'Quay lại giao diện chính'
                : 'Mở trang web (đăng nhập / xem tiến trình)',
            onPressed: () {
              if (_showWebDebug) {
                _exitWebMode();
              } else {
                setState(() {
                  _isLoginWebMode = false;
                  _showWebDebug = true;
                });
              }
            },
          ),
        ],
      ),
      body: Stack(
        children: [
          Opacity(
            opacity: _showWebDebug ? 1.0 : 0.01,
            child: IgnorePointer(
              ignoring: !_showWebDebug,
              child: InAppWebView(
                initialUrlRequest: URLRequest(url: WebUri(_targetUrl)),
                initialSettings: InAppWebViewSettings(
                  javaScriptEnabled: true,
                  domStorageEnabled: true,
                  thirdPartyCookiesEnabled: true,
                  supportMultipleWindows: true,
                  javaScriptCanOpenWindowsAutomatically: true,
                  userAgent: _mobileUserAgent,
                ),
                onWebViewCreated: (controller) => _webController = controller,
                onLoadStop: (controller, url) {
                  if (_pageLoadCompleter != null &&
                      !_pageLoadCompleter!.isCompleted) {
                    _pageLoadCompleter!.complete();
                  }
                  if (url != null &&
                      url.host.contains('aifaceswap.io') &&
                      !_isRunning) {
                    Future.delayed(const Duration(milliseconds: 800), () {
                      if (mounted && !_isRunning) {
                        unawaited(_runStartupSyncAndAutoCheckIn());
                      }
                    });
                  }
                },
                onReceivedError: (controller, request, error) {
                  if (request.isForMainFrame == true &&
                      _pageLoadCompleter != null &&
                      !_pageLoadCompleter!.isCompleted) {
                    _pageLoadCompleter!.complete();
                  }
                },
                onCreateWindow: (controller, createWindowAction) async {
                  if (!_showWebDebug || !mounted) {
                    return false;
                  }
                  bool popped = false;
                  showDialog<void>(
                    context: context,
                    barrierDismissible: false,
                    builder: (dialogCtx) {
                      void closePopup() {
                        if (!popped) {
                          popped = true;
                          if (dialogCtx.mounted &&
                              Navigator.of(dialogCtx).canPop()) {
                            Navigator.of(dialogCtx).pop();
                          }
                        }
                      }

                      return Dialog(
                        backgroundColor: const Color(0xFF1A1D24),
                        insetPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 20),
                        child: SizedBox(
                          width: double.maxFinite,
                          height: MediaQuery.of(context).size.height * 0.84,
                          child: Column(
                            children: [
                              Padding(
                                padding:
                                    const EdgeInsets.fromLTRB(16, 8, 8, 8),
                                child: Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    const Expanded(
                                      child: Text(
                                        'Đăng nhập Google / OAuth',
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 15),
                                      ),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.close),
                                      onPressed: closePopup,
                                    ),
                                  ],
                                ),
                              ),
                              const Divider(height: 1, color: Colors.white12),
                              Expanded(
                                child: InAppWebView(
                                  windowId: createWindowAction.windowId,
                                  initialSettings: InAppWebViewSettings(
                                    javaScriptEnabled: true,
                                    domStorageEnabled: true,
                                    thirdPartyCookiesEnabled: true,
                                    supportMultipleWindows: true,
                                    javaScriptCanOpenWindowsAutomatically: true,
                                    userAgent: _mobileUserAgent,
                                  ),
                                  onCloseWindow: (_) => closePopup(),
                                ),
                              ),
                              Container(
                                width: double.infinity,
                                color: const Color(0xFF12151C),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                                child: const Text(
                                  'Nếu Google báo lỗi 403 / trình duyệt không hỗ trợ, đóng cửa sổ này và dùng đăng nhập Email & Mật khẩu.',
                                  style: TextStyle(
                                      fontSize: 11, color: Colors.white60),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ).whenComplete(() async {
                    await Future.delayed(const Duration(milliseconds: 500));
                    if (mounted) {
                      await _refreshAccountState(verifyWithServer: true);
                    }
                  });
                  return true;
                },
              ),
            ),
          ),
          if (!_showWebDebug && _currentTab == 0)
            Container(
              color: const Color(0xFF0F1115),
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GestureDetector(
                    onTap: _pickSourceFace,
                    child: Container(
                      height: 120,
                      decoration: BoxDecoration(
                        color: const Color(0xFF1A1D24),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: _sourceFace == null
                          ? const Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.face,
                                    size: 36, color: Color(0xFF6C5CE7)),
                                SizedBox(height: 8),
                                Text('1. Chọn ảnh khuôn mặt gốc',
                                    style:
                                        TextStyle(fontWeight: FontWeight.w600)),
                              ],
                            )
                          : Row(
                              children: [
                                ClipRRect(
                                  borderRadius: const BorderRadius.horizontal(
                                      left: Radius.circular(16)),
                                  child: Image.file(_sourceFace!,
                                      width: 120,
                                      height: 120,
                                      fit: BoxFit.cover),
                                ),
                                const SizedBox(width: 16),
                                const Expanded(
                                  child: Text(
                                      'Đã chọn khuôn mặt gốc\n(Chạm để đổi ảnh)',
                                      style: TextStyle(color: Colors.white70)),
                                ),
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('2. Danh sách ảnh (${_targets.length}/20)',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      TextButton.icon(
                        onPressed: _isRunning ? null : _pickTargets,
                        icon: const Icon(Icons.photo_library),
                        label: const Text('Chọn 20 ảnh'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: _targets.isEmpty
                        ? Container(
                            decoration: BoxDecoration(
                              color: const Color(0xFF1A1D24),
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: const Center(
                              child: Text('Chưa chọn ảnh nào',
                                  style: TextStyle(color: Colors.white38)),
                            ),
                          )
                        : GridView.builder(
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 4,
                              crossAxisSpacing: 8,
                              mainAxisSpacing: 8,
                            ),
                            itemCount: _targets.length,
                            itemBuilder: (context, index) {
                              final item = _targets[index];
                              return GestureDetector(
                                onTap: () => _showItemDialog(item, index),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      item.resultBytes != null
                                          ? Image.memory(item.resultBytes!,
                                              fit: BoxFit.cover)
                                          : Image.file(item.file,
                                              fit: BoxFit.cover),
                                      if (item.status != ItemStatus.done ||
                                          item.resultBytes == null)
                                        Container(
                                          color: Colors.black38,
                                          child: Center(
                                              child: _statusIcon(item.status)),
                                        ),
                                      if (item.status == ItemStatus.done &&
                                          item.resultBytes != null) ...[
                                        Positioned(
                                          top: 4,
                                          left: 4,
                                          child: Container(
                                            padding: const EdgeInsets.all(2),
                                            decoration: const BoxDecoration(
                                              color: Colors.black54,
                                              shape: BoxShape.circle,
                                            ),
                                            child: const Icon(
                                              Icons.check_circle,
                                              color: Colors.greenAccent,
                                              size: 16,
                                            ),
                                          ),
                                        ),
                                        Positioned(
                                          right: 4,
                                          bottom: 4,
                                          child: GestureDetector(
                                            behavior: HitTestBehavior.opaque,
                                            onTap: () => _downloadSingleImage(
                                                item, index),
                                            child: Container(
                                              padding: const EdgeInsets.all(6),
                                              decoration: const BoxDecoration(
                                                color: Color(0xEB6C5CE7),
                                                shape: BoxShape.circle,
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: Colors.black45,
                                                    blurRadius: 4,
                                                  ),
                                                ],
                                              ),
                                              child: const Icon(
                                                Icons.download,
                                                color: Colors.white,
                                                size: 16,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _statusLog,
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  if (_hitNeedLogin && !_account.loggedIn && !_isRunning) ...[
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 44,
                      child: OutlinedButton.icon(
                        onPressed: _showAccountSheet,
                        icon:
                            const Icon(Icons.login, color: Colors.amberAccent),
                        label: const Text(
                          'Đăng nhập tài khoản để chạy tiếp',
                          style: TextStyle(
                            color: Colors.amberAccent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: Colors.amberAccent),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 52,
                    child: ElevatedButton(
                      onPressed: (_sourceFace != null && _targets.isNotEmpty)
                          ? () {
                              if (_isRunning) {
                                setState(() {
                                  _isRunning = false;
                                  _statusLog = 'Đang dừng...';
                                });
                              } else {
                                _startBatchAutomation();
                              }
                            }
                          : null,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _isRunning
                            ? Colors.redAccent
                            : const Color(0xFF6C5CE7),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      child: Text(
                        _isRunning
                            ? 'Dừng lại ($_completedCount/${_targets.length})'
                            : (_completedCount > 0 && remaining > 0)
                                ? 'Chạy tiếp $remaining ảnh còn lại'
                                : 'Chạy tự động ${_targets.length} ảnh',
                        style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: Colors.white),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (!_showWebDebug && _currentTab == 1) _buildGalleryTab(),
        ],
      ),
      bottomNavigationBar: _showWebDebug
          ? Container(
              color: const Color(0xFF151820),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: _isLoginWebMode
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              'Đăng nhập Google hoặc Email phía trên — app sẽ tự quay lại khi hoàn tất',
                              style: TextStyle(
                                  fontSize: 12, color: Colors.white70),
                            ),
                            const SizedBox(height: 6),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                TextButton(
                                  onPressed: _triggerWebLoginModal,
                                  child: const Text('Mở hộp đăng nhập'),
                                ),
                                const SizedBox(width: 8),
                                TextButton(
                                  onPressed: _exitWebMode,
                                  child: const Text('Quay lại'),
                                ),
                              ],
                            ),
                          ],
                        )
                      : Row(
                          children: [
                            const Expanded(
                              child: Text(
                                'Chế độ WebView (xem tiến trình / quản lý tài khoản)',
                                style: TextStyle(
                                    fontSize: 12, color: Colors.white70),
                              ),
                            ),
                            TextButton(
                              onPressed: _exitWebMode,
                              child: const Text('Quay lại'),
                            ),
                          ],
                        ),
                ),
              ),
            )
          : BottomNavigationBar(
              currentIndex: _currentTab,
              onTap: (index) {
                setState(() => _currentTab = index);
                if (index == 1) {
                  _loadAppGallery();
                }
              },
              backgroundColor: const Color(0xFF151820),
              selectedItemColor: const Color(0xFF6C5CE7),
              unselectedItemColor: Colors.white54,
              items: [
                const BottomNavigationBarItem(
                  icon: Icon(Icons.auto_fix_high),
                  label: 'Tạo ảnh',
                ),
                BottomNavigationBarItem(
                  icon: const Icon(Icons.collections),
                  label: _galleryEntries.isEmpty
                      ? 'Bộ sưu tập'
                      : 'Bộ sưu tập (${_galleryEntries.length})',
                ),
              ],
            ),
    );
  }

  Widget _statusIcon(ItemStatus status) {
    switch (status) {
      case ItemStatus.waiting:
        return const Icon(Icons.schedule, color: Colors.white70, size: 22);
      case ItemStatus.processing:
        return const SizedBox(
          width: 22,
          height: 22,
          child:
              CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
        );
      case ItemStatus.done:
        return const Icon(Icons.check_circle,
            color: Colors.greenAccent, size: 26);
      case ItemStatus.error:
        return const Icon(Icons.error_outline,
            color: Colors.redAccent, size: 26);
    }
  }
}

class _AccountBottomSheet extends StatefulWidget {
  final AccountInfo initialAccount;
  final List<SavedAccountInfo> initialSavedAccounts;
  final bool autoUseCredits;
  final bool autoDailyCheckIn;
  final bool isBatchRunning;
  final Future<_AccountSyncResult> Function({bool verifyWithServer})
      onRefreshAccount;
  final Future<_AccountSyncResult> Function() onCheckAllCredits;
  final Future<Map<String, dynamic>> Function(String key) onSwitchAccount;
  final Future<_AccountSyncResult> Function(String key) onRemoveAccount;
  final Future<Map<String, dynamic>> Function(String email, String password)
      onEmailLogin;
  final VoidCallback onGoogleLogin;
  final VoidCallback onAddGoogleAccount;
  final Future<Map<String, dynamic>> Function() onClaimCredits;
  final Future<void> Function() onLogout;
  final VoidCallback onOpenWeb;
  final ValueChanged<bool> onToggleAutoCredits;
  final ValueChanged<bool> onToggleAutoDailyCheckIn;

  const _AccountBottomSheet({
    required this.initialAccount,
    required this.initialSavedAccounts,
    required this.autoUseCredits,
    required this.autoDailyCheckIn,
    required this.isBatchRunning,
    required this.onRefreshAccount,
    required this.onCheckAllCredits,
    required this.onSwitchAccount,
    required this.onRemoveAccount,
    required this.onEmailLogin,
    required this.onGoogleLogin,
    required this.onAddGoogleAccount,
    required this.onClaimCredits,
    required this.onLogout,
    required this.onOpenWeb,
    required this.onToggleAutoCredits,
    required this.onToggleAutoDailyCheckIn,
  });

  @override
  State<_AccountBottomSheet> createState() => _AccountBottomSheetState();
}

class _AccountBottomSheetState extends State<_AccountBottomSheet> {
  final TextEditingController _emailCtrl = TextEditingController();
  final TextEditingController _passwordCtrl = TextEditingController();

  bool _obscurePassword = true;
  bool _submitting = false;
  bool _claiming = false;
  bool _refreshing = false;
  bool _checkingAll = false;
  bool _showAddAccountForm = false;
  String? _switchingKey;
  late AccountInfo _account;
  late List<SavedAccountInfo> _savedAccounts;
  late bool _autoUseCredits;
  late bool _autoDailyCheckIn;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _account = widget.initialAccount;
    _savedAccounts = List<SavedAccountInfo>.from(widget.initialSavedAccounts);
    _autoUseCredits = widget.autoUseCredits;
    _autoDailyCheckIn = widget.autoDailyCheckIn;
    _refresh(verifyWithServer: true);
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  Future<void> _refresh({bool verifyWithServer = false}) async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      final sync =
          await widget.onRefreshAccount(verifyWithServer: verifyWithServer);
      if (mounted) {
        setState(() {
          _account = sync.active;
          _savedAccounts = sync.saved;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _refreshing = false);
      }
    }
  }

  Future<void> _handleCheckAll() async {
    if (_checkingAll) return;
    setState(() {
      _checkingAll = true;
      _errorText = null;
    });
    final sync = await widget.onCheckAllCredits();
    if (!mounted) return;
    setState(() {
      _checkingAll = false;
      _account = sync.active;
      _savedAccounts = sync.saved;
    });
  }

  Future<void> _handleSwitchAccount(String key) async {
    if (_switchingKey != null || widget.isBatchRunning) return;
    setState(() {
      _switchingKey = key;
      _errorText = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    final res = await widget.onSwitchAccount(key);
    if (!mounted) return;
    final sync = await widget.onRefreshAccount(verifyWithServer: false);
    if (!mounted) return;
    setState(() {
      _switchingKey = null;
      _account = sync.active;
      _savedAccounts = sync.saved;
      _showAddAccountForm = false;
    });
    if (res['ok'] == true) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content:
                Text((res['message'] ?? 'Đã chuyển tài khoản!').toString()),
            backgroundColor: Colors.green.shade700,
            duration: const Duration(seconds: 2),
          ),
        );
    } else {
      setState(() {
        _errorText =
            (res['message'] ?? 'Không thể chuyển tài khoản').toString();
      });
    }
  }

  Future<void> _handleRemoveAccount(String key) async {
    final sync = await widget.onRemoveAccount(key);
    if (!mounted) return;
    setState(() {
      _account = sync.active;
      _savedAccounts = sync.saved;
    });
  }

  Future<void> _handleEmailLogin() async {
    final email = _emailCtrl.text.trim();
    final password = _passwordCtrl.text;
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _errorText = 'Vui lòng nhập email hợp lệ');
      return;
    }
    if (password.isEmpty) {
      setState(() => _errorText = 'Vui lòng nhập mật khẩu');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _submitting = true;
      _errorText = null;
    });

    final messenger = ScaffoldMessenger.of(context);
    final res = await widget.onEmailLogin(email, password);
    if (!mounted) return;
    if (res['ok'] == true) {
      Navigator.of(context).pop();
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: const Text('Đăng nhập thành công!'),
            backgroundColor: Colors.green.shade700,
            duration: const Duration(seconds: 2),
          ),
        );
    } else {
      setState(() {
        _submitting = false;
        _errorText = (res['message'] ?? 'Đăng nhập thất bại').toString();
      });
    }
  }

  Future<void> _handleClaimCredits() async {
    if (_claiming) return;
    setState(() {
      _claiming = true;
      _errorText = null;
    });
    final res = await widget.onClaimCredits();
    if (!mounted) return;
    final sync = await widget.onRefreshAccount(verifyWithServer: true);
    if (!mounted) return;
    setState(() {
      _claiming = false;
      _account = sync.active;
      _savedAccounts = sync.saved;
      if (res['ok'] != true) {
        _errorText =
            (res['message'] ?? 'Không thể nhận điểm lúc này').toString();
      }
    });
    if (res['ok'] == true) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
                (res['message'] ?? 'Đã nhận điểm thưởng hôm nay!').toString()),
            backgroundColor: Colors.green.shade700,
            duration: const Duration(seconds: 2),
          ),
        );
    }
  }

  Widget _buildCreditCard(String label, int value, Color accentColor) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFF1F242E),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.monetization_on, size: 18, color: accentColor),
                const SizedBox(width: 6),
                Text(
                  '$value',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSavedAccountsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                'Tài khoản đã lưu (${_savedAccounts.length})',
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
              ),
            ),
            TextButton.icon(
              onPressed: _checkingAll ? null : _handleCheckAll,
              icon: _checkingAll
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync, size: 16),
              label: const Text('Kiểm tra credits'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        ..._savedAccounts.map((acc) {
          final String dailyLabel;
          final Color dailyColor;
          if (acc.expired) {
            dailyLabel = 'Cần đăng nhập lại';
            dailyColor = Colors.redAccent;
          } else if (acc.claimedPoints) {
            dailyLabel = 'Đã điểm danh hôm nay';
            dailyColor = Colors.greenAccent;
          } else if (acc.canClaimPoints > 0) {
            dailyLabel = 'Chưa điểm danh (+${acc.canClaimPoints})';
            dailyColor = Colors.amberAccent;
          } else {
            dailyLabel = 'Đã đầy hạn mức miễn phí';
            dailyColor = Colors.white54;
          }

          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF1F242E),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: acc.isActive
                    ? const Color(0x9969F0AE)
                    : acc.expired
                        ? const Color(0x99FF5252)
                        : Colors.white12,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 16,
                      backgroundColor: acc.isActive
                          ? const Color(0xFF6C5CE7)
                          : const Color(0xFF2D3342),
                      child: Text(
                        acc.displayName.substring(0, 1).toUpperCase(),
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 14,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  acc.displayName,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: acc.isActive
                                      ? const Color(0x2B2ECC71)
                                      : acc.expired
                                          ? const Color(0x2BFF5252)
                                          : const Color(0x26A29BFE),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  acc.isActive
                                      ? 'Đang dùng'
                                      : acc.expired
                                          ? 'Hết hạn'
                                          : acc.planName.toUpperCase(),
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: acc.isActive
                                        ? Colors.greenAccent
                                        : acc.expired
                                            ? Colors.redAccent
                                            : const Color(0xFFA29BFE),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (acc.email.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              acc.email,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white54,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Xóa khỏi danh sách',
                      onPressed: (widget.isBatchRunning && acc.isActive)
                          ? null
                          : () => _handleRemoveAccount(acc.key),
                      icon: const Icon(
                        Icons.delete_outline,
                        size: 18,
                        color: Colors.white54,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Tổng: ${acc.totalCredits} · Trả phí: ${acc.points} · Miễn phí: ${acc.freePoints}',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            dailyLabel,
                            style: TextStyle(color: dailyColor, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    if (!acc.isActive && !acc.expired)
                      SizedBox(
                        height: 32,
                        child: OutlinedButton(
                          onPressed: (widget.isBatchRunning ||
                                  _switchingKey != null)
                              ? null
                              : () => _handleSwitchAccount(acc.key),
                          style: OutlinedButton.styleFrom(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          child: _switchingKey == acc.key
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Text(
                                  'Chuyển',
                                  style: TextStyle(fontSize: 12),
                                ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );
        }),
        if (_account.loggedIn) ...[
          const SizedBox(height: 4),
          SizedBox(
            height: 42,
            child: OutlinedButton.icon(
              onPressed: widget.isBatchRunning
                  ? null
                  : () {
                      setState(() {
                        _showAddAccountForm = true;
                        _errorText = null;
                      });
                    },
              icon: const Icon(Icons.person_add_alt_1, size: 18),
              label: const Text('Thêm tài khoản khác'),
              style: OutlinedButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  List<Widget> _buildLoginSection({required bool isAdding}) {
    return [
      if (isAdding)
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Expanded(
              child: Text(
                'Thêm tài khoản mới',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
            TextButton(
              onPressed: _submitting
                  ? null
                  : () {
                      setState(() {
                        _showAddAccountForm = false;
                        _errorText = null;
                      });
                    },
              child: const Text('Quay lại'),
            ),
          ],
        )
      else
        const Text(
          'Đăng nhập tài khoản',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
      const SizedBox(height: 6),
      const Text(
        'Đăng nhập tài khoản aifaceswap.io để nhận điểm miễn phí hằng ngày và dùng credits của bạn.',
        style: TextStyle(color: Colors.white60, fontSize: 13),
      ),
      const SizedBox(height: 16),
      SizedBox(
        height: 48,
        child: ElevatedButton.icon(
          onPressed: _submitting
              ? null
              : () {
                  Navigator.of(context).pop();
                  if (isAdding) {
                    widget.onAddGoogleAccount();
                  } else {
                    widget.onGoogleLogin();
                  }
                },
          icon: const Icon(Icons.g_mobiledata, size: 28, color: Colors.black87),
          label: const Text(
            'Đăng nhập bằng Google',
            style: TextStyle(
              color: Colors.black87,
              fontWeight: FontWeight.bold,
              fontSize: 15,
            ),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
      ),
      const SizedBox(height: 16),
      const Row(
        children: [
          Expanded(child: Divider(color: Colors.white12)),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 10),
            child: Text(
              'Hoặc đăng nhập bằng Email',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),
          Expanded(child: Divider(color: Colors.white12)),
        ],
      ),
      const SizedBox(height: 14),
      TextField(
        controller: _emailCtrl,
        enabled: !_submitting,
        keyboardType: TextInputType.emailAddress,
        textInputAction: TextInputAction.next,
        decoration: InputDecoration(
          labelText: 'Email',
          prefixIcon: const Icon(Icons.email_outlined),
          filled: true,
          fillColor: const Color(0xFF1F242E),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _passwordCtrl,
        enabled: !_submitting,
        obscureText: _obscurePassword,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _handleEmailLogin(),
        decoration: InputDecoration(
          labelText: 'Mật khẩu',
          prefixIcon: const Icon(Icons.lock_outline),
          suffixIcon: IconButton(
            icon: Icon(
                _obscurePassword ? Icons.visibility_off : Icons.visibility),
            onPressed: () =>
                setState(() => _obscurePassword = !_obscurePassword),
          ),
          filled: true,
          fillColor: const Color(0xFF1F242E),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      if (_errorText != null) ...[
        const SizedBox(height: 10),
        Text(
          _errorText!,
          style: const TextStyle(color: Colors.redAccent, fontSize: 13),
        ),
      ],
      const SizedBox(height: 14),
      SizedBox(
        height: 48,
        child: ElevatedButton(
          onPressed: _submitting ? null : _handleEmailLogin,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF6C5CE7),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: _submitting
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: Colors.white,
                  ),
                )
              : const Text(
                  'Đăng nhập bằng Email',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              if (_showAddAccountForm)
                ..._buildLoginSection(isAdding: true)
              else if (!_account.loggedIn) ...[
                ..._buildLoginSection(isAdding: false),
                if (_savedAccounts.isNotEmpty) ...[
                  const SizedBox(height: 18),
                  const Divider(color: Colors.white12),
                  const SizedBox(height: 10),
                  _buildSavedAccountsSection(),
                ],
              ] else ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1F242E),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 22,
                        backgroundColor: const Color(0xFF6C5CE7),
                        child: Text(
                          _account.displayName.substring(0, 1).toUpperCase(),
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 18,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    _account.displayName,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: const Color(0x336C5CE7),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    _account.planName.toUpperCase(),
                                    style: const TextStyle(
                                      color: Color(0xFFA29BFE),
                                      fontSize: 10,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (_account.email.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                _account.email,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: Colors.white60, fontSize: 12),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _buildCreditCard(
                        'Credits trả phí', _account.points, Colors.amberAccent),
                    const SizedBox(width: 10),
                    _buildCreditCard('Credits miễn phí', _account.freePoints,
                        Colors.lightBlueAccent),
                  ],
                ),
                const SizedBox(height: 12),
                if (!_account.claimedPoints)
                  SizedBox(
                    height: 46,
                    child: ElevatedButton.icon(
                      onPressed: _claiming ? null : _handleClaimCredits,
                      icon: _claiming
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.card_giftcard,
                              color: Colors.white),
                      label: Text(
                        'Nhận điểm thưởng hôm nay (+${_account.canClaimPoints > 0 ? _account.canClaimPoints : 0})',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green.shade700,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  )
                else
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0x1F2ECC71),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.check_circle,
                            size: 18, color: Colors.greenAccent),
                        SizedBox(width: 8),
                        Text(
                          'Đã nhận điểm thưởng hôm nay',
                          style: TextStyle(
                            color: Colors.greenAccent,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Tự động dùng Credits khi hết lượt miễn phí',
                    style: TextStyle(fontSize: 14),
                  ),
                  activeColor: const Color(0xFF6C5CE7),
                  value: _autoUseCredits,
                  onChanged: (val) {
                    setState(() => _autoUseCredits = val);
                    widget.onToggleAutoCredits(val);
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Tự động điểm danh nhận credits hằng ngày khi mở app',
                    style: TextStyle(fontSize: 14),
                  ),
                  activeColor: const Color(0xFF6C5CE7),
                  value: _autoDailyCheckIn,
                  onChanged: (val) {
                    setState(() => _autoDailyCheckIn = val);
                    widget.onToggleAutoDailyCheckIn(val);
                  },
                ),
                if (_errorText != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    _errorText!,
                    style:
                        const TextStyle(color: Colors.redAccent, fontSize: 13),
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _refreshing
                            ? null
                            : () => _refresh(verifyWithServer: true),
                        icon: _refreshing
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.refresh, size: 18),
                        label: const Text('Làm mới'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Navigator.of(context).pop();
                          widget.onOpenWeb();
                        },
                        icon: const Icon(Icons.open_in_browser, size: 18),
                        label: const Text('Mở Web'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          Navigator.of(context).pop();
                          await widget.onLogout();
                        },
                        icon: const Icon(Icons.logout, size: 18),
                        label: const Text('Đăng xuất'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.redAccent,
                          side: const BorderSide(color: Colors.redAccent),
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (_savedAccounts.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  const Divider(color: Colors.white12),
                  const SizedBox(height: 8),
                  _buildSavedAccountsSection(),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}
