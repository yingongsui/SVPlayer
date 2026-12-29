import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/hwdec_mode.dart';
import '../models/js_script.dart';
import '../models/media_item.dart';
import '../models/webdav_server.dart';
import '../scripts/demo_overlay_script.dart';
import 'script_io_service.dart';

enum LibrarySortMode {
  dateDesc('date_desc', 'Date (Newest)'),
  dateAsc('date_asc', 'Date (Oldest)'),
  nameAsc('name_asc', 'Name (A-Z)'),
  nameDesc('name_desc', 'Name (Z-A)'),
  sizeDesc('size_desc', 'Size (Largest)'),
  sizeAsc('size_asc', 'Size (Smallest)');

  const LibrarySortMode(this.storageKey, this.label);

  final String storageKey;
  final String label;

  static LibrarySortMode fromKey(String? key) {
    for (final mode in LibrarySortMode.values) {
      if (mode.storageKey == key) return mode;
    }
    return LibrarySortMode.dateDesc;
  }
}

class AppSettings extends ChangeNotifier {
  AppSettings._(this._prefs);

  static const _keyCustomExtensions = 'custom_extensions';
  static const _keyDisabledDefaultExtensions = 'disabled_default_extensions';
  static const _keyHwdecMode = 'hwdec_mode';
  static const _keyCustomDecodeParamsEnabled = 'custom_decode_params_enabled';
  static const _keyDecodeCorrectPts = 'decode_correct_pts';
  static const _keyDecodeHrSeekFramedrop = 'decode_hr_seek_framedrop';
  static const _keyDecodeAutoSyncRecovery = 'decode_auto_sync_recovery';
  static const _keyDecodeAudioOutput = 'decode_audio_output';
  static const _keyDecodeVideoSync = 'decode_video_sync';
  static const _keyDecodeFramedrop = 'decode_framedrop';
  static const _keyJsOverlayEnabled = 'js_overlay_enabled';
  static const _keyGridView = 'media_library_grid_view';
  static const _keyFolderView = 'media_library_folder_view';
  static const _keySortMode = 'media_library_sort_mode';
  static const _keyDisabledScriptIds = 'disabled_script_ids';
  static const _keyLegacyScriptOverrides = 'js_script_overrides_json';
  static const _keyInstalledScripts = 'installed_js_scripts_json';
  static const _keyDefaultScriptsSeeded = 'default_js_scripts_seeded_v1';
  static const _keyPlaybackPositions = 'playback_positions_json';
  static const _keyPlaybackDurations = 'playback_durations_json';
  static const _keyPlaybackHistory = 'playback_history_json';
  static const _keyScriptStorage = 'js_script_storage_json';
  static const _keyWebDavServers = 'webdav_servers_json';

  static const int _maxSavedPositions = 200;
  static const int maxPlaybackHistory = 30;

  /// Built-in common video file extensions (lowercase, without leading dot).
  static const List<String> defaultExtensions = [
    'mp4',
    'mkv',
    'avi',
    'mov',
    'wmv',
    'flv',
    'webm',
    'rmvb',
    'ts',
    'm2ts',
    'mpg',
    'mpeg',
    '3gp',
    'm4v',
    'vob',
    'f4v',
    'asf',
  ];

  final SharedPreferences _prefs;
  final List<String> _customExtensions = [];
  final Set<String> _disabledDefaultExtensions = {};
  final List<JsScript> _installedScripts = [];
  final Set<String> _disabledScriptIds = {};
  final Map<String, int> _playbackPositionsMs = {};
  final Map<String, int> _playbackDurationsMs = {};
  final List<PlaybackHistoryEntry> _playbackHistory = [];
  final Map<String, dynamic> _scriptStorage = {};
  final List<WebDavServer> _webDavServers = [];
  Timer? _scriptStorageFlushTimer;
  HwdecMode _hwdecMode = HwdecMode.autoSafe;
  bool _customDecodeParamsEnabled = false;
  bool _decodeCorrectPts = true;
  bool _decodeHrSeekFramedrop = true;
  bool _decodeAutoSyncRecovery = true;
  String _decodeAudioOutput = 'audiotrack,opensles';
  String _decodeVideoSync = 'audio';
  String _decodeFramedrop = 'vo';
  bool _jsOverlayEnabled = true;
  bool _isGridView = true;
  bool _isFolderView = true;
  LibrarySortMode _sortMode = LibrarySortMode.dateDesc;

