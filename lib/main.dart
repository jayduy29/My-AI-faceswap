import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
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

enum SaveFolderMode { defaultRoot, byDate, custom }

enum ImageQualityMode { original, balanced }

enum OutputImageFormat { jpg, original }

class BatchItem {
  final File file;
  ItemStatus status;
  Uint8List? resultBytes;
  String? savedUri;
  String? errorMessage;
  int retryCount;

  bool get hasResult =>
      resultBytes != null || (savedUri != null && savedUri!.isNotEmpty);

  BatchItem({
    required this.file,
    this.status = ItemStatus.waiting,
    this.resultBytes,
    this.savedUri,
    this.errorMessage,
    this.retryCount = 0,
  });
}

class _QueuedSwapTask {
  final int idx;
  final int retries;
  final int expiredRetries;
  final DateTime readyAt;

  const _QueuedSwapTask({
    required this.idx,
    this.retries = 0,
    this.expiredRetries = 0,
    required this.readyAt,
  });
}

class _ImageFormat {
  final String ext;
  final String mime;
  const _ImageFormat(this.ext, this.mime);
}

class _PreparedTarget {
  final String base64;
  final _ImageFormat fmt;
  const _PreparedTarget(this.base64, this.fmt);
}

class GalleryEntry {
  final String uri;
  final String name;
  final String folder;
  const GalleryEntry({
    required this.uri,
    required this.name,
    this.folder = '',
  });
}

class FacePreset {
  final String id;
  final String name;
  final String path;

  const FacePreset({
    required this.id,
    required this.name,
    required this.path,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'path': path,
      };

  factory FacePreset.fromMap(Map<String, dynamic> map) => FacePreset(
        id: (map['id'] ?? '').toString(),
        name: (map['name'] ?? '').toString(),
        path: (map['path'] ?? '').toString(),
      );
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

  // Cô lập key currentTaskStatus trong localStorage theo từng WebView riêng biệt
  // để 3 luồng xử lý song song không ghi đè trạng thái task của nhau (vẫn dùng chung đăng nhập & credits).
  static const String _tabTaskIsolationScript = r"""
    (function() {
      if (window.__FS_TASK_ISOLATED__) return;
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
        proto.getItem = function(key) {
          if (this === window.localStorage && isTaskKey(key)) {
            return mem.has(String(key)) ? mem.get(String(key)) : null;
          }
          return origGet.call(this, key);
        };
        proto.setItem = function(key, val) {
          if (this === window.localStorage && isTaskKey(key)) {
            mem.set(String(key), String(val));
            return;
          }
          return origSet.call(this, key, val);
        };
        proto.removeItem = function(key) {
          if (this === window.localStorage && isTaskKey(key)) {
            mem.delete(String(key));
            return;
          }
          return origRemove.call(this, key);
        };
      } catch (_) {}
    })();
  """;

  final ImagePicker _picker = ImagePicker();
  InAppWebViewController? _webController;
  Completer<void>? _pageLoadCompleter;
  int _extraWorkerCount = 0;
  final Map<int, InAppWebViewController> _extraControllers = {};
  final Map<int, Completer<InAppWebViewController>> _extraCreatedCompleters =
      {};
  final Map<int, Completer<void>> _extraLoadCompleters = {};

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
  bool _autoSwitchAccount = true;
  bool _prefsLoaded = false;
  bool _appDataLoaded = false;
  bool _vaultRestoredToWebView = false;
  Map<String, dynamic>? _accountsVaultCache;
  String _lastAutoCheckInUtcDate = '';
  static const int _defaultGuestDailyFree = 3;
  String _guestQuotaDateUtc = '';
  int _guestQuotaUsed = 0;
  int _guestQuotaLimit = _defaultGuestDailyFree;
  bool _guestQuotaExhausted = false;
  Timer? _loginWatchTimer;

  String? _appDataDir;
  List<FacePreset> _facePresets = [];
  String? _selectedPresetId;
  int _maxBatchLimit = 100; // 0 = không giới hạn
  int _concurrency = 1; // 1 | 2 ảnh xử lý cùng lúc (tự hạ về 1 nếu web bận)
  ImageQualityMode _imageQualityMode = ImageQualityMode.original;
  OutputImageFormat _outputImageFormat = OutputImageFormat.jpg;
  bool _autoRetry = true;
  bool _runInBackground = true;
  bool _keepScreenOn = true;
  bool _notifyOnDone = true;
  SaveFolderMode _folderMode = SaveFolderMode.defaultRoot;
  String _customFolderName = '';
  int _runTotalCount = 0;
  int _runProcessedCount = 0;
  final List<int> _itemDurationMs = [];
  bool _gallerySelectionMode = false;
  final Set<String> _selectedGalleryUris = {};
  String? _selectedFolderFilter;
  int _saveFileSeq = 0;
  final Random _rng = Random();
  bool _isDownloadingAll = false;

  String _todayUtcDateStr() =>
      DateTime.now().toUtc().toIso8601String().substring(0, 10);

  void _ensureGuestQuotaToday() {
    final today = _todayUtcDateStr();
    if (_guestQuotaDateUtc != today) {
      _guestQuotaDateUtc = today;
      _guestQuotaUsed = 0;
      _guestQuotaLimit = _defaultGuestDailyFree;
      _guestQuotaExhausted = false;
    }
  }

  int get _guestFreeRemaining {
    final today = _todayUtcDateStr();
    if (_guestQuotaDateUtc.isNotEmpty && _guestQuotaDateUtc != today) {
      return _defaultGuestDailyFree;
    }
    if (_guestQuotaExhausted) return 0;
    return max(0, _guestQuotaLimit - _guestQuotaUsed);
  }

  void _recordGuestSwapSuccess() {
    _ensureGuestQuotaToday();
    _guestQuotaUsed += 1;
    if (_guestQuotaUsed > _guestQuotaLimit) {
      _guestQuotaLimit = _guestQuotaUsed;
    }
    _guestQuotaExhausted = false;
    if (mounted) setState(() {});
    unawaited(_saveLocalPrefs());
  }

  void _markGuestQuotaExhausted() {
    _ensureGuestQuotaToday();
    _guestQuotaExhausted = true;
    if (_guestQuotaUsed > _guestQuotaLimit) {
      _guestQuotaLimit = _guestQuotaUsed;
    }
    if (mounted) setState(() {});
    unawaited(_saveLocalPrefs());
  }

  @override
  void initState() {
    super.initState();
    _guestQuotaDateUtc = _todayUtcDateStr();
    WidgetsBinding.instance.addObserver(this);
    _initGallery();
    unawaited(_initAppData());
  }

  @override
  void dispose() {
    _loginWatchTimer?.cancel();
    unawaited(_setKeepScreenOn(false));
    unawaited(_stopBackgroundService());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadAppGallery();
      if (!_isRunning) {
        unawaited(_runStartupSyncAndAutoCheckIn());
      } else if (_runInBackground) {
        unawaited(_resumeAllWebViewTimers());
      }
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      // Khi chuyển sang app khác mà batch đang chạy, đánh thức lại timer WebView để JS không bị Android đóng băng
      if (_isRunning && _runInBackground) {
        unawaited(_resumeAllWebViewTimers());
        Future.delayed(const Duration(milliseconds: 350), () {
          if (mounted && _isRunning && _runInBackground) {
            unawaited(_resumeAllWebViewTimers());
          }
        });
      }
    }
  }

  Future<void> _initGallery() async {
    try {
      await _galleryChannel.invokeMethod<bool>('requestReadPermission');
    } catch (_) {}
    await _loadAppGallery();
  }

  Future<void> _writeFileAtomically(File target, String content) async {
    try {
      final File tmp = File('${target.path}.tmp');
      await tmp.writeAsString(content, flush: true);
      if (await target.exists()) {
        try {
          await target.delete();
        } catch (_) {}
      }
      await tmp.rename(target.path);
    } catch (_) {
      await target.writeAsString(content, flush: true);
    }
  }

  Future<Map<String, dynamic>?> _loadAccountsVaultFromDisk() async {
    final dir = _appDataDir;
    if (dir == null) return _accountsVaultCache;
    try {
      final vaultFile = File('$dir/accounts_vault.json');
      if (!await vaultFile.exists()) return _accountsVaultCache;
      final decoded = jsonDecode(await vaultFile.readAsString());
      if (decoded is Map<String, dynamic>) {
        _accountsVaultCache = decoded;
        return decoded;
      } else if (decoded is Map) {
        final map = Map<String, dynamic>.from(decoded);
        _accountsVaultCache = map;
        return map;
      }
    } catch (_) {}
    return _accountsVaultCache;
  }

  Future<void> _saveAccountsVaultToDisk(Map<String, dynamic> vault) async {
    _accountsVaultCache = Map<String, dynamic>.from(vault);
    final dir = _appDataDir;
    if (dir == null) return;
    try {
      final vaultFile = File('$dir/accounts_vault.json');
      await _writeFileAtomically(vaultFile, jsonEncode(vault));
    } catch (_) {}
  }

  void _hydrateAccountsFromVaultCache(Map<String, dynamic> vault) {
    final rawSaved = vault['saved'];
    if (rawSaved is! List || rawSaved.isEmpty) return;
    final String activeKey = (vault['activeKey'] ?? '').toString();
    final String activeToken = (vault['activeToken'] ?? '').toString();
    final List<SavedAccountInfo> hydratedSaved = [];
    AccountInfo? hydratedActive;
    for (final item in rawSaved) {
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final String k = (m['key'] ?? '').toString();
      final String tok = (m['token'] ?? '').toString();
      final bool isAct = activeToken.isNotEmpty &&
          ((activeKey.isNotEmpty && k == activeKey) ||
              (tok.isNotEmpty && tok == activeToken));
      final info = SavedAccountInfo(
        key: k,
        name: (m['name'] ?? '').toString(),
        email: (m['email'] ?? '').toString(),
        planName: (m['planName'] ?? 'free').toString(),
        points: (m['points'] as num?)?.toInt() ?? 0,
        freePoints: (m['freePoints'] as num?)?.toInt() ?? 0,
        claimedPoints: m['claimedPoints'] == true,
        claimedDays: (m['claimedDays'] as num?)?.toInt() ?? 0,
        canClaimPoints: (m['canClaimPoints'] as num?)?.toInt() ?? 0,
        isActive: isAct,
        expired: m['expired'] == true,
      );
      hydratedSaved.add(info);
      if (isAct && !info.expired) {
        hydratedActive = AccountInfo(
          key: info.key,
          loggedIn: true,
          name: info.name,
          email: info.email,
          planName: info.planName,
          points: info.points,
          freePoints: info.freePoints,
          claimedPoints: info.claimedPoints,
          claimedDays: info.claimedDays,
          canClaimPoints: info.canClaimPoints,
        );
      }
    }
    if (mounted && hydratedSaved.isNotEmpty && _savedAccounts.isEmpty) {
      setState(() {
        _savedAccounts = hydratedSaved;
        if (!_account.loggedIn && hydratedActive != null) {
          _account = hydratedActive;
        }
      });
    }
  }

  Future<void> _initAppData() async {
    try {
      final dir = await _galleryChannel.invokeMethod<String>('getAppDataDir');
      if (dir == null || dir.isEmpty) return;
      _appDataDir = dir;

      String? lastPresetId;
      final prefsFile = File('$dir/app_prefs.json');
      if (await prefsFile.exists()) {
        try {
          final decoded = jsonDecode(await prefsFile.readAsString());
          if (decoded is Map<String, dynamic>) {
            lastPresetId = decoded['lastPresetId']?.toString();
            final modeName = (decoded['folderMode'] ?? '').toString();
            final SaveFolderMode loadedMode = SaveFolderMode.values.firstWhere(
              (m) => m.name == modeName,
              orElse: () => SaveFolderMode.defaultRoot,
            );
            final bool hasAccountPrefs = decoded.containsKey('autoUseCredits') ||
                decoded.containsKey('autoDailyCheckIn') ||
                decoded.containsKey('autoSwitchAccount');
            if (mounted) {
              setState(() {
                if (decoded.containsKey('maxBatchLimit')) {
                  final rawLimit = decoded['maxBatchLimit'];
                  final parsed = rawLimit is int
                      ? rawLimit
                      : int.tryParse(rawLimit.toString());
                  if (parsed != null && parsed >= 0) {
                    _maxBatchLimit = parsed;
                  }
                }
                if (decoded.containsKey('concurrency')) {
                  final rawConc = decoded['concurrency'];
                  final parsed = rawConc is int
                      ? rawConc
                      : int.tryParse(rawConc.toString());
                  if (parsed != null && parsed >= 1) {
                    _concurrency = parsed.clamp(1, 2);
                  }
                }
                if (decoded.containsKey('autoRetry')) {
                  _autoRetry = decoded['autoRetry'] != false;
                }
                if (decoded.containsKey('imageQualityMode')) {
                  final rawMode = (decoded['imageQualityMode'] ?? '').toString();
                  _imageQualityMode = rawMode == 'balanced'
                      ? ImageQualityMode.balanced
                      : ImageQualityMode.original;
                }
                if (decoded.containsKey('outputFormat')) {
                  final rawFmt = (decoded['outputFormat'] ?? '').toString();
                  _outputImageFormat = rawFmt == 'original'
                      ? OutputImageFormat.original
                      : OutputImageFormat.jpg;
                }
                if (decoded.containsKey('runInBackground')) {
                  _runInBackground = decoded['runInBackground'] != false;
                }
                if (decoded.containsKey('keepScreenOn')) {
                  _keepScreenOn = decoded['keepScreenOn'] != false;
                }
                if (decoded.containsKey('notifyOnDone')) {
                  _notifyOnDone = decoded['notifyOnDone'] != false;
                }
                _folderMode = loadedMode;
                _customFolderName =
                    (decoded['customFolderName'] ?? '').toString();
                if (decoded.containsKey('autoUseCredits')) {
                  _autoUseCredits = decoded['autoUseCredits'] == true;
                }
                if (decoded.containsKey('autoDailyCheckIn')) {
                  _autoDailyCheckIn = decoded['autoDailyCheckIn'] != false;
                }
                if (decoded.containsKey('autoSwitchAccount')) {
                  _autoSwitchAccount = decoded['autoSwitchAccount'] != false;
                }
                final String savedGuestDate =
                    (decoded['guestQuotaDateUtc'] ?? '').toString();
                if (savedGuestDate == _todayUtcDateStr()) {
                  _guestQuotaDateUtc = savedGuestDate;
                  _guestQuotaUsed =
                      max(0, (decoded['guestQuotaUsed'] as num?)?.toInt() ?? 0);
                  _guestQuotaLimit = max(
                    _defaultGuestDailyFree,
                    (decoded['guestQuotaLimit'] as num?)?.toInt() ??
                        _defaultGuestDailyFree,
                  );
                  _guestQuotaExhausted = decoded['guestQuotaExhausted'] == true;
                }
                if (hasAccountPrefs) {
                  _prefsLoaded = true;
                }
              });
            }
          }
        } catch (_) {}
      }

      final vault = await _loadAccountsVaultFromDisk();
      if (vault != null) {
        _hydrateAccountsFromVaultCache(vault);
      }

      await _loadFacePresets(lastPresetId: lastPresetId);
    } catch (_) {
    } finally {
      _appDataLoaded = true;
    }
  }

  Map<String, dynamic> _serializeLocalPrefsMap() => {
        'maxBatchLimit': _maxBatchLimit,
        'concurrency': _concurrency,
        'imageQualityMode': _imageQualityMode.name,
        'outputFormat': _outputImageFormat.name,
        'autoRetry': _autoRetry,
        'runInBackground': _runInBackground,
        'keepScreenOn': _keepScreenOn,
        'notifyOnDone': _notifyOnDone,
        'folderMode': _folderMode.name,
        'customFolderName': _customFolderName,
        'autoUseCredits': _autoUseCredits,
        'autoDailyCheckIn': _autoDailyCheckIn,
        'autoSwitchAccount': _autoSwitchAccount,
        'lastPresetId': _selectedPresetId ?? '',
        'guestQuotaDateUtc': _guestQuotaDateUtc,
        'guestQuotaUsed': _guestQuotaUsed,
        'guestQuotaLimit': _guestQuotaLimit,
        'guestQuotaExhausted': _guestQuotaExhausted,
      };

  Future<void> _saveLocalPrefs({bool force = false}) async {
    final dir = _appDataDir;
    if (dir == null || (!_appDataLoaded && !force)) return;
    try {
      final prefsFile = File('$dir/app_prefs.json');
      await _writeFileAtomically(
        prefsFile,
        jsonEncode(_serializeLocalPrefsMap()),
      );
    } catch (_) {}
  }

  Future<void> _loadFacePresets({String? lastPresetId}) async {
    final dir = _appDataDir;
    if (dir == null) return;
    try {
      final presetsFile = File('$dir/face_presets/presets.json');
      if (!await presetsFile.exists()) return;
      final decoded = jsonDecode(await presetsFile.readAsString());
      if (decoded is! List) return;

      final List<FacePreset> valid = [];
      for (final item in decoded) {
        if (item is Map) {
          final p = FacePreset.fromMap(Map<String, dynamic>.from(item));
          if (p.id.isNotEmpty &&
              p.path.isNotEmpty &&
              await File(p.path).exists()) {
            valid.add(p);
          }
        }
      }
      if (valid.length != decoded.length) {
        await presetsFile
            .writeAsString(jsonEncode(valid.map((e) => e.toMap()).toList()));
      }
      if (!mounted) return;
      setState(() {
        _facePresets = valid;
        if (_sourceFace == null &&
            lastPresetId != null &&
            lastPresetId.isNotEmpty) {
          for (final p in valid) {
            if (p.id == lastPresetId) {
              _sourceFace = File(p.path);
              _selectedPresetId = p.id;
              break;
            }
          }
        }
      });
    } catch (_) {}
  }

  Future<void> _writeFacePresetsList(List<FacePreset> list) async {
    final dir = _appDataDir;
    if (dir == null) return;
    final folder = Directory('$dir/face_presets');
    if (!await folder.exists()) {
      await folder.create(recursive: true);
    }
    final presetsFile = File('${folder.path}/presets.json');
    await presetsFile
        .writeAsString(jsonEncode(list.map((e) => e.toMap()).toList()));
  }

  Future<void> _saveCurrentFaceAsPreset() async {
    if (_sourceFace == null || _isRunning) return;
    final dir = _appDataDir;
    if (dir == null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(content: Text('Bộ nhớ app chưa sẵn sàng')),
        );
      return;
    }
    final String? name = await showDialog<String>(
      context: context,
      builder: (_) => _PresetNameDialog(
        initialName: 'Mẫu #${_facePresets.length + 1}',
      ),
    );
    if (name == null || !mounted) return;
    final cleanName =
        name.trim().isEmpty ? 'Mẫu #${_facePresets.length + 1}' : name.trim();

