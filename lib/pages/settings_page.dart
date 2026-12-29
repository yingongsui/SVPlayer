import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/hwdec_mode.dart';
import '../models/js_script.dart';
import '../models/webdav_server.dart';
import '../scripts/demo_overlay_script.dart';
import '../services/app_settings.dart';
import '../services/media_scanner.dart';
import '../services/script_io_service.dart';
import '../services/secret_store.dart';
import '../services/thumbnail_service.dart';
import '../services/webdav_service.dart';
import '../widgets/floating_pill.dart';
import '../widgets/sv_menu_sheet.dart';
import 'script_editor_page.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settings,
    this.initialAllFilesGranted = false,
    this.initialVolumes = const [],
  });

  final AppSettings settings;
  final bool initialAllFilesGranted;
  final List<StorageVolumeInfo> initialVolumes;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final TextEditingController _extController = TextEditingController();
  final MediaScanner _scanner = const MediaScanner();
  late List<StorageVolumeInfo> _volumes;
  final Map<String, ({int folders, int videos})> _webDavIndexCounts = {};
  final Set<String> _scanningWebDavIds = {};
  late bool _allFilesGranted;

  @override
  void initState() {
    super.initState();
    _allFilesGranted = widget.initialAllFilesGranted;
    _volumes = widget.initialVolumes;
    _checkAllFilesPermission();
    _loadVolumes();
    _loadWebDavIndexCounts();
  }

  Future<void> _loadWebDavIndexCounts() async {
    final next = <String, ({int folders, int videos})>{};
    for (final server in widget.settings.webDavServers) {
      if (!server.indexSubfolders) continue;
      final cached = await WebDavService.loadCachedIndex(server);
      if (cached == null) continue;
      final videoCount = cached.fold<int>(
        0,
        (sum, folder) => sum + folder.videos.length,
      );
      next[server.id] = (folders: cached.length, videos: videoCount);
    }
    if (!mounted) return;
    setState(() {
      _webDavIndexCounts
        ..clear()
        ..addAll(next);
    });
  }

  Future<void> _showWebDavEditor({WebDavServer? existing}) async {
    final existingPassword = existing == null
        ? ''
        : await SecretStore.instance.readWebDavPassword(existing.id);
    if (!mounted) return;
    final saved = await showDialog<({WebDavServer server, String password})>(
      context: context,
      builder: (_) => _WebDavServerDialog(
        existing: existing,
        initialPassword: existingPassword,
      ),
    );
    if (saved == null || !mounted) return;

    await SecretStore.instance.saveWebDavPassword(
      saved.server.id,
      saved.password,
    );
    if (existing == null) {
      await widget.settings.addWebDavServer(saved.server);
    } else {
      await widget.settings.updateWebDavServer(saved.server);
    }
    await _loadWebDavIndexCounts();
    if (!mounted) return;
    FloatingPill.show(
      context,
      existing == null
          ? 'Added ${saved.server.name}'
          : 'Updated ${saved.server.name}',
    );
  }

  Future<void> _checkAndSyncWebDavServer(WebDavServer server) async {
    if (_scanningWebDavIds.contains(server.id)) return;
    setState(() => _scanningWebDavIds.add(server.id));
    FloatingPill.show(
      context,
      server.indexSubfolders
          ? 'Checking & scanning ${server.name}...'
          : 'Testing ${server.name}...',
    );
    try {
      final password = await SecretStore.instance.readWebDavPassword(server.id);
      if (server.indexSubfolders) {
        final folders = await WebDavService.scanRecursive(
          server,
          password: password,
          extensions: widget.settings.allExtensions,
        );
        await WebDavService.saveCachedIndex(server, folders);
        if (!mounted) return;
        final videos = folders.fold<int>(0, (sum, f) => sum + f.videos.length);
        setState(() {
          _webDavIndexCounts[server.id] =
              (folders: folders.length, videos: videos);
        });
        FloatingPill.show(
          context,
          'Connected · ${folders.length} folders, $videos videos',
        );
      } else {
        await WebDavService.testConnection(server, password: password);
        if (!mounted) return;
        FloatingPill.show(context, 'Connected to ${server.name}');
      }
    } catch (e) {
      if (!mounted) return;
      FloatingPill.show(context, '$e', duration: const Duration(seconds: 3));
    } finally {
      if (mounted) {
        setState(() => _scanningWebDavIds.remove(server.id));
      }
    }
  }

  Future<void> _deleteWebDavServer(WebDavServer server) async {
    final fingerprints = <String>[];
    final cached = await WebDavService.loadCachedIndex(server);
    if (cached != null) {
      for (final folder in cached) {
        for (final video in folder.videos) {
          fingerprints.add(
            ThumbnailService.remoteCacheKey(
              url: video.url,
              sizeBytes: video.sizeBytes,
              modifiedAt: video.modifiedAt,
            ),
          );
        }
      }
    }
    await ThumbnailService.instance.removeByUrlPrefix(
      server.directoryUrl,
      fingerprints: fingerprints,
    );
    await widget.settings.clearPlaybackPositionsByPrefix(server.directoryUrl);
    await SecretStore.instance.deleteWebDavPassword(server.id);
    await WebDavService.deleteCachedIndex(server.id);
    await widget.settings.deleteWebDavServer(server.id);
    if (!mounted) return;
    setState(() => _webDavIndexCounts.remove(server.id));
    FloatingPill.show(context, 'Removed ${server.name}');
  }

  bool _volumesEqual(List<StorageVolumeInfo> a, List<StorageVolumeInfo> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].path != b[i].path ||
          a[i].label != b[i].label ||
          a[i].isRemovable != b[i].isRemovable ||
          a[i].canList != b[i].canList) {
        return false;
      }
    }
    return true;
  }

  Future<void> _loadVolumes() async {
    final volumes = await _scanner.discoverStorageVolumes();
    if (!mounted || _volumesEqual(volumes, _volumes)) return;
    setState(() {
      _volumes = volumes;
    });
  }

  @override
  void dispose() {
    _extController.dispose();
    super.dispose();
  }

  Future<void> _checkAllFilesPermission() async {
    if (!Platform.isAndroid) return;
    final granted = await Permission.manageExternalStorage.isGranted;
    if (!mounted || granted == _allFilesGranted) return;
    setState(() {
      _allFilesGranted = granted;
    });
  }

  Future<void> _requestAllFilesPermission() async {
    if (!Platform.isAndroid) return;
    final status = await Permission.manageExternalStorage.request();
    if (!mounted) return;
    setState(() {
      _allFilesGranted = status.isGranted;
    });
    if (status.isGranted) {
      FloatingPill.show(context, 'All Files Access granted');
      await _loadVolumes();
    } else {
      FloatingPill.show(
        context,
        'Enable All Files Access in system settings to scan SD cards and custom extensions',
      );
    }
  }

  Future<void> _handleAddExtensions() async {
    final raw = _extController.text.trim();
    if (raw.isEmpty) {
      FloatingPill.show(context, 'Enter an extension, e.g. dat or .myvid');
      return;
    }
    final added = await widget.settings.addCustomExtensions(raw);
    if (!mounted) return;
    if (added.isEmpty) {
      FloatingPill.show(
        context,
        'No new extensions added (already enabled or duplicate)',
      );
    } else {
      _extController.clear();
      FloatingPill.show(
        context,
        'Added: ${added.map((e) => '.$e').join(', ')}',
      );
    }
  }

  Future<void> _showAddScriptSheet() async {
    final choice = await showSvMenuSheet<String>(
      context: context,
      title: 'Add JS Script',
      subtitle: 'Create, import, download, or restore scripts',
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SvMenuItemTile(
            icon: Icons.note_add_outlined,
            title: 'New Script',
            subtitle: 'Create a blank script in the editor',
            onTap: () => Navigator.of(sheetContext).pop('new'),
          ),
          SvMenuItemTile(
            icon: Icons.file_open_outlined,
            title: 'Import .js File',
            subtitle: 'Load a JavaScript file from storage',
            onTap: () => Navigator.of(sheetContext).pop('file'),
          ),
          SvMenuItemTile(
            icon: Icons.link,
            title: 'Install from URL',
            subtitle: 'Download a script from an http/https link',
            onTap: () => Navigator.of(sheetContext).pop('url'),
          ),
          const SvMenuDivider(),
          SvMenuItemTile(
            icon: Icons.restore,
            title: 'Restore Default Scripts',
            subtitle: 'Re-add any deleted default scripts',
            onTap: () => Navigator.of(sheetContext).pop('restore'),
          ),
        ],
      ),
    );

    if (!mounted || choice == null) return;
    switch (choice) {
      case 'new':
        await _createNewScript();
      case 'file':
        await _importScriptFromFile();
      case 'url':
        await _installScriptFromUrl();
      case 'restore':
        await _restoreDefaults();
    }
  }

  Future<void> _createNewScript() async {
    final result = await showDialog<({String name, String desc})>(
      context: context,
      builder: (_) => const _DualFieldDialog(
        title: 'New JS Script',
        primaryLabel: 'Name',
        primaryHint: 'My Custom Script',
        secondaryLabel: 'Description (optional)',
        confirmLabel: 'Create',
      ),
    );

    if (result == null || !mounted) return;
    final cleanName = result.name.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    final cleanDesc = result.desc.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
    final name = cleanName.isEmpty ? 'My Custom Script' : cleanName;
    final desc = cleanDesc.isEmpty ? 'Describe what this script does.' : cleanDesc;
    final template = kNewScriptTemplate
        .replaceFirst(
          RegExp(r'^// @name .*$', multiLine: true),
          '// @name $name',
        )
        .replaceFirst(
          RegExp(r'^// @description .*$', multiLine: true),
          '// @description $desc',
        );
    final created = await widget.settings.addScript(
      name: name,
      description: desc,
      source: template,
      origin: 'user',
    );
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ScriptEditorPage(
          settings: widget.settings,
          script: created,
        ),
      ),
    );
  }

  Future<void> _importScriptFromFile() async {
    try {
      final picked = await ScriptIoService.pickLocalScriptFile();
      if (!mounted || picked == null) return;
      if (picked.content.trim().isEmpty) {
        FloatingPill.show(context, 'Selected file is empty');
        return;
      }
      final fallbackName = picked.fileName.endsWith('.js')
          ? picked.fileName.substring(0, picked.fileName.length - 3)
          : picked.fileName;
      final meta = ScriptIoService.parseMetadata(picked.content);
      final script = await widget.settings.addScript(
        name: meta.name ?? fallbackName,
        version: meta.version ?? '1.0.0',
        description: meta.description ?? 'Imported from ${picked.fileName}',
        source: picked.content,
        origin: 'file',
      );
      if (!mounted) return;
      FloatingPill.show(context, 'Imported ${script.name}');
    } catch (e) {
      if (!mounted) return;
      FloatingPill.show(context, 'Import failed: $e');
    }
  }

  Future<void> _installScriptFromUrl() async {
    final result = await showDialog<({String name, String desc})>(
      context: context,
      builder: (_) => const _DualFieldDialog(
        title: 'Install Script from URL',
        primaryLabel: 'Script URL',
        primaryHint: 'https://example.com/my_script.js',
        secondaryLabel: 'Name (optional)',
        confirmLabel: 'Install',
        primaryKeyboardType: TextInputType.url,
      ),
    );

    if (result == null || !mounted) return;
    final url = result.name.trim();
    final customName = result.desc.trim();
    final parsed = Uri.tryParse(url);
    if (parsed == null ||
        !(parsed.scheme == 'http' || parsed.scheme == 'https') ||
        parsed.host.isEmpty) {
      FloatingPill.show(context, 'Enter a valid http:// or https:// URL');
      return;
    }
    FloatingPill.show(context, 'Downloading script...');
    try {
      final source = await ScriptIoService.fetchScriptFromUrl(url);
      final meta = ScriptIoService.parseMetadata(source);
      final resolvedName = customName.isNotEmpty
          ? customName
          : (meta.name ?? ScriptIoService.deriveNameFromUrl(url));
      final script = await widget.settings.addScript(
        name: resolvedName,
        version: meta.version ?? '1.0.0',
        description: meta.description ?? 'Installed from $url',
        source: source,
        origin: 'url',
        sourceUrl: url,
      );
      if (!mounted) return;
      FloatingPill.show(context, 'Installed ${script.name}');
    } catch (e) {
      if (!mounted) return;
      FloatingPill.show(context, 'Install failed: $e');
    }
  }

  Future<void> _restoreDefaults() async {
    final count = await widget.settings.restoreDefaultScripts();
    if (!mounted) return;
    if (count == 0) {
      FloatingPill.show(context, 'All default scripts are already installed');
    } else {
      FloatingPill.show(
        context,
        'Restored $count default script${count == 1 ? '' : 's'}',
      );
    }
  }

  Future<void> _exportScript(JsScript script) async {
    try {
      final ok = await ScriptIoService.exportScriptFile(
        fileName: ScriptIoService.deriveFileName(script.name),
        content: script.source,
      );
      if (!mounted) return;
      if (ok) {
        FloatingPill.show(context, 'Exported ${script.name}');
      }
    } catch (e) {
      if (!mounted) return;
      FloatingPill.show(context, 'Export failed: $e');
    }
  }

  Future<void> _deleteScript(JsScript script) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete Script'),
        content: Text('Delete "${script.name}"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    await widget.settings.deleteScript(script.id);
    if (!mounted) return;
    FloatingPill.show(context, 'Deleted ${script.name}');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.settings,
      builder: (context, _) {
        final settings = widget.settings;
        final colorScheme = Theme.of(context).colorScheme;
        final scripts = settings.installedScripts;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Settings'),
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // 1. Android Storage Access
              if (Platform.isAndroid) ...[
                const _SectionHeader(
                  icon: Icons.folder_open_outlined,
                  title: 'Android Storage Access',
                  subtitle:
                      'Android 11+ restricts non-standard extensions. All Files Access is recommended for custom extensions and SD cards.',
                ),
                const SizedBox(height: 10),
                Card(
                  margin: EdgeInsets.zero,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(
                      color: _allFilesGranted
                          ? Colors.green.withValues(alpha: 0.45)
                          : colorScheme.outlineVariant.withValues(alpha: 0.4),
                    ),
                  ),
                  color: _allFilesGranted
                      ? Colors.green.withValues(alpha: 0.08)
                      : colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.35),
                  child: ListTile(
                    leading: Icon(
                      _allFilesGranted
                          ? Icons.verified_outlined
                          : Icons.folder_off_outlined,
                      color: _allFilesGranted
                          ? Colors.green
                          : colorScheme.onSurfaceVariant,
                    ),
                    title: Text(
                      _allFilesGranted
                          ? 'All Files Access granted'
                          : 'All Files Access not granted',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      _allFilesGranted
                          ? 'Direct access enabled for SD cards and custom extensions'
                          : 'Tap Grant to scan SD cards and custom extensions',
                    ),
                    trailing: _allFilesGranted
                        ? const Icon(Icons.verified, color: Colors.green)
                        : FilledButton.tonal(
                            onPressed: _requestAllFilesPermission,
                            child: const Text('Grant'),
                          ),
                  ),
                ),
                if (_volumes.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 210,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                      mainAxisExtent: 102,
                    ),
                    itemCount: _volumes.length,
                    itemBuilder: (context, index) {
                      final volume = _volumes[index];
                      final accent =
                          volume.canList ? Colors.green : Colors.orange;
                      return Material(
                        color: colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.3),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(
                            color: colorScheme.outlineVariant
                                .withValues(alpha: 0.35),
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 28,
                                    height: 28,
                                    decoration: BoxDecoration(
                                      color: accent.withValues(alpha: 0.14),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    alignment: Alignment.center,
                                    child: Icon(
                                      volume.isRemovable
                                          ? Icons.sd_storage
                                          : Icons.phone_android,
                                      size: 16,
                                      color: accent,
                                    ),
                                  ),
                                  const Spacer(),
                                  Text(
                                    volume.canList ? 'DIRECT' : 'MEDIASTORE',
                                    style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.w700,
                                      color: accent,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                volume.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Expanded(
                                child: Text(
                                  volume.path,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10,
                                    height: 1.2,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ],
                const Divider(height: 36),
              ],

              // 2. WebDAV
              Row(
                children: [
                  const Expanded(
                    child: _SectionHeader(
                      icon: Icons.cloud_outlined,
                      title: 'WebDAV',
                      subtitle: 'Stream videos from NAS, router, or WebDAV servers.',
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: () => _showWebDavEditor(),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (settings.webDavServers.isEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: colorScheme.outlineVariant.withValues(alpha: 0.35),
                    ),
                  ),
                  child: const Text(
                    'No WebDAV servers configured. Tap Add to connect.',
                    style: TextStyle(fontSize: 13),
                  ),
                )
              else
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 210,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    mainAxisExtent: 152,
                  ),
                  itemCount: settings.webDavServers.length,
                  itemBuilder: (context, index) {
                    final server = settings.webDavServers[index];
                    final isScanning = _scanningWebDavIds.contains(server.id);
                    final counts = _webDavIndexCounts[server.id];
                    final statusParts = <String>[
                      if (server.indexSubfolders)
                        counts != null
                            ? '${counts.folders} folders, ${counts.videos} files'
                            : 'Index on',
                      if (server.fetchRemoteThumbnails) 'Thumbnails',
                    ];
                    return Material(
                      key: ValueKey('webdav:${server.id}'),
                      color: colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.35),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(
                          color: colorScheme.primary.withValues(alpha: 0.35),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 8, 10, 2),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 28,
                                  height: 28,
                                  decoration: BoxDecoration(
                                    color: colorScheme.primary
                                        .withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  alignment: Alignment.center,
                                  child: isScanning
                                      ? SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: colorScheme.primary,
                                          ),
                                        )
                                      : Icon(
                                          Icons.cloud_queue_rounded,
                                          size: 16,
                                          color: colorScheme.primary,
                                        ),
                                ),
                                const Spacer(),
                                if (server.indexSubfolders)
                                  Text(
                                    'INDEXED',
                                    style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.w700,
                                      color: colorScheme.primary,
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              server.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              server.normalizedUrl,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Expanded(
                              child: Text(
                                statusParts.isEmpty
                                    ? (server.hasUsername
                                        ? server.username
                                        : 'Manual browse')
                                    : statusParts.join(' · '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 1.2,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Divider(
                              height: 1,
                              color: colorScheme.outlineVariant
                                  .withValues(alpha: 0.3),
                            ),
                            SizedBox(
                              height: 32,
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceEvenly,
                                children: [
                                  IconButton(
                                    tooltip: server.indexSubfolders
                                        ? 'Check & rescan'
                                        : 'Test connection',
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 32,
                                      minHeight: 30,
                                    ),
                                    onPressed: isScanning
                                        ? null
                                        : () =>
                                            _checkAndSyncWebDavServer(server),
                                    icon: Icon(
                                      server.indexSubfolders
                                          ? Icons.sync
                                          : Icons.wifi_tethering,
                                      size: 17,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Edit',
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 32,
                                      minHeight: 30,
                                    ),
                                    onPressed: () =>
                                        _showWebDavEditor(existing: server),
                                    icon: const Icon(
                                      Icons.edit_outlined,
                                      size: 17,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Delete',
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 32,
                                      minHeight: 30,
                                    ),
                                    onPressed: () =>
                                        _deleteWebDavServer(server),
                                    icon: Icon(
                                      Icons.delete_outline,
                                      size: 17,
                                      color: colorScheme.error,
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
                ),
              const Divider(height: 36),

              // 3. Default Decoding Mode
              const _SectionHeader(
                icon: Icons.memory_outlined,
                title: 'Default Decoding Mode',
                subtitle: 'Maps to libmpv hwdec. You can also switch modes during playback.',
              ),
              const SizedBox(height: 10),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 210,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  mainAxisExtent: 124,
                ),
                itemCount: HwdecMode.values.length,
                itemBuilder: (context, index) {
                  final mode = HwdecMode.values[index];
                  final selected = settings.hwdecMode == mode;
                  return Material(
                    color: selected
                        ? colorScheme.primary.withValues(alpha: 0.14)
                        : colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.25),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(
                        color: selected
                            ? colorScheme.primary.withValues(alpha: 0.7)
                            : colorScheme.outlineVariant
                                .withValues(alpha: 0.35),
                        width: selected ? 1.4 : 1.0,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => settings.setHwdecMode(mode),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              mode.shortTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: selected ? colorScheme.primary : null,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              mode.decoderSubtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: selected
                                    ? colorScheme.primary.withValues(alpha: 0.85)
                                    : colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Expanded(
                              child: Text(
                                mode.description,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 1.25,
                                  color: colorScheme.onSurfaceVariant,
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
              const SizedBox(height: 12),
              _buildCustomDecodeParamsSection(settings, colorScheme),

              // 4. JS Scripts
              const Divider(height: 36),
              Row(
                children: [
                  const Expanded(
                    child: _SectionHeader(
                      icon: Icons.javascript_outlined,
                      title: 'JS Scripts',
                      subtitle:
                          'Standalone browser-side scripts injected into the WebView overlay.',
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _showAddScriptSheet,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Card(
                margin: EdgeInsets.zero,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(
                    color: settings.jsOverlayEnabled
                        ? colorScheme.primary.withValues(alpha: 0.45)
                        : colorScheme.outlineVariant.withValues(alpha: 0.4),
                  ),
                ),
                color: settings.jsOverlayEnabled
                    ? colorScheme.primary.withValues(alpha: 0.08)
                    : colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
                child: SwitchListTile(
                  secondary: Icon(
                    Icons.layers_outlined,
                    color: settings.jsOverlayEnabled
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                  title: const Text(
                    'Enable JS Overlay Layer',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Inject enabled scripts into a transparent WebView over the video',
                  ),
                  value: settings.jsOverlayEnabled,
                  onChanged: settings.setJsOverlayEnabled,
                ),
              ),
              const SizedBox(height: 10),
              if (scripts.isEmpty)
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                    ),
                  ),
                  child: const Text(
                    'No scripts installed. Tap Add to create, import, install from URL, or restore default scripts.',
                    style: TextStyle(fontSize: 13),
                  ),
                )
              else
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 210,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    mainAxisExtent: 158,
                  ),
                  itemCount: scripts.length,
                  itemBuilder: (context, index) {
                    final script = scripts[index];
                    final enabled = settings.isScriptEnabled(script.id);
                    return Material(
                      color: colorScheme.surfaceContainerHighest.withValues(
                        alpha: enabled ? 0.45 : 0.25,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(
                          color: enabled
                              ? colorScheme.primary.withValues(alpha: 0.4)
                              : colorScheme.outlineVariant
                                  .withValues(alpha: 0.35),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 8, 10, 2),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 28,
                                  height: 28,
                                  decoration: BoxDecoration(
                                    color: enabled
                                        ? colorScheme.primary
                                            .withValues(alpha: 0.16)
                                        : colorScheme.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(
                                    'JS',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      color: enabled
                                          ? colorScheme.primary
                                          : colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                                const Spacer(),
                                Transform.scale(
                                  scale: 0.72,
                                  alignment: Alignment.centerRight,
                                  child: Switch(
                                    value: enabled,
                                    materialTapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    onChanged: (value) => settings
                                        .setScriptEnabled(script.id, value),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              script.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'v${script.version} · ${script.originLabel}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: enabled
                                    ? colorScheme.primary
                                    : colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Expanded(
                              child: Text(
                                script.description,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 1.25,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Divider(
                              height: 1,
                              color: colorScheme.outlineVariant
                                  .withValues(alpha: 0.3),
                            ),
                            SizedBox(
                              height: 32,
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceEvenly,
                                children: [
                                  if (Platform.isAndroid)
                                    IconButton(
                                      tooltip: 'Export',
                                      visualDensity: VisualDensity.compact,
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 32,
                                        minHeight: 30,
                                      ),
                                      onPressed: () => _exportScript(script),
                                      icon: const Icon(
                                        Icons.file_upload_outlined,
                                        size: 17,
                                      ),
                                    ),
                                  IconButton(
                                    tooltip: 'Edit',
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 32,
                                      minHeight: 30,
                                    ),
                                    onPressed: () {
                                      Navigator.of(context).push(
                                        MaterialPageRoute<void>(
                                          builder: (_) => ScriptEditorPage(
                                            settings: settings,
                                            script: script,
                                          ),
                                        ),
                                      );
                                    },
                                    icon: const Icon(
                                      Icons.edit_outlined,
                                      size: 17,
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Delete',
                                    visualDensity: VisualDensity.compact,
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 32,
                                      minHeight: 30,
                                    ),
                                    onPressed: () => _deleteScript(script),
                                    icon: Icon(
                                      Icons.delete_outline,
                                      size: 17,
                                      color: colorScheme.error,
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
                ),

              // 5. Video Extensions
              const Divider(height: 36),
              Row(
                children: [
                  const Expanded(
                    child: _SectionHeader(
                      icon: Icons.extension_outlined,
                      title: 'Video Extensions',
                      subtitle:
                          'Remove any extension to hide those files. Neutral: built-in, blue: custom.',
                    ),
                  ),
                  if (settings.disabledDefaultExtensions.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    TextButton.icon(
                      onPressed: () async {
                        final count = await settings.restoreDefaultExtensions();
                        if (!context.mounted || count == 0) return;
                        FloatingPill.show(
                          context,
                          'Restored $count built-in extension${count == 1 ? '' : 's'}',
                        );
                      },
                      icon: const Icon(Icons.restore, size: 16),
                      label: const Text('Restore'),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _extController,
                      decoration: const InputDecoration(
                        hintText: 'e.g. dat, .vdat, iso',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => _handleAddExtensions(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _handleAddExtensions,
                    icon: const Icon(Icons.add),
                    label: const Text('Add'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Builder(
                builder: (context) {
                  final activeDefaults = settings.activeDefaultExtensions;
                  final customExts = settings.customExtensions;
                  final totalCount = activeDefaults.length + customExts.length;
                  if (totalCount == 0) {
                    return Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainerHighest
                            .withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Text(
                        'No video extensions enabled. Add one above or tap Restore.',
                        style: TextStyle(fontSize: 13),
                      ),
                    );
                  }
                  return GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 108,
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      mainAxisExtent: 34,
                    ),
                    itemCount: totalCount,
                    itemBuilder: (context, index) {
                      final isCustom = index >= activeDefaults.length;
                      final ext = isCustom
                          ? customExts[index - activeDefaults.length]
                          : activeDefaults[index];
                      return Material(
                        color: isCustom
                            ? colorScheme.primary.withValues(alpha: 0.14)
                            : colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.45),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                          side: BorderSide(
                            color: isCustom
                                ? colorScheme.primary.withValues(alpha: 0.55)
                                : colorScheme.outlineVariant
                                    .withValues(alpha: 0.45),
                          ),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Row(
                          children: [
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.only(left: 10),
                                child: Text(
                                  '.$ext',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: isCustom
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color:
                                        isCustom ? colorScheme.primary : null,
                                  ),
                                ),
                              ),
                            ),
                            Tooltip(
                              message: 'Remove .$ext',
                              child: InkWell(
                                onTap: () => settings.removeExtension(ext),
                                child: SizedBox(
                                  width: 28,
                                  height: 34,
                                  child: Icon(
                                    Icons.close,
                                    size: 14,
                                    color: isCustom
                                        ? colorScheme.primary
                                        : colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),

              // 6. About
              const Divider(height: 36),
              const _SectionHeader(
                icon: Icons.info_outline,
                title: 'About',
                subtitle: 'Application information',
              ),
              const SizedBox(height: 10),
              Card(
                margin: EdgeInsets.zero,
                elevation: 0,
                color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Image.asset(
                              'assets/icon/app_icon.png',
                              width: 48,
                              height: 48,
                              fit: BoxFit.cover,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'SVPlayer',
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                                Text(
                                  'Version 2.1.0 - com.yin.svplayer',
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(
                                        color: colorScheme.onSurfaceVariant,
                                      ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Extensible Android video player powered by libmpv + FFmpeg and a transparent WebView JavaScript extension layer (window.SVPlayer).',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              height: 1.4,
                            ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        );
      },
    );
  }
  Widget _buildCustomDecodeParamsSection(
    AppSettings settings,
    ColorScheme colorScheme,
  ) {
    final enabled = settings.customDecodeParamsEnabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          margin: EdgeInsets.zero,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: enabled
                  ? colorScheme.primary.withValues(alpha: 0.45)
                  : colorScheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          color: enabled
              ? colorScheme.primary.withValues(alpha: 0.08)
              : colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
          child: SwitchListTile(
            secondary: Icon(
              Icons.tune,
              color:
                  enabled ? colorScheme.primary : colorScheme.onSurfaceVariant,
            ),
            title: const Text(
              'Custom Decode Parameters',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: const Text(
              'Off uses automatic defaults; on unlocks manual libmpv tuning',
            ),
            value: enabled,
            onChanged: settings.setCustomDecodeParamsEnabled,
          ),
        ),
        const SizedBox(height: 8),
        Opacity(
          opacity: enabled ? 1.0 : 0.45,
          child: IgnorePointer(
            ignoring: !enabled,
            child: GridView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 210,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                mainAxisExtent: 108,
              ),
              children: [
                _DecodeSwitchCard(
                  title: 'correct-pts',
                  description:
                      'Container timestamps; turn off to fix HW B-frame desync.',
                  value: settings.decodeCorrectPts,
                  enabled: enabled,
                  onChanged: settings.setDecodeCorrectPts,
                ),
                _DecodeSwitchCard(
                  title: 'hr-seek-framedrop',
                  description: 'Drop frames for faster exact seeks.',
                  value: settings.decodeHrSeekFramedrop,
                  enabled: enabled,
                  onChanged: settings.setDecodeHrSeekFramedrop,
                ),
                _DecodeSwitchCard(
                  title: 'Auto Recovery',
                  description:
                      'Auto-adjust correct-pts or fall back to SW on desync.',
                  value: settings.decodeAutoSyncRecovery,
                  enabled: enabled,
                  onChanged: settings.setDecodeAutoSyncRecovery,
                ),
                _DecodeChipCard(
                  title: 'Audio Output (ao)',
                  selectedValue: settings.decodeAudioOutput,
                  enabled: enabled,
                  options: const [
                    (value: 'audiotrack,opensles', label: 'AudioTrack'),
                    (value: 'opensles', label: 'OpenSL ES'),
                  ],
                  onSelected: settings.setDecodeAudioOutput,
                ),
                _DecodeChipCard(
                  title: 'Video Sync',
                  selectedValue: settings.decodeVideoSync,
                  enabled: enabled,
                  options: const [
                    (value: 'audio', label: 'audio'),
                    (value: 'display-resample', label: 'display-resample'),
                  ],
                  onSelected: settings.setDecodeVideoSync,
                ),
                _DecodeChipCard(
                  title: 'Frame Drop',
                  selectedValue: settings.decodeFramedrop,
                  enabled: enabled,
                  options: const [
                    (value: 'vo', label: 'vo'),
                    (value: 'no', label: 'no'),
                    (value: 'decoder+vo', label: 'decoder+vo'),
                  ],
                  onSelected: settings.setDecodeFramedrop,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _DecodeSwitchCard extends StatelessWidget {
  const _DecodeSwitchCard({
    required this.title,
    required this.description,
    required this.value,
    required this.enabled,
    required this.onChanged,
  });

  final String title;
  final String description;
  final bool value;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: value
          ? colorScheme.primary.withValues(alpha: 0.1)
          : colorScheme.surfaceContainerHighest.withValues(alpha: 0.25),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: value
              ? colorScheme.primary.withValues(alpha: 0.45)
              : colorScheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: value ? colorScheme.primary : null,
                    ),
                  ),
                ),
                Transform.scale(
                  scale: 0.72,
                  alignment: Alignment.centerRight,
                  child: Switch(
                    value: value,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onChanged: enabled ? onChanged : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Expanded(
              child: Text(
                description,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  height: 1.25,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DecodeChipCard extends StatelessWidget {
  const _DecodeChipCard({
    required this.title,
    required this.selectedValue,
    required this.enabled,
    required this.options,
    required this.onSelected,
  });

  final String title;
  final String selectedValue;
  final bool enabled;
  final List<({String value, String label})> options;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.25),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: colorScheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: SingleChildScrollView(
                physics: const NeverScrollableScrollPhysics(),
                child: Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: options.map((opt) {
                    final selected = opt.value == selectedValue;
                    return Material(
                      color: selected
                          ? colorScheme.primary.withValues(alpha: 0.16)
                          : colorScheme.surfaceContainerHighest
                              .withValues(alpha: 0.4),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: BorderSide(
                          color: selected
                              ? colorScheme.primary.withValues(alpha: 0.7)
                              : colorScheme.outlineVariant
                                  .withValues(alpha: 0.35),
                          width: selected ? 1.2 : 1.0,
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: enabled ? () => onSelected(opt.value) : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Text(
                            opt.label,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: selected
                                  ? colorScheme.primary
                                  : colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 20),
            const SizedBox(width: 8),
            Text(title, style: textTheme.titleMedium),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _DualFieldDialog extends StatefulWidget {
  const _DualFieldDialog({
    required this.title,
    required this.primaryLabel,
    required this.primaryHint,
    required this.secondaryLabel,
    required this.confirmLabel,
    this.primaryKeyboardType,
  });

  final String title;
  final String primaryLabel;
  final String primaryHint;
  final String secondaryLabel;
  final String confirmLabel;
  final TextInputType? primaryKeyboardType;

  @override
  State<_DualFieldDialog> createState() => _DualFieldDialogState();
}

class _DualFieldDialogState extends State<_DualFieldDialog> {
  final TextEditingController _primaryController = TextEditingController();
  final TextEditingController _secondaryController = TextEditingController();

  @override
  void dispose() {
    _primaryController.dispose();
    _secondaryController.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop((
      name: _primaryController.text,
      desc: _secondaryController.text,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _primaryController,
            decoration: InputDecoration(
              labelText: widget.primaryLabel,
              hintText: widget.primaryHint,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            keyboardType: widget.primaryKeyboardType,
            autofocus: true,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _secondaryController,
            decoration: InputDecoration(
              labelText: widget.secondaryLabel,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class _WebDavServerDialog extends StatefulWidget {
  const _WebDavServerDialog({
    this.existing,
    this.initialPassword = '',
  });

  final WebDavServer? existing;
  final String initialPassword;

  @override
  State<_WebDavServerDialog> createState() => _WebDavServerDialogState();
}

class _WebDavServerDialogState extends State<_WebDavServerDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _urlController;
  late final TextEditingController _userController;
  late final TextEditingController _passController;
  late bool _allowSelfSigned;
  late bool _indexSubfolders;
  late bool _fetchRemoteThumbnails;
  bool _obscurePassword = true;
  bool _testing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.existing?.name ?? '');
    _urlController = TextEditingController(text: widget.existing?.url ?? '');
    _userController =
        TextEditingController(text: widget.existing?.username ?? '');
    _passController = TextEditingController(text: widget.initialPassword);
    _allowSelfSigned = widget.existing?.allowSelfSigned ?? false;
    _indexSubfolders = widget.existing?.indexSubfolders ?? false;
    _fetchRemoteThumbnails = widget.existing?.fetchRemoteThumbnails ?? false;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _urlController.dispose();
    _userController.dispose();
    _passController.dispose();
    super.dispose();
  }

  WebDavServer? _buildCandidate() {
    final rawUrl = _urlController.text.trim();
    final uri = Uri.tryParse(rawUrl);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      setState(() => _error = 'Enter a valid http:// or https:// URL');
      return null;
    }
    final name = _nameController.text.trim().isEmpty
        ? uri.host
        : _nameController.text.trim();
    final id = widget.existing?.id ??
        'webdav.${DateTime.now().microsecondsSinceEpoch}';
    return WebDavServer(
      id: id,
      name: name,
      url: rawUrl,
      username: _userController.text.trim(),
      allowSelfSigned: _allowSelfSigned,
      indexSubfolders: _indexSubfolders,
      fetchRemoteThumbnails: _fetchRemoteThumbnails,
    );
  }

  Future<void> _runTest() async {
    final candidate = _buildCandidate();
    if (candidate == null) return;
    setState(() {
      _testing = true;
      _error = null;
    });
    try {
      await WebDavService.testConnection(
        candidate,
        password: _passController.text,
      );
      if (!mounted) return;
      FloatingPill.show(context, 'Connection succeeded');
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted) {
        setState(() => _testing = false);
      }
    }
  }

  void _save() {
    final candidate = _buildCandidate();
    if (candidate == null) return;
    Navigator.of(context).pop((
      server: candidate,
      password: _passController.text,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.existing == null ? 'Add WebDAV Server' : 'Edit WebDAV Server',
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: 'Name',
                hintText: 'Home NAS / Router WebDAV',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _urlController,
              decoration: const InputDecoration(
                labelText: 'Server URL',
                hintText: 'https://nas.local:5006/dav',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _userController,
              decoration: const InputDecoration(
                labelText: 'Username (optional)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passController,
              obscureText: _obscurePassword,
              decoration: InputDecoration(
                labelText: 'Password (optional)',
                border: const OutlineInputBorder(),
                isDense: true,
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _allowSelfSigned,
              onChanged: (v) => setState(() => _allowSelfSigned = v ?? false),
              title: const Text('Allow self-signed HTTPS certificate'),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _indexSubfolders,
              onChanged: (v) => setState(() => _indexSubfolders = v ?? false),
              title: const Text('Index subfolders'),
              subtitle: const Text(
                'Scan subdirectories and show folders in All Folders (cached locally)',
                style: TextStyle(fontSize: 11),
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _fetchRemoteThumbnails,
              onChanged: (v) =>
                  setState(() => _fetchRemoteThumbnails = v ?? false),
              title: const Text('Fetch remote thumbnails'),
              subtitle: const Text(
                'Load preview frames over HTTP on demand (LAN recommended)',
                style: TextStyle(fontSize: 11),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _testing ? null : _runTest,
          child: Text(_testing ? 'Testing...' : 'Test'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