  static Future<AppSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettings._(prefs);
    settings._restore();
    await settings._seedDefaultScriptsIfNeeded();
    return settings;
  }

  /// Creates an instance from SharedPreferences (for tests).
  @visibleForTesting
  static AppSettings fromPrefs(
    SharedPreferences prefs, {
    List<JsScript>? initialScripts,
  }) {
    final settings = AppSettings._(prefs);
    settings._restore();
    if (initialScripts != null) {
      settings._installedScripts
        ..clear()
        ..addAll(initialScripts);
    }
    return settings;
  }

  void _restore() {
    final savedCustom = _prefs.getStringList(_keyCustomExtensions) ?? const [];
    _customExtensions
      ..clear()
      ..addAll(savedCustom.map(normalizeExtension).where((e) => e.isNotEmpty));

    final savedDisabledDefaults =
        _prefs.getStringList(_keyDisabledDefaultExtensions) ?? const [];
    _disabledDefaultExtensions
      ..clear()
      ..addAll(
        savedDisabledDefaults
            .map(normalizeExtension)
            .where((e) => defaultExtensions.contains(e)),
      );

    final savedDisabled =
        _prefs.getStringList(_keyDisabledScriptIds) ?? const [];
    _disabledScriptIds
      ..clear()
      ..addAll(savedDisabled);

    _installedScripts.clear();
    final scriptsRaw = _prefs.getString(_keyInstalledScripts);
    if (scriptsRaw != null && scriptsRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(scriptsRaw) as List<dynamic>;
        for (final entry in decoded) {
          if (entry is Map<String, dynamic>) {
            _installedScripts.add(JsScript.fromJson(entry));
          } else if (entry is Map) {
            _installedScripts
                .add(JsScript.fromJson(Map<String, dynamic>.from(entry)));
          }
        }
      } catch (_) {
        // Ignore corrupted script list.
      }
    }

    _playbackPositionsMs.clear();
    final posRaw = _prefs.getString(_keyPlaybackPositions);
    if (posRaw != null && posRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(posRaw) as Map<String, dynamic>;
        decoded.forEach((key, value) {
          if (value is num && value > 0) {
            _playbackPositionsMs[key] = value.toInt();
          }
        });
      } catch (_) {
        // Ignore corrupted saved positions map.
      }
    }

    _playbackDurationsMs.clear();
    final durRaw = _prefs.getString(_keyPlaybackDurations);
    if (durRaw != null && durRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(durRaw) as Map<String, dynamic>;
        decoded.forEach((key, value) {
          if (value is num && value > 0) {
            _playbackDurationsMs[key] = value.toInt();
          }
        });
      } catch (_) {
        // Ignore corrupted saved durations map.
      }
    }

    _playbackHistory.clear();
    final historyRaw = _prefs.getString(_keyPlaybackHistory);
    if (historyRaw != null && historyRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(historyRaw) as List<dynamic>;
        for (final entry in decoded) {
          Map<String, dynamic>? map;
          if (entry is Map<String, dynamic>) {
            map = entry;
          } else if (entry is Map) {
            map = Map<String, dynamic>.from(entry);
          }
          if (map == null) continue;
          final parsed = PlaybackHistoryEntry.fromJson(map);
          if (parsed.path.isNotEmpty) {
            _playbackHistory.add(parsed);
          }
          if (_playbackHistory.length >= maxPlaybackHistory) break;
        }
      } catch (_) {
        // Ignore corrupted playback history list.
      }
    }

    _scriptStorage.clear();
    final storeRaw = _prefs.getString(_keyScriptStorage);
    if (storeRaw != null && storeRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(storeRaw) as Map<String, dynamic>;
        _scriptStorage.addAll(decoded);
      } catch (_) {
        // Ignore corrupted script storage map.
      }
    }

    _webDavServers.clear();
    final webDavRaw = _prefs.getString(_keyWebDavServers);
    if (webDavRaw != null && webDavRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(webDavRaw) as List<dynamic>;
        for (final entry in decoded) {
          if (entry is Map<String, dynamic>) {
            _webDavServers.add(WebDavServer.fromJson(entry));
          } else if (entry is Map) {
            _webDavServers
                .add(WebDavServer.fromJson(Map<String, dynamic>.from(entry)));
          }
        }
      } catch (_) {
        // Ignore corrupted WebDAV server list.
      }
    }

    _hwdecMode = HwdecMode.fromMpvValue(_prefs.getString(_keyHwdecMode));
    _customDecodeParamsEnabled =
        _prefs.getBool(_keyCustomDecodeParamsEnabled) ?? false;
    _decodeCorrectPts = _prefs.getBool(_keyDecodeCorrectPts) ?? true;
    _decodeHrSeekFramedrop =
        _prefs.getBool(_keyDecodeHrSeekFramedrop) ?? true;
    _decodeAutoSyncRecovery =
        _prefs.getBool(_keyDecodeAutoSyncRecovery) ?? true;
    final savedAo = _prefs.getString(_keyDecodeAudioOutput);
    _decodeAudioOutput = (savedAo == 'opensles')
        ? 'opensles'
        : 'audiotrack,opensles';
    final savedVideoSync = _prefs.getString(_keyDecodeVideoSync);
    _decodeVideoSync =
        (savedVideoSync == 'display-resample') ? 'display-resample' : 'audio';
    final savedFramedrop = _prefs.getString(_keyDecodeFramedrop);
    _decodeFramedrop =
        (savedFramedrop == 'no' || savedFramedrop == 'decoder+vo')
            ? savedFramedrop!
            : 'vo';
    _jsOverlayEnabled = _prefs.getBool(_keyJsOverlayEnabled) ?? true;
    _isGridView = _prefs.getBool(_keyGridView) ?? true;
    _isFolderView = _prefs.getBool(_keyFolderView) ?? true;
    _sortMode = LibrarySortMode.fromKey(_prefs.getString(_keySortMode));
  }

  /// Copies standalone default script assets into user-managed storage once.
  /// Once seeded, users may freely edit or delete any script.
  Future<void> _seedDefaultScriptsIfNeeded() async {
    final alreadySeeded = _prefs.getBool(_keyDefaultScriptsSeeded) ?? false;
    if (alreadySeeded) return;

    final legacyOverrides = <String, String>{};
    final overridesRaw = _prefs.getString(_keyLegacyScriptOverrides);
    if (overridesRaw != null && overridesRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(overridesRaw) as Map<String, dynamic>;
        decoded.forEach((k, v) {
          if (v is String) legacyOverrides[k] = v;
        });
      } catch (_) {
        // Ignore legacy migration errors.
      }
    }

    final defaults = await loadDefaultScriptsFromAssets();
    for (final script in defaults) {
      if (_installedScripts.any((s) => s.id == script.id)) continue;
      final overrideSource = legacyOverrides[script.id];
      _installedScripts.add(
        overrideSource != null
            ? script.copyWith(source: overrideSource)
            : script,
      );
    }

    await _saveInstalledScripts();
    await _prefs.setBool(_keyDefaultScriptsSeeded, true);
  }

  Future<void> _saveInstalledScripts() async {
    final encoded = jsonEncode(
      _installedScripts.map((s) => s.toJson()).toList(),
    );
    await _prefs.setString(_keyInstalledScripts, encoded);
  }

  List<String> get customExtensions => List.unmodifiable(_customExtensions);

  Set<String> get disabledDefaultExtensions =>
      Set.unmodifiable(_disabledDefaultExtensions);

  List<String> get activeDefaultExtensions => defaultExtensions
      .where((e) => !_disabledDefaultExtensions.contains(e))
      .toList(growable: false);

  Set<String> get allExtensions => {
        ...activeDefaultExtensions,
        ..._customExtensions,
      };

  HwdecMode get hwdecMode => _hwdecMode;

  bool get customDecodeParamsEnabled => _customDecodeParamsEnabled;
  bool get decodeCorrectPts => _decodeCorrectPts;
  bool get decodeHrSeekFramedrop => _decodeHrSeekFramedrop;
  bool get decodeAutoSyncRecovery => _decodeAutoSyncRecovery;
  String get decodeAudioOutput => _decodeAudioOutput;
  String get decodeVideoSync => _decodeVideoSync;
  String get decodeFramedrop => _decodeFramedrop;

  bool get effectiveCorrectPts =>
      _customDecodeParamsEnabled ? _decodeCorrectPts : true;
  bool get effectiveHrSeekFramedrop =>
      _customDecodeParamsEnabled ? _decodeHrSeekFramedrop : true;
  bool get effectiveAutoSyncRecovery =>
      _customDecodeParamsEnabled ? _decodeAutoSyncRecovery : true;
  String get effectiveAudioOutput =>
      _customDecodeParamsEnabled ? _decodeAudioOutput : 'audiotrack,opensles';
  String get effectiveVideoSync =>
      _customDecodeParamsEnabled ? _decodeVideoSync : 'audio';
  String get effectiveFramedrop =>
      _customDecodeParamsEnabled ? _decodeFramedrop : 'vo';

  bool get jsOverlayEnabled => _jsOverlayEnabled;

  bool get isGridView => _isGridView;

  bool get isFolderView => _isFolderView;

  LibrarySortMode get sortMode => _sortMode;

  List<JsScript> get installedScripts => List.unmodifiable(_installedScripts);

  bool isScriptEnabled(String scriptId) =>
      !_disabledScriptIds.contains(scriptId);

  List<JsScript> get enabledScripts =>
      _installedScripts.where((s) => isScriptEnabled(s.id)).toList();

  String getScriptSource(JsScript script) => script.source;

  Future<JsScript> addScript({
    required String name,
    required String source,
    String version = '1.0.0',
    String description = '',
    String origin = 'user',
    String? sourceUrl,
    String? id,
  }) async {
    final meta = ScriptIoService.parseMetadata(source);
    final resolvedName = name.trim().isNotEmpty
        ? name.trim()
        : (meta.name ?? 'Untitled Script');
    final resolvedVersion = meta.version ?? version;
    final resolvedDesc = description.trim().isNotEmpty
        ? description.trim()
        : (meta.description ?? 'User JS script');

    var resolvedId = id ?? 'user.${DateTime.now().microsecondsSinceEpoch}';
    if (_installedScripts.any((s) => s.id == resolvedId)) {
      resolvedId = '$resolvedId.${DateTime.now().microsecondsSinceEpoch}';
    }

    final script = JsScript(
      id: resolvedId,
      name: resolvedName,
      version: resolvedVersion,
      description: resolvedDesc,
      source: source,
      origin: origin,
      sourceUrl: sourceUrl,
    );

    _installedScripts.add(script);
    await _saveInstalledScripts();
    notifyListeners();
    return script;
  }

  Future<bool> updateScriptSource(String scriptId, String newSource) async {
    final index = _installedScripts.indexWhere((s) => s.id == scriptId);
    if (index < 0) return false;

    final existing = _installedScripts[index];
    final meta = ScriptIoService.parseMetadata(newSource);
    _installedScripts[index] = existing.copyWith(
      source: newSource,
      name: meta.name ?? existing.name,
      version: meta.version ?? existing.version,
      description: meta.description ?? existing.description,
    );
    await _saveInstalledScripts();
    notifyListeners();
    return true;
  }

  Future<bool> deleteScript(String scriptId) async {
    final index = _installedScripts.indexWhere((s) => s.id == scriptId);
    if (index < 0) return false;
    _installedScripts.removeAt(index);
    _disabledScriptIds.remove(scriptId);
    await _saveInstalledScripts();
    await _prefs.setStringList(
      _keyDisabledScriptIds,
      _disabledScriptIds.toList(),
    );
    notifyListeners();
    return true;
  }

  /// Restores any deleted default scripts from standalone app assets.
  Future<int> restoreDefaultScripts({List<JsScript>? defaultsOverride}) async {
    final defaults = defaultsOverride ?? await loadDefaultScriptsFromAssets();
    var restored = 0;
    for (final script in defaults) {
      if (_installedScripts.any((s) => s.id == script.id)) continue;
      _installedScripts.add(script);
      _disabledScriptIds.remove(script.id);
      restored++;
    }
    if (restored > 0) {
      await _saveInstalledScripts();
      await _prefs.setStringList(
        _keyDisabledScriptIds,
        _disabledScriptIds.toList(),
      );
      notifyListeners();
    }
    return restored;
  }

  Map<String, dynamic> get scriptStorageSnapshot =>
      Map.unmodifiable(_scriptStorage);

  dynamic getScriptStorageValue(String key) => _scriptStorage[key];

  Future<void> setScriptStorageValue(String key, dynamic value) async {
    if (key.isEmpty) return;
    if (value == null) {
      _scriptStorage.remove(key);
    } else {
      _scriptStorage[key] = value;
    }
    _scriptStorageFlushTimer?.cancel();
    _scriptStorageFlushTimer = Timer(
      const Duration(milliseconds: 300),
      () => _prefs.setString(_keyScriptStorage, jsonEncode(_scriptStorage)),
    );
  }

  @override
  void dispose() {
    if (_scriptStorageFlushTimer?.isActive == true) {
      _scriptStorageFlushTimer!.cancel();
      _prefs.setString(_keyScriptStorage, jsonEncode(_scriptStorage));
    }
    super.dispose();
  }

  Duration? getPlaybackPosition(String mediaPath) {
    final ms = _playbackPositionsMs[mediaPath];
    if (ms == null || ms <= 0) return null;
    return Duration(milliseconds: ms);
  }

  Duration? getPlaybackDuration(String mediaPath) {
    final ms = _playbackDurationsMs[mediaPath];
    if (ms == null || ms <= 0) return null;
    return Duration(milliseconds: ms);
  }

  /// Returns saved watch progress in `0.0..1.0`, or `null` if unknown.
  double? getPlaybackProgress(String mediaPath) {
    final pos = _playbackPositionsMs[mediaPath];
    final dur = _playbackDurationsMs[mediaPath];
    if (pos == null || dur == null || pos <= 0 || dur <= 0) return null;
    return (pos / dur).clamp(0.0, 1.0);
  }

  Future<void> _savePlaybackMaps() async {
    await Future.wait([
      _prefs.setString(_keyPlaybackPositions, jsonEncode(_playbackPositionsMs)),
      _prefs.setString(_keyPlaybackDurations, jsonEncode(_playbackDurationsMs)),
    ]);
  }

  Future<void> savePlaybackPosition({
    required String mediaPath,
    required Duration position,
    required Duration duration,
  }) async {
    if (mediaPath.isEmpty || duration.inMilliseconds <= 0) return;

    final nearStart = position.inSeconds < 3;
    final remainingMs = duration.inMilliseconds - position.inMilliseconds;
    final nearEnd =
        remainingMs < 5000 || (position.inMilliseconds / duration.inMilliseconds) >= 0.98;

    if (nearStart || nearEnd) {
      final removedPos = _playbackPositionsMs.remove(mediaPath) != null;
      final removedDur = _playbackDurationsMs.remove(mediaPath) != null;
      if (removedPos || removedDur) {
        await _savePlaybackMaps();
      }
      return;
    }

    _playbackPositionsMs.remove(mediaPath);
    _playbackPositionsMs[mediaPath] = position.inMilliseconds;
    _playbackDurationsMs.remove(mediaPath);
    _playbackDurationsMs[mediaPath] = duration.inMilliseconds;
    while (_playbackPositionsMs.length > _maxSavedPositions) {
      final oldest = _playbackPositionsMs.keys.first;
      _playbackPositionsMs.remove(oldest);
      _playbackDurationsMs.remove(oldest);
    }
    await _savePlaybackMaps();
  }

  Future<void> clearPlaybackPosition(String mediaPath) async {
    final removedPos = _playbackPositionsMs.remove(mediaPath) != null;
    final removedDur = _playbackDurationsMs.remove(mediaPath) != null;
    if (removedPos || removedDur) {
      await _savePlaybackMaps();
    }
  }

  List<PlaybackHistoryEntry> get playbackHistory =>
      List.unmodifiable(_playbackHistory);

  Future<void> _savePlaybackHistory() async {
    final encoded = jsonEncode(_playbackHistory.map((e) => e.toJson()).toList());
    await _prefs.setString(_keyPlaybackHistory, encoded);
  }

  Future<void> recordPlaybackHistory(MediaItem item) async {
    if (item.path.isEmpty) return;
    _playbackHistory.removeWhere((e) => e.path == item.path);
    _playbackHistory.insert(0, PlaybackHistoryEntry.fromMediaItem(item));
    if (_playbackHistory.length > maxPlaybackHistory) {
      _playbackHistory.removeRange(maxPlaybackHistory, _playbackHistory.length);
    }
    await _savePlaybackHistory();
    notifyListeners();
  }

  Future<void> removePlaybackHistoryEntry(String path) async {
    final before = _playbackHistory.length;
    _playbackHistory.removeWhere((e) => e.path == path);
    if (_playbackHistory.length != before) {
      await _savePlaybackHistory();
      notifyListeners();
    }
  }

  Future<void> clearPlaybackHistory() async {
    if (_playbackHistory.isEmpty) return;
    _playbackHistory.clear();
    await _savePlaybackHistory();
    notifyListeners();
  }

  Future<void> clearPlaybackPositionsByPrefix(String urlPrefix) async {
    if (urlPrefix.isEmpty) return;
    final beforePos = _playbackPositionsMs.length;
    final beforeDur = _playbackDurationsMs.length;
    final beforeHist = _playbackHistory.length;
    _playbackPositionsMs.removeWhere((key, _) => key.startsWith(urlPrefix));
    _playbackDurationsMs.removeWhere((key, _) => key.startsWith(urlPrefix));
    _playbackHistory.removeWhere((e) => e.path.startsWith(urlPrefix));
    if (_playbackPositionsMs.length != beforePos ||
        _playbackDurationsMs.length != beforeDur) {
      await _savePlaybackMaps();
    }
    if (_playbackHistory.length != beforeHist) {
      await _savePlaybackHistory();
      notifyListeners();
    }
  }

  Future<void> movePlaybackPosition(String oldPath, String newPath) async {
    final savedPos = _playbackPositionsMs.remove(oldPath);
    final savedDur = _playbackDurationsMs.remove(oldPath);
    if (savedPos == null && savedDur == null) return;
    if (savedPos != null) _playbackPositionsMs[newPath] = savedPos;
    if (savedDur != null) _playbackDurationsMs[newPath] = savedDur;
    await _savePlaybackMaps();
  }

  static String normalizeExtension(String raw) {
    var value = raw.trim().toLowerCase();
    while (value.startsWith('.')) {
      value = value.substring(1);
    }
    return value.replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  Future<List<String>> addCustomExtensions(String rawInput) async {
    final tokens = rawInput.split(RegExp(r'[,;\s]+'));
    final added = <String>[];
    var changedCustom = false;
    var changedDefaults = false;
    for (final token in tokens) {
      final normalized = normalizeExtension(token);
      if (normalized.isEmpty) continue;
      if (defaultExtensions.contains(normalized)) {
        if (_disabledDefaultExtensions.remove(normalized)) {
          changedDefaults = true;
          added.add(normalized);
        }
        continue;
      }
      if (_customExtensions.contains(normalized)) continue;
      _customExtensions.add(normalized);
      changedCustom = true;
      added.add(normalized);
    }
    if (changedCustom) {
      await _prefs.setStringList(_keyCustomExtensions, _customExtensions);
    }
    if (changedDefaults) {
      await _prefs.setStringList(
        _keyDisabledDefaultExtensions,
        _disabledDefaultExtensions.toList(),
      );
    }
    if (added.isNotEmpty) {
      notifyListeners();
    }
    return added;
  }

  /// Removes a custom extension or hides a built-in extension from scanning.
  Future<bool> removeExtension(String ext) async {
    final normalized = normalizeExtension(ext);
    if (normalized.isEmpty) return false;
    if (defaultExtensions.contains(normalized)) {
      if (!_disabledDefaultExtensions.add(normalized)) return false;
      await _prefs.setStringList(
        _keyDisabledDefaultExtensions,
        _disabledDefaultExtensions.toList(),
      );
      notifyListeners();
      return true;
    }
    return removeCustomExtension(normalized);
  }

  /// Restores all previously removed built-in video extensions.
  Future<int> restoreDefaultExtensions() async {
    final count = _disabledDefaultExtensions.length;
    if (count == 0) return 0;
    _disabledDefaultExtensions.clear();
    await _prefs.setStringList(_keyDisabledDefaultExtensions, const []);
    notifyListeners();
    return count;
  }

  Future<bool> removeCustomExtension(String ext) async {
    final normalized = normalizeExtension(ext);
    final removed = _customExtensions.remove(normalized);
    if (removed) {
      await _prefs.setStringList(_keyCustomExtensions, _customExtensions);
      notifyListeners();
    }
    return removed;
  }

  Future<void> setHwdecMode(HwdecMode mode) async {
    if (_hwdecMode == mode) return;
    _hwdecMode = mode;
    await _prefs.setString(_keyHwdecMode, mode.mpvValue);
    notifyListeners();
  }

  Future<void> setCustomDecodeParamsEnabled(bool enabled) async {
    if (_customDecodeParamsEnabled == enabled) return;
    _customDecodeParamsEnabled = enabled;
    await _prefs.setBool(_keyCustomDecodeParamsEnabled, enabled);
    notifyListeners();
  }

  Future<void> setDecodeCorrectPts(bool value) async {
    if (_decodeCorrectPts == value) return;
    _decodeCorrectPts = value;
    await _prefs.setBool(_keyDecodeCorrectPts, value);
    notifyListeners();
  }

  Future<void> setDecodeHrSeekFramedrop(bool value) async {
    if (_decodeHrSeekFramedrop == value) return;
    _decodeHrSeekFramedrop = value;
    await _prefs.setBool(_keyDecodeHrSeekFramedrop, value);
    notifyListeners();
  }

  Future<void> setDecodeAutoSyncRecovery(bool value) async {
    if (_decodeAutoSyncRecovery == value) return;
    _decodeAutoSyncRecovery = value;
    await _prefs.setBool(_keyDecodeAutoSyncRecovery, value);
    notifyListeners();
  }

  Future<void> setDecodeAudioOutput(String value) async {
    if (_decodeAudioOutput == value) return;
    _decodeAudioOutput = value;
    await _prefs.setString(_keyDecodeAudioOutput, value);
    notifyListeners();
  }

  Future<void> setDecodeVideoSync(String value) async {
    if (_decodeVideoSync == value) return;
    _decodeVideoSync = value;
    await _prefs.setString(_keyDecodeVideoSync, value);
    notifyListeners();
  }

  Future<void> setDecodeFramedrop(String value) async {
    if (_decodeFramedrop == value) return;
    _decodeFramedrop = value;
    await _prefs.setString(_keyDecodeFramedrop, value);
    notifyListeners();
  }

  Future<void> setJsOverlayEnabled(bool enabled) async {
    if (_jsOverlayEnabled == enabled) return;
    _jsOverlayEnabled = enabled;
    await _prefs.setBool(_keyJsOverlayEnabled, enabled);
    notifyListeners();
  }

  List<WebDavServer> get webDavServers => List.unmodifiable(_webDavServers);

  WebDavServer? getWebDavServer(String id) {
    for (final server in _webDavServers) {
      if (server.id == id) return server;
    }
    return null;
  }

  Future<void> _saveWebDavServers() async {
    final encoded = jsonEncode(_webDavServers.map((s) => s.toJson()).toList());
    await _prefs.setString(_keyWebDavServers, encoded);
  }

  Future<void> addWebDavServer(WebDavServer server) async {
    _webDavServers.add(server);
    await _saveWebDavServers();
    notifyListeners();
  }

  Future<void> updateWebDavServer(WebDavServer server) async {
    final idx = _webDavServers.indexWhere((s) => s.id == server.id);
    if (idx < 0) return;
    _webDavServers[idx] = server;
    await _saveWebDavServers();
    notifyListeners();
  }

  Future<bool> deleteWebDavServer(String serverId) async {
    final idx = _webDavServers.indexWhere((s) => s.id == serverId);
    if (idx < 0) return false;
    _webDavServers.removeAt(idx);
    await _saveWebDavServers();
    notifyListeners();
    return true;
  }

  Future<void> setGridView(bool grid) async {
    if (_isGridView == grid) return;
    _isGridView = grid;
    await _prefs.setBool(_keyGridView, grid);
    notifyListeners();
  }

  Future<void> setFolderView(bool folder) async {
    if (_isFolderView == folder) return;
    _isFolderView = folder;
    await _prefs.setBool(_keyFolderView, folder);
    notifyListeners();
  }

  Future<void> setSortMode(LibrarySortMode mode) async {
    if (_sortMode == mode) return;
    _sortMode = mode;
    await _prefs.setString(_keySortMode, mode.storageKey);
    notifyListeners();
  }

  Future<void> setScriptEnabled(String scriptId, bool enabled) async {
    final changed = enabled
        ? _disabledScriptIds.remove(scriptId)
        : _disabledScriptIds.add(scriptId);
    if (!changed) return;
    await _prefs.setStringList(
      _keyDisabledScriptIds,
      _disabledScriptIds.toList(),
    );
    notifyListeners();
  }
}