    try {
      final bytes = await _sourceFace!.readAsBytes();
      final fmt = _detectImageFormat(bytes);
      final ts = DateTime.now().millisecondsSinceEpoch;
      final folder = Directory('$dir/face_presets');
      if (!await folder.exists()) {
        await folder.create(recursive: true);
      }
      final outFile = File('${folder.path}/preset_$ts.${fmt.ext}');
      await outFile.writeAsBytes(bytes);

      final preset = FacePreset(
        id: 'preset_$ts',
        name: cleanName,
        path: outFile.path,
      );
      final next = [preset, ..._facePresets];
      await _writeFacePresetsList(next);
      if (!mounted) return;
      setState(() {
        _facePresets = next;
        _sourceFace = outFile;
        _selectedPresetId = preset.id;
      });
      unawaited(_saveLocalPrefs());
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Đã lưu khuôn mặt mẫu "$cleanName"'),
            duration: const Duration(seconds: 2),
          ),
        );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Không thể lưu mẫu: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
    }
  }

  Future<void> _deleteFacePreset(FacePreset preset) async {
    try {
      final f = File(preset.path);
      if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
    final next = _facePresets.where((p) => p.id != preset.id).toList();
    await _writeFacePresetsList(next);
    if (!mounted) return;
    setState(() {
      _facePresets = next;
      if (_selectedPresetId == preset.id) {
        _selectedPresetId = null;
      }
    });
    unawaited(_saveLocalPrefs());
  }

  String _sanitizeFolderName(String raw) {
    return raw
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_')
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'^[._]+|[._]+$'), '');
  }

  String _effectiveSaveAlbum() {
    switch (_folderMode) {
      case SaveFolderMode.defaultRoot:
        return _albumName;
      case SaveFolderMode.byDate:
        final now = DateTime.now();
        final y = now.year.toString();
        final m = now.month.toString().padLeft(2, '0');
        final d = now.day.toString().padLeft(2, '0');
        return '$_albumName/$y-$m-$d';
      case SaveFolderMode.custom:
        final clean = _sanitizeFolderName(_customFolderName);
        return clean.isEmpty ? _albumName : '$_albumName/$clean';
    }
  }

  Future<void> _setKeepScreenOn(bool enable) async {
    try {
      await _galleryChannel.invokeMethod('setKeepScreenOn', {'enable': enable});
    } catch (_) {}
  }

  Future<void> _startBackgroundService({
    required String title,
    required String body,
    required int done,
    required int total,
  }) async {
    try {
      await _galleryChannel.invokeMethod('startBackgroundService', {
        'title': title,
        'body': body,
        'done': done,
        'total': total,
      });
    } catch (_) {}
  }

  Future<void> _updateBackgroundService({
    required String title,
    required String body,
    required int done,
    required int total,
  }) async {
    try {
      await _galleryChannel.invokeMethod('updateBackgroundService', {
        'title': title,
        'body': body,
        'done': done,
        'total': total,
      });
    } catch (_) {}
  }

  Future<void> _stopBackgroundService() async {
    try {
      await _galleryChannel.invokeMethod('stopBackgroundService');
    } catch (_) {}
  }

  Future<void> _resumeAllWebViewTimers() async {
    try {
      await _galleryChannel.invokeMethod('resumeWebViews');
    } catch (_) {}
    final List<InAppWebViewController> ctrls = [
      if (_webController != null) _webController!,
      ..._extraControllers.values,
    ];
    for (final c in ctrls) {
      try {
        await c.resume();
      } catch (_) {}
      try {
        await c.resumeTimers();
      } catch (_) {}
    }
  }

  Future<bool> _isIgnoringBatteryOptimizations() async {
    try {
      final res = await _galleryChannel
          .invokeMethod<bool>('isIgnoringBatteryOptimizations');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _requestIgnoreBatteryOptimizations() async {
    try {
      await _galleryChannel.invokeMethod('requestIgnoreBatteryOptimizations');
    } catch (_) {}
  }

  Future<void> _notifyBatchDone(String title, String body) async {
    try {
      await _galleryChannel.invokeMethod('notifyBatchDone', {
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }

  Future<void> _shareUris(List<String> uris, {String? text}) async {
    final valid = uris.where((u) => u.isNotEmpty).toList();
    if (valid.isEmpty) return;
    try {
      await _galleryChannel.invokeMethod('shareImages', {
        'uris': valid,
        if (text != null && text.isNotEmpty) 'text': text,
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Không thể chia sẻ ảnh: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
    }
  }

  Future<void> _loadAppGallery() async {
    if (_isLoadingGallery) return;
    _isLoadingGallery = true;
    try {
      final List<dynamic>? rawList =
          await _galleryChannel.invokeMethod<List<dynamic>>(
        'listGalleryImages',
        {'album': _albumName},
      );
      final List<GalleryEntry> next = [];
      if (rawList != null) {
        for (final item in rawList) {
          if (item is Map) {
            final uri = (item['uri'] ?? '').toString();
            final name = (item['name'] ?? '').toString();
            final folder = (item['folder'] ?? '').toString();
            if (uri.isNotEmpty) {
              next.add(GalleryEntry(uri: uri, name: name, folder: folder));
            }
          }
        }
      }
      final validUris = next.map((e) => e.uri).toSet();
      _thumbCache.removeWhere((key, _) => !validUris.contains(key));
      _thumbLoading.removeWhere((key) => !validUris.contains(key));
      if (mounted) {
        setState(() {
          _galleryEntries = next;
          _selectedGalleryUris.removeWhere((u) => !validUris.contains(u));
          if (_selectedGalleryUris.isEmpty && _gallerySelectionMode) {
            _gallerySelectionMode = false;
          }
          if (_selectedFolderFilter != null &&
              !next.any((e) => e.folder == _selectedFolderFilter)) {
            _selectedFolderFilter = null;
          }
        });
      }
    } catch (_) {
      // Fallback đọc trực tiếp thư mục nếu ngoài MediaStore
      try {
        final dir = Directory('/storage/emulated/0/Pictures/$_albumName');
        if (await dir.exists()) {
          final files = dir.listSync(recursive: true).whereType<File>().toList()
            ..sort(
                (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
          final rootPath = dir.path;
          final next = files.map((f) {
            final parentPath = f.parent.path;
            String folder = '';
            if (parentPath.length > rootPath.length &&
                parentPath.startsWith(rootPath)) {
              folder = parentPath
                  .substring(rootPath.length + 1)
                  .replaceAll('\\', '/');
            }
            return GalleryEntry(
              uri: f.path,
              name: f.path.split(Platform.pathSeparator).last,
              folder: folder,
            );
          }).toList();
          final validUris = next.map((e) => e.uri).toSet();
          if (mounted) {
            setState(() {
              _galleryEntries = next;
              _selectedGalleryUris.removeWhere((u) => !validUris.contains(u));
              if (_selectedGalleryUris.isEmpty && _gallerySelectionMode) {
                _gallerySelectionMode = false;
              }
              if (_selectedFolderFilter != null &&
                  !next.any((e) => e.folder == _selectedFolderFilter)) {
                _selectedFolderFilter = null;
              }
            });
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
          if (_thumbCache.length >= 180) {
            _thumbCache.remove(_thumbCache.keys.first);
          }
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

  void _prependGalleryEntry(String uri, String filename, String album) {
    if (uri.isEmpty || !mounted) return;
    String folder = '';
    if (album.length > _albumName.length && album.startsWith('$_albumName/')) {
      folder = album.substring(_albumName.length + 1);
    }
    setState(() {
      _galleryEntries = [
        GalleryEntry(uri: uri, name: filename, folder: folder),
        ..._galleryEntries.where((e) => e.uri != uri),
      ];
    });
  }

  Future<Uint8List?> _resolveBatchItemBytes(BatchItem item) async {
    if (item.resultBytes != null && item.resultBytes!.isNotEmpty) {
      return item.resultBytes;
    }
    final uri = item.savedUri;
    if (uri == null || uri.isEmpty) return null;
    final fromChannel = await _readGalleryImageBytes(uri);
    if (fromChannel != null && fromChannel.isNotEmpty) {
      return fromChannel;
    }
    try {
      final f = File(uri);
      if (await f.exists()) {
        final bytes = await f.readAsBytes();
        if (bytes.isNotEmpty) return bytes;
      }
    } catch (_) {}
    return null;
  }

  String _buildUniqueFilename(int index, String ext) {
    _saveFileSeq++;
    final now = DateTime.now();
    final y = now.year.toString();
    final mo = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    final h = now.hour.toString().padLeft(2, '0');
    final mi = now.minute.toString().padLeft(2, '0');
    final s = now.second.toString().padLeft(2, '0');
    final ms = now.millisecond.toString().padLeft(3, '0');
    final seq = _saveFileSeq.toString().padLeft(3, '0');
    final rand =
        _rng.nextInt(0x10000).toRadixString(16).padLeft(4, '0');
    return 'faceswap_$y$mo${d}_$h$mi${s}_${ms}_${seq}_${rand}_$index.$ext';
  }

  Future<File> _resolveUniqueFile(Directory dir, int index, String ext) async {
    for (int tries = 0; tries < 20; tries++) {
      final candidate = File('${dir.path}/${_buildUniqueFilename(index, ext)}');
      if (!await candidate.exists()) {
        return candidate;
      }
    }
    return File(
      '${dir.path}/faceswap_${DateTime.now().microsecondsSinceEpoch}_${_rng.nextInt(999999)}_$index.$ext',
    );
  }

  Future<String?> _saveImageToGallery(
    Uint8List bytes,
    int index, {
    String? albumOverride,
  }) async {
    final bool forceJpeg = _outputImageFormat == OutputImageFormat.jpg;
    final detected = _detectImageFormat(bytes);
    final format =
        forceJpeg ? const _ImageFormat('jpg', 'image/jpeg') : detected;
    final filename = _buildUniqueFilename(index, format.ext);
    final album = albumOverride ?? _effectiveSaveAlbum();

    try {
      final String? uri = await _galleryChannel.invokeMethod<String>('saveImage', {
        'bytes': bytes,
        'filename': filename,
        'mimeType': format.mime,
        'album': album,
        'forceJpeg': forceJpeg,
      });
      if (uri != null && uri.isNotEmpty) {
        _prependGalleryEntry(uri, filename, album);
      }
      return uri;
    } catch (_) {
      // Fallback nếu chạy ngoài Android hoặc kênh native chưa sẵn sàng
    }

    try {
      final dir = Directory('/storage/emulated/0/Pictures/$album');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final file = await _resolveUniqueFile(dir, index, format.ext);
      await file.writeAsBytes(bytes);
      final actualName = file.path.split(Platform.pathSeparator).last;
      _prependGalleryEntry(file.path, actualName, album);
      return file.path;
    } catch (_) {
      final fallbackDir = Directory('/storage/emulated/0/Download');
      if (!await fallbackDir.exists()) {
        await fallbackDir.create(recursive: true);
      }
      final file = await _resolveUniqueFile(fallbackDir, index, format.ext);
      await file.writeAsBytes(bytes);
      return file.path;
    }
  }

  String _targetCountLabel([int? count]) {
    final int c = count ?? _targets.length;
    return _maxBatchLimit > 0 ? '$c/$_maxBatchLimit' : '$c';
  }

  Future<void> _pickSourceFace() async {
    if (_isRunning) return;
    final bool useOriginal = _imageQualityMode == ImageQualityMode.original;
    final XFile? picked = await _picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: useOriginal ? null : 2048,
      maxHeight: useOriginal ? null : 2048,
      imageQuality: useOriginal ? null : 92,
    );
    if (picked != null) {
      setState(() {
        _sourceFace = File(picked.path);
        _selectedPresetId = null;
      });
      unawaited(_saveLocalPrefs());
    }
  }

  Future<void> _pickTargets({bool append = false}) async {
    if (_isRunning) return;
    final bool hasLimit = _maxBatchLimit > 0;
    final int? remainingSlots = hasLimit
        ? (append ? (_maxBatchLimit - _targets.length) : _maxBatchLimit)
        : null;
    if (remainingSlots != null && remainingSlots <= 0) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content:
                Text('Đã đạt tối đa $_maxBatchLimit ảnh trong danh sách'),
          ),
        );
      return;
    }

    final bool useOriginal = _imageQualityMode == ImageQualityMode.original;
    List<XFile> pickedList = [];
    if (remainingSlots == 1) {
      final XFile? single = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: useOriginal ? null : 2048,
        maxHeight: useOriginal ? null : 2048,
        imageQuality: useOriginal ? null : 92,
      );
      if (single != null) {
        pickedList = [single];
      }
    } else {
      pickedList = await _picker.pickMultiImage(
        limit: remainingSlots,
        maxWidth: useOriginal ? null : 2048,
        maxHeight: useOriginal ? null : 2048,
        imageQuality: useOriginal ? null : 92,
      );
    }

    if (pickedList.isEmpty || !mounted) return;
    if (append) {
      final existingPaths = _targets.map((e) => e.file.path).toSet();
      Iterable<XFile> filtered =
          pickedList.where((x) => !existingPaths.contains(x.path));
      if (remainingSlots != null) {
        filtered = filtered.take(remainingSlots);
      }
      final additions =
          filtered.map((x) => BatchItem(file: File(x.path))).toList();
      if (additions.isEmpty) return;
      setState(() {
        _targets = [..._targets, ...additions];
        _completedCount =
            _targets.where((item) => item.status == ItemStatus.done).length;
        _statusLog =
            'Đã thêm ${additions.length} ảnh (${_targetCountLabel()})';
      });
    } else {
      final Iterable<XFile> selected =
          hasLimit ? pickedList.take(_maxBatchLimit) : pickedList;
      setState(() {
        _targets = selected.map((x) => BatchItem(file: File(x.path))).toList();
        _completedCount = 0;
        _runTotalCount = 0;
        _runProcessedCount = 0;
        _itemDurationMs.clear();
        _statusLog = 'Đã chọn ${_targets.length} ảnh — sẵn sàng chạy';
      });
    }
  }

  void _removeTargetAt(int index) {
    if (_isRunning || index < 0 || index >= _targets.length) return;
    setState(() {
      _targets.removeAt(index);
      _completedCount =
          _targets.where((item) => item.status == ItemStatus.done).length;
      if (_targets.isEmpty) {
        _runTotalCount = 0;
        _runProcessedCount = 0;
        _itemDurationMs.clear();
        _statusLog = 'Sẵn sàng';
      } else {
        _statusLog = 'Còn ${_targetCountLabel()} ảnh — sẵn sàng chạy';
      }
    });
  }

  void _clearAllTargets() {
    if (_isRunning || _targets.isEmpty) return;
    setState(() {
      _targets = [];
      _completedCount = 0;
      _runTotalCount = 0;
      _runProcessedCount = 0;
      _itemDurationMs.clear();
      _statusLog = 'Sẵn sàng';
    });
  }

  String _formatEta() {
    if (_runTotalCount <= 0) return '';
    final int remainingInRun =
        (_runTotalCount - _runProcessedCount).clamp(0, _runTotalCount);
    if (remainingInRun == 0) return 'Sắp xong';
    if (_itemDurationMs.isEmpty) return 'Đang ước tính thời gian...';
    final int totalMs = _itemDurationMs.reduce((a, b) => a + b);
    final int avgMs = (totalMs / _itemDurationMs.length).round();
    final int activeWorkers =
        _concurrency.clamp(1, remainingInRun > 0 ? remainingInRun : 1);
    final int estSec = ((avgMs * remainingInRun) / activeWorkers / 1000)
        .round()
        .clamp(1, 36000);
    if (estSec < 60) {
      return 'Còn ~${estSec}s';
    }
    final int mins = estSec ~/ 60;
    final int secs = estSec % 60;
    return secs == 0 ? 'Còn ~${mins}p' : 'Còn ~${mins}p ${secs}s';
  }

  Future<void> _waitForSwapPageReady(InAppWebViewController ctrl) async {
    for (int k = 0; k < 40; k++) {
      if (!mounted) return;
      try {
        final dynamic ok = await ctrl
            .evaluateJavascript(
              source:
                  "Boolean(window.MYGLOBAL && window.MYGLOBAL.verify_axios && window.MYUtils && window.CryptoJS && window.crypto && window.crypto.subtle && typeof window.crypto.subtle.signx === 'function' && (document.querySelector('#sourceImage input[type=\"file\"]') || document.querySelectorAll('#faceswap input[type=\"file\"]').length >= 2))",
            )
            .timeout(const Duration(seconds: 4));
        if (ok == true) break;
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 250));
    }
    // Chờ Fingerprint2 (MYUtils.userFP) tính xong để tránh gửi fp rỗng gây HTTP 601/641/642 (page has expired)
    for (int k = 0; k < 24; k++) {
      if (!mounted) return;
      try {
        final dynamic fpOk = await ctrl
            .evaluateJavascript(
              source:
                  "Boolean(window.MYUtils && window.MYUtils.userFP && window.MYUtils.userFP !== '817ddfb1-ea6c-4e07-b37d-3aa9281e4fb7')",
            )
            .timeout(const Duration(seconds: 3));
        if (fpOk == true) break;
      } catch (_) {}
      await Future.delayed(const Duration(milliseconds: 250));
    }
    await Future.delayed(const Duration(milliseconds: 450));
  }

  Future<void> _loadFreshPage({bool hardReset = false}) async {
    if (_webController == null) return;

    // Xóa trạng thái task treo cũ trong localStorage (nếu có) trước khi tải lại
    try {
      await _webController!
          .evaluateJavascript(source: """
        (function() {
          try {
            Object.keys(localStorage).forEach(function(k) {
              if (k.includes('currentTaskStatus')) localStorage.removeItem(k);
            });
            window.__fsLastCreditConfirmAt = 0;
            window.__fsOldPageStamp = 1;
          } catch (_) {}
        })();
      """)
          .timeout(const Duration(seconds: 5));
    } catch (_) {}

    if (hardReset) {
      try {
        await _webController!
            .loadUrl(urlRequest: URLRequest(url: WebUri('about:blank')))
            .timeout(const Duration(seconds: 4));
        await Future.delayed(const Duration(milliseconds: 250));
      } catch (_) {}
    }

    _pageLoadCompleter = Completer<void>();
    try {
      await _webController!
          .loadUrl(urlRequest: URLRequest(url: WebUri(_targetUrl)))
          .timeout(const Duration(seconds: 10));
    } catch (_) {}

    try {
      await _pageLoadCompleter!.future.timeout(const Duration(seconds: 18));
    } catch (_) {
      // Hết timeout onLoadStop vẫn thử chờ DOM mount bên dưới
    }

    // Xác minh trang thật sự đã điều hướng mới (nếu vẫn còn stamp cũ thì ép reset qua about:blank)
    bool stillStale = false;
    try {
      final dynamic stamp = await _webController!
          .evaluateJavascript(source: "window.__fsOldPageStamp === 1")
          .timeout(const Duration(seconds: 3));
      stillStale = stamp == true;
    } catch (_) {}
    if (stillStale) {
      try {
        await _webController!
            .loadUrl(urlRequest: URLRequest(url: WebUri('about:blank')))
            .timeout(const Duration(seconds: 4));
        await Future.delayed(const Duration(milliseconds: 250));
        _pageLoadCompleter = Completer<void>();
        await _webController!
            .loadUrl(urlRequest: URLRequest(url: WebUri(_targetUrl)))
            .timeout(const Duration(seconds: 10));
        await _pageLoadCompleter!.future.timeout(const Duration(seconds: 18));
      } catch (_) {}
    }

    await _waitForSwapPageReady(_webController!);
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
      const vault = {
        activeKey: activeKey,
        activeToken: String(token || ''),
        activeUser: (token && u && typeof u === 'object' && Object.keys(u).length > 0) ? u : null,
        saved: list,
        updatedAt: Date.now()
      };
      return { active: active, saved: saved, vault: vault };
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
            if (decoded.containsKey('autoSwitchAccount')) {
              _autoSwitchAccount = decoded['autoSwitchAccount'] != false;
            }
          });
          unawaited(_saveLocalPrefs());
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
        'autoSwitchAccount': _autoSwitchAccount,
      });
      await _webController!.evaluateJavascript(
        source:
            "try { localStorage.setItem('$_prefsStorageKey', ${jsonEncode(payload)}); } catch (_) {}",
      );
    } catch (_) {}
  }

  _AccountSyncResult _applySyncPayload(
    Map<String, dynamic> payload, {
    bool persistVault = true,
    bool allowOverwriteEmpty = false,
  }) {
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
    if (persistVault && payload['vault'] is Map) {
      final vaultMap = Map<String, dynamic>.from(payload['vault'] as Map);
      final List incomingSaved =
          vaultMap['saved'] is List ? (vaultMap['saved'] as List) : const [];
      final List cachedSaved = (_accountsVaultCache?['saved'] is List)
          ? (_accountsVaultCache!['saved'] as List)
          : const [];
      final bool canWrite = allowOverwriteEmpty ||
          _vaultRestoredToWebView ||
          incomingSaved.isNotEmpty ||
          cachedSaved.isEmpty;
      if (canWrite) {
        unawaited(_saveAccountsVaultToDisk(vaultMap));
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

  Future<bool> _restoreAccountsVaultToWebView({
    InAppWebViewController? controller,
    Map<String, dynamic>? overrideVault,
    bool forceSwitchActive = false,
  }) async {
    final InAppWebViewController? activeCtrl = controller ?? _webController;
    if (activeCtrl == null) return false;
    final Map<String, dynamic>? vault =
        overrideVault ?? _accountsVaultCache ?? await _loadAccountsVaultFromDisk();
    if (vault == null) {
      _vaultRestoredToWebView = true;
      return false;
    }
    final List rawSaved =
        vault['saved'] is List ? List.from(vault['saved'] as List) : [];
    final String activeToken = (vault['activeToken'] ?? '').toString();
    if (rawSaved.isEmpty && activeToken.isEmpty) {
      _vaultRestoredToWebView = true;
      return false;
    }
    try {
      const String jsBody = _accountJsHelpers +
          r"""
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
            const curTs = Number(cur.updatedAt || 0) || 0;
            const incTs = Number(item.updatedAt || 0) || 0;
            if ((cur.expired && !item.expired) || incTs > curTs) {
              list[idx] = Object.assign({}, cur, item, { key: k, token: String(item.token) });
              changed = true;
            }
          }
        }
        if (changed) {
          writeSaved(list);
        }

        let token = (store && store.id_token) ||
          (window.CommonHistory && window.CommonHistory.getItem('id_token')) ||
          '';
        let user = (store && store.user && Object.keys(store.user).length > 0)
          ? store.user
          : ((window.CommonHistory && window.CommonHistory.getItem('user')) || {});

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
        return JSON.stringify(buildSyncResult(getStore(), token, user, list, claimList));
      """;
      final CallAsyncJavaScriptResult? res = await activeCtrl
          .callAsyncJavaScript(
            functionBody: jsBody,
            arguments: {
              'vaultData': vault,
              'forceSwitchActive': forceSwitchActive,
            },
          )
          .timeout(const Duration(seconds: 10));
      _vaultRestoredToWebView = true;
      if (mounted && res != null && res.error == null && res.value is String) {
        final decoded = jsonDecode(res.value as String);
        if (decoded is Map<String, dynamic>) {
          _applySyncPayload(decoded, persistVault: true);
          return true;
        }
      }
    } catch (_) {
      _vaultRestoredToWebView = true;
    }
    return false;
  }

  Future<Map<String, dynamic>> _exportBackupData() async {
    try {
      if (_webController != null) {
        await _refreshAccountState(verifyWithServer: false);
      }
      final vault =
          _accountsVaultCache ?? await _loadAccountsVaultFromDisk() ?? {};
      final now = DateTime.now();
      final ts =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
      final backupObj = <String, dynamic>{
        'format': 'faceswap_auto_backup_v1',
        'exportedAt': now.toUtc().toIso8601String(),
        'appVersion': '2.14',
        'prefs': _serializeLocalPrefsMap(),
        'accountsVault': {
          'activeKey': (vault['activeKey'] ?? '').toString(),
          'activeToken': (vault['activeToken'] ?? '').toString(),
          'activeUser': vault['activeUser'],
          'saved': vault['saved'] is List ? vault['saved'] : const [],
        },
      };
      final String jsonStr =
          const JsonEncoder.withIndent('  ').convert(backupObj);
      final String filename = 'faceswap_backup_$ts.json';
      final dynamic result = await _galleryChannel.invokeMethod<dynamic>(
        'exportBackupJson',
        {
          'filename': filename,
          'content': jsonStr,
        },
      );
      if (result == null || (result is Map && result['cancelled'] == true)) {
        return {'ok': false, 'cancelled': true, 'message': 'Đã hủy xuất sao lưu'};
      }
      final int accCount =
          vault['saved'] is List ? (vault['saved'] as List).length : 0;
      return {
        'ok': true,
        'message':
            'Đã sao lưu $accCount tài khoản và toàn bộ cài đặt ($filename)!',
      };
    } catch (e) {
      return {'ok': false, 'message': 'Lỗi xuất sao lưu: $e'};
    }
  }

  Future<Map<String, dynamic>> _importBackupData() async {
    if (_isRunning) {
      return {
        'ok': false,
        'message': 'Hãy dừng tiến trình ghép ảnh trước khi khôi phục sao lưu.',
      };
    }
    try {
      final String? raw =
          await _galleryChannel.invokeMethod<String>('importBackupJson');
      if (raw == null || raw.trim().isEmpty) {
        return {'ok': false, 'cancelled': true, 'message': 'Đã hủy chọn tệp'};
      }
      final dynamic decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return {'ok': false, 'message': 'Tệp sao lưu không hợp lệ'};
      }
      final map = Map<String, dynamic>.from(decoded);
      final rawPrefs = map['prefs'];
      final rawVault = map['accountsVault'];
      if (rawPrefs is! Map && rawVault is! Map) {
        return {
          'ok': false,
          'message': 'Tệp này không phải bản sao lưu của FaceSwap Auto.',
        };
      }

      if (rawPrefs is Map) {
        final p = Map<String, dynamic>.from(rawPrefs);
        if (mounted) {
          setState(() {
            if (p.containsKey('maxBatchLimit')) {
              final v = (p['maxBatchLimit'] as num?)?.toInt();
              if (v != null && v >= 0) _maxBatchLimit = v;
            }
            if (p.containsKey('concurrency')) {
              final v = (p['concurrency'] as num?)?.toInt();
              if (v != null && v >= 1) _concurrency = v.clamp(1, 2);
            }
            if (p.containsKey('imageQualityMode')) {
              _imageQualityMode =
                  (p['imageQualityMode'] ?? '').toString() == 'balanced'
                      ? ImageQualityMode.balanced
                      : ImageQualityMode.original;
            }
            if (p.containsKey('outputFormat')) {
              _outputImageFormat =
                  (p['outputFormat'] ?? '').toString() == 'original'
                      ? OutputImageFormat.original
                      : OutputImageFormat.jpg;
            }
            if (p.containsKey('autoRetry')) {
              _autoRetry = p['autoRetry'] != false;
            }
            if (p.containsKey('runInBackground')) {
              _runInBackground = p['runInBackground'] != false;
            }
            if (p.containsKey('keepScreenOn')) {
              _keepScreenOn = p['keepScreenOn'] != false;
            }
            if (p.containsKey('notifyOnDone')) {
              _notifyOnDone = p['notifyOnDone'] != false;
            }
            if (p.containsKey('folderMode')) {
              final modeName = (p['folderMode'] ?? '').toString();
              _folderMode = SaveFolderMode.values.firstWhere(
                (m) => m.name == modeName,
                orElse: () => SaveFolderMode.defaultRoot,
              );
            }
            if (p.containsKey('customFolderName')) {
              _customFolderName = (p['customFolderName'] ?? '').toString();
            }
            if (p.containsKey('autoUseCredits')) {
              _autoUseCredits = p['autoUseCredits'] == true;
            }
            if (p.containsKey('autoDailyCheckIn')) {
              _autoDailyCheckIn = p['autoDailyCheckIn'] != false;
            }
            if (p.containsKey('autoSwitchAccount')) {
              _autoSwitchAccount = p['autoSwitchAccount'] != false;
            }
            _prefsLoaded = true;
          });
        }
        await _saveLocalPrefs(force: true);
        await _saveAccountPrefs();
      }

      int restoredCount = 0;
      if (rawVault is Map) {
        final v = Map<String, dynamic>.from(rawVault);
        restoredCount = v['saved'] is List ? (v['saved'] as List).length : 0;
        await _saveAccountsVaultToDisk(v);
        _hydrateAccountsFromVaultCache(v);
        if (_webController != null) {
          final currentUrl = await _webController!.getUrl();
          if (currentUrl == null || !currentUrl.host.contains('aifaceswap.io')) {
            await _loadFreshPage();
          }
          await _restoreAccountsVaultToWebView(
            overrideVault: v,
            forceSwitchActive: true,
          );
          await _refreshAccountState(verifyWithServer: true);
        }
      }

      return {
        'ok': true,
        'message':
            'Đã khôi phục $restoredCount tài khoản và cài đặt thành công!',
        'sync': _AccountSyncResult(active: _account, saved: _savedAccounts),
      };
    } catch (e) {
      return {'ok': false, 'message': 'Lỗi khôi phục sao lưu: $e'};
    }
  }

  Future<_AccountSyncResult> _refreshAccountState({
    bool verifyWithServer = false,
    InAppWebViewController? controller,
  }) async {
    final InAppWebViewController? activeCtrl = controller ?? _webController;
    if (activeCtrl == null || _isRefreshingAccount) {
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
      final CallAsyncJavaScriptResult? res = await activeCtrl
          .callAsyncJavaScript(
            functionBody: jsBody,
            arguments: {'verifyWithServer': verifyWithServer},
          )
          .timeout(const Duration(seconds: 6));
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

  Future<void> _syncCreditsAfterSwap(InAppWebViewController ctrl) async {
    if (!_account.loggedIn) {
      _recordGuestSwapSuccess();
      return;
    }
    final int prevTotal = _account.totalCredits;
    bool verified = false;
    try {
      final res = await _refreshAccountState(
        verifyWithServer: true,
        controller: ctrl,
      ).timeout(const Duration(seconds: 4));
      verified = res.active.loggedIn;
    } catch (_) {}
    if (!mounted) return;
    // Nếu máy chủ xác thực bị timeout, trừ lạc quan 1 credit để giao diện cập nhật liên tục
    if (!verified && _account.totalCredits == prevTotal && prevTotal > 0) {
      final int nextFree =
          _account.freePoints > 0 ? _account.freePoints - 1 : _account.freePoints;
      final int nextPaid = _account.freePoints > 0
          ? _account.points
          : max(0, _account.points - 1);
      setState(() {
        _account = AccountInfo(
          key: _account.key,
          loggedIn: _account.loggedIn,
          name: _account.name,
          email: _account.email,
          planName: _account.planName,
          points: nextPaid,
          freePoints: nextFree,
          claimedPoints: _account.claimedPoints,
          claimedDays: _account.claimedDays,
          canClaimPoints: _account.canClaimPoints,
        );
        _savedAccounts = _savedAccounts.map((a) {
          if (a.key.isNotEmpty && a.key == _account.key) {
            return SavedAccountInfo(
              key: a.key,
              name: a.name,
              email: a.email,
              planName: a.planName,
              points: nextPaid,
              freePoints: nextFree,
              claimedPoints: a.claimedPoints,
              claimedDays: a.claimedDays,
              canClaimPoints: a.canClaimPoints,
              isActive: a.isActive,
              expired: a.expired,
            );
          }
          return a;
        }).toList();
      });
    }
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

  Future<Map<String, dynamic>> _switchSavedAccount(
    String targetKey, {
    bool allowWhileRunning = false,
  }) async {
    if (_isRunning && !allowWhileRunning) {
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
          _vaultRestoredToWebView = true;
          return _applySyncPayload(decoded, allowOverwriteEmpty: true);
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
      if (!_vaultRestoredToWebView) {
        await _restoreAccountsVaultToWebView();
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
    _vaultRestoredToWebView = true;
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
        guestFreeRemaining: _guestFreeRemaining,
        guestQuotaUsed: _guestQuotaUsed,
        guestQuotaLimit: _guestQuotaLimit,
        autoUseCredits: _autoUseCredits,
        autoDailyCheckIn: _autoDailyCheckIn,
        autoSwitchAccount: _autoSwitchAccount,
        isBatchRunning: _isRunning,
        onRefreshAccount: _refreshAccountState,
        onCheckAllCredits: _checkAllSavedAccountsCredits,
        onSwitchAccount: (key) => _switchSavedAccount(key),
        onRemoveAccount: _removeSavedAccount,
        onEmailLogin: _loginWithEmail,
        onGoogleLogin: () => _openWebLoginFlow(openModal: true),
        onAddGoogleAccount: _startAddGoogleAccount,
        onClaimCredits: _claimDailyCredits,
        onLogout: _logoutAccount,
        onExportBackup: _exportBackupData,
        onImportBackup: _importBackupData,
        onOpenWeb: () {
          setState(() {
            _isLoginWebMode = false;
            _showWebDebug = true;
          });
        },
        onToggleAutoCredits: (val) {
          setState(() => _autoUseCredits = val);
          unawaited(_saveAccountPrefs());
          unawaited(_saveLocalPrefs());
        },
        onToggleAutoDailyCheckIn: (val) {
          setState(() => _autoDailyCheckIn = val);
          unawaited(_saveAccountPrefs());
          unawaited(_saveLocalPrefs());
        },
        onToggleAutoSwitchAccount: (val) {
          setState(() => _autoSwitchAccount = val);
          unawaited(_saveAccountPrefs());
          unawaited(_saveLocalPrefs());
        },
      ),
    );
  }

  void _showBatchSettingsSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF161920),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _BatchSettingsBottomSheet(
        albumName: _albumName,
        maxBatchLimit: _maxBatchLimit,
        concurrency: _concurrency,
        imageQualityMode: _imageQualityMode,
        outputImageFormat: _outputImageFormat,
        autoRetry: _autoRetry,
        runInBackground: _runInBackground,
        keepScreenOn: _keepScreenOn,
        notifyOnDone: _notifyOnDone,
        folderMode: _folderMode,
        customFolderName: _customFolderName,
        sanitizeFolder: _sanitizeFolderName,
        onCheckBatteryExempt: _isIgnoringBatteryOptimizations,
        onRequestBatteryExempt: _requestIgnoreBatteryOptimizations,
        onExportBackup: _exportBackupData,
        onImportBackup: _importBackupData,
        onChanged: ({
          required int maxBatchLimit,
          required int concurrency,
          required ImageQualityMode imageQualityMode,
          required OutputImageFormat outputImageFormat,
          required bool autoRetry,
          required bool runInBackground,
          required bool keepScreenOn,
          required bool notifyOnDone,
          required SaveFolderMode folderMode,
          required String customFolderName,
        }) {
          setState(() {
            _maxBatchLimit = maxBatchLimit;
            _concurrency = concurrency;
            _imageQualityMode = imageQualityMode;
            _outputImageFormat = outputImageFormat;
            _autoRetry = autoRetry;
            _runInBackground = runInBackground;
            _keepScreenOn = keepScreenOn;
            _notifyOnDone = notifyOnDone;
            _folderMode = folderMode;
            _customFolderName = customFolderName;
          });
          if (_isRunning) {
            unawaited(_setKeepScreenOn(keepScreenOn));
            if (runInBackground) {
              unawaited(_startBackgroundService(
                title:
                    'FaceSwap Auto đang chạy ngầm ($_completedCount/${_targets.length})',
                body: _statusLog,
                done: _completedCount,
                total: _targets.length,
              ));
            } else {
              unawaited(_stopBackgroundService());
            }
          }
          unawaited(_saveLocalPrefs());
        },
      ),
    );
  }

  Future<bool> _tryAutoSwitchAccountForBatch(
    Set<String> exhaustedKeys, {
    required bool checkedAllOnce,
    required VoidCallback markCheckedAll,
  }) async {
    if (!_autoSwitchAccount || _savedAccounts.isEmpty || _webController == null) {
      return false;
    }
    if (_account.key.isNotEmpty) {
      exhaustedKeys.add(_account.key);
    }

    if (!checkedAllOnce) {
      markCheckedAll();
      if (mounted) {
        setState(() {
          _statusLog = 'Đang kiểm tra credits các tài khoản đã lưu...';
        });
      }
      await _checkAllSavedAccountsCredits();
      if (!mounted || !_isRunning) return false;
    }

    final List<SavedAccountInfo> candidates = _savedAccounts
        .where((acc) =>
            acc.key.isNotEmpty &&
            !acc.expired &&
            !exhaustedKeys.contains(acc.key))
        .toList()
      ..sort((a, b) {
        final int scoreA = a.totalCredits +
            (!a.claimedPoints && a.canClaimPoints > 0 ? a.canClaimPoints : 0);
        final int scoreB = b.totalCredits +
            (!b.claimedPoints && b.canClaimPoints > 0 ? b.canClaimPoints : 0);
        return scoreB.compareTo(scoreA);
      });

    for (final candidate in candidates) {
      if (!mounted || !_isRunning) return false;
      final int potentialCredits = candidate.totalCredits +
          (!candidate.claimedPoints && candidate.canClaimPoints > 0
              ? candidate.canClaimPoints
              : 0);
      if (potentialCredits <= 0) {
        exhaustedKeys.add(candidate.key);
        continue;
      }

      if (mounted) {
        setState(() {
          _statusLog =
              'Tài khoản hiện tại hết lượt — đang chuyển sang ${candidate.displayName}...';
        });
      }

      final sw = await _switchSavedAccount(
        candidate.key,
        allowWhileRunning: true,
      );
      if (!mounted || !_isRunning) return false;

      if (sw['ok'] != true) {
        exhaustedKeys.add(candidate.key);
        continue;
      }

      if (_autoDailyCheckIn &&
          !_account.claimedPoints &&
          _account.canClaimPoints > 0) {
        await _claimDailyCredits();
        if (!mounted || !_isRunning) return false;
      }

      if (_account.totalCredits > 0) {
        if (mounted) {
          setState(() {
            _statusLog =
                'Đã chuyển sang ${_account.displayName} (${_account.totalCredits} credits) — chạy tiếp...';
          });
        }
        return true;
      }

      exhaustedKeys.add(candidate.key);
    }

    return false;
  }

  Future<Map<String, dynamic>> _injectAndStartSwap({
    required String targetB64,
    required String targetName,
    required String targetMime,
    required String sourceB64,
    required String sourceName,
    required String sourceMime,
    required bool forceUploadSource,
    InAppWebViewController? controller,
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
          if (!sourceB64) {
            return JSON.stringify({ ok: false, code: 'NEED_SOURCE_REUPLOAD', message: 'Cần nạp lại ảnh khuôn mặt gốc' });
          }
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
        await sleep(150);
        startBtn.click();

        return JSON.stringify({ ok: true, prevUrl: prevUrl });
      } catch (err) {
        return JSON.stringify({ ok: false, code: 'JS_ERROR', message: String(err) });
      }
    """;

    final InAppWebViewController? activeCtrl = controller ?? _webController;
    if (activeCtrl == null) {
      return {
        'ok': false,
        'code': 'NO_CONTROLLER',
        'message': 'WebView chưa sẵn sàng'
      };
    }
    CallAsyncJavaScriptResult? res;
    try {
      res = await activeCtrl
          .callAsyncJavaScript(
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
          )
          .timeout(const Duration(seconds: 35));
    } on TimeoutException {
      return {
        'ok': false,
        'code': 'JS_TIMEOUT',
        'message': 'WebView không phản hồi khi nạp ảnh (timeout 35s)'
      };
    } catch (e) {
      return {
        'ok': false,
        'code': 'BRIDGE_EXCEPTION',
        'message': 'Lỗi gọi WebView: $e'
      };
    }

    if (res == null) {
      return {
        'ok': false,
        'code': 'NULL_RESULT',
        'message': 'WebView không phản hồi'
      };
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
    InAppWebViewController? controller,
  }) async {
    final InAppWebViewController? activeCtrl = controller ?? _webController;
    if (activeCtrl == null) {
      return {'status': 'RUNNING', 'progress': ''};
    }
    final String safePrevUrl = jsonEncode(prevUrl);
    final String safeAutoConfirm = autoConfirmCredits ? 'true' : 'false';
    dynamic raw;
    try {
      raw = await activeCtrl
          .evaluateJavascript(source: """
      (function() {
        const prevUrl = $safePrevUrl;
        const autoConfirmCredits = $safeAutoConfirm;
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
              const now = Date.now();
              if (!window.__fsLastCreditConfirmAt || now - window.__fsLastCreditConfirmAt > 4000) {
                window.__fsLastCreditConfirmAt = now;
                confirmBtn.click();
              }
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
          const transient = classifyTransient(combined);
          if (transient) {
            // Không bấm OK trên popup PAGE_EXPIRED vì site sẽ gọi window.location.reload() nền,
            // dễ đụng độ với _loadFreshPage() của chúng ta gây "Request aborted" ở ảnh kế tiếp.
            if (confirmBtn && transient !== 'PAGE_EXPIRED') confirmBtn.click();
            return JSON.stringify({ status: transient, message: combined });
          }
          return JSON.stringify({ status: 'SWAL', message: combined });
        }

        // 2. Kiểm tra tất cả thông báo nổi của ElementPlus (error + warning + info)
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
            return JSON.stringify({ status: transient, message: msg });
          }
          if (lowerMsg.includes('insufficient') || lowerMsg.includes('out of credit')) {
            toastEl.remove();
            return JSON.stringify({ status: 'OUT_OF_CREDITS', message: msg });
          }
          if (lowerMsg.includes('sign in') || lowerMsg.includes('please login')) {
            toastEl.remove();
            return JSON.stringify({ status: 'NEED_LOGIN', message: msg });
          }
          if (isErrOrWarn) {
            toastEl.remove();
            return JSON.stringify({ status: 'ERROR', message: msg });
          }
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
    """)
          .timeout(const Duration(seconds: 10));
    } on TimeoutException {
      return {'status': 'POLL_TIMEOUT', 'progress': ''};
    } catch (_) {
      return {'status': 'RUNNING', 'progress': ''};
    }

    if (raw is String) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) return decoded;
      } catch (_) {}
    }
    return {'status': 'RUNNING', 'progress': ''};
  }

  Future<void> _startBatchAutomation({bool retryErrorsOnly = false}) async {
    if (_sourceFace == null ||
        _targets.isEmpty ||
        _webController == null ||
        _isRunning) {
      return;
    }

    final List<int> indicesToRun = [];
    if (retryErrorsOnly) {
      for (int i = 0; i < _targets.length; i++) {
        if (_targets[i].status == ItemStatus.error) {
          indicesToRun.add(i);
        }
      }
      if (indicesToRun.isEmpty) return;
      setState(() {
        for (final idx in indicesToRun) {
          _targets[idx].status = ItemStatus.waiting;
          _targets[idx].errorMessage = null;
        }
        _completedCount =
            _targets.where((item) => item.status == ItemStatus.done).length;
      });
    } else {
      // Nếu tất cả ảnh đã xong thì reset để chạy lại từ đầu; ngược lại chỉ chạy các ảnh chưa xong/lỗi
      final bool allDone =
          _targets.every((item) => item.status == ItemStatus.done);
      if (allDone) {
        setState(() {
          for (final item in _targets) {
            item.status = ItemStatus.waiting;
            item.resultBytes = null;
            item.savedUri = null;
            item.errorMessage = null;
          }
          _completedCount = 0;
        });
      } else {
        setState(() {
          for (final item in _targets) {
            if (item.status == ItemStatus.error ||
                item.status == ItemStatus.processing) {
              item.status = ItemStatus.waiting;
              item.errorMessage = null;
            }
          }
          _completedCount =
              _targets.where((item) => item.status == ItemStatus.done).length;
        });
      }
      for (int i = 0; i < _targets.length; i++) {
        if (_targets[i].status != ItemStatus.done) {
          indicesToRun.add(i);
        }
      }
    }

    if (indicesToRun.isEmpty) return;

    setState(() {
      _isRunning = true;
      _hitNeedLogin = false;
      _runTotalCount = indicesToRun.length;
      _runProcessedCount = 0;
      _itemDurationMs.clear();
      _statusLog = 'Đang chuẩn bị ảnh khuôn mặt gốc...';
    });

    if (_keepScreenOn) {
      unawaited(_setKeepScreenOn(true));
    }
    if (_runInBackground) {
      unawaited(_startBackgroundService(
        title: 'FaceSwap Auto đang chạy ngầm ($_completedCount/${_targets.length})',
        body: 'Đang chuẩn bị ghép ${indicesToRun.length} ảnh...',
        done: _completedCount,
        total: _targets.length,
      ));
    }

    bool hitLimitOrAuth = false;
    bool wasCancelledByUser = false;
    int runSucceeded = 0;
    int runFailed = 0;
    final Set<String> exhaustedAccountKeys = {};
    bool checkedAllAccountsOnce = false;
    final List<Future<void>> pendingSaves = [];

    Future<_PreparedTarget> prepareTarget(File file) async {
      final Uint8List bytes = await file.readAsBytes();
      final _ImageFormat fmt = _detectImageFormat(bytes);
      return _PreparedTarget(base64Encode(bytes), fmt);
    }

    Future<void> downloadAndSaveResult({
      required int itemIdx,
      required String resultImgUrl,
      required DateTime itemStart,
    }) async {
      String? downloadError;
      for (int dlTry = 0; dlTry < 2; dlTry++) {
        try {
          final response = await http.get(
            Uri.parse(resultImgUrl),
            headers: const {
              'Referer': _targetUrl,
              'User-Agent': _mobileUserAgent,
            },
          ).timeout(const Duration(seconds: 30));

          if (response.statusCode == 200 && response.bodyBytes.isNotEmpty) {
            final bytes = response.bodyBytes;
            final savedUri = await _saveImageToGallery(bytes, itemIdx + 1);
            if (!mounted) return;
            runSucceeded++;
            _itemDurationMs
                .add(DateTime.now().difference(itemStart).inMilliseconds);
            setState(() {
              // Giải phóng ảnh gốc khỏi RAM nếu đã lưu thành công vào thư viện
              _targets[itemIdx].savedUri = savedUri;
              _targets[itemIdx].resultBytes =
                  (savedUri != null && savedUri.isNotEmpty) ? null : bytes;
              _targets[itemIdx].status = ItemStatus.done;
              _targets[itemIdx].errorMessage = null;
              _completedCount = _targets
                  .where((item) => item.status == ItemStatus.done)
                  .length;
              _runProcessedCount++;
            });
            if (savedUri != null && savedUri.isNotEmpty) {
              unawaited(_ensureThumbnail(savedUri));
            }
            if (_runInBackground) {
              unawaited(_updateBackgroundService(
                title:
                    'FaceSwap Auto đang chạy ngầm ($_completedCount/${_targets.length})',
                body: 'Đã lưu ảnh #${itemIdx + 1} ($_completedCount/${_targets.length})',
                done: _completedCount,
                total: _targets.length,
              ));
            }
            return;
          } else {
            downloadError =
                'Tải ảnh kết quả thất bại (HTTP ${response.statusCode})';
          }
        } catch (e) {
          downloadError = 'Lỗi tải ảnh kết quả: $e';
        }
        if (dlTry == 0) {
          await Future.delayed(const Duration(seconds: 2));
        }
      }

      if (!mounted) return;
      runFailed++;
      setState(() {
        _targets[itemIdx].status = ItemStatus.error;
        _targets[itemIdx].errorMessage =
            downloadError ?? 'Tải ảnh kết quả thất bại';
        _runProcessedCount++;
      });
    }

    String? limitMessage;

    try {
      final Uint8List sourceBytes = await _sourceFace!.readAsBytes();
      final _ImageFormat sourceFmt = _detectImageFormat(sourceBytes);
      final String sourceBase64 = base64Encode(sourceBytes);
      final int maxRetries = _autoRetry ? 3 : 0;
      final int workerCount =
          _concurrency.clamp(1, min(2, indicesToRun.length));

      bool isPermanentImageError(String msg) {
        final l = msg.toLowerCase();
        return l.contains('no face') ||
            l.contains('face not') ||
            l.contains('cannot detect') ||
            l.contains('nsfw') ||
            l.contains('porn') ||
            l.contains('illegal') ||
            l.contains('violat') ||
            l.contains('inappropriate');
      }

      // Cơ chế thông minh chống "request repeated":
      // - Giãn cách thích ứng + jitter ngẫu nhiên giữa các lần bấm Start
      // - Gặp request repeated/overloaded: tăng giãn cách + đẩy cooldown chung
      // - Nếu đang chạy 2 luồng mà gặp >= 2 lần request repeated: tự hạ về 1 luồng ổn định
      // - Sau 2 ảnh thành công sạch liên tiếp: giảm dần giãn cách về mức cơ bản
      final int baseGapMs = workerCount > 1 ? 5500 : 3000;
      int adaptiveGapMs = baseGapMs;
      int repeatedHits = 0;
      int cleanStreak = 0;
      bool downshiftedToSingle = false;

      Future<void> submitChain = Future<void>.value();
      DateTime? lastSubmitAt;
      DateTime? submitCooldownUntil;
      Future<T?> runInSubmitSlot<T>(Future<T> Function() fn) {
        final Completer<T?> out = Completer<T?>();
        submitChain = submitChain.then((_) async {
          if (!mounted || !_isRunning || hitLimitOrAuth) {
            out.complete(null);
            return;
          }
          final DateTime now = DateTime.now();
          final int jitterMs =
              lastSubmitAt != null ? (600 + _rng.nextInt(1200)) : 0;
          final int requiredGap = adaptiveGapMs + jitterMs;
          int waitMs = 0;
          if (lastSubmitAt != null) {
            final int elapsed = now.difference(lastSubmitAt!).inMilliseconds;
            if (elapsed < requiredGap) waitMs = max(waitMs, requiredGap - elapsed);
          }
          if (submitCooldownUntil != null &&
              submitCooldownUntil!.isAfter(now)) {
            waitMs = max(
                waitMs, submitCooldownUntil!.difference(now).inMilliseconds);
          }
          while (waitMs > 0 && mounted && _isRunning && !hitLimitOrAuth) {
            final int step = min(waitMs, 400);
            await Future.delayed(Duration(milliseconds: step));
            waitMs -= step;
          }
          if (!mounted || !_isRunning || hitLimitOrAuth) {
            out.complete(null);
            return;
          }
          try {
            final T res = await fn();
            lastSubmitAt = DateTime.now();
            out.complete(res);
          } catch (e, st) {
            out.completeError(e, st);
          }
        });
        return out.future;
      }

      Future<bool>? sharedSwitchFuture;
      Future<bool> trySharedAccountSwitch() {
        sharedSwitchFuture ??= _tryAutoSwitchAccountForBatch(
          exhaustedAccountKeys,
          checkedAllOnce: checkedAllAccountsOnce,
          markCheckedAll: () => checkedAllAccountsOnce = true,
        ).whenComplete(() {
          sharedSwitchFuture = null;
        });
        return sharedSwitchFuture!;
      }

      // Tạo danh sách các luồng WebView thật gắn trong Stack (tối đa 2 luồng)
      final List<Future<void> Function({bool hardReset})> workerLoaders = [
        _loadFreshPage
      ];
      final List<InAppWebViewController> workerControllers = [_webController!];

      final int neededExtra = workerCount - 1;
      if (neededExtra > 0 && mounted) {
        _extraControllers.clear();
        _extraCreatedCompleters.clear();
        _extraLoadCompleters.clear();
        for (int w = 1; w <= neededExtra; w++) {
          _extraCreatedCompleters[w] = Completer<InAppWebViewController>();
        }
        setState(() {
          _extraWorkerCount = neededExtra;
        });

        for (int w = 1; w <= neededExtra; w++) {
          try {
            final InAppWebViewController ctrl = await _extraCreatedCompleters[w]!
                .future
                .timeout(const Duration(seconds: 12));
            final int slot = w;
            workerControllers.add(ctrl);
            workerLoaders.add(({bool hardReset = false}) async {
              try {
                await ctrl
                    .evaluateJavascript(source: """
                  (function() {
                    try {
                      Object.keys(localStorage).forEach(function(k) {
                        if (k.includes('currentTaskStatus')) localStorage.removeItem(k);
                      });
                      window.__fsLastCreditConfirmAt = 0;
                      window.__fsOldPageStamp = 1;
                    } catch (_) {}
                  })();
                """)
                    .timeout(const Duration(seconds: 4));
              } catch (_) {}

              if (hardReset) {
                try {
                  await ctrl
                      .loadUrl(
                          urlRequest: URLRequest(url: WebUri('about:blank')))
                      .timeout(const Duration(seconds: 4));
                  await Future.delayed(const Duration(milliseconds: 250));
                } catch (_) {}
              }

              final Completer<void> loadDone = Completer<void>();
              _extraLoadCompleters[slot] = loadDone;
              try {
                await ctrl
                    .loadUrl(urlRequest: URLRequest(url: WebUri(_targetUrl)))
                    .timeout(const Duration(seconds: 10));
              } catch (_) {}
              try {
                await loadDone.future.timeout(const Duration(seconds: 18));
              } catch (_) {}

              bool stillStale = false;
              try {
                final dynamic stamp = await ctrl
                    .evaluateJavascript(source: "window.__fsOldPageStamp === 1")
                    .timeout(const Duration(seconds: 3));
                stillStale = stamp == true;
              } catch (_) {}
              if (stillStale) {
                try {
                  await ctrl
                      .loadUrl(
                          urlRequest: URLRequest(url: WebUri('about:blank')))
                      .timeout(const Duration(seconds: 4));
                  await Future.delayed(const Duration(milliseconds: 250));
                  final Completer<void> retryDone = Completer<void>();
                  _extraLoadCompleters[slot] = retryDone;
                  await ctrl
                      .loadUrl(urlRequest: URLRequest(url: WebUri(_targetUrl)))
                      .timeout(const Duration(seconds: 10));
                  await retryDone.future.timeout(const Duration(seconds: 18));
                } catch (_) {}
              }

              await _waitForSwapPageReady(ctrl);
            });
          } catch (_) {
            // Nếu máy yếu không tạo kịp WebView phụ thì vẫn chạy tiếp với các luồng đã tạo
          }
        }
      }

      final List<_QueuedSwapTask> taskQueue = [
        for (final idx in indicesToRun)
          _QueuedSwapTask(idx: idx, readyAt: DateTime.fromMillisecondsSinceEpoch(0)),
      ];
      for (final idx in indicesToRun) {
        _targets[idx].retryCount = 0;
      }
      final Set<int> activeItems = {};
      final Set<String> claimedResultUrls = {};

      void updateActiveStatus(String fallbackMsg) {
        if (!mounted) return;
        String msg;
        if (activeItems.length > 1) {
          final sorted = activeItems.toList()..sort();
          final nums = sorted.map((n) => '#${n + 1}').join(', ');
          msg = 'Đang xử lý song song ${activeItems.length} ảnh ($nums)...';
        } else {
          msg = fallbackMsg;
        }
        setState(() {
          _statusLog = msg;
        });
        if (_runInBackground) {
          unawaited(_updateBackgroundService(
            title: 'FaceSwap Auto đang chạy ngầm ($_completedCount/${_targets.length})',
            body: msg,
            done: _completedCount,
            total: _targets.length,
          ));
        }
      }

      Future<void> runWorker(int workerIdx) async {
        final InAppWebViewController ctrl = workerControllers[workerIdx];
        final Future<void> Function({bool hardReset}) reloadWorkerPage =
            workerLoaders[workerIdx];
        bool workerNeedReload = true;
        bool workerNeedHardReset = false;
        bool workerNeedSource = true;

        while (mounted && _isRunning && !hitLimitOrAuth) {
          if (workerIdx > 0 && downshiftedToSingle) break;
          if (taskQueue.isEmpty) break;

          // Lấy ảnh đầu tiên đã hết thời gian chờ (ưu tiên ảnh chưa chạy, ảnh hoãn nằm cuối hàng đợi)
          final DateTime nowDt = DateTime.now();
          int readyPos = -1;
          for (int k = 0; k < taskQueue.length; k++) {
            if (!taskQueue[k].readyAt.isAfter(nowDt)) {
              readyPos = k;
              break;
            }
          }
          if (readyPos < 0) {
            _QueuedSwapTask earliest = taskQueue.first;
            for (final t in taskQueue) {
              if (t.readyAt.isBefore(earliest.readyAt)) earliest = t;
            }
            final int remMs =
                max(0, earliest.readyAt.difference(nowDt).inMilliseconds);
            if (activeItems.isEmpty && mounted) {
              final int remSec = max(1, (remMs / 1000).ceil());
              setState(() {
                _statusLog =
                    'Đang chờ ${remSec}s trước khi quay lại thử ảnh #${earliest.idx + 1}...';
              });
            }
            await Future.delayed(Duration(milliseconds: min(400, max(100, remMs))));
            continue;
          }

          final _QueuedSwapTask task = taskQueue.removeAt(readyPos);
          final int i = task.idx;
          final DateTime itemStart = DateTime.now();
          final int totalRetriesSoFar = task.retries + task.expiredRetries;
          final bool isRetryPass = totalRetriesSoFar > 0;
          final String labelPrefix = totalRetriesSoFar > 0
              ? 'Quay lại thử ảnh ${i + 1}/${_targets.length} (lần ${totalRetriesSoFar + 1})'
              : 'ảnh ${i + 1}/${_targets.length}';

          bool itemDispatched = false;
          bool shouldRetry = false;
          bool instantRequeue = false;
          bool freeExpiredRetry = false;
          int customDelaySec = 0;
          String? attemptError;

          activeItems.add(i);
          if (mounted) {
            setState(() {
              _targets[i].status = ItemStatus.processing;
              _targets[i].errorMessage = null;
              _targets[i].retryCount = totalRetriesSoFar;
            });
          }
          updateActiveStatus(totalRetriesSoFar > 0
              ? 'Đang ${labelPrefix.toLowerCase()}...'
              : 'Đang chuẩn bị ảnh ${i + 1}/${_targets.length}...');

          try {
            if (workerNeedReload) {
              updateActiveStatus(
                  'Đang tải trang aifaceswap.io cho $labelPrefix...');
              await reloadWorkerPage(hardReset: isRetryPass || workerNeedHardReset);
              if (mounted && _isRunning && !hitLimitOrAuth) {
                workerNeedReload = false;
                workerNeedHardReset = false;
                workerNeedSource = true;
              }
            }

            if (mounted && _isRunning && !hitLimitOrAuth) {
              final _PreparedTarget prepared =
                  await prepareTarget(_targets[i].file);
              if (mounted && _isRunning && !hitLimitOrAuth) {
                updateActiveStatus('Đang nạp $labelPrefix lên web...');

                final int tsNow = DateTime.now().millisecondsSinceEpoch;
                final Map<String, dynamic>? startRes =
                    await runInSubmitSlot<Map<String, dynamic>>(
                  () => _injectAndStartSwap(
                    targetB64: prepared.base64,
                    targetName: 'target_${i}_$tsNow.${prepared.fmt.ext}',
                    targetMime: prepared.fmt.mime,
                    sourceB64: workerNeedSource ? sourceBase64 : '',
                    sourceName: 'source_$tsNow.${sourceFmt.ext}',
                    sourceMime: sourceFmt.mime,
                    forceUploadSource: workerNeedSource,
                    controller: ctrl,
                  ),
                );

                if (startRes != null &&
                    mounted &&
                    _isRunning &&
                    !hitLimitOrAuth) {
                  if (startRes['ok'] != true) {
                    final String errCode =
                        (startRes['code'] ?? 'ERR').toString();
                    if (errCode == 'NEED_SOURCE_REUPLOAD' &&
                        !workerNeedSource) {
                      workerNeedSource = true;
                      instantRequeue = true;
                    } else {
                      attemptError =
                          '$errCode: ${startRes['message'] ?? 'Không rõ lỗi'}';
                      workerNeedReload = true;
                      workerNeedHardReset = true;
                      shouldRetry = true;
                      customDelaySec = 5;
                    }
                  } else {
                    workerNeedSource = false;
                    final String prevUrl =
                        (startRes['prevUrl'] ?? '').toString();
                    updateActiveStatus('AI đang xử lý $labelPrefix...');

                    String? resultImgUrl;
                    String? pollError;
                    bool sawTransition = prevUrl.isEmpty;
                    int consecutiveTimeouts = 0;

                    for (int sec = 0; sec < 120; sec++) {
                      await Future.delayed(const Duration(seconds: 1));
                      if (!mounted || !_isRunning || hitLimitOrAuth) {
                        if (!hitLimitOrAuth) wasCancelledByUser = true;
                        break;
                      }
                      if (_runInBackground && sec > 0 && sec % 8 == 0) {
                        unawaited(ctrl.resumeTimers().catchError((_) {}));
                      }

                      final Map<String, dynamic> poll = await _pollSwapStatus(
                        prevUrl,
                        autoConfirmCredits: _autoUseCredits,
                        controller: ctrl,
                      );
                      final String status =
                          (poll['status'] ?? 'RUNNING').toString();

                      if (status == 'POLL_TIMEOUT') {
                        consecutiveTimeouts++;
                        if (consecutiveTimeouts >= 3) {
                          pollError = 'WebView tạm không phản hồi';
                          workerNeedReload = true;
                          workerNeedHardReset = true;
                          workerNeedSource = true;
                          shouldRetry = true;
                          customDelaySec = 5;
                          break;
                        }
                        continue;
                      }
                      consecutiveTimeouts = 0;

                      if (status == 'NEED_LOGIN' ||
                          status == 'OUT_OF_CREDITS') {
                        final bool switched = await trySharedAccountSwitch();
                        if (!mounted || !_isRunning) {
                          wasCancelledByUser = true;
                          break;
                        }
                        if (switched) {
                          workerNeedReload = true;
                          workerNeedHardReset = true;
                          workerNeedSource = true;
                          instantRequeue = true;
                          break;
                        }

                        if (status == 'NEED_LOGIN') {
                          pollError =
                              'Hết lượt khách miễn phí. Hãy đăng nhập tài khoản ngay trong app để tiếp tục.';
                          _markGuestQuotaExhausted();
                          if (mounted) {
                            setState(() => _hitNeedLogin = true);
                          }
                        } else {
                          pollError =
                              _autoSwitchAccount && _savedAccounts.length > 1
                                  ? 'Tất cả tài khoản đã lưu đều hết credits.'
                                  : 'Tài khoản đã hết credits. Mở mục Tài khoản ở góc trên để nhận điểm hằng ngày hoặc nạp thêm.';
                          if (mounted) {
                            setState(() => _hitNeedLogin = false);
                          }
                          unawaited(_refreshAccountState(
                              verifyWithServer: true, controller: ctrl));
                        }
                        hitLimitOrAuth = true;
                        limitMessage = pollError;
                        break;
                      } else if (status == 'CREDIT_CONFIRM') {
                        pollError =
                            'Đã hết lượt miễn phí hôm nay. Bật "Tự động dùng Credits" trong mục Tài khoản để chạy tiếp bằng điểm của bạn.';
                        hitLimitOrAuth = true;
                        limitMessage = pollError;
                        break;
                      } else if (status == 'PAGE_EXPIRED') {
                        pollError = 'Phiên trang đã hết hạn (page has expired)';
                        workerNeedReload = true;
                        workerNeedHardReset = true;
                        workerNeedSource = true;
                        shouldRetry = true;
                        customDelaySec = 4;
                        if (task.expiredRetries < 2) {
                          freeExpiredRetry = true;
                        }
                        break;
                      } else if (status == 'REQUEST_REPEATED' ||
                          status == 'OVERLOADED') {
                        repeatedHits++;
                        cleanStreak = 0;
                        adaptiveGapMs = min(16000, adaptiveGapMs + 3000);
                        submitCooldownUntil = DateTime.now()
                            .add(Duration(milliseconds: adaptiveGapMs + 1500));
                        if (workerCount > 1 &&
                            repeatedHits >= 2 &&
                            !downshiftedToSingle) {
                          downshiftedToSingle = true;
                          pollError =
                              'Web đang giới hạn tần suất (request repeated) — tự hạ về 1 luồng ổn định';
                        } else {
                          pollError =
                              'Web tạm bận (${poll['message'] ?? 'request repeated'})';
                        }
                        workerNeedReload = true;
                        workerNeedHardReset = true;
                        workerNeedSource = true;
                        shouldRetry = true;
                        customDelaySec =
                            max(8, (adaptiveGapMs / 1000).round() + 2);
                        break;
                      } else if (status == 'SWAL' || status == 'ERROR') {
                        pollError =
                            (poll['message'] ?? 'Lỗi từ trang web').toString();
                        workerNeedReload = true;
                        workerNeedHardReset = true;
                        if (!isPermanentImageError(pollError)) {
                          shouldRetry = true;
                          customDelaySec = 6;
                        }
                        break;
                      } else if (status == 'RESULT_VISIBLE') {
                        final String foundUrl = (poll['url'] ?? '').toString();
                        final bool isNew = poll['isNew'] == true;
                        if (foundUrl.isNotEmpty &&
                            (isNew || sawTransition) &&
                            !claimedResultUrls.contains(foundUrl)) {
                          claimedResultUrls.add(foundUrl);
                          resultImgUrl = foundUrl;
                          break;
                        }
                      } else {
                        if (poll['wrapperVisible'] == false) {
                          sawTransition = true;
                        }
                        final String progress =
                            (poll['progress'] ?? '').toString();
                        if (progress.isNotEmpty &&
                            activeItems.length <= 1 &&
                            mounted) {
                          setState(() => _statusLog =
                              'Ảnh ${i + 1}/${_targets.length}: $progress');
                        }
                      }
                    }

                    if (!wasCancelledByUser &&
                        mounted &&
                        _isRunning &&
                        !hitLimitOrAuth) {
                      if (resultImgUrl != null) {
                        cleanStreak++;
                        if (cleanStreak >= 2 && adaptiveGapMs > baseGapMs) {
                          adaptiveGapMs = max(baseGapMs, adaptiveGapMs - 1500);
                          cleanStreak = 0;
                        }
                        // Trừ / đồng bộ credits (hoặc lượt miễn phí khách) ngay sau mỗi ảnh thành công trước khi reload
                        await _syncCreditsAfterSwap(ctrl);
                        // aifaceswap.io dùng token/Turnstile 1 lần — luôn tải lại trang cho ảnh kế tiếp
                        workerNeedReload = true;
                        workerNeedSource = true;
                        _targets[i].retryCount = 0;
                        final Future<void> saveTask = downloadAndSaveResult(
                          itemIdx: i,
                          resultImgUrl: resultImgUrl,
                          itemStart: itemStart,
                        );
                        pendingSaves.add(saveTask);
                        itemDispatched = true;
                      } else if (pollError != null) {
                        attemptError = pollError;
                      } else if (!instantRequeue) {
                        attemptError =
                            'Quá thời gian chờ (120s) ở ảnh ${i + 1}';
                        workerNeedReload = true;
                        workerNeedHardReset = true;
                        shouldRetry = true;
                        customDelaySec = 6;
                      }
                    } else if (hitLimitOrAuth) {
                      attemptError = pollError ?? limitMessage;
                    }
                  }
                }
              }
            }
          } catch (e) {
            if (mounted && _isRunning && !hitLimitOrAuth) {
              attemptError = 'Lỗi ngoại lệ: $e';
              workerNeedReload = true;
              workerNeedHardReset = true;
              shouldRetry = true;
              customDelaySec = 6;
            }
          }

          activeItems.remove(i);

          if (wasCancelledByUser || !mounted || !_isRunning) {
            wasCancelledByUser = true;
            if (mounted &&
                !itemDispatched &&
                _targets[i].status == ItemStatus.processing) {
              setState(() {
                _targets[i].status = ItemStatus.waiting;
              });
            }
            break;
          }

          if (itemDispatched) {
            continue;
          }

          if (instantRequeue && !hitLimitOrAuth) {
            if (mounted) {
              setState(() => _targets[i].status = ItemStatus.waiting);
            }
            taskQueue.insert(
              0,
              _QueuedSwapTask(
                idx: task.idx,
                retries: task.retries,
                expiredRetries: task.expiredRetries,
                readyAt: DateTime.fromMillisecondsSinceEpoch(0),
              ),
            );
            continue;
          }

          // Cơ chế hoãn xoay vòng (Deferred Round-Robin):
          // Không đứng thử đi thử lại 1 ảnh — đưa ảnh về cuối hàng đợi kèm thời gian nghỉ và chạy ngay ảnh tiếp theo!
          final bool canRequeue = !hitLimitOrAuth &&
              shouldRetry &&
              (freeExpiredRetry || task.retries < maxRetries);

          if (canRequeue) {
            final int nextRetries =
                freeExpiredRetry ? task.retries : task.retries + 1;
            final int nextExpired =
                freeExpiredRetry ? task.expiredRetries + 1 : task.expiredRetries;
            final int delaySec =
                customDelaySec > 0 ? customDelaySec : (nextRetries <= 1 ? 6 : 10);
            final DateTime nowRequeue = DateTime.now();
            taskQueue.add(_QueuedSwapTask(
              idx: i,
              retries: nextRetries,
              expiredRetries: nextExpired,
              readyAt: nowRequeue.add(Duration(seconds: delaySec)),
            ));
            if (mounted) {
              setState(() {
                _targets[i].status = ItemStatus.waiting;
                _targets[i].retryCount = nextRetries + nextExpired;
                _targets[i].errorMessage = attemptError;
              });
            }
            final bool hasOtherReady = taskQueue
                .any((t) => t.idx != i && !t.readyAt.isAfter(nowRequeue));
            updateActiveStatus(hasOtherReady
                ? 'Ảnh #${i + 1} tạm lỗi (${attemptError ?? 'web bận'}) — chuyển qua ảnh tiếp theo, sẽ quay lại thử sau ~${delaySec}s...'
                : 'Ảnh #${i + 1} tạm lỗi (${attemptError ?? 'web bận'}) — sẽ thử lại sau ~${delaySec}s...');
            continue;
          }

          if (hitLimitOrAuth && attemptError == null) {
            if (mounted) {
              setState(() => _targets[i].status = ItemStatus.waiting);
            }
          } else {
            runFailed++;
            if (mounted) {
              setState(() {
                _targets[i].status = ItemStatus.error;
                _targets[i].errorMessage =
                    attemptError ?? 'Lỗi không rõ nguyên nhân';
                if (!hitLimitOrAuth) {
                  _runProcessedCount++;
                }
              });
            }
          }
          if (hitLimitOrAuth) break;
        }
      }

      if (mounted) {
        setState(() {
          _statusLog = workerControllers.length > 1
              ? 'Khởi chạy ${workerControllers.length} luồng xử lý song song cho ${indicesToRun.length} ảnh...'
              : 'Bắt đầu xử lý ${indicesToRun.length} ảnh...';
        });
      }

      await Future.wait([
        for (int w = 0; w < workerControllers.length; w++) runWorker(w),
      ]);

      if (pendingSaves.isNotEmpty) {
        if (mounted) {
          setState(() {
            _statusLog = 'Đang hoàn tất tải & lưu ảnh cuối...';
          });
        }
        await Future.wait(pendingSaves);
      }
      if (runSucceeded > 0) {
        await _loadAppGallery();
      }
    } finally {
      _extraControllers.clear();
      _extraCreatedCompleters.clear();
      _extraLoadCompleters.clear();
      if (mounted && _extraWorkerCount != 0) {
        setState(() => _extraWorkerCount = 0);
      }
      unawaited(_setKeepScreenOn(false));
      unawaited(_stopBackgroundService());
    }

    if (mounted) {
      setState(() {
        _isRunning = false;
        if (hitLimitOrAuth && limitMessage != null) {
          _statusLog = limitMessage!;
        } else if (!hitLimitOrAuth) {
          _statusLog = wasCancelledByUser
              ? 'Đã dừng ($_completedCount/${_targets.length} ảnh)'
              : 'Hoàn tất $_completedCount/${_targets.length} ảnh';
        }
      });

      if (!wasCancelledByUser &&
          _notifyOnDone &&
          (runSucceeded > 0 || runFailed > 0)) {
        HapticFeedback.heavyImpact();
        final String title =
            hitLimitOrAuth ? 'FaceSwap tạm dừng' : 'Hoàn tất xử lý ảnh';
        final String body =
            'Xong $runSucceeded ảnh${runFailed > 0 ? ', $runFailed lỗi' : ''} — lưu tại Pictures/${_effectiveSaveAlbum()}';
        unawaited(_notifyBatchDone(title, body));
      }
    }
  }

  Future<void> _downloadSingleImage(BatchItem item, int index) async {
    final bytes = await _resolveBatchItemBytes(item);
    if (bytes == null || bytes.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Không tìm thấy dữ liệu ảnh #${index + 1}'),
            backgroundColor: Colors.redAccent,
          ),
        );
      return;
    }
    try {
      final savedUri = await _saveImageToGallery(bytes, index + 1);
      item.savedUri = savedUri;
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
                'Đã tải ảnh #${index + 1} vào Pictures/${_effectiveSaveAlbum()}'),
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

  Future<void> _downloadAllBatchResults() async {
    if (_isDownloadingAll) return;
    final List<int> doneIndices = [
      for (int idx = 0; idx < _targets.length; idx++)
        if (_targets[idx].status == ItemStatus.done && _targets[idx].hasResult)
          idx,
    ];
    if (doneIndices.isEmpty) return;

    setState(() {
      _isDownloadingAll = true;
      _statusLog = 'Đang tải ${doneIndices.length} ảnh kết quả...';
    });

    int savedCount = 0;
    int failCount = 0;
    try {
      for (int k = 0; k < doneIndices.length; k++) {
        final idx = doneIndices[k];
        if (mounted) {
          setState(() {
            _statusLog =
                'Đang lưu ảnh kết quả ${k + 1}/${doneIndices.length}...';
          });
        }
        final bytes = await _resolveBatchItemBytes(_targets[idx]);
        if (bytes == null || bytes.isEmpty) {
          failCount++;
          continue;
        }
        try {
          await _saveImageToGallery(bytes, idx + 1);
          savedCount++;
        } catch (_) {
          failCount++;
        }
      }
      await _loadAppGallery();
    } finally {
      if (mounted) {
        setState(() {
          _isDownloadingAll = false;
          _statusLog =
              'Đã tải $savedCount/${doneIndices.length} ảnh (tên file riêng biệt) vào Pictures/${_effectiveSaveAlbum()}';
        });
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                'Đã tải $savedCount ảnh${failCount > 0 ? ' ($failCount lỗi)' : ''} vào Pictures/${_effectiveSaveAlbum()}',
              ),
              duration: const Duration(seconds: 3),
            ),
          );
      }
    }
  }

  Future<void> _downloadGalleryEntries(List<GalleryEntry> entries) async {
    if (_isDownloadingAll || entries.isEmpty) return;
    setState(() => _isDownloadingAll = true);
    int savedCount = 0;
    int failCount = 0;
    try {
      for (int i = 0; i < entries.length; i++) {
        final bytes = await _readGalleryImageBytes(entries[i].uri);
        if (bytes == null || bytes.isEmpty) {
          failCount++;
          continue;
        }
        try {
          await _saveImageToGallery(bytes, i + 1);
          savedCount++;
        } catch (_) {
          failCount++;
        }
      }
      await _loadAppGallery();
    } finally {
      if (mounted) {
        setState(() => _isDownloadingAll = false);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                'Đã tải $savedCount ảnh${failCount > 0 ? ' ($failCount lỗi)' : ''} (không trùng tên) vào Pictures/${_effectiveSaveAlbum()}',
              ),
              duration: const Duration(seconds: 3),
            ),
          );
      }
    }
  }

  Future<void> _shareBatchItem(BatchItem item, int index) async {
    try {
      if (item.savedUri == null || item.savedUri!.isEmpty) {
        final bytes = await _resolveBatchItemBytes(item);
        if (bytes == null || bytes.isEmpty) return;
        final uri = await _saveImageToGallery(bytes, index + 1);
        item.savedUri = uri;
      }
      if (item.savedUri != null && item.savedUri!.isNotEmpty) {
        await _shareUris([item.savedUri!]);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text('Lỗi chia sẻ ảnh #${index + 1}: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
    }
  }

  void _showItemDialog(BatchItem item, int index) {
    if (_targets.isEmpty || index < 0 || index >= _targets.length) return;
    showDialog<void>(
      context: context,
      builder: (_) => _ResultPreviewDialog(
        targets: _targets,
        initialPos: index,
        isBatchRunning: _isRunning,
        canRetryErrors: !_isRunning && _sourceFace != null,
        onReadBytes: _resolveBatchItemBytes,
        onDownload: (it, origIdx) => _downloadSingleImage(it, origIdx),
        onShare: (it, origIdx) => _shareBatchItem(it, origIdx),
        onRetryErrors: () => _startBatchAutomation(retryErrorsOnly: true),
        onRemoveTarget: (origIdx) => _removeTargetAt(origIdx),
      ),
    );
  }

  void _showGalleryDialog(List<GalleryEntry> entries, int initialIndex) {
    if (entries.isEmpty ||
        initialIndex < 0 ||
        initialIndex >= entries.length) {
      return;
    }
    showDialog<void>(
      context: context,
      builder: (_) => _GalleryPreviewDialog(
        entries: entries,
        initialIndex: initialIndex,
        onReadBytes: _readGalleryImageBytes,
        onShare: (entry) => _shareUris([entry.uri]),
        onDownload: (entry, idx) => _downloadGalleryEntry(entry, idx),
        onDelete: _deleteGalleryEntry,
      ),
    );
  }

  Future<void> _deleteSelectedGalleryImages() async {
    final uris = _selectedGalleryUris.toList();
    if (uris.isEmpty) return;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1D24),
        title: const Text('Xác nhận xóa'),
        content: Text('Xóa ${uris.length} ảnh đã chọn khỏi máy?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Hủy'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _galleryChannel.invokeMethod<int>(
        'deleteGalleryImages',
        {'uris': uris},
      );
    } catch (_) {
      for (final u in uris) {
        try {
          await _galleryChannel.invokeMethod<bool>(
            'deleteGalleryImage',
            {'uri': u},
          );
        } catch (_) {}
      }
    }
    for (final u in uris) {
      _thumbCache.remove(u);
    }
    if (mounted) {
      setState(() {
        _gallerySelectionMode = false;
        _selectedGalleryUris.clear();
      });
    }
    await _loadAppGallery();
  }

  Widget _buildGalleryTab() {
    final Set<String> folderSet = _galleryEntries.map((e) => e.folder).toSet();
    final List<String> sortedFolders = folderSet.toList()
      ..sort((a, b) {
        if (a.isEmpty) return -1;
        if (b.isEmpty) return 1;
        return b.compareTo(a);
      });
    final List<GalleryEntry> visibleEntries = _selectedFolderFilter == null
        ? _galleryEntries
        : _galleryEntries
            .where((e) => e.folder == _selectedFolderFilter)
            .toList();

    return Container(
      color: const Color(0xFF0F1115),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_gallerySelectionMode)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Đã chọn ${_selectedGalleryUris.length}/${visibleEntries.length}',
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 16),
                ),
                Row(
                  children: [
                    TextButton(
                      onPressed: visibleEntries.isEmpty
                          ? null
                          : () {
                              setState(() {
                                final visibleUris =
                                    visibleEntries.map((e) => e.uri).toSet();
                                final allSelected = visibleUris.every(
                                    (u) => _selectedGalleryUris.contains(u));
                                if (allSelected) {
                                  _selectedGalleryUris.removeAll(visibleUris);
                                } else {
                                  _selectedGalleryUris.addAll(visibleUris);
                                }
                              });
                            },
                      child: Text(
                        visibleEntries.isNotEmpty &&
                                visibleEntries.every(
                                    (e) => _selectedGalleryUris.contains(e.uri))
                            ? 'Bỏ chọn'
                            : 'Chọn tất cả',
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        setState(() {
                          _gallerySelectionMode = false;
                          _selectedGalleryUris.clear();
                        });
                      },
                      child: const Text('Hủy'),
                    ),
                  ],
                ),
              ],
            )
          else
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Bộ sưu tập (${visibleEntries.length} ảnh)',
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 16),
                    ),
                    const Text(
                      'Đồng bộ trực tiếp thư mục Pictures/$_albumName',
                      style: TextStyle(color: Colors.white38, fontSize: 11),
                    ),
                  ],
                ),
                Row(
                  children: [
                    if (visibleEntries.isNotEmpty)
                      IconButton(
                        onPressed: _isDownloadingAll
                            ? null
                            : () => _downloadGalleryEntries(visibleEntries),
                        tooltip: 'Tải tất cả ảnh (tên không trùng)',
                        icon: _isDownloadingAll
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white70),
                              )
                            : const Icon(Icons.download_for_offline_outlined,
                                color: Color(0xFFA29BFE)),
                      ),
                    if (_galleryEntries.isNotEmpty)
                      IconButton(
                        onPressed: () =>
                            setState(() => _gallerySelectionMode = true),
                        tooltip: 'Chọn nhiều ảnh',
                        icon:
                            const Icon(Icons.checklist, color: Colors.white70),
                      ),
                    IconButton(
                      onPressed: _loadAppGallery,
                      tooltip: 'Làm mới danh sách',
                      icon: const Icon(Icons.refresh, color: Colors.white70),
                    ),
                  ],
                ),
              ],
            ),
          if (sortedFolders.length > 1) ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 36,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: const Text('Tất cả', style: TextStyle(fontSize: 12)),
                      selected: _selectedFolderFilter == null,
                      onSelected: (_) =>
                          setState(() => _selectedFolderFilter = null),
                    ),
                  ),
                  ...sortedFolders.map((folder) => Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(
                            folder.isEmpty ? 'Thư mục gốc' : folder,
                            style: const TextStyle(fontSize: 12),
                          ),
                          selected: _selectedFolderFilter == folder,
                          onSelected: (_) =>
                              setState(() => _selectedFolderFilter = folder),
                        ),
                      )),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadAppGallery,
              child: visibleEntries.isEmpty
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
                      itemCount: visibleEntries.length,
                      itemBuilder: (context, index) {
                        final entry = visibleEntries[index];
                        final thumbBytes = _thumbCache[entry.uri];
                        final bool isSelected =
                            _selectedGalleryUris.contains(entry.uri);
                        if (thumbBytes == null) {
                          _ensureThumbnail(entry.uri);
                        }
                        return GestureDetector(
                          onLongPress: () {
                            HapticFeedback.selectionClick();
                            setState(() {
                              _gallerySelectionMode = true;
                              _selectedGalleryUris.add(entry.uri);
                            });
                          },
                          onTap: () {
                            if (_gallerySelectionMode) {
                              setState(() {
                                if (isSelected) {
                                  _selectedGalleryUris.remove(entry.uri);
                                } else {
                                  _selectedGalleryUris.add(entry.uri);
                                }
                              });
                            } else {
                              _showGalleryDialog(visibleEntries, index);
                            }
                          },
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              border: isSelected
                                  ? Border.all(
                                      color: const Color(0xFF6C5CE7), width: 3)
                                  : null,
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(10),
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
                                  if (isSelected)
                                    Container(color: Colors.black26),
                                  if (_gallerySelectionMode)
                                    Positioned(
                                      top: 6,
                                      right: 6,
                                      child: Icon(
                                        isSelected
                                            ? Icons.check_circle
                                            : Icons.radio_button_unchecked,
                                        color: isSelected
                                            ? const Color(0xFF6C5CE7)
                                            : Colors.white70,
                                        size: 22,
                                      ),
                                    )
                                  else
                                    Positioned(
                                      right: 6,
                                      bottom: 6,
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () => _downloadGalleryEntry(
                                            entry, index),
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
                          ),
                        );
                      },
                    ),
            ),
          ),
          if (_gallerySelectionMode) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: ElevatedButton.icon(
                      onPressed: _selectedGalleryUris.isEmpty || _isDownloadingAll
                          ? null
                          : () {
                              final selectedEntries = visibleEntries
                                  .where((e) =>
                                      _selectedGalleryUris.contains(e.uri))
                                  .toList();
                              _downloadGalleryEntries(selectedEntries);
                            },
                      icon: const Icon(Icons.download,
                          color: Colors.white, size: 18),
                      label: Text(
                        'Tải (${_selectedGalleryUris.length})',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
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
                const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: OutlinedButton.icon(
                      onPressed: _selectedGalleryUris.isEmpty
                          ? null
                          : () => _shareUris(_selectedGalleryUris.toList()),
                      icon: const Icon(Icons.share, size: 18),
                      label: const Text('Chia sẻ',
                          overflow: TextOverflow.ellipsis),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white24),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: OutlinedButton.icon(
                      onPressed: _selectedGalleryUris.isEmpty
                          ? null
                          : _deleteSelectedGalleryImages,
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: const Text('Xóa', overflow: TextOverflow.ellipsis),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.redAccent,
                        side: const BorderSide(color: Colors.redAccent),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final int remaining =
        _targets.where((item) => item.status != ItemStatus.done).length;
    final int failedCount =
        _targets.where((item) => item.status == ItemStatus.error).length;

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
            const SizedBox(width: 8),
            const Flexible(
              child: Text(
                'FaceSwap Auto 20',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
              ),
            ),
          ],
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
            child: InkWell(
              onTap: _showAccountSheet,
              borderRadius: BorderRadius.circular(20),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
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
                          const SizedBox(width: 4),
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
                      : [
                          const Icon(Icons.login,
                              size: 14, color: Colors.white),
                          const SizedBox(width: 4),
                          const Text(
                            'Đăng nhập',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 1),
                            decoration: BoxDecoration(
                              color: _guestFreeRemaining > 0
                                  ? const Color(0x332ECC71)
                                  : const Color(0x33F87171),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'Free $_guestFreeRemaining',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: _guestFreeRemaining > 0
                                    ? Colors.greenAccent
                                    : Colors.redAccent,
                              ),
                            ),
                          ),
                        ],
                ),
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.tune),
            tooltip: 'Cài đặt chạy batch & thư mục lưu',
            onPressed: _showBatchSettingsSheet,
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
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
          for (int w = 1; w <= _extraWorkerCount; w++)
            Positioned.fill(
              child: Opacity(
                opacity: 0.01,
                child: IgnorePointer(
                  ignoring: true,
                  child: InAppWebView(
                    key: ValueKey('worker_webview_$w'),
                    initialUrlRequest: URLRequest(url: WebUri('about:blank')),
                    initialSettings: InAppWebViewSettings(
                      javaScriptEnabled: true,
                      domStorageEnabled: true,
                      thirdPartyCookiesEnabled: true,
                      userAgent: _mobileUserAgent,
                    ),
                    initialUserScripts: UnmodifiableListView<UserScript>([
                      UserScript(
                        source: _tabTaskIsolationScript,
                        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                      ),
                    ]),
                    onWebViewCreated: (ctrl) {
                      _extraControllers[w] = ctrl;
                      final c = _extraCreatedCompleters[w];
                      if (c != null && !c.isCompleted) c.complete(ctrl);
                    },
                    onLoadStop: (_, url) {
                      if (url != null && url.host.contains('aifaceswap.io')) {
                        final c = _extraLoadCompleters[w];
                        if (c != null && !c.isCompleted) c.complete();
                      }
                    },
                    onReceivedError: (_, request, __) {
                      if (request.isForMainFrame == true) {
                        final c = _extraLoadCompleters[w];
                        if (c != null && !c.isCompleted) c.complete();
                      }
                    },
                  ),
                ),
              ),
            ),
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
                initialUserScripts: UnmodifiableListView<UserScript>([
                  UserScript(
                    source: _tabTaskIsolationScript,
                    injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
                  ),
                ]),
                onWebViewCreated: (controller) => _webController = controller,
                onLoadStop: (controller, url) {
                  if (url != null &&
                      url.host.contains('aifaceswap.io') &&
                      _pageLoadCompleter != null &&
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
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GestureDetector(
                    onTap: _pickSourceFace,
                    child: Container(
                      height: 96,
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
                                    size: 32, color: Color(0xFF6C5CE7)),
                                SizedBox(height: 6),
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
                                      width: 96, height: 96, fit: BoxFit.cover),
                                ),
                                const SizedBox(width: 12),
                                const Expanded(
                                  child: Text(
                                      'Đã chọn khuôn mặt gốc\n(Chạm để đổi ảnh)',
                                      style: TextStyle(
                                          color: Colors.white70, fontSize: 13)),
                                ),
                                if (!_isRunning)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: TextButton.icon(
                                      onPressed: _saveCurrentFaceAsPreset,
                                      icon: const Icon(
                                        Icons.bookmark_add_outlined,
                                        size: 18,
                                      ),
                                      label: const Text('Lưu mẫu',
                                          style: TextStyle(fontSize: 12)),
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ),
                  if (_facePresets.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 54,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _facePresets.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 8),
                        itemBuilder: (context, idx) {
                          final preset = _facePresets[idx];
                          final bool selected = _selectedPresetId == preset.id;
                          return GestureDetector(
                            onTap: _isRunning
                                ? null
                                : () {
                                    setState(() {
                                      _sourceFace = File(preset.path);
                                      _selectedPresetId = preset.id;
                                    });
                                    unawaited(_saveLocalPrefs());
                                  },
                            child: Container(
                              padding: const EdgeInsets.fromLTRB(5, 5, 6, 5),
                              decoration: BoxDecoration(
                                color: selected
                                    ? const Color(0x336C5CE7)
                                    : const Color(0xFF1A1D24),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: selected
                                      ? const Color(0xFF6C5CE7)
                                      : Colors.white12,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: Image.file(
                                      File(preset.path),
                                      width: 42,
                                      height: 42,
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  ConstrainedBox(
                                    constraints:
                                        const BoxConstraints(maxWidth: 88),
                                    child: Text(
                                      preset.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: selected
                                            ? FontWeight.w600
                                            : FontWeight.normal,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                  if (!_isRunning) ...[
                                    const SizedBox(width: 4),
                                    GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () => _deleteFacePreset(preset),
                                      child: const Padding(
                                        padding: EdgeInsets.all(2),
                                        child: Icon(
                                          Icons.close,
                                          size: 14,
                                          color: Colors.white54,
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
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '2. Danh sách ảnh (${_targetCountLabel()})',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            GestureDetector(
                              onTap: _showBatchSettingsSheet,
                              child: Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.folder_outlined,
                                        size: 13, color: Colors.white54),
                                    const SizedBox(width: 4),
                                    Flexible(
                                      child: Text(
                                        'Lưu: Pictures/${_effectiveSaveAlbum()}',
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            color: Colors.white54,
                                            fontSize: 11),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (_targets.isNotEmpty && !_isRunning)
                        IconButton(
                          onPressed: _clearAllTargets,
                          tooltip: 'Xóa danh sách ảnh',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.delete_sweep_outlined,
                              color: Colors.white54, size: 20),
                        ),
                      if (_targets.isNotEmpty &&
                          (_maxBatchLimit <= 0 ||
                              _targets.length < _maxBatchLimit))
                        TextButton.icon(
                          onPressed: _isRunning
                              ? null
                              : () => _pickTargets(append: true),
                          icon: const Icon(Icons.add_photo_alternate_outlined,
                              size: 18),
                          label: const Text('Thêm'),
                        )
                      else
                        TextButton.icon(
                          onPressed: _isRunning
                              ? null
                              : () => _pickTargets(append: false),
                          icon: const Icon(Icons.photo_library, size: 18),
                          label:
                              Text(_targets.isEmpty ? 'Chọn ảnh' : 'Đổi ảnh'),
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
                              final String? savedUri = item.savedUri;
                              Uint8List? displayBytes = item.resultBytes;
                              if (displayBytes == null &&
                                  savedUri != null &&
                                  savedUri.isNotEmpty) {
                                displayBytes = _thumbCache[savedUri];
                                if (displayBytes == null) {
                                  unawaited(_ensureThumbnail(savedUri));
                                }
                              }
                              return GestureDetector(
                                onTap: () => _showItemDialog(item, index),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      displayBytes != null
                                          ? Image.memory(displayBytes,
                                              fit: BoxFit.cover,
                                              cacheWidth: 256)
                                          : Image.file(item.file,
                                              fit: BoxFit.cover,
                                              cacheWidth: 256),
                                      if (item.status != ItemStatus.done ||
                                          !item.hasResult)
                                        Container(
                                          color: Colors.black38,
                                          child: Center(
                                              child: _statusIcon(item.status,
                                                  retryCount: item.retryCount)),
                                        ),
                                      if (item.status == ItemStatus.done &&
                                          item.hasResult) ...[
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
                                      if (!_isRunning)
                                        Positioned(
                                          top: 3,
                                          right: 3,
                                          child: GestureDetector(
                                            behavior: HitTestBehavior.opaque,
                                            onTap: () => _removeTargetAt(index),
                                            child: Container(
                                              padding: const EdgeInsets.all(3),
                                              decoration: const BoxDecoration(
                                                color: Colors.black54,
                                                shape: BoxShape.circle,
                                              ),
                                              child: const Icon(
                                                Icons.close,
                                                color: Colors.white,
                                                size: 13,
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
                  if (_runTotalCount > 0 &&
                      (_isRunning || _runProcessedCount > 0)) ...[
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Tiến độ: $_runProcessedCount/$_runTotalCount (${((_runProcessedCount / _runTotalCount) * 100).round()}%)',
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 12),
                        ),
                        if (_isRunning)
                          Text(
                            _formatEta(),
                            style: const TextStyle(
                              color: Color(0xFFA29BFE),
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value:
                            (_runProcessedCount / _runTotalCount).clamp(0.0, 1.0),
                        minHeight: 6,
                        backgroundColor: const Color(0xFF1F242E),
                        valueColor: const AlwaysStoppedAnimation<Color>(
                            Color(0xFF6C5CE7)),
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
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
                  if (!_isRunning && failedCount > 0 && _sourceFace != null) ...[
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 42,
                      child: OutlinedButton.icon(
                        onPressed: () =>
                            _startBatchAutomation(retryErrorsOnly: true),
                        icon: const Icon(Icons.refresh,
                            color: Colors.orangeAccent),
                        label: Text(
                          'Chạy lại $failedCount ảnh lỗi',
                          style: const TextStyle(
                            color: Colors.orangeAccent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: Colors.orangeAccent),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (!_isRunning && _completedCount > 0) ...[
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 44,
                      child: OutlinedButton.icon(
                        onPressed: _isDownloadingAll
                            ? null
                            : _downloadAllBatchResults,
                        icon: _isDownloadingAll
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Color(0xFFA29BFE),
                                ),
                              )
                            : const Icon(Icons.download,
                                color: Color(0xFFA29BFE)),
                        label: Text(
                          _isDownloadingAll
                              ? 'Đang tải tất cả ảnh kết quả...'
                              : 'Tải tất cả kết quả ($_completedCount ảnh)',
                          style: const TextStyle(
                            color: Color(0xFFA29BFE),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: Color(0xFF6C5CE7)),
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

  Widget _statusIcon(ItemStatus status, {int retryCount = 0}) {
    switch (status) {
      case ItemStatus.waiting:
        if (retryCount > 0) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.replay, color: Colors.amberAccent, size: 20),
              const SizedBox(height: 2),
              Text(
                'Thử ($retryCount)',
                style: const TextStyle(
                  color: Colors.amberAccent,
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          );
        }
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
  final int guestFreeRemaining;
  final int guestQuotaUsed;
  final int guestQuotaLimit;
  final bool autoUseCredits;
  final bool autoDailyCheckIn;
  final bool autoSwitchAccount;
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
  final Future<Map<String, dynamic>> Function() onExportBackup;
  final Future<Map<String, dynamic>> Function() onImportBackup;
  final VoidCallback onOpenWeb;
  final ValueChanged<bool> onToggleAutoCredits;
  final ValueChanged<bool> onToggleAutoDailyCheckIn;
  final ValueChanged<bool> onToggleAutoSwitchAccount;

  const _AccountBottomSheet({
    required this.initialAccount,
    required this.initialSavedAccounts,
    required this.guestFreeRemaining,
    required this.guestQuotaUsed,
    required this.guestQuotaLimit,
    required this.autoUseCredits,
    required this.autoDailyCheckIn,
    required this.autoSwitchAccount,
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
    required this.onExportBackup,
    required this.onImportBackup,
    required this.onOpenWeb,
    required this.onToggleAutoCredits,
    required this.onToggleAutoDailyCheckIn,
    required this.onToggleAutoSwitchAccount,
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
  bool _backupBusy = false;
  bool _showAddAccountForm = false;
  String? _switchingKey;
  late AccountInfo _account;
  late List<SavedAccountInfo> _savedAccounts;
  late bool _autoUseCredits;
  late bool _autoDailyCheckIn;
  late bool _autoSwitchAccount;
  String? _errorText;
  String? _backupMsg;

  Future<void> _handleExportBackup() async {
    if (_backupBusy) return;
    setState(() {
      _backupBusy = true;
      _errorText = null;
      _backupMsg = null;
    });
    final res = await widget.onExportBackup();
    if (!mounted) return;
    setState(() {
      _backupBusy = false;
      if (res['cancelled'] == true) return;
      if (res['ok'] == true) {
        _backupMsg = (res['message'] ?? 'Đã sao lưu thành công!').toString();
      } else {
        _errorText = (res['message'] ?? 'Không thể xuất sao lưu').toString();
      }
    });
  }

  Future<void> _handleImportBackup() async {
    if (_backupBusy) return;
    setState(() {
      _backupBusy = true;
      _errorText = null;
      _backupMsg = null;
    });
    final res = await widget.onImportBackup();
    if (!mounted) return;
    setState(() {
      _backupBusy = false;
      if (res['cancelled'] == true) return;
      if (res['ok'] == true) {
        final sync = res['sync'];
        if (sync is _AccountSyncResult) {
          _account = sync.active;
          _savedAccounts = sync.saved;
        }
        _backupMsg =
            (res['message'] ?? 'Đã khôi phục sao lưu thành công!').toString();
      } else {
        _errorText = (res['message'] ?? 'Không thể khôi phục sao lưu').toString();
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _account = widget.initialAccount;
    _savedAccounts = List<SavedAccountInfo>.from(widget.initialSavedAccounts);
    _autoUseCredits = widget.autoUseCredits;
    _autoDailyCheckIn = widget.autoDailyCheckIn;
    _autoSwitchAccount = widget.autoSwitchAccount;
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
      if (!isAdding) ...[
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xFF1F232C),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: widget.guestFreeRemaining > 0
                  ? const Color(0x552ECC71)
                  : const Color(0x55F87171),
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.card_giftcard,
                size: 20,
                color: widget.guestFreeRemaining > 0
                    ? Colors.greenAccent
                    : Colors.redAccent,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Chế độ Khách • Lượt Free hôm nay: ${widget.guestFreeRemaining}/${widget.guestQuotaLimit}',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: widget.guestFreeRemaining > 0
                            ? Colors.greenAccent
                            : Colors.redAccent,
                      ),
                    ),
                    Text(
                      'Đã dùng ${widget.guestQuotaUsed} lượt (tự làm mới 00:00 UTC). Đăng nhập để nhận thêm +30 credits/ngày.',
                      style:
                          const TextStyle(fontSize: 11, color: Colors.white54),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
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
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Tự động chuyển tài khoản khác khi hết credits',
                    style: TextStyle(fontSize: 14),
                  ),
                  subtitle: const Text(
                    'Tự tìm tài khoản đã lưu còn điểm để chạy tiếp batch',
                    style: TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                  activeColor: const Color(0xFF6C5CE7),
                  value: _autoSwitchAccount,
                  onChanged: (val) {
                    setState(() => _autoSwitchAccount = val);
                    widget.onToggleAutoSwitchAccount(val);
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
              const SizedBox(height: 14),
              const Divider(color: Colors.white12),
              const SizedBox(height: 8),
              const Text(
                'Sao lưu & Khôi phục tài khoản, cài đặt',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              const Text(
                'Tự giữ nguyên khi cài đè bản cập nhật mới. Nên xuất tệp .json nếu muốn gỡ app, đổi máy hoặc đồng bộ với bản Web.',
                style: TextStyle(color: Colors.white54, fontSize: 11),
              ),
              if (_backupMsg != null) ...[
                const SizedBox(height: 6),
                Text(
                  _backupMsg!,
                  style: const TextStyle(
                    color: Colors.greenAccent,
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _backupBusy ? null : _handleExportBackup,
                      icon: const Icon(Icons.upload_file, size: 17),
                      label: const Text('Xuất sao lưu'),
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
                      onPressed: (_backupBusy || widget.isBatchRunning)
                          ? null
                          : _handleImportBackup,
                      icon: const Icon(Icons.download_for_offline_outlined,
                          size: 17),
                      label: const Text('Khôi phục'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFFA29BFE),
                        side: const BorderSide(color: Color(0xFF6C5CE7)),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HorizontalSplitClipper extends CustomClipper<Rect> {
  final double fraction;
  const _HorizontalSplitClipper(this.fraction);

  @override
  Rect getClip(Size size) => Rect.fromLTRB(
      0, 0, size.width * fraction.clamp(0.0, 1.0), size.height);

  @override
  bool shouldReclip(covariant _HorizontalSplitClipper oldClipper) =>
      oldClipper.fraction != fraction;
}

class _BeforeAfterCompareView extends StatefulWidget {
  final File originalFile;
  final Uint8List resultBytes;

  const _BeforeAfterCompareView({
    required this.originalFile,
    required this.resultBytes,
  });

  @override
  State<_BeforeAfterCompareView> createState() =>
      _BeforeAfterCompareViewState();
}

class _BeforeAfterCompareViewState extends State<_BeforeAfterCompareView> {
  double _splitFraction = 0.5;

  void _updateFraction(double localDx, double width) {
    if (width <= 0) return;
    setState(() {
      _splitFraction = (localDx / width).clamp(0.02, 0.98);
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double w = constraints.maxWidth;
        final double h =
            constraints.hasBoundedHeight ? constraints.maxHeight : 340.0;
        final double lineLeft = (w * _splitFraction - 1).clamp(0.0, w - 2);
        final double handleLeft =
            (w * _splitFraction - 16).clamp(0.0, (w - 32).clamp(0.0, w));
        final double handleTop =
            (h / 2 - 16).clamp(0.0, (h - 32).clamp(0.0, h));

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragUpdate: (d) =>
              _updateFraction(d.localPosition.dx, w),
          onTapDown: (d) => _updateFraction(d.localPosition.dx, w),
          child: SizedBox(
            width: w,
            height: h,
            child: Stack(
              children: [
                Positioned.fill(
                  child: Image.file(
                    widget.originalFile,
                    width: w,
                    height: h,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.high,
                  ),
                ),
                Positioned.fill(
                  child: ClipRect(
                    clipper: _HorizontalSplitClipper(_splitFraction),
                    child: Image.memory(
                      widget.resultBytes,
                      width: w,
                      height: h,
                      fit: BoxFit.contain,
                      filterQuality: FilterQuality.high,
                    ),
                  ),
                ),
                Positioned(
                  left: lineLeft,
                  top: 0,
                  bottom: 0,
                  child: Container(
                    width: 2,
                    color: Colors.white,
                  ),
                ),
                Positioned(
                  left: handleLeft,
                  top: handleTop,
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: const Color(0xFF6C5CE7),
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2),
                      boxShadow: const [
                        BoxShadow(color: Colors.black54, blurRadius: 4),
                      ],
                    ),
                    child: const Icon(
                      Icons.compare_arrows,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                ),
                Positioned(
                  top: 8,
                  left: 8,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text(
                      'Sau',
                      style: TextStyle(
                        color: Colors.greenAccent,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text(
                      'Gốc',
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ZoomableImagePage extends StatefulWidget {
  final Uint8List? bytes;
  final File? file;
  const _ZoomableImagePage({this.bytes, this.file});

  @override
  State<_ZoomableImagePage> createState() => _ZoomableImagePageState();
}

class _ZoomableImagePageState extends State<_ZoomableImagePage>
    with SingleTickerProviderStateMixin {
  final TransformationController _transformCtrl = TransformationController();
  late final AnimationController _zoomAnimCtrl;
  Animation<Matrix4>? _zoomAnim;
  bool _isZoomed = false;
  Offset? _doubleTapLocalPos;

  @override
  void initState() {
    super.initState();
    _transformCtrl.addListener(_onTransformChanged);
    _zoomAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(() {
        if (_zoomAnim != null) {
          _transformCtrl.value = _zoomAnim!.value;
        }
      });
  }

  @override
  void dispose() {
    _zoomAnimCtrl.dispose();
    _transformCtrl.removeListener(_onTransformChanged);
    _transformCtrl.dispose();
    super.dispose();
  }

  void _onTransformChanged() {
    final bool zoomed = _transformCtrl.value.getMaxScaleOnAxis() > 1.02;
    if (zoomed != _isZoomed && mounted) {
      setState(() => _isZoomed = zoomed);
    }
  }

  void _animateToMatrix(Matrix4 target) {
    _zoomAnim = Matrix4Tween(
      begin: _transformCtrl.value,
      end: target,
    ).animate(
      CurvedAnimation(parent: _zoomAnimCtrl, curve: Curves.easeOutCubic),
    );
    _zoomAnimCtrl.forward(from: 0);
  }

  void _handleDoubleTap() {
    if (_isZoomed) {
      _animateToMatrix(Matrix4.identity());
    } else {
      final pos = _doubleTapLocalPos ?? Offset.zero;
      const double scale = 2.5;
      final Matrix4 target = Matrix4.identity()
        ..translate(-pos.dx * (scale - 1), -pos.dy * (scale - 1))
        ..scale(scale);
      _animateToMatrix(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget imgWidget = widget.bytes != null
        ? Image.memory(
            widget.bytes!,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            filterQuality: FilterQuality.high,
          )
        : (widget.file != null
            ? Image.file(
                widget.file!,
                fit: BoxFit.contain,
                gaplessPlayback: true,
                filterQuality: FilterQuality.high,
              )
            : const Center(
                child: Text(
                  'Không có dữ liệu ảnh',
                  style: TextStyle(color: Colors.white54),
                ),
              ));

    return GestureDetector(
      onDoubleTapDown: (d) => _doubleTapLocalPos = d.localPosition,
      onDoubleTap: _handleDoubleTap,
      child: InteractiveViewer(
        transformationController: _transformCtrl,
        panEnabled: _isZoomed,
        minScale: 1.0,
        maxScale: 4.0,
        child: Center(child: imgWidget),
      ),
    );
  }
}

class _ResultPreviewDialog extends StatefulWidget {
  final List<BatchItem> targets;
  final int initialPos;
  final bool isBatchRunning;
  final bool canRetryErrors;
  final Future<Uint8List?> Function(BatchItem item) onReadBytes;
  final Future<void> Function(BatchItem item, int origIndex) onDownload;
  final Future<void> Function(BatchItem item, int origIndex) onShare;
  final VoidCallback onRetryErrors;
  final void Function(int origIndex) onRemoveTarget;

  const _ResultPreviewDialog({
    required this.targets,
    required this.initialPos,
    required this.isBatchRunning,
    required this.canRetryErrors,
    required this.onReadBytes,
    required this.onDownload,
    required this.onShare,
    required this.onRetryErrors,
    required this.onRemoveTarget,
  });

  @override
  State<_ResultPreviewDialog> createState() => _ResultPreviewDialogState();
}

class _ResultPreviewDialogState extends State<_ResultPreviewDialog> {
  late final PageController _pageController;
  late List<BatchItem> _items;
  late List<int> _origIndices;
  late int _currentPos;
  bool _compareMode = false;
  bool _downloading = false;
  bool _sharing = false;
  final Map<int, Uint8List?> _bytesCache = {};
  final Set<int> _loadingOrigIndices = {};
  final Set<int> _precachedOrigIndices = {};

  @override
  void initState() {
    super.initState();
    _items = List<BatchItem>.of(widget.targets);
    _origIndices = List<int>.generate(_items.length, (i) => i);
    _currentPos = widget.initialPos.clamp(0, max(0, _items.length - 1));
    _pageController = PageController(initialPage: _currentPos);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ensureLoaded(_currentPos);
    });
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _ensureLoaded(int centerPos) {
    final Set<int> keepOrigIndices = {};
    for (int d = -2; d <= 2; d++) {
      final pos = centerPos + d;
      if (pos >= 0 && pos < _origIndices.length) {
        keepOrigIndices.add(_origIndices[pos]);
      }
    }
    _bytesCache.removeWhere((origIdx, _) => !keepOrigIndices.contains(origIdx));
    _precachedOrigIndices.removeWhere((origIdx) => !keepOrigIndices.contains(origIdx));
    for (final pos in [centerPos, centerPos - 1, centerPos + 1]) {
      if (pos >= 0 && pos < _items.length) {
        _loadAndPrecachePos(pos);
      }
    }
  }

  Future<void> _loadAndPrecachePos(int pos) async {
    if (pos < 0 || pos >= _items.length) return;
    final item = _items[pos];
    final origIdx = _origIndices[pos];

    if (!item.hasResult) {
      if (!_precachedOrigIndices.contains(origIdx) && mounted) {
        _precachedOrigIndices.add(origIdx);
        unawaited(
          precacheImage(FileImage(item.file), context).catchError((_) {}),
        );
      }
      return;
    }

    if (_bytesCache.containsKey(origIdx)) {
      final bytes = _bytesCache[origIdx];
      if (bytes != null && !_precachedOrigIndices.contains(origIdx) && mounted) {
        _precachedOrigIndices.add(origIdx);
        unawaited(
          precacheImage(MemoryImage(bytes), context).catchError((_) {}),
        );
      }
      return;
    }

    if (_loadingOrigIndices.contains(origIdx)) return;
    if (item.resultBytes != null && item.resultBytes!.isNotEmpty) {
      _bytesCache[origIdx] = item.resultBytes;
      if (!_precachedOrigIndices.contains(origIdx) && mounted) {
        _precachedOrigIndices.add(origIdx);
        unawaited(
          precacheImage(MemoryImage(item.resultBytes!), context)
              .catchError((_) {}),
        );
      }
      return;
    }
    _loadingOrigIndices.add(origIdx);
    try {
      final bytes = await widget.onReadBytes(item);
      if (mounted) {
        setState(() {
          _bytesCache[origIdx] = bytes;
        });
        if (bytes != null && bytes.isNotEmpty) {
          _precachedOrigIndices.add(origIdx);
          unawaited(
            precacheImage(MemoryImage(bytes), context).catchError((_) {}),
          );
        }
      }
    } finally {
      _loadingOrigIndices.remove(origIdx);
    }
  }

  void _goToPage(int pos) {
    if (pos < 0 || pos >= _items.length) return;
    _pageController.animateToPage(
      pos,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  void _handleRemoveCurrent() {
    if (widget.isBatchRunning || _items.isEmpty) return;
    final int removePos = _currentPos;
    widget.onRemoveTarget(removePos);
    _items.removeAt(removePos);
    _origIndices.removeAt(removePos);
    if (_items.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    final int nextPos = removePos.clamp(0, _items.length - 1);
    setState(() {
      _currentPos = nextPos;
      if (!_items[nextPos].hasResult) _compareMode = false;
    });
    _pageController.jumpToPage(nextPos);
    _ensureLoaded(nextPos);
  }

  String _titleForItem(BatchItem item, int origIdx) {
    if (item.hasResult) return 'Ảnh kết quả #${origIdx + 1}';
    if (item.status == ItemStatus.error) return 'Ảnh lỗi #${origIdx + 1}';
    if (item.status == ItemStatus.waiting && item.retryCount > 0) {
      return 'Ảnh #${origIdx + 1} • Chờ thử (${item.retryCount})';
    }
    return 'Ảnh mục tiêu #${origIdx + 1}';
  }

  Widget? _buildStatusBanner(BatchItem item, int origIdx) {
    if (item.hasResult) return null;
    Color bg;
    Color border;
    Color fg;
    IconData icon;
    String text;

    if (item.status == ItemStatus.error) {
      bg = const Color(0x1FF87171);
      border = const Color(0x66F87171);
      fg = const Color(0xFFFECACA);
      icon = Icons.error_outline;
      text =
          'Lỗi: ${item.errorMessage ?? 'Không rõ nguyên nhân khi xử lý ảnh.'}';
    } else if (item.status == ItemStatus.waiting && item.retryCount > 0) {
      bg = const Color(0x1FFBBF24);
      border = const Color(0x66FBBF24);
      fg = const Color(0xFFFDE68A);
      icon = Icons.replay;
      text =
          'Chờ thử lại (lần ${item.retryCount}): ${item.errorMessage ?? 'Ảnh tạm lỗi, sẽ tự quay lại thử sau các ảnh kế tiếp.'}';
    } else {
      bg = const Color(0x1F6C5CE7);
      border = const Color(0x556C5CE7);
      fg = const Color(0xFFDDD6FE);
      icon = item.status == ItemStatus.processing
          ? Icons.hourglass_top
          : Icons.schedule;
      text = item.status == ItemStatus.processing
          ? (item.retryCount > 0
              ? 'Đang thử lại ảnh #${origIdx + 1} (lần ${item.retryCount})...'
              : 'Đang ghép ảnh #${origIdx + 1}...')
          : 'Đang chờ xử lý';
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      child: Container(
        width: double.infinity,
        constraints: const BoxConstraints(maxHeight: 82),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: border),
        ),
        child: SingleChildScrollView(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(icon, size: 15, color: fg),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(color: fg, fontSize: 12, height: 1.35),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final int currentOrigIndex = _origIndices[_currentPos];
    final BatchItem currentItem = _items[_currentPos];
    final bool hasMultiple = _items.length > 1;
    final bool isDone = currentItem.hasResult;
    final Widget? statusBanner = _buildStatusBanner(currentItem, currentOrigIndex);

    return Dialog(
      backgroundColor: const Color(0xFF1A1D24),
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 6, 4),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          _titleForItem(currentItem, currentOrigIndex),
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      if (hasMultiple) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0x336C5CE7),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${_currentPos + 1}/${_items.length}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Color(0xFFA29BFE),
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (hasMultiple) ...[
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.chevron_left),
                    onPressed: _currentPos > 0
                        ? () => _goToPage(_currentPos - 1)
                        : null,
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.chevron_right),
                    onPressed: _currentPos < _items.length - 1
                        ? () => _goToPage(_currentPos + 1)
                        : null,
                  ),
                ],
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          if (isDone) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: ChoiceChip(
                      label: const Center(
                        child: Text('Kết quả (Zoom)',
                            style: TextStyle(fontSize: 12)),
                      ),
                      selected: !_compareMode,
                      onSelected: (_) => setState(() => _compareMode = false),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ChoiceChip(
                      label: const Center(
                        child: Text('So sánh Trước/Sau',
                            style: TextStyle(fontSize: 12)),
                      ),
                      selected: _compareMode,
                      onSelected: (_) => setState(() => _compareMode = true),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ] else if (statusBanner != null) ...[
            statusBanner,
          ],
          SizedBox(
            width: double.maxFinite,
            height: MediaQuery.of(context).size.height * 0.52,
            child: PageView.builder(
              controller: _pageController,
              itemCount: _items.length,
              allowImplicitScrolling: true,
              physics: (_compareMode && isDone)
                  ? const NeverScrollableScrollPhysics()
                  : const PageScrollPhysics(parent: BouncingScrollPhysics()),
              onPageChanged: (pos) {
                setState(() {
                  _currentPos = pos;
                  if (!_items[pos].hasResult) _compareMode = false;
                });
                _ensureLoaded(pos);
              },
              itemBuilder: (context, pos) {
                final int origIdx = _origIndices[pos];
                final BatchItem pageItem = _items[pos];
                if (!pageItem.hasResult) {
                  return _ZoomableImagePage(file: pageItem.file);
                }
                final Uint8List? bytes =
                    pageItem.resultBytes ?? _bytesCache[origIdx];
                if (bytes == null) {
                  if (!_bytesCache.containsKey(origIdx)) {
                    unawaited(_loadAndPrecachePos(pos));
                    return const Center(child: CircularProgressIndicator());
                  }
                  return const Center(
                    child: Text(
                      'Không thể tải ảnh từ bộ nhớ',
                      style: TextStyle(color: Colors.white54),
                    ),
                  );
                }
                return _compareMode
                    ? _BeforeAfterCompareView(
                        originalFile: pageItem.file,
                        resultBytes: bytes,
                      )
                    : _ZoomableImagePage(bytes: bytes);
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: isDone
                ? Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 44,
                          child: ElevatedButton.icon(
                            onPressed: _downloading
                                ? null
                                : () async {
                                    setState(() => _downloading = true);
                                    await widget.onDownload(
                                        currentItem, currentOrigIndex);
                                    if (mounted) {
                                      setState(() => _downloading = false);
                                    }
                                  },
                            icon: _downloading
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.download,
                                    color: Colors.white),
                            label: const Text(
                              'Tải về máy',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600),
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
                      Expanded(
                        child: SizedBox(
                          height: 44,
                          child: OutlinedButton.icon(
                            onPressed: _sharing
                                ? null
                                : () async {
                                    setState(() => _sharing = true);
                                    await widget.onShare(
                                        currentItem, currentOrigIndex);
                                    if (mounted) {
                                      setState(() => _sharing = false);
                                    }
                                  },
                            icon: _sharing
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : const Icon(Icons.share, color: Colors.white),
                            label: const Text(
                              'Chia sẻ',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600),
                            ),
                            style: OutlinedButton.styleFrom(
                              side: const BorderSide(color: Colors.white24),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                : Row(
                    children: [
                      if (currentItem.status == ItemStatus.error &&
                          widget.canRetryErrors) ...[
                        Expanded(
                          child: SizedBox(
                            height: 44,
                            child: ElevatedButton.icon(
                              onPressed: () {
                                Navigator.of(context).pop();
                                widget.onRetryErrors();
                              },
                              icon: const Icon(Icons.refresh,
                                  color: Colors.white),
                              label: const Text(
                                'Chạy lại ảnh lỗi',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFFD97706),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      if (!widget.isBatchRunning)
                        Expanded(
                          child: SizedBox(
                            height: 44,
                            child: OutlinedButton.icon(
                              onPressed: _handleRemoveCurrent,
                              icon: const Icon(Icons.delete_outline,
                                  color: Colors.redAccent),
                              label: const Text(
                                'Xóa khỏi DS',
                                style: TextStyle(
                                    color: Colors.redAccent,
                                    fontWeight: FontWeight.w600),
                              ),
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(
                                    color: Color(0x66F87171)),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                            ),
                          ),
                        )
                      else
                        Expanded(
                          child: SizedBox(
                            height: 44,
                            child: OutlinedButton(
                              onPressed: () => Navigator.of(context).pop(),
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(color: Colors.white24),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              child: const Text(
                                'Đóng',
                                style: TextStyle(color: Colors.white),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _GalleryPreviewDialog extends StatefulWidget {
  final List<GalleryEntry> entries;
  final int initialIndex;
  final Future<Uint8List?> Function(String uri) onReadBytes;
  final Future<void> Function(GalleryEntry entry) onShare;
  final Future<void> Function(GalleryEntry entry, int index) onDownload;
  final Future<void> Function(GalleryEntry entry) onDelete;

  const _GalleryPreviewDialog({
    required this.entries,
    required this.initialIndex,
    required this.onReadBytes,
    required this.onShare,
    required this.onDownload,
    required this.onDelete,
  });

  @override
  State<_GalleryPreviewDialog> createState() => _GalleryPreviewDialogState();
}

class _GalleryPreviewDialogState extends State<_GalleryPreviewDialog> {
  late final PageController _pageController;
  late List<GalleryEntry> _entries;
  late int _currentIndex;
  final Map<String, Uint8List?> _bytesCache = {};
  final Set<String> _loadingUris = {};
  final Set<String> _precachedUris = {};
  bool _deleting = false;

  @override
  void initState() {
    super.initState();
    _entries = List<GalleryEntry>.of(widget.entries);
    _currentIndex = widget.initialIndex.clamp(0, _entries.length - 1);
    _pageController = PageController(initialPage: _currentIndex);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ensureLoaded(_currentIndex);
    });
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _ensureLoaded(int centerIdx) {
    final Set<String> keepUris = {};
    for (int d = -2; d <= 2; d++) {
      final idx = centerIdx + d;
      if (idx >= 0 && idx < _entries.length) {
        keepUris.add(_entries[idx].uri);
      }
    }
    _bytesCache.removeWhere((u, _) => !keepUris.contains(u));
    _precachedUris.removeWhere((u) => !keepUris.contains(u));
    for (final idx in [centerIdx, centerIdx - 1, centerIdx + 1]) {
      if (idx >= 0 && idx < _entries.length) {
        _loadUri(_entries[idx].uri);
      }
    }
  }

  Future<void> _loadUri(String uri) async {
    if (_bytesCache.containsKey(uri)) {
      final bytes = _bytesCache[uri];
      if (bytes != null &&
          bytes.isNotEmpty &&
          !_precachedUris.contains(uri) &&
          mounted) {
        _precachedUris.add(uri);
        unawaited(
          precacheImage(MemoryImage(bytes), context).catchError((_) {}),
        );
      }
      return;
    }
    if (_loadingUris.contains(uri)) return;
    _loadingUris.add(uri);
    try {
      final bytes = await widget.onReadBytes(uri);
      if (mounted) {
        setState(() {
          _bytesCache[uri] = bytes;
        });
        if (bytes != null && bytes.isNotEmpty) {
          _precachedUris.add(uri);
          unawaited(
            precacheImage(MemoryImage(bytes), context).catchError((_) {}),
          );
        }
      }
    } finally {
      _loadingUris.remove(uri);
    }
  }

  void _goToPage(int index) {
    if (index < 0 || index >= _entries.length) return;
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _handleDeleteCurrent() async {
    if (_deleting || _entries.isEmpty) return;
    setState(() => _deleting = true);
    final removed = _entries[_currentIndex];
    await widget.onDelete(removed);
    if (!mounted) return;
    _entries.removeAt(_currentIndex);
    _bytesCache.remove(removed.uri);
    _precachedUris.remove(removed.uri);
    if (_entries.isEmpty) {
      Navigator.of(context).pop();
      return;
    }
    final int nextIdx = _currentIndex.clamp(0, _entries.length - 1);
    setState(() {
      _deleting = false;
      _currentIndex = nextIdx;
    });
    _pageController.jumpToPage(nextIdx);
    _ensureLoaded(nextIdx);
  }

  @override
  Widget build(BuildContext context) {
    final GalleryEntry current = _entries[_currentIndex];
    final bool hasMultiple = _entries.length > 1;

    return Dialog(
      backgroundColor: const Color(0xFF1A1D24),
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 6, 6),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              current.name.isNotEmpty
                                  ? current.name
                                  : 'Bộ sưu tập #${_currentIndex + 1}',
                              overflow: TextOverflow.ellipsis,
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          if (hasMultiple) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0x336C5CE7),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '${_currentIndex + 1}/${_entries.length}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Color(0xFFA29BFE),
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (current.folder.isNotEmpty)
                        Text(
                          'Thư mục: ${current.folder}',
                          style: const TextStyle(
                              color: Colors.white54, fontSize: 11),
                        ),
                    ],
                  ),
                ),
                if (hasMultiple) ...[
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.chevron_left),
                    onPressed: _currentIndex > 0
                        ? () => _goToPage(_currentIndex - 1)
                        : null,
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.chevron_right),
                    onPressed: _currentIndex < _entries.length - 1
                        ? () => _goToPage(_currentIndex + 1)
                        : null,
                  ),
                ],
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          SizedBox(
            width: double.maxFinite,
            height: MediaQuery.of(context).size.height * 0.54,
            child: PageView.builder(
              controller: _pageController,
              itemCount: _entries.length,
              allowImplicitScrolling: true,
              physics: const PageScrollPhysics(parent: BouncingScrollPhysics()),
              onPageChanged: (idx) {
                setState(() => _currentIndex = idx);
                _ensureLoaded(idx);
              },
              itemBuilder: (context, idx) {
                final entry = _entries[idx];
                if (!_bytesCache.containsKey(entry.uri)) {
                  _loadUri(entry.uri);
                  return const Center(child: CircularProgressIndicator());
                }
                final bytes = _bytesCache[entry.uri];
                if (bytes == null || bytes.isEmpty) {
                  return const Center(
                    child: Text(
                      'Ảnh đã bị dời đi hoặc xóa khỏi thư mục',
                      style: TextStyle(color: Colors.white54),
                    ),
                  );
                }
                return _ZoomableImagePage(bytes: bytes);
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
                      onPressed: () => widget.onShare(current),
                      icon: const Icon(Icons.share, color: Colors.white),
                      label: const Text(
                        'Chia sẻ',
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
                const SizedBox(width: 8),
                SizedBox(
                  height: 44,
                  child: OutlinedButton(
                    onPressed: () => widget.onDownload(current, _currentIndex),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white24),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Icon(Icons.download),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  height: 44,
                  child: OutlinedButton(
                    onPressed: _deleting ? null : _handleDeleteCurrent,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.redAccent,
                      side: const BorderSide(color: Colors.redAccent),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: _deleting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.redAccent,
                            ),
                          )
                        : const Icon(Icons.delete_outline),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PresetNameDialog extends StatefulWidget {
  final String initialName;
  const _PresetNameDialog({required this.initialName});

  @override
  State<_PresetNameDialog> createState() => _PresetNameDialogState();
}

class _PresetNameDialogState extends State<_PresetNameDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: const Color(0xFF1A1D24),
      title: const Text('Lưu khuôn mặt mẫu'),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (v) => Navigator.of(context).pop(v),
        decoration: InputDecoration(
          labelText: 'Tên mẫu',
          filled: true,
          fillColor: const Color(0xFF12151C),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Hủy'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.of(context).pop(_ctrl.text),
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFF6C5CE7),
          ),
          child: const Text('Lưu', style: TextStyle(color: Colors.white)),
        ),
      ],
    );
  }
}

class _BatchSettingsBottomSheet extends StatefulWidget {
  final String albumName;
  final int maxBatchLimit;
  final int concurrency;
  final ImageQualityMode imageQualityMode;
  final OutputImageFormat outputImageFormat;
  final bool autoRetry;
  final bool runInBackground;
  final bool keepScreenOn;
  final bool notifyOnDone;
  final SaveFolderMode folderMode;
  final String customFolderName;
  final String Function(String raw) sanitizeFolder;
  final Future<bool> Function() onCheckBatteryExempt;
  final Future<void> Function() onRequestBatteryExempt;
  final Future<Map<String, dynamic>> Function() onExportBackup;
  final Future<Map<String, dynamic>> Function() onImportBackup;
  final void Function({
    required int maxBatchLimit,
    required int concurrency,
    required ImageQualityMode imageQualityMode,
    required OutputImageFormat outputImageFormat,
    required bool autoRetry,
    required bool runInBackground,
    required bool keepScreenOn,
    required bool notifyOnDone,
    required SaveFolderMode folderMode,
    required String customFolderName,
  }) onChanged;

  const _BatchSettingsBottomSheet({
    required this.albumName,
    required this.maxBatchLimit,
    required this.concurrency,
    required this.imageQualityMode,
    required this.outputImageFormat,
    required this.autoRetry,
    required this.runInBackground,
    required this.keepScreenOn,
    required this.notifyOnDone,
    required this.folderMode,
    required this.customFolderName,
    required this.sanitizeFolder,
    required this.onCheckBatteryExempt,
    required this.onRequestBatteryExempt,
    required this.onExportBackup,
    required this.onImportBackup,
    required this.onChanged,
  });

  @override
  State<_BatchSettingsBottomSheet> createState() =>
      _BatchSettingsBottomSheetState();
}

class _BatchSettingsBottomSheetState extends State<_BatchSettingsBottomSheet> {
  static const List<int> _limitOptions = [20, 50, 100, 200, 0];
  static const List<int> _concurrencyOptions = [1, 2];

  late int _maxBatchLimit;
  late int _concurrency;
  late ImageQualityMode _imageQualityMode;
  late OutputImageFormat _outputImageFormat;
  late bool _autoRetry;
  late bool _runInBackground;
  late bool _keepScreenOn;
  late bool _notifyOnDone;
  bool? _batteryExempt;
  bool _backupBusy = false;
  String? _backupMsg;
  bool _backupIsError = false;
  late SaveFolderMode _folderMode;
  late final TextEditingController _folderCtrl;

  @override
  void initState() {
    super.initState();
    _maxBatchLimit = widget.maxBatchLimit;
    _concurrency = widget.concurrency.clamp(1, 2);
    _imageQualityMode = widget.imageQualityMode;
    _outputImageFormat = widget.outputImageFormat;
    _autoRetry = widget.autoRetry;
    _runInBackground = widget.runInBackground;
    _keepScreenOn = widget.keepScreenOn;
    _notifyOnDone = widget.notifyOnDone;
    _folderMode = widget.folderMode;
    _folderCtrl = TextEditingController(text: widget.customFolderName);
    unawaited(_refreshBatteryStatus());
  }

  Future<void> _refreshBatteryStatus() async {
    final exempt = await widget.onCheckBatteryExempt();
    if (mounted) {
      setState(() => _batteryExempt = exempt);
    }
  }

  @override
  void dispose() {
    _folderCtrl.dispose();
    super.dispose();
  }

  void _emit() {
    widget.onChanged(
      maxBatchLimit: _maxBatchLimit,
      concurrency: _concurrency,
      imageQualityMode: _imageQualityMode,
      outputImageFormat: _outputImageFormat,
      autoRetry: _autoRetry,
      runInBackground: _runInBackground,
      keepScreenOn: _keepScreenOn,
      notifyOnDone: _notifyOnDone,
      folderMode: _folderMode,
      customFolderName: _folderCtrl.text,
    );
  }

  String _previewPath() {
    switch (_folderMode) {
      case SaveFolderMode.defaultRoot:
        return widget.albumName;
      case SaveFolderMode.byDate:
        final now = DateTime.now();
        final m = now.month.toString().padLeft(2, '0');
        final d = now.day.toString().padLeft(2, '0');
        return '${widget.albumName}/${now.year}-$m-$d';
      case SaveFolderMode.custom:
        final clean = widget.sanitizeFolder(_folderCtrl.text);
        return clean.isEmpty ? widget.albumName : '${widget.albumName}/$clean';
    }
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
              const Text(
                'Cài đặt chạy batch & thư mục lưu',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              const Text(
                'Số ảnh tối đa mỗi đợt',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: _limitOptions.map((opt) {
                  final label = opt == 0 ? 'Không giới hạn' : '$opt ảnh';
                  return ChoiceChip(
                    label: Text(label),
                    selected: _maxBatchLimit == opt,
                    onSelected: (_) {
                      setState(() => _maxBatchLimit = opt);
                      _emit();
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              const Text(
                'Số ảnh xử lý cùng lúc (tối đa 2)',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: _concurrencyOptions.map((opt) {
                  final label = opt == 1
                      ? '1 ảnh (ổn định nhất)'
                      : '2 ảnh cùng lúc (tự hạ về 1 nếu web bận)';
                  return ChoiceChip(
                    label: Text(label),
                    selected: _concurrency == opt,
                    onSelected: (_) {
                      setState(() => _concurrency = opt);
                      _emit();
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              const Text(
                'Chất lượng ảnh đầu vào',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              const Text(
                'Mặc định giữ nguyên độ phân giải gốc 100% khi chọn ảnh để kết quả sắc nét nhất.',
                style: TextStyle(color: Colors.white54, fontSize: 12),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('Ảnh gốc 100% (nét nhất)'),
                    selected: _imageQualityMode == ImageQualityMode.original,
                    onSelected: (_) {
                      setState(
                        () => _imageQualityMode = ImageQualityMode.original,
                      );
                      _emit();
                    },
                  ),
                  ChoiceChip(
                    label: const Text('Nén nhẹ 2048px (tải nhanh hơn)'),
                    selected: _imageQualityMode == ImageQualityMode.balanced,
                    onSelected: (_) {
                      setState(
                        () => _imageQualityMode = ImageQualityMode.balanced,
                      );
                      _emit();
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const Text(
                'Định dạng ảnh xuất ra',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              const Text(
                'Tự động chuyển ảnh .webp từ web sang JPEG (.jpg chất lượng 96%) để tương thích mọi thiết bị & ứng dụng.',
                style: TextStyle(color: Colors.white54, fontSize: 12),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('JPEG (.jpg — phổ biến nhất)'),
                    selected: _outputImageFormat == OutputImageFormat.jpg,
                    onSelected: (_) {
                      setState(
                        () => _outputImageFormat = OutputImageFormat.jpg,
                      );
                      _emit();
                    },
                  ),
                  ChoiceChip(
                    label: const Text('Gốc từ web (.webp / .png)'),
                    selected: _outputImageFormat == OutputImageFormat.original,
                    onSelected: (_) {
                      setState(
                        () => _outputImageFormat = OutputImageFormat.original,
                      );
                      _emit();
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Divider(color: Colors.white12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Tự động thử lại thông minh khi lỗi mạng / web quá tải',
                  style: TextStyle(fontSize: 14),
                ),
                subtitle: const Text(
                  'Gặp ảnh lỗi tạm thời sẽ qua ảnh tiếp theo, rồi tự quay lại thử sau (tối đa 3 lượt)',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
                activeColor: const Color(0xFF6C5CE7),
                value: _autoRetry,
                onChanged: (v) {
                  setState(() => _autoRetry = v);
                  _emit();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Chạy ngầm liên tục khi chuyển sang app khác',
                  style: TextStyle(fontSize: 14),
                ),
                subtitle: const Text(
                  'Dùng dịch vụ nền Android + giữ timer WebView hoạt động và hiện tiến độ trên thanh thông báo',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
                activeColor: const Color(0xFF6C5CE7),
                value: _runInBackground,
                onChanged: (v) {
                  setState(() => _runInBackground = v);
                  _emit();
                },
              ),
              if (_runInBackground)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1F232C),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _batteryExempt == true
                          ? const Color(0x552ECC71)
                          : const Color(0x55FBBF24),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _batteryExempt == true
                            ? Icons.verified_user
                            : Icons.battery_saver,
                        size: 18,
                        color: _batteryExempt == true
                            ? Colors.greenAccent
                            : Colors.amberAccent,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _batteryExempt == true
                              ? 'Đã tắt giới hạn pin — chạy ngầm ổn định'
                              : 'Khuyên dùng: Tắt tối ưu pin để Samsung/Android không đóng app khi chạy ngầm',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.white70,
                          ),
                        ),
                      ),
                      if (_batteryExempt != true)
                        TextButton(
                          onPressed: () async {
                            await widget.onRequestBatteryExempt();
                            await Future.delayed(
                                const Duration(milliseconds: 800));
                            await _refreshBatteryStatus();
                          },
                          child: const Text('Bật ngay'),
                        ),
                    ],
                  ),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Giữ màn hình luôn sáng khi đang chạy',
                  style: TextStyle(fontSize: 14),
                ),
                subtitle: const Text(
                  'Tránh tắt màn hình khi đang mở trực tiếp ứng dụng',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
                activeColor: const Color(0xFF6C5CE7),
                value: _keepScreenOn,
                onChanged: (v) {
                  setState(() => _keepScreenOn = v);
                  _emit();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Rung & thông báo khi chạy xong',
                  style: TextStyle(fontSize: 14),
                ),
                activeColor: const Color(0xFF6C5CE7),
                value: _notifyOnDone,
                onChanged: (v) {
                  setState(() => _notifyOnDone = v);
                  _emit();
                },
              ),
              const Divider(color: Colors.white12),
              const SizedBox(height: 6),
              const Text(
                'Thư mục lưu ảnh kết quả',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('Mặc định'),
                    selected: _folderMode == SaveFolderMode.defaultRoot,
                    onSelected: (_) {
                      setState(() => _folderMode = SaveFolderMode.defaultRoot);
                      _emit();
                    },
                  ),
                  ChoiceChip(
                    label: const Text('Theo ngày'),
                    selected: _folderMode == SaveFolderMode.byDate,
                    onSelected: (_) {
                      setState(() => _folderMode = SaveFolderMode.byDate);
                      _emit();
                    },
                  ),
                  ChoiceChip(
                    label: const Text('Tùy chỉnh'),
                    selected: _folderMode == SaveFolderMode.custom,
                    onSelected: (_) {
                      setState(() => _folderMode = SaveFolderMode.custom);
                      _emit();
                    },
                  ),
                ],
              ),
              if (_folderMode == SaveFolderMode.custom) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _folderCtrl,
                  onChanged: (_) {
                    setState(() {});
                    _emit();
                  },
                  decoration: InputDecoration(
                    labelText: 'Tên thư mục con (ví dụ: Bo_Anh_Bien)',
                    filled: true,
                    fillColor: const Color(0xFF1F242E),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFF1F242E),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.folder_outlined,
                        size: 16, color: Color(0xFFA29BFE)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Pictures/${_previewPath()}',
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              const Divider(color: Colors.white12),
              const SizedBox(height: 6),
              const Text(
                'Sao lưu & Khôi phục tài khoản, cài đặt',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              const Text(
                'Khi cập nhật phiên bản mới, chỉ cần bấm cài đè APK (không gỡ bản cũ) để giữ nguyên tài khoản. Có thể xuất tệp .json dự phòng khi đổi máy hoặc đồng bộ Web.',
                style: TextStyle(color: Colors.white54, fontSize: 12),
              ),
              if (_backupMsg != null) ...[
                const SizedBox(height: 6),
                Text(
                  _backupMsg!,
                  style: TextStyle(
                    color:
                        _backupIsError ? Colors.redAccent : Colors.greenAccent,
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _backupBusy
                          ? null
                          : () async {
                              setState(() {
                                _backupBusy = true;
                                _backupMsg = null;
                              });
                              final res = await widget.onExportBackup();
                              if (!mounted) return;
                              setState(() {
                                _backupBusy = false;
                                if (res['cancelled'] == true) return;
                                _backupIsError = res['ok'] != true;
                                _backupMsg =
                                    (res['message'] ?? 'Hoàn tất').toString();
                              });
                            },
                      icon: const Icon(Icons.upload_file, size: 17),
                      label: const Text('Xuất sao lưu'),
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
                      onPressed: _backupBusy
                          ? null
                          : () async {
                              setState(() {
                                _backupBusy = true;
                                _backupMsg = null;
                              });
                              final res = await widget.onImportBackup();
                              if (!mounted) return;
                              if (res['ok'] == true) {
                                final messenger = ScaffoldMessenger.of(context);
                                Navigator.of(context).pop();
                                messenger
                                  ..hideCurrentSnackBar()
                                  ..showSnackBar(
                                    SnackBar(
                                      content: Text((res['message'] ??
                                              'Đã khôi phục sao lưu!')
                                          .toString()),
                                      backgroundColor: Colors.green.shade700,
                                    ),
                                  );
                                return;
                              }
                              setState(() {
                                _backupBusy = false;
                                if (res['cancelled'] == true) return;
                                _backupIsError = true;
                                _backupMsg =
                                    (res['message'] ?? 'Không thể khôi phục')
                                        .toString();
                              });
                            },
                      icon: const Icon(Icons.download_for_offline_outlined,
                          size: 17),
                      label: const Text('Khôi phục'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFFA29BFE),
                        side: const BorderSide(color: Color(0xFF6C5CE7)),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
