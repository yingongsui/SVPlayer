import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../models/media_item.dart';
import '../models/webdav_server.dart';
import '../services/app_settings.dart';
import '../services/media_file_service.dart';
import '../services/media_scanner.dart';
import '../widgets/floating_pill.dart';
import '../widgets/sv_menu_sheet.dart';
import '../widgets/sv_player_view.dart';
import '../widgets/video_thumbnail_view.dart';
import 'settings_page.dart';
import '../services/secret_store.dart';
import '../services/thumbnail_service.dart';
import '../services/webdav_service.dart';

class _BreadcrumbSegment {
  const _BreadcrumbSegment({
    required this.label,
    required this.path,
  });

  final String label;
  final String? path;
}

class _MediaFolderGroup {
  _MediaFolderGroup({
    required this.path,
    required this.name,
    required this.displayPath,
    required this.items,
  })  : totalBytes = items.fold(0, (sum, item) => sum + item.sizeBytes),
        latestModified = items
            .map((item) => item.modifiedAt)
            .reduce((a, b) => a.isAfter(b) ? a : b);

  final String path;
  final String name;
  final String displayPath;
  final List<MediaItem> items;
  final int totalBytes;
  final DateTime latestModified;

  MediaItem get preview => items.first;

  String get formattedTotalSize {
    final bytes = totalBytes;
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    final mb = kb / 1024;
    if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
    return '${(mb / 1024).toStringAsFixed(2)} GB';
  }
}

class MediaLibraryPage extends StatefulWidget {
  const MediaLibraryPage({
    super.key,
    required this.settings,
    this.scanner = const MediaScanner(),
  });

  final AppSettings settings;
  final MediaScanner scanner;

  @override
  State<MediaLibraryPage> createState() => _MediaLibraryPageState();
}

