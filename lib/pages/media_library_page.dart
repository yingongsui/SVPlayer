import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../models/media_item.dart';
import '../services/app_settings.dart';
import '../services/media_file_service.dart';
import '../services/media_scanner.dart';
import '../widgets/floating_pill.dart';
import '../widgets/sv_menu_sheet.dart';
import '../widgets/sv_player_view.dart';
import '../widgets/video_thumbnail_view.dart';
import 'settings_page.dart';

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
  List<MediaItem> _items = const [];
  List<StorageVolumeInfo> _volumes = const [];
  MediaItem? _activeMediaItem;
  bool _isPlayerFullscreen = false;
  double _playerAspectRatio = 16 / 9;
  bool _loading = true;
  bool _permissionGranted = true;
  bool _allFilesGranted = false;
  bool _searchActive = false;
  int _scanGeneration = 0;
  String? _error;
  String _query = '';
  String? _browsePath;
  final List<String?> _folderHistory = [];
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
    _restoreSystemUi();
    super.dispose();
  }

  Future<void> _restoreSystemUi() async {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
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
  }

  void _handleSettingsChanged() {
    final currentExts = widget.settings.allExtensions;
    if (currentExts.length != _lastExtensions.length ||
        !currentExts.containsAll(_lastExtensions)) {
      _lastExtensions = currentExts;
      _scan();
    } else if (mounted) {
      setState(() {});
    }
  }

  Future<void> _initAndScan() async {
    if (Platform.isAndroid) {
      await _checkAndRequestPermissions(requestIfNeeded: true);
    }
    await _scan();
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

  Future<void> _scan() async {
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
    if (!isFolderMode) {
      return const [
        _BreadcrumbSegment(label: 'All Storage', path: null),
      ];
    }

    final segments = <_BreadcrumbSegment>[
      const _BreadcrumbSegment(label: 'All Folders', path: null),
    ];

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

  List<MediaItem> _visibleFiles() {
    var base = _items;
    if (widget.settings.isFolderView && _browsePath != null) {
      final targetNorm = _normalizePath(_browsePath!);
      base = base
          .where((item) => _normalizePath(p.dirname(item.path)) == targetNorm)
          .toList();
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
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsPage(settings: widget.settings),
      ),
    );
    if (Platform.isAndroid && mounted) {
      await _checkAndRequestPermissions();
      if ((!prevGranted && _permissionGranted) ||
          (!prevAllFiles && _allFilesGranted)) {
        await _scan();
      }
    }
  }

  void _openPlayer(MediaItem item) {
    setState(() {
      _activeMediaItem = item;
      _isPlayerFullscreen = false;
      _playerAspectRatio = 16 / 9;
    });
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
                icon: Icons.video_file_outlined,
                title: 'All Files',
                selected: !isFolderMode,
                onTap: () {
                  _setFolderMode(false);
                  Navigator.of(sheetContext).pop();
                },
              ),
              SvMenuItemTile(
                icon: Icons.folder_outlined,
                title: 'Folders',
                selected: isFolderMode,
                onTap: () {
                  _setFolderMode(true);
                  Navigator.of(sheetContext).pop();
                },
              ),
              const SvMenuDivider(),
              const SvMenuSectionLabel('Layout'),
              SvMenuItemTile(
                icon: Icons.view_list,
                title: 'List',
                selected: !isGrid,
                onTap: () {
                  widget.settings.setGridView(false);
                  Navigator.of(sheetContext).pop();
                },
              ),
              SvMenuItemTile(
                icon: Icons.grid_view,
                title: 'Grid',
                selected: isGrid,
                onTap: () {
                  widget.settings.setGridView(true);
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
                onTap: widget.settings.isFolderView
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

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final customSet = widget.settings.customExtensions.toSet();
    final isGrid = widget.settings.isGridView;
    final isFolderMode = widget.settings.isFolderView;
    final sortMode = widget.settings.sortMode;
    final folderGroups =
        isFolderMode ? _visibleFolders() : const <_MediaFolderGroup>[];
    final files = isFolderMode && _browsePath == null
        ? const <MediaItem>[]
        : _visibleFiles();

    final sdVolumes = _volumes.where((v) => v.isRemovable).toList();
    final sdSummary = sdVolumes.isEmpty
        ? ''
        : ' (Internal + ${sdVolumes.length} SD${sdVolumes.any((v) => !v.canList) ? ', MediaStore' : ''})';

    final statusSummary = isFolderMode
        ? (_browsePath == null
            ? '${folderGroups.length} folders, ${_items.length} files$sdSummary'
            : (folderGroups.isEmpty
                ? '${files.length} files'
                : '${folderGroups.length} folders, ${files.length} files'))
        : '${files.length} files$sdSummary';

    final hasActivePlayer = _activeMediaItem != null;
    final canSystemPop = !hasActivePlayer &&
        !_searchActive &&
        (!isFolderMode || _browsePath == null);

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
        onAspectRatioChanged: (ratio) {
          if (!mounted || !ratio.isFinite || ratio <= 0) return;
          final clamped = ratio.clamp(0.75, 2.5);
          if ((clamped - _playerAspectRatio).abs() > 0.02) {
            setState(() => _playerAspectRatio = clamped);
          }
        },
      );
    }

    final screenSize = MediaQuery.sizeOf(context);
    final maxInlineHeight =
        screenSize.height > 0 ? screenSize.height * 0.45 : 0.0;
    final minInlineHeight =
        maxInlineHeight < 180.0 ? maxInlineHeight : 180.0;
    final inlineHeight = (screenSize.width / _playerAspectRatio)
        .clamp(minInlineHeight, maxInlineHeight);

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
        } else if (isFolderMode && _browsePath != null) {
          _goUpFolder();
        }
      },
      child: Scaffold(
      backgroundColor: _isPlayerFullscreen ? Colors.black : null,
      appBar: _isPlayerFullscreen
          ? null
          : AppBar(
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
                'SVPlayer Library',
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
                  tooltip: 'Rescan',
                  onPressed: _loading ? null : _scan,
                  icon: const Icon(Icons.refresh),
                ),
                IconButton(
                  tooltip: 'Settings',
                  onPressed: _openSettings,
                  icon: const Icon(Icons.settings_outlined),
                ),
              ],
      ),
      body: _isPlayerFullscreen && activePlayerWidget != null
          ? activePlayerWidget
          : Column(
              children: [
                if (activePlayerWidget != null)
                  SizedBox(
                    width: double.infinity,
                    height: inlineHeight,
                    child: activePlayerWidget,
                  ),
                if (Platform.isAndroid &&
                    (!_permissionGranted || !_allFilesGranted))
            MaterialBanner(
              content: Text(
                !_permissionGranted
                    ? 'Storage permission is required to scan local videos.'
                    : 'Grant All Files Access to scan custom extensions and SD cards.',
              ),
              leading: const Icon(Icons.folder_outlined),
              actions: [
                if (!_permissionGranted)
                  TextButton(
                    onPressed: () async {
                      await _checkAndRequestPermissions(requestIfNeeded: true);
                      await _scan();
                    },
                    child: const Text('Grant Video Access'),
                  ),
                if (!_allFilesGranted)
                  TextButton(
                    onPressed: _requestAllFilesPermission,
                    child: const Text('All Files Access'),
                  ),
              ],
            ),
          _buildBreadcrumbBar(colorScheme),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
            color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.25),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '$statusSummary - ${sortMode.label}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: _openSettings,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      customSet.isEmpty
                          ? 'Default (${AppSettings.defaultExtensions.length})'
                          : '+${customSet.length} custom ext',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _buildBody(
              folderGroups: folderGroups,
              files: files,
              customSet: customSet,
              isGrid: isGrid,
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildBody({
    required List<_MediaFolderGroup> folderGroups,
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

    if (folderGroups.isEmpty && files.isEmpty) {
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
          ? _buildCombinedGridView(folderGroups, files, customSet)
          : _buildCombinedListView(folderGroups, files, customSet),
    );
  }

  Widget _buildCombinedListView(
    List<_MediaFolderGroup> groups,
    List<MediaItem> files,
    Set<String> customSet,
  ) {
    final total = groups.length + files.length;
    final colorScheme = Theme.of(context).colorScheme;
    return ListView.separated(
      itemCount: total,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        if (index < groups.length) {
          final group = groups[index];
          return ListTile(
            key: ValueKey('folder:${group.path}'),
            leading: SizedBox(
              width: 88,
              height: 50,
              child: VideoThumbnailView(
                videoPath: group.preview.path,
                extensionLabel: '${group.items.length}',
                isCustomExtension: false,
                borderRadius: 6,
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

        final item = files[index - groups.length];
        final isCustomExt = customSet.contains(item.extension);
        final isPlaying = _activeMediaItem?.path == item.path;
        return ListTile(
          key: ValueKey('file:${item.path}'),
          selected: isPlaying,
          selectedTileColor: colorScheme.primary.withValues(alpha: 0.12),
          leading: SizedBox(
            width: 88,
            height: 50,
            child: VideoThumbnailView(
              videoPath: item.path,
              extensionLabel: item.extension,
              isCustomExtension: isCustomExt,
              borderRadius: 6,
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
          onLongPress: () => _showMediaContextMenu(item),
        );
      },
    );
  }

  Widget _buildCombinedGridView(
    List<_MediaFolderGroup> groups,
    List<MediaItem> files,
    Set<String> customSet,
  ) {
    final total = groups.length + files.length;
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 220,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 1.06,
      ),
      itemCount: total,
      itemBuilder: (context, index) {
        final colorScheme = Theme.of(context).colorScheme;
        if (index < groups.length) {
          final group = groups[index];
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
                        const Positioned(
                          right: 6,
                          top: 6,
                          child: Icon(
                            Icons.folder,
                            color: Colors.white70,
                            size: 20,
                          ),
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

        final item = files[index - groups.length];
        final isCustomExt = customSet.contains(item.extension);
        final isPlaying = _activeMediaItem?.path == item.path;
        return InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _openPlayer(item),
          onLongPress: () => _showMediaContextMenu(item),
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
                  child: VideoThumbnailView(
                    videoPath: item.path,
                    extensionLabel: item.extension,
                    isCustomExtension: isCustomExt,
                    borderRadius: 0,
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
                        '${item.folderName} - ${item.formattedSize}',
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