class _MediaLibraryPageState extends State<MediaLibraryPage> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final GlobalKey<SvPlayerViewState> _playerKey = GlobalKey<SvPlayerViewState>();
  final ValueNotifier<String?> _activeMediaPathNotifier =
      ValueNotifier<String?>(null);
  List<MediaItem> _items = const [];
  List<StorageVolumeInfo> _volumes = const [];
  MediaItem? _activeMediaItem;
  bool _isPlayerFullscreen = false;
  double _playerAspectRatio = 16 / 9;
  bool _loading = true;
  bool _permissionGranted = true;
  bool _allFilesGranted = false;
  bool _permissionBannerDismissed = false;
  bool _searchActive = false;
  int _scanGeneration = 0;
  String? _error;
  String _query = '';
  String? _browsePath;
  final List<String?> _folderHistory = [];
  WebDavServer? _activeWebDavServer;
  String _activeWebDavPassword = '';
  String _webDavDirUrl = '';
  final List<String> _webDavDirHistory = [];
  List<WebDavEntry> _webDavEntries = const [];
  bool _webDavLoading = false;
  String? _webDavError;
  int _webDavLoadGen = 0;
  final Map<String, List<WebDavIndexedFolder>> _webDavIndexedFolders = {};
  final Map<String, String> _webDavPasswords = {};
  final Set<String> _webDavIndexingIds = {};
  final Set<String> _offlineWebDavIds = {};
  int _webDavIndexGen = 0;
  Set<String> _lastExtensions = const {};

  @override
  void initState() {
    super.initState();
    _lastExtensions = widget.settings.allExtensions;
    widget.settings.addListener(_handleSettingsChanged);
    _initAndScan();
  }

  @override
  void dispose() {
    widget.settings.removeListener(_handleSettingsChanged);
    _searchController.dispose();
    _searchFocusNode.dispose();
    _activeMediaPathNotifier.dispose();
    _restoreSystemUi();
    super.dispose();
  }

  Future<void> _restoreSystemUi() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    // Passing an empty list restores SCREEN_ORIENTATION_UNSPECIFIED so Android
    // respects the user's system Auto-Rotate lock instead of forcing rotation.
    await SystemChrome.setPreferredOrientations(const []);
  }

  Future<void> _togglePlayerFullscreen() async {
    final next = !_isPlayerFullscreen;
    setState(() => _isPlayerFullscreen = next);
    if (next) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      await _restoreSystemUi();
    }
  }

  Future<void> _closeInlinePlayer() async {
    if (_isPlayerFullscreen) {
      await _togglePlayerFullscreen();
      return;
    }
    setState(() {
      _activeMediaItem = null;
      _playerAspectRatio = 16 / 9;
    });
    _activeMediaPathNotifier.value = null;
  }

  void _handleSettingsChanged() {
    final currentIds = widget.settings.webDavServers.map((s) => s.id).toSet();
    _webDavIndexedFolders.removeWhere((id, _) => !currentIds.contains(id));
    _webDavPasswords.removeWhere((id, _) => !currentIds.contains(id));
    _offlineWebDavIds.removeWhere((id) => !currentIds.contains(id));
    var needsIndexRefresh = false;
    for (final server in widget.settings.webDavServers) {
      if (!server.indexSubfolders) {
        _webDavIndexedFolders.remove(server.id);
      } else if (!_webDavIndexedFolders.containsKey(server.id) &&
          !_webDavIndexingIds.contains(server.id)) {
        needsIndexRefresh = true;
      }
    }

    if (_activeWebDavServer != null) {
      final updated = widget.settings.getWebDavServer(_activeWebDavServer!.id);
      if (updated == null) {
        _activeWebDavServer = null;
        _activeWebDavPassword = '';
        _webDavDirUrl = '';
        _webDavDirHistory.clear();
        _webDavEntries = const [];
        _webDavLoading = false;
        _webDavError = null;
      } else {
        _activeWebDavServer = updated;
      }
    }
    final currentExts = widget.settings.allExtensions;
    if (currentExts.length != _lastExtensions.length ||
        !currentExts.containsAll(_lastExtensions)) {
      _lastExtensions = currentExts;
      _scan();
    } else if (mounted) {
      setState(() {});
      if (needsIndexRefresh) {
        _refreshWebDavIndexes(force: false);
      }
    }
  }

  Future<void> _initAndScan() async {
    if (Platform.isAndroid) {
      await _checkAndRequestPermissions(requestIfNeeded: true);
    }
    await _loadCachedWebDavIndexes();
    await _scan(refreshWebDav: false);
    _refreshWebDavIndexes(force: true, notifyOffline: false);
  }

  Future<void> _loadCachedWebDavIndexes() async {
    final servers = widget.settings.webDavServers
        .where((s) => s.indexSubfolders)
        .toList();
    if (servers.isEmpty) return;
    final loadedFolders = <String, List<WebDavIndexedFolder>>{};
    final loadedPasswords = <String, String>{};
    for (final server in servers) {
      final cached = await WebDavService.loadCachedIndex(server);
      if (cached != null) {
        loadedFolders[server.id] = cached;
      }
      loadedPasswords[server.id] =
          await SecretStore.instance.readWebDavPassword(server.id);
    }
    if (!mounted) return;
    setState(() {
      _webDavIndexedFolders.addAll(loadedFolders);
      _webDavPasswords.addAll(loadedPasswords);
    });
  }

  Future<void> _refreshWebDavIndexes({
    required bool force,
    bool notifyOffline = false,
  }) async {
    final targets = widget.settings.webDavServers
        .where((s) =>
            force ||
            (s.indexSubfolders && !_webDavIndexedFolders.containsKey(s.id)))
        .toList();
    if (targets.isEmpty) return;
    final gen = ++_webDavIndexGen;
    final exts = widget.settings.allExtensions;
    for (final server in targets) {
      if (!mounted || gen != _webDavIndexGen) return;
      setState(() {
        _webDavIndexingIds.add(server.id);
      });
      try {
        final password =
            await SecretStore.instance.readWebDavPassword(server.id);
        await WebDavService.testConnection(server, password: password);
        if (!mounted || gen != _webDavIndexGen) return;
        if (_offlineWebDavIds.remove(server.id)) {
          _webDavPasswords[server.id] = password;
          setState(() {});
        }
        if (server.indexSubfolders) {
          final folders = await WebDavService.scanRecursive(
            server,
            password: password,
            extensions: exts,
          );
          await WebDavService.saveCachedIndex(server, folders);
          if (!mounted || gen != _webDavIndexGen) return;
          setState(() {
            _webDavPasswords[server.id] = password;
            _webDavIndexedFolders[server.id] = folders;
          });
        } else {
          _webDavPasswords[server.id] = password;
        }
      } catch (_) {
        // Keep the disk cache intact for instant reconnect; only hide offline
        // WebDAV files/folders from the library until reachable again.
        if (!mounted || gen != _webDavIndexGen) return;
        final markedOffline = _offlineWebDavIds.add(server.id);
        if (markedOffline) {
          setState(() {});
        }
        if (notifyOffline) {
          FloatingPill.show(
            context,
            '${server.name} offline - hidden until reconnected',
          );
        }
      } finally {
        _webDavIndexingIds.remove(server.id);
        if (mounted) {
          setState(() {});
        }
      }
    }
  }

  Future<void> _checkAndRequestPermissions({
    bool requestIfNeeded = false,
  }) async {
    final statuses = await Future.wait([
      Permission.videos.status,
      Permission.storage.status,
      Permission.manageExternalStorage.status,
    ]);
    final videosStatus = statuses[0];
    final storageStatus = statuses[1];
    final manageStatus = statuses[2];

    var granted = videosStatus.isGranted ||
        videosStatus.isLimited ||
        storageStatus.isGranted ||
        manageStatus.isGranted;

    if (!granted && requestIfNeeded) {
      if (videosStatus.isPermanentlyDenied) {
        await openAppSettings();
      } else {
        final result = await Permission.videos.request();
        granted = result.isGranted || result.isLimited;
        if (!granted && result.isPermanentlyDenied) {
          await openAppSettings();
        }
      }
      if (!granted) {
        final fallback = await Permission.storage.request();
        granted = fallback.isGranted;
      }
    }

    if (mounted) {
      setState(() {
        _permissionGranted = granted;
        _allFilesGranted = manageStatus.isGranted;
      });
    }
  }

  Future<void> _requestAllFilesPermission() async {
    final status = await Permission.manageExternalStorage.request();
    if (!mounted) return;
    setState(() {
      _allFilesGranted = status.isGranted;
      if (status.isGranted) {
        _permissionGranted = true;
      }
    });
    if (status.isGranted) {
      await _scan();
    }
  }

  Future<void> _scan({bool refreshWebDav = true}) async {
    if (refreshWebDav) {
      _refreshWebDavIndexes(force: true, notifyOffline: true);
    }
    final gen = ++_scanGeneration;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final volumes = await widget.scanner.discoverStorageVolumes();
      final result = await widget.scanner.scanLocalMedia(
        extensions: widget.settings.allExtensions,
        roots: volumes.map((v) => v.path).toList(),
        includeMediaStore: true,
      );
      if (!mounted || gen != _scanGeneration) return;
      final pathStillValid = _browsePath != null &&
          result.any((item) => _isInsideDirectory(item.path, _browsePath!));
      setState(() {
        _volumes = volumes;
        _items = result;
        if (!pathStillValid) {
          _browsePath = null;
          _folderHistory.clear();
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _scanGeneration) return;
      setState(() {
        _error = 'Scan failed: $e';
        _loading = false;
      });
    }
  }

  String _normalizePath(String path) =>
      path.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');

  bool _isInsideDirectory(String filePath, String dirPath) {
    final fileNorm = _normalizePath(filePath);
    final dirNorm = _normalizePath(dirPath);
    return fileNorm.startsWith('$dirNorm/');
  }

  /// Resolves a storage root path and friendly display label (e.g. "SD Card").
  ({String rootPath, String label})? _resolveStorageRoot(String path) {
    final norm = _normalizePath(path);
    for (final volume in _volumes) {
      final volNorm = _normalizePath(volume.path);
      if (volNorm.isEmpty) continue;
      if (norm == volNorm || norm.startsWith('$volNorm/')) {
        final label = volume.isRemovable
            ? 'SD Card'
            : (volNorm == '/storage/emulated/0' ? 'Internal' : volume.label);
        return (rootPath: volNorm, label: label);
      }
    }

    if (norm == '/storage/emulated/0' ||
        norm.startsWith('/storage/emulated/0/')) {
      return (rootPath: '/storage/emulated/0', label: 'Internal');
    }

    final sdMatch = RegExp(r'^(/storage/[^/]+)(?:/|$)').firstMatch(norm);
    if (sdMatch != null) {
      final root = sdMatch.group(1)!;
      if (!root.endsWith('/emulated') && !root.endsWith('/self')) {
        return (rootPath: root, label: 'SD Card');
      }
    }

    return null;
  }

  String _formatFriendlyPath(String path) {
    final norm = _normalizePath(path);
    final resolved = _resolveStorageRoot(norm);
    if (resolved == null) return norm;
    if (norm == resolved.rootPath) return resolved.label;
    final relative = norm.substring(resolved.rootPath.length + 1);
    return '${resolved.label} > ${relative.split('/').join(' > ')}';
  }

  List<_BreadcrumbSegment> _buildBreadcrumbs() {
    final isFolderMode = widget.settings.isFolderView;
    final rootLabel = isFolderMode ? 'All Folders' : 'All Storage';
    final segments = <_BreadcrumbSegment>[
      _BreadcrumbSegment(label: rootLabel, path: null),
    ];

    final davServer = _activeWebDavServer;
    if (davServer != null) {
      segments.add(
        _BreadcrumbSegment(label: davServer.name, path: davServer.directoryUrl),
      );
      final baseUri = Uri.tryParse(davServer.directoryUrl);
      final curUri = Uri.tryParse(_webDavDirUrl);
      if (baseUri != null && curUri != null) {
        final baseSegs = baseUri.pathSegments.where((s) => s.isNotEmpty).toList();
        final curSegs = curUri.pathSegments.where((s) => s.isNotEmpty).toList();
        final builtSegs = [...baseSegs];
        for (var i = baseSegs.length; i < curSegs.length; i++) {
          final seg = curSegs[i];
          builtSegs.add(seg);
          final running = baseUri.replace(path: '/${builtSegs.join('/')}/');
          String label;
          try {
            label = Uri.decodeComponent(seg);
          } catch (_) {
            label = seg;
          }
          segments.add(_BreadcrumbSegment(label: label, path: running.toString()));
        }
      }
      return segments;
    }

    if (!isFolderMode) {
      return segments;
    }

    final browse = _browsePath;
    if (browse == null) return segments;

    final norm = _normalizePath(browse);
    final resolved = _resolveStorageRoot(norm);
    if (resolved != null) {
      segments.add(
        _BreadcrumbSegment(label: resolved.label, path: resolved.rootPath),
      );
      if (norm.length > resolved.rootPath.length) {
        final relative = norm.substring(resolved.rootPath.length + 1);
        var current = resolved.rootPath;
        for (final part in relative.split('/')) {
          if (part.isEmpty) continue;
          current = '$current/$part';
          segments.add(_BreadcrumbSegment(label: part, path: current));
        }
      }
      return segments;
    }

    var current = '';
    for (final part in norm.split('/')) {
      if (part.isEmpty) continue;
      current = '$current/$part';
      segments.add(_BreadcrumbSegment(label: part, path: current));
    }
    return segments;
  }

  List<MediaItem> _sortItems(List<MediaItem> source) {
    final sorted = List<MediaItem>.from(source);
    switch (widget.settings.sortMode) {
      case LibrarySortMode.dateDesc:
        sorted.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
      case LibrarySortMode.dateAsc:
        sorted.sort((a, b) => a.modifiedAt.compareTo(b.modifiedAt));
      case LibrarySortMode.nameAsc:
        sorted.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      case LibrarySortMode.nameDesc:
        sorted.sort((a, b) => b.name.toLowerCase().compareTo(a.name.toLowerCase()));
      case LibrarySortMode.sizeDesc:
        sorted.sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
      case LibrarySortMode.sizeAsc:
        sorted.sort((a, b) => a.sizeBytes.compareTo(b.sizeBytes));
    }
    return sorted;
  }

  List<_MediaFolderGroup> _sortFolders(List<_MediaFolderGroup> source) {
    final sorted = List<_MediaFolderGroup>.from(source);
    switch (widget.settings.sortMode) {
      case LibrarySortMode.dateDesc:
        sorted.sort((a, b) => b.latestModified.compareTo(a.latestModified));
      case LibrarySortMode.dateAsc:
        sorted.sort((a, b) => a.latestModified.compareTo(b.latestModified));
      case LibrarySortMode.nameAsc:
        sorted.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      case LibrarySortMode.nameDesc:
        sorted.sort((a, b) => b.name.toLowerCase().compareTo(a.name.toLowerCase()));
      case LibrarySortMode.sizeDesc:
        sorted.sort((a, b) => b.totalBytes.compareTo(a.totalBytes));
      case LibrarySortMode.sizeAsc:
        sorted.sort((a, b) => a.totalBytes.compareTo(b.totalBytes));
    }
    return sorted;
  }

  bool _isSdCardPath(String path) {
    final resolved = _resolveStorageRoot(path);
    if (resolved == null) return false;
    final normRoot = _normalizePath(resolved.rootPath);
    for (final volume in _volumes) {
      if (_normalizePath(volume.path) == normRoot) {
        return volume.isRemovable;
      }
    }
    return resolved.label == 'SD Card';
  }

  _SourceBadgeType _sourceBadgeForPath(String path) {
    return _isSdCardPath(path) ? _SourceBadgeType.sdCard : _SourceBadgeType.none;
  }

  bool _allowRemoteThumbnailsFor(MediaItem item) {
    final id = item.webdavServerId;
    if (id == null) return false;
    return widget.settings.getWebDavServer(id)?.fetchRemoteThumbnails ?? false;
  }

  Future<void> _showRemoteMediaContextMenu(MediaItem item) async {
    final action = await showSvMenuSheet<String>(
      context: context,
      title: item.name,
      subtitle: '${item.formattedSize} - ${item.formattedDate}',
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SvMenuItemTile(
            icon: Icons.play_arrow_rounded,
            title: 'Play Stream',
            onTap: () => Navigator.of(sheetContext).pop('play'),
          ),
          SvMenuItemTile(
            icon: Icons.copy_outlined,
            title: 'Copy Stream URL',
            onTap: () => Navigator.of(sheetContext).pop('copy'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'play') {
      _openPlayer(item);
    } else if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: item.path));
      if (!mounted) return;
      FloatingPill.show(context, 'Copied stream URL');
    }
  }

  List<MediaItem> _visibleFiles() {
    var base = List<MediaItem>.from(_items);
    if (widget.settings.isFolderView && _browsePath != null) {
      final targetNorm = _normalizePath(_browsePath!);
      base = base
          .where((item) => _normalizePath(p.dirname(item.path)) == targetNorm)
          .toList();
    } else if (!widget.settings.isFolderView) {
      // In Files mode, flatten videos from WebDAV servers that have recursive
      // indexing enabled right into the unified file list/grid.
      for (final server in widget.settings.webDavServers) {
        if (!server.indexSubfolders) continue;
        if (_offlineWebDavIds.contains(server.id)) continue;
        final indexed = _webDavIndexedFolders[server.id];
        if (indexed == null || indexed.isEmpty) continue;
        final headers = _webDavHeadersFor(server);
        for (final folder in indexed) {
          for (final entry in folder.videos) {
            base.add(
              MediaItem.fromWebDav(
                url: entry.url,
                name: entry.name,
                sizeBytes: entry.sizeBytes,
                modifiedAt: entry.modifiedAt,
                folderName: folder.name,
                httpHeaders: headers,
                allowSelfSignedTls: server.allowSelfSigned,
                webdavServerId: server.id,
              ),
            );
          }
        }
      }
    }
    if (_query.isNotEmpty) {
      final lower = _query.toLowerCase();
      base = base.where((item) {
        return item.name.toLowerCase().contains(lower) ||
            item.folderName.toLowerCase().contains(lower) ||
            item.extension.toLowerCase().contains(lower);
      }).toList();
    }
    return _sortItems(base);
  }

  List<_MediaFolderGroup> _visibleFolders() {
    final map = <String, List<MediaItem>>{};
    final browse = _browsePath;

    if (browse == null) {
      // At root, list every folder directly containing video files.
      for (final item in _items) {
        final dirPath = _normalizePath(p.dirname(item.path));
        map.putIfAbsent(dirPath, () => []).add(item);
      }
    } else {
      final browseNorm = _normalizePath(browse);
      final resolved = _resolveStorageRoot(browseNorm);
      final isStorageRoot = resolved != null && browseNorm == resolved.rootPath;
      // Only show subfolders when browsing a storage root via breadcrumb.
      // Regular folders already appear flat in All Folders, so show only videos inside them.
      if (!isStorageRoot) {
        return const [];
      }
      for (final item in _items) {
        final itemDirNorm = _normalizePath(p.dirname(item.path));
        if (!itemDirNorm.startsWith('$browseNorm/')) continue;
        map.putIfAbsent(itemDirNorm, () => []).add(item);
      }
    }

    var groups = map.entries.map((entry) {
      final name = p.basename(entry.key);
      return _MediaFolderGroup(
        path: entry.key,
        name: name.isEmpty ? entry.key : name,
        displayPath: _formatFriendlyPath(entry.key),
        items: _sortItems(entry.value),
      );
    }).toList();

    if (_query.isNotEmpty) {
      final lower = _query.toLowerCase();
      groups = groups.where((g) {
        return g.name.toLowerCase().contains(lower) ||
            g.displayPath.toLowerCase().contains(lower) ||
            g.items.any((i) => i.name.toLowerCase().contains(lower));
      }).toList();
    }

    return _sortFolders(groups);
  }

  Future<void> _openSettings() async {
    final prevGranted = _permissionGranted;
    final prevAllFiles = _allFilesGranted;
    final remoteItem = await Navigator.of(context).push<MediaItem>(
      MaterialPageRoute<MediaItem>(
        builder: (_) => SettingsPage(
          settings: widget.settings,
          initialAllFilesGranted: _allFilesGranted,
          initialVolumes: _volumes,
        ),
      ),
    );
    if (!mounted) return;
    if (remoteItem != null) {
      _openPlayer(remoteItem);
      return;
    }
    if (Platform.isAndroid) {
      await _checkAndRequestPermissions();
      if ((!prevGranted && _permissionGranted) ||
          (!prevAllFiles && _allFilesGranted)) {
        await _scan();
      }
    }
    await _loadCachedWebDavIndexes();
    if (_offlineWebDavIds.isNotEmpty) {
      _refreshWebDavIndexes(force: true, notifyOffline: false);
    }
  }

  void _openPlayer(
    MediaItem item, {
    bool keepFullscreen = false,
    bool recordHistory = true,
  }) {
    if (recordHistory) {
      widget.settings.recordPlaybackHistory(item).ignore();
    }
    setState(() {
      _activeMediaItem = item;
      if (!keepFullscreen) {
        _isPlayerFullscreen = false;
      }
      _playerAspectRatio = 16 / 9;
    });
    _activeMediaPathNotifier.value = item.path;
  }

  Future<void> _playHistoryEntry(PlaybackHistoryEntry entry) async {
    if (_activeMediaItem?.path == entry.path) return;
    if (entry.isRemote) {
      final serverId = entry.webdavServerId;
      final server = serverId == null
          ? null
          : widget.settings.getWebDavServer(serverId);
      if (server == null) {
        if (!mounted) return;
        FloatingPill.show(context, 'WebDAV server was removed');
        return;
      }
      final password =
          await SecretStore.instance.readWebDavPassword(server.id);
      if (!mounted) return;
      final headers = WebDavService.buildAuthHeaders(
        username: server.username,
        password: password,
      );
      _openPlayer(
        entry.toMediaItem(
          httpHeaders: headers,
          allowSelfSignedTls: server.allowSelfSigned,
        ),
        keepFullscreen: _isPlayerFullscreen,
        recordHistory: false,
      );
      return;
    }

    final exists = await File(entry.path).exists();
    if (!mounted) return;
    if (!exists) {
      FloatingPill.show(context, 'File not found');
      return;
    }
    _openPlayer(
      entry.toMediaItem(),
      keepFullscreen: _isPlayerFullscreen,
      recordHistory: false,
    );
  }

  Future<void> _showPlaybackHistoryDrawer() async {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Dismiss history',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (dialogContext, _, _) {
        final screenSize = MediaQuery.sizeOf(dialogContext);
        final panelWidth = (screenSize.width * 0.6).clamp(220.0, 290.0);
        final maxPanelHeight = screenSize.height * 0.55;
        return SafeArea(
          child: Align(
            alignment: Alignment.bottomLeft,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: panelWidth,
                  maxHeight: maxPanelHeight,
                ),
                child: RepaintBoundary(
                  child: Material(
                    color: const Color(0xEB0F172A),
                    elevation: 10,
                    shadowColor: Colors.black54,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(
                        color: kSvDodgerBlue.withValues(alpha: 0.45),
                        width: 1,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: ListenableBuilder(
                      listenable: Listenable.merge([
                        widget.settings,
                        _activeMediaPathNotifier,
                      ]),
                      builder: (context, _) {
                        final history = widget.settings.playbackHistory;
                        final activePath = _activeMediaPathNotifier.value;
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 7, 4, 5),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.history,
                                    color: kSvDodgerBlue,
                                    size: 16,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      'History (${history.length})',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  if (history.isNotEmpty)
                                    IconButton(
                                      tooltip: 'Clear history',
                                      visualDensity: VisualDensity.compact,
                                      constraints: const BoxConstraints(
                                        minWidth: 28,
                                        minHeight: 28,
                                      ),
                                      padding: EdgeInsets.zero,
                                      onPressed: () => widget.settings
                                          .clearPlaybackHistory(),
                                      icon: const Icon(
                                        Icons.delete_sweep_outlined,
                                        color: Color(0xFF94A3B8),
                                        size: 17,
                                      ),
                                    ),
                                  IconButton(
                                    tooltip: 'Close',
                                    visualDensity: VisualDensity.compact,
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    padding: EdgeInsets.zero,
                                    onPressed: () =>
                                        Navigator.of(dialogContext).pop(),
                                    icon: const Icon(
                                      Icons.close,
                                      color: Color(0xFF94A3B8),
                                      size: 17,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Divider(
                              height: 1,
                              color: Colors.white.withValues(alpha: 0.1),
                            ),
                            if (history.isEmpty)
                              const Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 18,
                                ),
                                child: Text(
                                  'No playback history yet',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Color(0xFF94A3B8),
                                    fontSize: 12,
                                  ),
                                ),
                              )
                            else
                              Flexible(
                                child: ListView.separated(
                                  shrinkWrap: true,
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 4),
                                  itemCount: history.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 1),
                                  itemBuilder: (context, index) {
                                    final entry = history[index];
                                    final isCurrent = entry.path == activePath;
                                    final subParts = <String>[
                                      if (entry.isRemote) 'WebDAV',
                                      if (entry.folderName.isNotEmpty)
                                        entry.folderName,
                                      if (entry.sizeBytes > 0)
                                        entry.formattedSize,
                                      entry.formattedPlayedAt,
                                    ];
                                    return Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                      ),
                                      child: Material(
                                        color: isCurrent
                                            ? kSvDodgerBlue.withValues(
                                                alpha: 0.22,
                                              )
                                            : Colors.transparent,
                                        shape: RoundedRectangleBorder(
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          side: isCurrent
                                              ? BorderSide(
                                                  color: kSvDodgerBlue
                                                      .withValues(alpha: 0.7),
                                                )
                                              : BorderSide.none,
                                        ),
                                        clipBehavior: Clip.antiAlias,
                                        child: InkWell(
                                          onTap: () => _playHistoryEntry(entry),
                                          child: Padding(
                                            padding: const EdgeInsets.fromLTRB(
                                              8,
                                              5,
                                              2,
                                              5,
                                            ),
                                            child: Row(
                                              children: [
                                                Icon(
                                                  isCurrent
                                                      ? Icons
                                                          .play_circle_filled
                                                      : (entry.isRemote
                                                          ? Icons.cloud_outlined
                                                          : Icons
                                                              .movie_outlined),
                                                  size: 16,
                                                  color: isCurrent
                                                      ? kSvDodgerBlue
                                                      : const Color(0xFF94A3B8),
                                                ),
                                                const SizedBox(width: 7),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Text(
                                                        entry.name,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          color: isCurrent
                                                              ? Colors.white
                                                              : const Color(
                                                                  0xFFE2E8F0,
                                                                ),
                                                          fontSize: 12,
                                                          height: 1.2,
                                                          fontWeight: isCurrent
                                                              ? FontWeight.w600
                                                              : FontWeight.w500,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 1),
                                                      Text(
                                                        subParts.join(' · '),
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: const TextStyle(
                                                          color:
                                                              Color(0xFF94A3B8),
                                                          fontSize: 10,
                                                          height: 1.15,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                IconButton(
                                                  tooltip: 'Remove',
                                                  visualDensity:
                                                      VisualDensity.compact,
                                                  constraints:
                                                      const BoxConstraints(
                                                    minWidth: 24,
                                                    minHeight: 24,
                                                  ),
                                                  padding: EdgeInsets.zero,
                                                  onPressed: () => widget
                                                      .settings
                                                      .removePlaybackHistoryEntry(
                                                    entry.path,
                                                  ),
                                                  icon: const Icon(
                                                    Icons.close,
                                                    size: 13,
                                                    color: Color(0xFF64748B),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (context, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(-1, 0),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        );
      },
    );
  }

  List<MediaItem> _activePlaylist() {
    final activeDav = _activeWebDavServer;
    if (activeDav != null) {
      final visible = _visibleWebDavEntries();
      final headers = _webDavHeadersFor(activeDav);
      final folderLabel = _currentWebDavFolderLabel(activeDav);
      return visible.videos
          .map(
            (entry) => MediaItem.fromWebDav(
              url: entry.url,
              name: entry.name,
              sizeBytes: entry.sizeBytes,
              modifiedAt: entry.modifiedAt,
              folderName: folderLabel,
              httpHeaders: headers,
              allowSelfSignedTls: activeDav.allowSelfSigned,
              webdavServerId: activeDav.id,
            ),
          )
          .toList();
    }
    if (_activeMediaItem == null) return const [];
    return _visibleFiles();
  }

  void _playAdjacent(int delta) {
    final current = _activeMediaItem;
    if (current == null) return;
    final playlist = _activePlaylist();
    if (playlist.length <= 1) return;
    final idx = playlist.indexWhere((e) => e.path == current.path);
    if (idx < 0) return;
    final nextIdx = idx + delta;
    if (nextIdx < 0 || nextIdx >= playlist.length) return;
    _openPlayer(playlist[nextIdx], keepFullscreen: _isPlayerFullscreen);
  }

  void _setFolderMode(bool folderMode) {
    if (!folderMode) {
      setState(() {
        _browsePath = null;
        _folderHistory.clear();
      });
    }
    widget.settings.setFolderView(folderMode);
  }

  Future<void> _showDisplayOptionsSheet() async {
    await showSvMenuSheet<void>(
      context: context,
      title: 'Display Options',
      subtitle: 'Mode, layout, and sort order',
      builder: (sheetContext) => ListenableBuilder(
        listenable: widget.settings,
        builder: (_, _) {
          final isFolderMode = widget.settings.isFolderView;
          final isGrid = widget.settings.isGridView;
          final sortMode = widget.settings.sortMode;

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SvMenuSectionLabel('Mode'),
              SvMenuItemTile(
                icon: Icons.folder_outlined,
                title: 'Folders',
                selected: isFolderMode,
                onTap: () {
                  _setFolderMode(true);
                  Navigator.of(sheetContext).pop();
                },
              ),
              SvMenuItemTile(
                icon: Icons.video_file_outlined,
                title: 'Files',
                selected: !isFolderMode,
                onTap: () {
                  _setFolderMode(false);
                  Navigator.of(sheetContext).pop();
                },
              ),
              const SvMenuDivider(),
              const SvMenuSectionLabel('Layout'),
              SvMenuItemTile(
                icon: Icons.grid_view,
                title: 'Grid',
                selected: isGrid,
                onTap: () {
                  widget.settings.setGridView(true);
                  Navigator.of(sheetContext).pop();
                },
              ),
              SvMenuItemTile(
                icon: Icons.view_list,
                title: 'List',
                selected: !isGrid,
                onTap: () {
                  widget.settings.setGridView(false);
                  Navigator.of(sheetContext).pop();
                },
              ),
              const SvMenuDivider(),
              const SvMenuSectionLabel('Sort'),
              SvMenuItemTile(
                icon: Icons.schedule,
                title: 'Date (Newest)',
                selected: sortMode == LibrarySortMode.dateDesc,
                onTap: () {
                  widget.settings.setSortMode(LibrarySortMode.dateDesc);
                  Navigator.of(sheetContext).pop();
                },
              ),
              SvMenuItemTile(
                icon: Icons.history,
                title: 'Date (Oldest)',
                selected: sortMode == LibrarySortMode.dateAsc,
                onTap: () {
                  widget.settings.setSortMode(LibrarySortMode.dateAsc);
                  Navigator.of(sheetContext).pop();
                },
              ),
              SvMenuItemTile(
                icon: Icons.sort_by_alpha,
                title: 'Name (A-Z)',
                selected: sortMode == LibrarySortMode.nameAsc,
                onTap: () {
                  widget.settings.setSortMode(LibrarySortMode.nameAsc);
                  Navigator.of(sheetContext).pop();
                },
              ),
              SvMenuItemTile(
                icon: Icons.sort_by_alpha,
                title: 'Name (Z-A)',
                selected: sortMode == LibrarySortMode.nameDesc,
                onTap: () {
                  widget.settings.setSortMode(LibrarySortMode.nameDesc);
                  Navigator.of(sheetContext).pop();
                },
              ),
              SvMenuItemTile(
                icon: Icons.data_usage,
                title: 'Size (Largest)',
                selected: sortMode == LibrarySortMode.sizeDesc,
                onTap: () {
                  widget.settings.setSortMode(LibrarySortMode.sizeDesc);
                  Navigator.of(sheetContext).pop();
                },
              ),
              SvMenuItemTile(
                icon: Icons.data_usage,
                title: 'Size (Smallest)',
                selected: sortMode == LibrarySortMode.sizeAsc,
                onTap: () {
                  widget.settings.setSortMode(LibrarySortMode.sizeAsc);
                  Navigator.of(sheetContext).pop();
                },
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showMediaContextMenu(MediaItem item) async {
    final action = await showSvMenuSheet<String>(
      context: context,
      title: item.name,
      subtitle: '${item.folderName} - ${item.formattedSize}',
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SvMenuItemTile(
            icon: Icons.drive_file_rename_outline,
            title: 'Rename',
            subtitle: 'Change file name or extension',
            onTap: () => Navigator.of(sheetContext).pop('rename'),
          ),
          SvMenuItemTile(
            icon: Icons.info_outline,
            title: 'Details',
            subtitle: 'View resolution, duration, bitrate, and path',
            onTap: () => Navigator.of(sheetContext).pop('details'),
          ),
          const SvMenuDivider(),
          SvMenuItemTile(
            icon: Icons.delete_outline,
            title: 'Delete',
            subtitle: 'Permanently delete this file from storage',
            destructive: true,
            onTap: () => Navigator.of(sheetContext).pop('delete'),
          ),
        ],
      ),
    );

    if (!mounted || action == null) return;
    switch (action) {
      case 'rename':
        await _renameMediaItem(item);
      case 'details':
        await _showVideoDetailsDialog(item);
      case 'delete':
        await _deleteMediaItem(item);
    }
  }

  Future<void> _renameMediaItem(MediaItem item) async {
    final newName = await showDialog<String>(
      context: context,
      builder: (_) => _RenameFileDialog(initialName: item.name),
    );

    if (newName == null || !mounted || newName == item.name) return;
    try {
      final renamed = await MediaFileService.renameFile(item, newName);
      await widget.settings.movePlaybackPosition(item.path, renamed.path);
      if (!mounted) return;
      if (_activeMediaItem?.path == item.path) {
        _playerKey.currentState?.updateRenamedPath(item.path, renamed.path);
      }
      setState(() {
        final idx = _items.indexWhere((e) => e.path == item.path);
        if (idx >= 0) {
          final updated = List<MediaItem>.from(_items);
          updated[idx] = renamed;
          _items = updated;
        }
        if (_activeMediaItem?.path == item.path) {
          _activeMediaItem = renamed;
        }
      });
      FloatingPill.show(context, 'Renamed to ${renamed.name}');
    } catch (e) {
      if (!mounted) return;
      FloatingPill.show(context, 'Rename failed: $e');
    }
  }

  Future<void> _deleteMediaItem(MediaItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete File'),
        content: Text(
          'Permanently delete "${item.name}"?\n\n${item.path}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;
    try {
      await MediaFileService.deleteFile(item);
      await widget.settings.clearPlaybackPosition(item.path);
      if (!mounted) return;
      final deletingActive = _activeMediaItem?.path == item.path;
      final wasFullscreen = deletingActive && _isPlayerFullscreen;
      setState(() {
        _items = _items.where((e) => e.path != item.path).toList();
        if (deletingActive) {
          _activeMediaItem = null;
          _isPlayerFullscreen = false;
        }
      });
      if (wasFullscreen) {
        await _restoreSystemUi();
      }
      if (!mounted) return;
      FloatingPill.show(context, 'Deleted ${item.name}');
    } catch (e) {
      if (!mounted) return;
      FloatingPill.show(context, 'Delete failed: $e');
    }
  }

  Future<void> _showVideoDetailsDialog(MediaItem item) async {
    final detailsFuture = MediaFileService.getVideoDetails(item);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Video Details'),
        content: FutureBuilder<VideoDetails>(
          future: detailsFuture,
          builder: (_, snapshot) {
            if (!snapshot.hasData) {
              return const SizedBox(
                height: 80,
                child: Center(child: CircularProgressIndicator()),
              );
            }
            final details = snapshot.data!;
            return SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _DetailRow(label: 'Name', value: item.name),
                  _DetailRow(
                    label: 'Extension',
                    value: item.extension.isEmpty
                        ? 'None'
                        : '.${item.extension}',
                  ),
                  _DetailRow(label: 'Size', value: item.formattedSize),
                  _DetailRow(label: 'Modified', value: item.formattedDate),
                  _DetailRow(
                    label: 'Resolution',
                    value: details.formattedResolution,
                  ),
                  _DetailRow(
                    label: 'Duration',
                    value: details.formattedDuration,
                  ),
                  _DetailRow(
                    label: 'Bitrate',
                    value: details.formattedBitrate,
                  ),
                  _DetailRow(
                    label: 'Frame Rate',
                    value: details.formattedFrameRate,
                  ),
                  _DetailRow(
                    label: 'Rotation',
                    value: details.rotation != null
                        ? '${details.rotation} deg'
                        : 'N/A',
                  ),
                  _DetailRow(
                    label: 'MIME Type',
                    value: details.mimeType ?? 'N/A',
                  ),
                  _DetailRow(
                    label: 'Tracks',
                    value:
                        'Video: ${details.hasVideo == true ? 'Yes' : 'No'}, Audio: ${details.hasAudio == true ? 'Yes' : 'No'}',
                  ),
                  _DetailRow(label: 'Path', value: item.path),
                ],
              ),
            );
          },
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _openSearch() {
    setState(() => _searchActive = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  void _closeSearch() {
    _searchController.clear();
    setState(() {
      _searchActive = false;
      _query = '';
    });
  }

  void _openFolder(String path) {
    if (_browsePath == path) return;
    setState(() {
      _folderHistory.add(_browsePath);
      _browsePath = path;
    });
  }

  void _jumpToBreadcrumb(String? path) {
    if (_activeWebDavServer != null) {
      if (path == null) {
        _closeWebDavBrowser();
        return;
      }
      final target = path.endsWith('/') ? path : '$path/';
      if (target == _webDavDirUrl) return;
      _webDavDirHistory.clear();
      _loadWebDavDirectory(target);
      return;
    }
    if (_browsePath == path) return;
    setState(() {
      _folderHistory.clear();
      _browsePath = path;
    });
  }

  void _goUpFolder() {
    if (_browsePath == null) return;
    String? previous;
    while (_folderHistory.isNotEmpty) {
      final candidate = _folderHistory.removeLast();
      if (candidate == null ||
          _items.any((item) => _isInsideDirectory(item.path, candidate))) {
        previous = candidate;
        break;
      }
    }
    setState(() => _browsePath = previous);
  }

  Widget _buildBreadcrumbBar(ColorScheme colorScheme) {
    final segments = _buildBreadcrumbs();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.25),
      alignment: Alignment.centerLeft,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.folder_outlined,
              size: 16,
              color: colorScheme.primary,
            ),
            const SizedBox(width: 4),
            for (var i = 0; i < segments.length; i++) ...[
              if (i > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Icon(
                    Icons.chevron_right,
                    size: 16,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: widget.settings.isFolderView || _activeWebDavServer != null
                    ? () => _jumpToBreadcrumb(segments[i].path)
                    : null,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                  child: Text(
                    segments[i].label,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: i == segments.length - 1
                              ? colorScheme.primary
                              : colorScheme.onSurface,
                          fontWeight: i == segments.length - 1
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  List<({WebDavServer server, WebDavIndexedFolder? folder})>
      _visibleWebDavEntriesAtRoot() {
    if (_browsePath != null) {
      return const [];
    }
    final isFolderMode = widget.settings.isFolderView;
    final lower = _query.toLowerCase();
    final rows = <({WebDavServer server, WebDavIndexedFolder? folder})>[];

    for (final server in widget.settings.webDavServers) {
      if (_offlineWebDavIds.contains(server.id)) continue;
      final indexed = _webDavIndexedFolders[server.id];
      if (server.indexSubfolders && indexed != null) {
        if (!isFolderMode || indexed.isEmpty) {
          // In Files mode, indexed WebDAV videos are flattened into _visibleFiles().
          // When indexing found no video files, hide the server from the main screen.
          continue;
        }
        final sorted = List<WebDavIndexedFolder>.from(indexed);
        switch (widget.settings.sortMode) {
          case LibrarySortMode.dateDesc:
            sorted.sort((a, b) => b.latestModified.compareTo(a.latestModified));
          case LibrarySortMode.dateAsc:
            sorted.sort((a, b) => a.latestModified.compareTo(b.latestModified));
          case LibrarySortMode.nameAsc:
            sorted.sort(
              (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
            );
          case LibrarySortMode.nameDesc:
            sorted.sort(
              (a, b) => b.name.toLowerCase().compareTo(a.name.toLowerCase()),
            );
          case LibrarySortMode.sizeDesc:
            sorted.sort((a, b) => b.totalBytes.compareTo(a.totalBytes));
          case LibrarySortMode.sizeAsc:
            sorted.sort((a, b) => a.totalBytes.compareTo(b.totalBytes));
        }
        for (final folder in sorted) {
          if (lower.isNotEmpty &&
              !folder.name.toLowerCase().contains(lower) &&
              !folder.displayPath.toLowerCase().contains(lower) &&
              !folder.videos.any((v) => v.name.toLowerCase().contains(lower))) {
            continue;
          }
          rows.add((server: server, folder: folder));
        }
      } else {
        if (lower.isNotEmpty &&
            !server.name.toLowerCase().contains(lower) &&
            !server.normalizedUrl.toLowerCase().contains(lower)) {
          continue;
        }
        rows.add((server: server, folder: null));
      }
    }
    return rows;
  }

  Map<String, String> _webDavHeadersFor(WebDavServer server) {
    final password = _activeWebDavServer?.id == server.id
        ? _activeWebDavPassword
        : (_webDavPasswords[server.id] ?? '');
    return WebDavService.buildAuthHeaders(
      username: server.username,
      password: password,
    );
  }

  Future<void> _openWebDavServer(
    WebDavServer server, {
    String? initialDirUrl,
  }) async {
    final targetDir = initialDirUrl ?? server.directoryUrl;
    setState(() {
      _activeWebDavServer = server;
      _activeWebDavPassword = _webDavPasswords[server.id] ?? '';
      _webDavDirUrl = targetDir.endsWith('/') ? targetDir : '$targetDir/';
      _webDavDirHistory.clear();
      _webDavEntries = const [];
      _webDavLoading = true;
      _webDavError = null;
    });
    final password = await SecretStore.instance.readWebDavPassword(server.id);
    if (!mounted || _activeWebDavServer?.id != server.id) return;
    _activeWebDavPassword = password;
    _webDavPasswords[server.id] = password;
    await _loadWebDavDirectory(targetDir);
  }

  void _closeWebDavBrowser() {
    ++_webDavLoadGen;
    setState(() {
      _activeWebDavServer = null;
      _activeWebDavPassword = '';
      _webDavDirUrl = '';
      _webDavDirHistory.clear();
      _webDavEntries = const [];
      _webDavLoading = false;
      _webDavError = null;
    });
  }

  Future<void> _loadWebDavDirectory(String dirUrl) async {
    final server = _activeWebDavServer;
    if (server == null) return;
    final normalized = dirUrl.endsWith('/') ? dirUrl : '$dirUrl/';
    final gen = ++_webDavLoadGen;
    setState(() {
      _webDavDirUrl = normalized;
      _webDavLoading = true;
      _webDavError = null;
    });
    try {
      final list = await WebDavService.listDirectory(
        server,
        directoryUrl: normalized,
        password: _activeWebDavPassword,
      );
      if (!mounted || gen != _webDavLoadGen) return;
      setState(() {
        _webDavEntries = list;
        _webDavLoading = false;
      });
    } catch (e) {
      if (!mounted || gen != _webDavLoadGen) return;
      setState(() {
        _webDavEntries = const [];
        _webDavError = '$e';
        _webDavLoading = false;
      });
    }
  }

  void _openWebDavSubfolder(WebDavEntry entry) {
    _webDavDirHistory.add(_webDavDirUrl);
    _loadWebDavDirectory(entry.url);
  }

  void _goUpWebDav() {
    if (_webDavDirHistory.isNotEmpty) {
      final prev = _webDavDirHistory.removeLast();
      _loadWebDavDirectory(prev);
    } else {
      _closeWebDavBrowser();
    }
  }

  bool _isWebDavVideo(WebDavEntry entry) {
    if (entry.isDirectory) return false;
    if (entry.contentType.toLowerCase().startsWith('video/')) return true;
    final ext = entry.extension;
    if (ext.isEmpty) return false;
    return widget.settings.allExtensions.contains(ext);
  }

  List<WebDavEntry> _sortWebDavEntries(List<WebDavEntry> source) {
    final sorted = List<WebDavEntry>.from(source);
    switch (widget.settings.sortMode) {
      case LibrarySortMode.dateDesc:
        sorted.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
      case LibrarySortMode.dateAsc:
        sorted.sort((a, b) => a.modifiedAt.compareTo(b.modifiedAt));
      case LibrarySortMode.nameAsc:
        sorted.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      case LibrarySortMode.nameDesc:
        sorted.sort((a, b) => b.name.toLowerCase().compareTo(a.name.toLowerCase()));
      case LibrarySortMode.sizeDesc:
        sorted.sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
      case LibrarySortMode.sizeAsc:
        sorted.sort((a, b) => a.sizeBytes.compareTo(b.sizeBytes));
    }
    return sorted;
  }

  ({List<WebDavEntry> folders, List<WebDavEntry> videos}) _visibleWebDavEntries() {
    final lower = _query.toLowerCase();
    final activeDav = _activeWebDavServer;
    final currentNorm = _normalizePath(_webDavDirUrl);
    // Indexed video folders already appear flat in All Folders, so hide nested
    // subfolders inside them and show only their videos (matching local folders).
    final hideSubfolders = activeDav != null &&
        activeDav.indexSubfolders &&
        (_webDavIndexedFolders[activeDav.id]?.any(
              (f) => _normalizePath(f.url) == currentNorm,
            ) ??
            false);
    final folders = <WebDavEntry>[];
    final videos = <WebDavEntry>[];
    for (final entry in _webDavEntries) {
      if (lower.isNotEmpty &&
          !entry.name.toLowerCase().contains(lower) &&
          !entry.extension.toLowerCase().contains(lower)) {
        continue;
      }
      if (entry.isDirectory) {
        if (!hideSubfolders) {
          folders.add(entry);
        }
      } else if (_isWebDavVideo(entry)) {
        videos.add(entry);
      }
    }
    return (
      folders: _sortWebDavEntries(folders),
      videos: _sortWebDavEntries(videos),
    );
  }

  String _currentWebDavFolderLabel(WebDavServer server) {
    final baseUri = Uri.tryParse(server.directoryUrl);
    final curUri = Uri.tryParse(_webDavDirUrl);
    if (baseUri == null || curUri == null) return server.name;
    final baseSegs = baseUri.pathSegments.where((s) => s.isNotEmpty).toList();
    final curSegs = curUri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (curSegs.length <= baseSegs.length) return server.name;
    try {
      return Uri.decodeComponent(curSegs.last);
    } catch (_) {
      return curSegs.last;
    }
  }

  void _playWebDavEntry(WebDavEntry entry) {
    final server = _activeWebDavServer;
    if (server == null) return;
    final headers = WebDavService.buildAuthHeaders(
      username: server.username,
      password: _activeWebDavPassword,
    );
    final item = MediaItem.fromWebDav(
      url: entry.url,
      name: entry.name,
      sizeBytes: entry.sizeBytes,
      modifiedAt: entry.modifiedAt,
      folderName: _currentWebDavFolderLabel(server),
      httpHeaders: headers,
      allowSelfSignedTls: server.allowSelfSigned,
      webdavServerId: server.id,
    );
    _openPlayer(item);
  }

  Future<void> _showWebDavEntryMenu(WebDavEntry entry) async {
    final action = await showSvMenuSheet<String>(
      context: context,
      title: entry.name,
      subtitle: '${entry.formattedSize} - ${entry.formattedDate}',
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SvMenuItemTile(
            icon: Icons.play_arrow_rounded,
            title: 'Play Stream',
            onTap: () => Navigator.of(sheetContext).pop('play'),
          ),
          SvMenuItemTile(
            icon: Icons.copy_outlined,
            title: 'Copy Stream URL',
            onTap: () => Navigator.of(sheetContext).pop('copy'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'play') {
      _playWebDavEntry(entry);
    } else if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: entry.url));
      if (!mounted) return;
      FloatingPill.show(context, 'Copied stream URL');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final customSet = widget.settings.customExtensions.toSet();
    final isGrid = widget.settings.isGridView;
    final isFolderMode = widget.settings.isFolderView;
    final sortMode = widget.settings.sortMode;
    final folderGroups =
        isFolderMode ? _visibleFolders() : const <_MediaFolderGroup>[];
    final webDavRows = _visibleWebDavEntriesAtRoot();
    final files = isFolderMode && _browsePath == null
        ? const <MediaItem>[]
        : _visibleFiles();

    final activeDavServer = _activeWebDavServer;
    final davVisible = activeDavServer != null
        ? _visibleWebDavEntries()
        : (folders: const <WebDavEntry>[], videos: const <WebDavEntry>[]);

    final indexedDavFileCount = isFolderMode && _browsePath == null
        ? webDavRows
            .where((row) => row.folder != null)
            .fold<int>(0, (sum, row) => sum + row.folder!.videos.length)
        : 0;
    final totalRootFolders = folderGroups.length + webDavRows.length;
    final totalRootFiles = _items.length + indexedDavFileCount;
    final statusSummary = activeDavServer != null
        ? (_webDavLoading
            ? 'Loading...'
            : (davVisible.folders.isEmpty
                ? '${davVisible.videos.length} files'
                : '${davVisible.folders.length} folders, ${davVisible.videos.length} files'))
        : (isFolderMode
            ? (_browsePath == null
                ? '$totalRootFolders folders, $totalRootFiles files'
                : (folderGroups.isEmpty
                    ? '${files.length} files'
                    : '${folderGroups.length} folders, ${files.length} files'))
            : '${files.length} files');

    final hasActivePlayer = _activeMediaItem != null;
    final isFullscreenActive = _isPlayerFullscreen && hasActivePlayer;
    final canSystemPop = !hasActivePlayer &&
        !_searchActive &&
        activeDavServer == null &&
        (!isFolderMode || _browsePath == null);

    bool hasPrev = false;
    bool hasNext = false;
    if (hasActivePlayer) {
      final playlist = _activePlaylist();
      final currentIdx =
          playlist.indexWhere((e) => e.path == _activeMediaItem!.path);
      hasPrev = currentIdx > 0;
      hasNext = currentIdx >= 0 && currentIdx < playlist.length - 1;
    }

    Widget? activePlayerWidget;
    if (hasActivePlayer) {
      activePlayerWidget = SvPlayerView(
        key: _playerKey,
        mediaItem: _activeMediaItem!,
        settings: widget.settings,
        isFullscreen: _isPlayerFullscreen,
        inlineMode: true,
        onToggleFullscreen: _togglePlayerFullscreen,
        onClose: _closeInlinePlayer,
        onOpenHistory: _showPlaybackHistoryDrawer,
        onPrevious: hasPrev ? () => _playAdjacent(-1) : null,
        onNext: hasNext ? () => _playAdjacent(1) : null,
        onCompleted: hasNext ? () => _playAdjacent(1) : null,
        onAspectRatioChanged: (ratio) {
          if (!mounted || !ratio.isFinite || ratio <= 0) return;
          final clamped = ratio.clamp(0.75, 2.5);
          if ((clamped - _playerAspectRatio).abs() > 0.02) {
            setState(() => _playerAspectRatio = clamped);
          }
        },
      );
    }

    final mediaQuery = MediaQuery.of(context);
    final screenSize = mediaQuery.size;
    final topInset = mediaQuery.padding.top;
    final maxInlineHeight =
        screenSize.height > 0 ? screenSize.height * 0.45 : 0.0;
    final minInlineHeight =
        maxInlineHeight < 180.0 ? maxInlineHeight : 180.0;
    final inlineHeight = (screenSize.width / _playerAspectRatio)
        .clamp(minInlineHeight, maxInlineHeight);
    final isIndexing = _webDavIndexingIds.isNotEmpty;

    final libraryAppBar = SizedBox(
      height: kToolbarHeight,
      child: AppBar(
        primary: false,
        automaticallyImplyLeading: false,
        leading: _searchActive
            ? IconButton(
                tooltip: 'Close search',
                onPressed: _closeSearch,
                icon: const Icon(Icons.arrow_back),
              )
            : null,
        title: _searchActive
            ? TextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                decoration: InputDecoration(
                  hintText: isFolderMode && _browsePath == null
                      ? 'Search folder or file name'
                      : 'Search file name, folder, or extension',
                  border: InputBorder.none,
                ),
                textInputAction: TextInputAction.search,
                onChanged: (value) => setState(() => _query = value.trim()),
              )
            : const Text(
                'SVPlayer',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
        actions: _searchActive
            ? [
                if (_query.isNotEmpty)
                  IconButton(
                    tooltip: 'Clear',
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _query = '');
                    },
                    icon: const Icon(Icons.clear),
                  ),
              ]
            : [
                IconButton(
                  tooltip: 'Search',
                  onPressed: _openSearch,
                  icon: const Icon(Icons.search),
                ),
                IconButton(
                  tooltip: 'Display options',
                  onPressed: _showDisplayOptionsSheet,
                  icon: Icon(isGrid ? Icons.grid_view : Icons.view_list),
                ),
                IconButton(
                  tooltip: activeDavServer != null ? 'Refresh' : 'Rescan',
                  onPressed: activeDavServer != null
                      ? (_webDavLoading
                          ? null
                          : () => _loadWebDavDirectory(_webDavDirUrl))
                      : (_loading ? null : _scan),
                  icon: isIndexing
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: colorScheme.primary,
                          ),
                        )
                      : const Icon(Icons.refresh),
                ),
                IconButton(
                  tooltip: 'Settings',
                  onPressed: _openSettings,
                  icon: const Icon(Icons.settings_outlined),
                ),
              ],
      ),
    );

    final showPermissionStrip = Platform.isAndroid &&
        !_permissionBannerDismissed &&
        (!_permissionGranted || !_allFilesGranted);

    return PopScope(
      canPop: canSystemPop,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_isPlayerFullscreen) {
          _togglePlayerFullscreen();
        } else if (hasActivePlayer) {
          _closeInlinePlayer();
        } else if (_searchActive) {
          _closeSearch();
        } else if (activeDavServer != null) {
          _goUpWebDav();
        } else if (isFolderMode && _browsePath != null) {
          _goUpFolder();
        }
      },
      child: Scaffold(
        backgroundColor: isFullscreenActive ? Colors.black : null,
        body: Stack(
          fit: StackFit.expand,
          children: [
            // Layer 0: Keep app bar and library mounted inside Offstage so
            // inline <-> fullscreen never reparents SvPlayerView.
            Offstage(
              offstage: isFullscreenActive,
              child: SafeArea(
                bottom: false,
                child: Column(
                  children: [
                    libraryAppBar,
                    if (hasActivePlayer) SizedBox(height: inlineHeight),
                    if (showPermissionStrip)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                        color: colorScheme.primaryContainer.withValues(alpha: 0.45),
                        child: Row(
                          children: [
                            Icon(
                              Icons.folder_outlined,
                              size: 16,
                              color: colorScheme.primary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                !_permissionGranted
                                    ? 'Grant storage permission to scan videos.'
                                    : 'Enable All Files Access for SD cards & custom extensions.',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ),
                            TextButton(
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 8),
                              ),
                              onPressed: () async {
                                if (!_permissionGranted) {
                                  await _checkAndRequestPermissions(
                                    requestIfNeeded: true,
                                  );
                                  await _scan();
                                } else {
                                  await _requestAllFilesPermission();
                                }
                              },
                              child: Text(
                                !_permissionGranted ? 'Grant' : 'Allow',
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              iconSize: 16,
                              tooltip: 'Dismiss',
                              onPressed: () => setState(
                                () => _permissionBannerDismissed = true,
                              ),
                              icon: const Icon(Icons.close),
                            ),
                          ],
                        ),
                      ),
                    _buildBreadcrumbBar(colorScheme),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                      color: colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.25),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              isIndexing
                                  ? '$statusSummary - ${sortMode.label} - Indexing...'
                                  : '$statusSummary - ${sortMode.label}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: activeDavServer != null
                          ? _buildWebDavBody(
                              server: activeDavServer,
                              folders: davVisible.folders,
                              videos: davVisible.videos,
                              customSet: customSet,
                              isGrid: isGrid,
                            )
                          : _buildBody(
                              folderGroups: folderGroups,
                              webDavRows: webDavRows,
                              files: files,
                              customSet: customSet,
                              isGrid: isGrid,
                            ),
                    ),
                  ],
                ),
              ),
            ),
            // Layer 1: Fixed slot for SvPlayerView (updates geometry in-place).
            if (activePlayerWidget != null)
              Positioned(
                top: isFullscreenActive ? 0 : topInset + kToolbarHeight,
                left: 0,
                right: 0,
                height: isFullscreenActive ? null : inlineHeight,
                bottom: isFullscreenActive ? 0 : null,
                child: activePlayerWidget,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildWebDavBody({
    required WebDavServer server,
    required List<WebDavEntry> folders,
    required List<WebDavEntry> videos,
    required Set<String> customSet,
    required bool isGrid,
  }) {
    if (_webDavLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('Loading remote folder...'),
          ],
        ),
      );
    }

    if (_webDavError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_outlined, size: 42),
              const SizedBox(height: 12),
              Text(_webDavError!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: _goUpWebDav,
                    child: const Text('Back'),
                  ),
                  FilledButton(
                    onPressed: () => _loadWebDavDirectory(_webDavDirUrl),
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    if (folders.isEmpty && videos.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.folder_open_outlined, size: 52),
              const SizedBox(height: 12),
              Text(
                _query.isNotEmpty
                    ? 'No remote items matching "$_query"'
                    : 'No folders or videos in this directory',
                style: Theme.of(context).textTheme.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => _loadWebDavDirectory(_webDavDirUrl),
                icon: const Icon(Icons.refresh),
                label: const Text('Refresh'),
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadWebDavDirectory(_webDavDirUrl),
      child: isGrid
          ? _buildWebDavGridView(server, folders, videos, customSet)
          : _buildWebDavListView(server, folders, videos, customSet),
    );
  }

  Widget _buildWebDavListView(
    WebDavServer server,
    List<WebDavEntry> folders,
    List<WebDavEntry> videos,
    Set<String> customSet,
  ) {
    final headers = _webDavHeadersFor(server);
    final total = folders.length + videos.length;
    final colorScheme = Theme.of(context).colorScheme;
    return ListView.separated(
      key: PageStorageKey<String>('dav-list:${server.id}:$_webDavDirUrl'),
      itemCount: total,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        if (index < folders.length) {
          final entry = folders[index];
          return ListTile(
            key: ValueKey('dav-dir:${entry.url}'),
            leading: Container(
              width: 88,
              height: 50,
              decoration: BoxDecoration(
                color: colorScheme.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Center(
                    child: Icon(
                      Icons.folder_outlined,
                      color: colorScheme.primary,
                      size: 28,
                    ),
                  ),
                  const _SourceCornerBadge(type: _SourceBadgeType.webDav),
                ],
              ),
            ),
            title: Text(
              entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              entry.formattedDate,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openWebDavSubfolder(entry),
          );
        }

        final entry = videos[index - folders.length];
        final isCustomExt = customSet.contains(entry.extension);
        final isPlaying = _activeMediaItem?.path == entry.url;
        return ListTile(
          key: ValueKey('dav-file:${entry.url}'),
          selected: isPlaying,
          selectedTileColor: colorScheme.primary.withValues(alpha: 0.12),
          leading: SizedBox(
            width: 88,
            height: 50,
            child: Stack(
              fit: StackFit.expand,
              children: [
                VideoThumbnailView(
                  videoPath: entry.url,
                  extensionLabel: entry.extension,
                  isCustomExtension: isCustomExt,
                  borderRadius: 6,
                  isRemote: true,
                  cacheKey: ThumbnailService.remoteCacheKey(
                    url: entry.url,
                    sizeBytes: entry.sizeBytes,
                    modifiedAt: entry.modifiedAt,
                  ),
                  httpHeaders: headers,
                  allowRemoteFetch: server.fetchRemoteThumbnails,
                  progress: widget.settings.getPlaybackProgress(entry.url),
                ),
                const _SourceCornerBadge(type: _SourceBadgeType.webDav),
              ],
            ),
          ),
          title: Text(
            entry.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: isPlaying
                ? TextStyle(
                    color: colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  )
                : null,
          ),
          subtitle: Text(
            '${entry.formattedSize} - ${entry.formattedDate}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Icon(
            isPlaying ? Icons.equalizer : Icons.play_circle_outline,
            color: isPlaying ? colorScheme.primary : null,
          ),
          onTap: () => _playWebDavEntry(entry),
          onLongPress: () => _showWebDavEntryMenu(entry),
        );
      },
    );
  }

  Widget _buildWebDavGridView(
    WebDavServer server,
    List<WebDavEntry> folders,
    List<WebDavEntry> videos,
    Set<String> customSet,
  ) {
    final headers = _webDavHeadersFor(server);
    final total = folders.length + videos.length;
    return GridView.builder(
      key: PageStorageKey<String>('dav-grid:${server.id}:$_webDavDirUrl'),
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 1.16,
      ),
      itemCount: total,
      itemBuilder: (context, index) {
        final colorScheme = Theme.of(context).colorScheme;
        if (index < folders.length) {
          final entry = folders[index];
          return InkWell(
            key: ValueKey('dav-dir-grid:${entry.url}'),
            borderRadius: BorderRadius.circular(10),
            onTap: () => _openWebDavSubfolder(entry),
            child: Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              elevation: 0,
              color: colorScheme.primary.withValues(alpha: 0.08),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Center(
                          child: Icon(
                            Icons.folder_outlined,
                            color: colorScheme.primary,
                            size: 44,
                          ),
                        ),
                        const _SourceCornerBadge(type: _SourceBadgeType.webDav),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          entry.formattedDate,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: colorScheme.onSurfaceVariant,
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

        final entry = videos[index - folders.length];
        final isCustomExt = customSet.contains(entry.extension);
        final isPlaying = _activeMediaItem?.path == entry.url;
        final savedDuration = widget.settings.getPlaybackDuration(entry.url);
        final durationLabel = savedDuration == null
            ? null
            : MediaItem.formatDuration(savedDuration);
        final bitrateLabel = savedDuration == null
            ? ''
            : MediaItem.formatBitrate(entry.sizeBytes, savedDuration);
        final metaLine = bitrateLabel.isNotEmpty
            ? '${entry.formattedSize} · $bitrateLabel'
            : entry.formattedSize;
        return InkWell(
          key: ValueKey('dav-file-grid:${entry.url}'),
          borderRadius: BorderRadius.circular(10),
          onTap: () => _playWebDavEntry(entry),
          onLongPress: () => _showWebDavEntryMenu(entry),
          child: Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            elevation: 0,
            shape: isPlaying
                ? RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: BorderSide(color: colorScheme.primary, width: 2),
                  )
                : null,
            color: isPlaying
                ? colorScheme.primary.withValues(alpha: 0.12)
                : colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      VideoThumbnailView(
                        videoPath: entry.url,
                        extensionLabel: entry.extension,
                        isCustomExtension: isCustomExt,
                        borderRadius: 0,
                        isRemote: true,
                        cacheKey: ThumbnailService.remoteCacheKey(
                          url: entry.url,
                          sizeBytes: entry.sizeBytes,
                          modifiedAt: entry.modifiedAt,
                        ),
                        httpHeaders: headers,
                        allowRemoteFetch: server.fetchRemoteThumbnails,
                        progress: widget.settings.getPlaybackProgress(entry.url),
                        durationLabel: durationLabel,
                      ),
                      const _SourceCornerBadge(type: _SourceBadgeType.webDav),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        metaLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildBody({
    required List<_MediaFolderGroup> folderGroups,
    required List<({WebDavServer server, WebDavIndexedFolder? folder})>
        webDavRows,
    required List<MediaItem> files,
    required Set<String> customSet,
    required bool isGrid,
  }) {
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('Scanning local storage and SD cards...'),
          ],
        ),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 42),
              const SizedBox(height: 12),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _scan,
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    if (folderGroups.isEmpty && webDavRows.isEmpty && files.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                widget.settings.isFolderView
                    ? Icons.folder_off_outlined
                    : Icons.video_library_outlined,
                size: 56,
              ),
              const SizedBox(height: 12),
              Text(
                _query.isNotEmpty
                    ? 'No media matching "$_query"'
                    : 'No local videos found',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              const Text(
                'Add videos to internal storage or SD card and refresh, or add custom extensions in Settings.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _scan,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Rescan'),
                  ),
                  FilledButton.icon(
                    onPressed: _openSettings,
                    icon: const Icon(Icons.settings_outlined),
                    label: const Text('Manage Extensions'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _scan,
      child: isGrid
          ? _buildCombinedGridView(folderGroups, webDavRows, files, customSet)
          : _buildCombinedListView(folderGroups, webDavRows, files, customSet),
    );
  }

  Widget _buildCombinedListView(
    List<_MediaFolderGroup> groups,
    List<({WebDavServer server, WebDavIndexedFolder? folder})> webDavRows,
    List<MediaItem> files,
    Set<String> customSet,
  ) {
    final total = webDavRows.length + groups.length + files.length;
    final colorScheme = Theme.of(context).colorScheme;
    final scope =
        widget.settings.isFolderView ? (_browsePath ?? 'root') : 'all-files';
    return ListView.separated(
      key: PageStorageKey<String>('lib-list:$scope'),
      itemCount: total,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        if (index < webDavRows.length) {
          final row = webDavRows[index];
          final server = row.server;
          final folder = row.folder;
          if (folder != null) {
            final preview = folder.videos.first;
            return ListTile(
              key: ValueKey('webdav-indexed-folder:${folder.url}'),
              leading: SizedBox(
                width: 88,
                height: 50,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    VideoThumbnailView(
                      videoPath: preview.url,
                      extensionLabel: '${folder.videos.length}',
                      isCustomExtension: false,
                      borderRadius: 6,
                      isRemote: true,
                      cacheKey: ThumbnailService.remoteCacheKey(
                        url: preview.url,
                        sizeBytes: preview.sizeBytes,
                        modifiedAt: preview.modifiedAt,
                      ),
                      httpHeaders: _webDavHeadersFor(server),
                      allowRemoteFetch: server.fetchRemoteThumbnails,
                    ),
                    const _SourceCornerBadge(type: _SourceBadgeType.webDav),
                  ],
                ),
              ),
              title: Text(
                folder.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${folder.videos.length} videos - ${folder.formattedTotalSize}\n${folder.displayPath}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              isThreeLine: true,
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openWebDavServer(server, initialDirUrl: folder.url),
            );
          }
          return ListTile(
            key: ValueKey('webdav-folder:${server.id}'),
            leading: Container(
              width: 88,
              height: 50,
              decoration: BoxDecoration(
                color: colorScheme.primary.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Center(
                    child: Icon(
                      Icons.folder_outlined,
                      color: colorScheme.primary,
                      size: 26,
                    ),
                  ),
                  const _SourceCornerBadge(type: _SourceBadgeType.webDav),
                ],
              ),
            ),
            title: Text(
              server.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              server.hasUsername
                  ? '${server.username} @ ${server.normalizedUrl}'
                  : server.normalizedUrl,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            isThreeLine: true,
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openWebDavServer(server),
          );
        }

        final localIndex = index - webDavRows.length;
        if (localIndex < groups.length) {
          final group = groups[localIndex];
          return ListTile(
            key: ValueKey('folder:${group.path}'),
            leading: SizedBox(
              width: 88,
              height: 50,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  VideoThumbnailView(
                    videoPath: group.preview.path,
                    extensionLabel: '${group.items.length}',
                    isCustomExtension: false,
                    borderRadius: 6,
                  ),
                  _SourceCornerBadge(type: _sourceBadgeForPath(group.path)),
                ],
              ),
            ),
            title: Text(
              group.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              '${group.items.length} videos - ${group.formattedTotalSize}\n${group.displayPath}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            isThreeLine: true,
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openFolder(group.path),
          );
        }

        final item = files[localIndex - groups.length];
        final isCustomExt = customSet.contains(item.extension);
        final isPlaying = _activeMediaItem?.path == item.path;
        return ListTile(
          key: ValueKey('file:${item.path}'),
          selected: isPlaying,
          selectedTileColor: colorScheme.primary.withValues(alpha: 0.12),
          leading: SizedBox(
            width: 88,
            height: 50,
            child: Stack(
              fit: StackFit.expand,
              children: [
                VideoThumbnailView(
                  videoPath: item.path,
                  extensionLabel: item.extension,
                  isCustomExtension: isCustomExt,
                  borderRadius: 6,
                  isRemote: item.isRemote,
                  cacheKey: item.isRemote
                      ? ThumbnailService.remoteCacheKey(
                          url: item.path,
                          sizeBytes: item.sizeBytes,
                          modifiedAt: item.modifiedAt,
                        )
                      : null,
                  httpHeaders: item.isRemote ? item.httpHeaders : null,
                  allowRemoteFetch:
                      item.isRemote && _allowRemoteThumbnailsFor(item),
                  progress: widget.settings.getPlaybackProgress(item.path),
                ),
                _SourceCornerBadge(
                  type: item.isRemote
                      ? _SourceBadgeType.webDav
                      : _sourceBadgeForPath(item.path),
                ),
              ],
            ),
          ),
          title: Text(
            item.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: isPlaying
                ? TextStyle(
                    fontWeight: FontWeight.w700,
                    color: colorScheme.primary,
                  )
                : null,
          ),
          subtitle: Text(
            '${item.folderName} - ${item.formattedSize} - ${item.formattedDate}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: Icon(
            isPlaying ? Icons.equalizer : Icons.play_circle_outline,
            color: isPlaying ? colorScheme.primary : null,
          ),
          onTap: () => _openPlayer(item),
          onLongPress: () => item.isRemote
              ? _showRemoteMediaContextMenu(item)
              : _showMediaContextMenu(item),
        );
      },
    );
  }

  Widget _buildCombinedGridView(
    List<_MediaFolderGroup> groups,
    List<({WebDavServer server, WebDavIndexedFolder? folder})> webDavRows,
    List<MediaItem> files,
    Set<String> customSet,
  ) {
    final total = webDavRows.length + groups.length + files.length;
    final scope =
        widget.settings.isFolderView ? (_browsePath ?? 'root') : 'all-files';
    return GridView.builder(
      key: PageStorageKey<String>('lib-grid:$scope'),
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 1.16,
      ),
      itemCount: total,
      itemBuilder: (context, index) {
        final colorScheme = Theme.of(context).colorScheme;
        if (index < webDavRows.length) {
          final row = webDavRows[index];
          final server = row.server;
          final folder = row.folder;
          if (folder != null) {
            final preview = folder.videos.first;
            return InkWell(
              key: ValueKey('webdav-indexed-grid:${folder.url}'),
              borderRadius: BorderRadius.circular(10),
              onTap: () => _openWebDavServer(server, initialDirUrl: folder.url),
              child: Card(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                elevation: 0,
                color: colorScheme.primary.withValues(alpha: 0.08),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          VideoThumbnailView(
                            videoPath: preview.url,
                            extensionLabel: '${folder.videos.length} vids',
                            isCustomExtension: false,
                            borderRadius: 0,
                            isRemote: true,
                            cacheKey: ThumbnailService.remoteCacheKey(
                              url: preview.url,
                              sizeBytes: preview.sizeBytes,
                              modifiedAt: preview.modifiedAt,
                            ),
                            httpHeaders: _webDavHeadersFor(server),
                            allowRemoteFetch: server.fetchRemoteThumbnails,
                          ),
                          const _SourceCornerBadge(
                            type: _SourceBadgeType.webDav,
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            folder.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${folder.videos.length} videos - ${folder.formattedTotalSize}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: colorScheme.onSurfaceVariant,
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
          return InkWell(
            key: ValueKey('webdav-grid:${server.id}'),
            borderRadius: BorderRadius.circular(10),
            onTap: () => _openWebDavServer(server),
            child: Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              elevation: 0,
              color: colorScheme.primary.withValues(alpha: 0.1),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Center(
                          child: Icon(
                            Icons.folder_outlined,
                            color: colorScheme.primary,
                            size: 40,
                          ),
                        ),
                        const _SourceCornerBadge(
                          type: _SourceBadgeType.webDav,
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          server.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          server.normalizedUrl,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: colorScheme.onSurfaceVariant,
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

        final localIndex = index - webDavRows.length;
        if (localIndex < groups.length) {
          final group = groups[localIndex];
          return InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _openFolder(group.path),
            child: Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              elevation: 0,
              color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        VideoThumbnailView(
                          videoPath: group.preview.path,
                          extensionLabel: '${group.items.length} vids',
                          isCustomExtension: false,
                          borderRadius: 0,
                        ),
                        _SourceCornerBadge(
                          type: _sourceBadgeForPath(group.path),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          group.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${group.items.length} videos - ${group.formattedTotalSize}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: colorScheme.onSurfaceVariant,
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

        final item = files[localIndex - groups.length];
        final isCustomExt = customSet.contains(item.extension);
        final isPlaying = _activeMediaItem?.path == item.path;
        final resolvedDuration =
            item.duration ?? widget.settings.getPlaybackDuration(item.path);
        final durationLabel = resolvedDuration == null
            ? null
            : MediaItem.formatDuration(resolvedDuration);
        final bitrateLabel = resolvedDuration == null
            ? ''
            : MediaItem.formatBitrate(item.sizeBytes, resolvedDuration);
        final metaLine = bitrateLabel.isNotEmpty
            ? '${item.formattedSize} · $bitrateLabel'
            : '${item.folderName} · ${item.formattedSize}';
        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _openPlayer(item),
          onLongPress: () => item.isRemote
              ? _showRemoteMediaContextMenu(item)
              : _showMediaContextMenu(item),
          child: Card(
            margin: EdgeInsets.zero,
            clipBehavior: Clip.antiAlias,
            elevation: 0,
            shape: isPlaying
                ? RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                    side: BorderSide(color: colorScheme.primary, width: 2),
                  )
                : null,
            color: isPlaying
                ? colorScheme.primary.withValues(alpha: 0.12)
                : colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      VideoThumbnailView(
                        videoPath: item.path,
                        extensionLabel: item.extension,
                        isCustomExtension: isCustomExt,
                        borderRadius: 0,
                        isRemote: item.isRemote,
                        cacheKey: item.isRemote
                            ? ThumbnailService.remoteCacheKey(
                                url: item.path,
                                sizeBytes: item.sizeBytes,
                                modifiedAt: item.modifiedAt,
                              )
                            : null,
                        httpHeaders: item.isRemote ? item.httpHeaders : null,
                        allowRemoteFetch:
                            item.isRemote && _allowRemoteThumbnailsFor(item),
                        progress:
                            widget.settings.getPlaybackProgress(item.path),
                        durationLabel: durationLabel,
                      ),
                      _SourceCornerBadge(
                        type: item.isRemote
                            ? _SourceBadgeType.webDav
                            : _sourceBadgeForPath(item.path),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        metaLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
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

enum _SourceBadgeType { none, sdCard, webDav }

class _SourceCornerBadge extends StatelessWidget {
  const _SourceCornerBadge({required this.type});

  final _SourceBadgeType type;

  @override
  Widget build(BuildContext context) {
    if (type == _SourceBadgeType.none) return const SizedBox.shrink();
    final isWebDav = type == _SourceBadgeType.webDav;
    return Positioned(
      right: 4,
      top: 4,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: isWebDav
              ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.9)
              : Colors.black54,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Icon(
          isWebDav ? Icons.cloud_outlined : Icons.sd_card_outlined,
          size: 12,
          color: Colors.white,
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: colorScheme.primary,
            ),
          ),
          const SizedBox(height: 2),
          SelectableText(
            value,
            style: const TextStyle(fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class _RenameFileDialog extends StatefulWidget {
  const _RenameFileDialog({required this.initialName});

  final String initialName;

  @override
  State<_RenameFileDialog> createState() => _RenameFileDialogState();
}

class _RenameFileDialogState extends State<_RenameFileDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
    final dotIndex = widget.initialName.lastIndexOf('.');
    if (dotIndex > 0) {
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: dotIndex,
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Rename File'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(
          labelText: 'File name (including extension)',
          border: OutlineInputBorder(),
          isDense: true,
        ),
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Rename'),
        ),
      ],
    );
  }
}
