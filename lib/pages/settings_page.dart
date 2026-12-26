import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/hwdec_mode.dart';
import '../models/js_script.dart';
import '../scripts/demo_overlay_script.dart';
import '../services/app_settings.dart';
import '../services/media_scanner.dart';
import '../services/script_io_service.dart';
import '../widgets/floating_pill.dart';
import '../widgets/sv_menu_sheet.dart';
import 'script_editor_page.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settings,
  });

  final AppSettings settings;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final TextEditingController _extController = TextEditingController();
  final MediaScanner _scanner = const MediaScanner();
  List<StorageVolumeInfo> _volumes = const [];
  bool _showDefaultExtensions = false;
  bool _allFilesGranted = false;

  @override
  void initState() {
    super.initState();
    _checkAllFilesPermission();
    _loadVolumes();
  }

  Future<void> _loadVolumes() async {
    final volumes = await _scanner.discoverStorageVolumes();
    if (mounted) {
      setState(() {
        _volumes = volumes;
      });
    }
  }

  @override
  void dispose() {
    _extController.dispose();
    super.dispose();
  }

  Future<void> _checkAllFilesPermission() async {
    if (!Platform.isAndroid) return;
    final granted = await Permission.manageExternalStorage.isGranted;
    if (mounted) {
      setState(() {
        _allFilesGranted = granted;
      });
    }
  }

  Future<void> _requestAllFilesPermission() async {
    if (!Platform.isAndroid) return;
    final status = await Permission.manageExternalStorage.request();
    if (!mounted) return;
    setState(() {
      _allFilesGranted = status.isGranted;
    });
    if (status.isGranted) {
      _showSnack('All Files Access granted');
      await _loadVolumes();
    } else {
      _showSnack(
        'Enable All Files Access in system settings to scan SD cards and custom extensions',
      );
    }
  }

  Future<void> _handleAddExtensions() async {
    final raw = _extController.text.trim();
    if (raw.isEmpty) {
      _showSnack('Enter an extension, e.g. dat or .myvid');
      return;
    }
    final added = await widget.settings.addCustomExtensions(raw);
    if (!mounted) return;
    if (added.isEmpty) {
      _showSnack('No new extensions added (already built-in or duplicate)');
    } else {
      _extController.clear();
      _showSnack('Added: ${added.map((e) => '.$e').join(', ')}');
    }
  }

  void _showSnack(String message) {
    FloatingPill.show(context, message);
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
        _showSnack('Selected file is empty');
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
      _showSnack('Imported ${script.name}');
    } catch (e) {
      if (!mounted) return;
      _showSnack('Import failed: $e');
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
      _showSnack('Enter a valid http:// or https:// URL');
      return;
    }
    _showSnack('Downloading script...');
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
      _showSnack('Installed ${script.name}');
    } catch (e) {
      if (!mounted) return;
      _showSnack('Install failed: $e');
    }
  }

  Future<void> _restoreDefaults() async {
    final count = await widget.settings.restoreDefaultScripts();
    if (!mounted) return;
    if (count == 0) {
      _showSnack('All default scripts are already installed');
    } else {
      _showSnack('Restored $count default script${count == 1 ? '' : 's'}');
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
        _showSnack('Exported ${script.name}');
      }
    } catch (e) {
      if (!mounted) return;
      _showSnack('Export failed: $e');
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
    _showSnack('Deleted ${script.name}');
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
                const SizedBox(height: 8),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    _allFilesGranted
                        ? 'All Files Access granted'
                        : 'All Files Access not granted',
                  ),
                  trailing: _allFilesGranted
                      ? const Icon(Icons.verified, color: Colors.green)
                      : OutlinedButton(
                          onPressed: _requestAllFilesPermission,
                          child: const Text('Grant'),
                        ),
                ),
                if (_volumes.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  ..._volumes.map(
                    (volume) => Card(
                      margin: const EdgeInsets.only(bottom: 6),
                      elevation: 0,
                      color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
                      child: ListTile(
                        dense: true,
                        leading: Icon(
                          volume.isRemovable ? Icons.sd_storage : Icons.phone_android,
                        ),
                        title: Text(volume.label),
                        subtitle: Text(volume.path),
                        trailing: Text(
                          volume.canList ? 'Direct' : 'MediaStore',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: volume.canList ? Colors.green : Colors.orange,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                const Divider(height: 36),
              ],

              // 2. Default Decoding Mode
              const _SectionHeader(
                icon: Icons.memory_outlined,
                title: 'Default Decoding Mode',
                subtitle: 'Maps to libmpv hwdec. You can also switch modes during playback.',
              ),
              const SizedBox(height: 8),
              ...HwdecMode.values.map((mode) {
                final selected = settings.hwdecMode == mode;
                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  elevation: 0,
                  color: selected
                      ? colorScheme.primaryContainer.withValues(alpha: 0.65)
                      : colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
                  child: ListTile(
                    title: Text(mode.label),
                    subtitle: Text(mode.description),
                    trailing: selected
                        ? Icon(Icons.check_circle, color: colorScheme.primary)
                        : const Icon(Icons.circle_outlined),
                    onTap: () => settings.setHwdecMode(mode),
                  ),
                );
              }),

              // 3. JS Scripts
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
                ...scripts.map((script) {
                  final enabled = settings.isScriptEnabled(script.id);
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(
                        color: enabled
                            ? colorScheme.primary.withValues(alpha: 0.35)
                            : colorScheme.outlineVariant.withValues(alpha: 0.35),
                      ),
                    ),
                    color: colorScheme.surfaceContainerHighest.withValues(
                      alpha: enabled ? 0.45 : 0.25,
                    ),
                    child: Column(
                      children: [
                        SwitchListTile(
                          value: enabled,
                          onChanged: (value) =>
                              settings.setScriptEnabled(script.id, value),
                          secondary: Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: enabled
                                  ? colorScheme.primary.withValues(alpha: 0.16)
                                  : colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              'JS',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: enabled
                                    ? colorScheme.primary
                                    : colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          title: Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                script.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: colorScheme.secondaryContainer,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  'v${script.version}',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                    color: colorScheme.onSecondaryContainer,
                                  ),
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: colorScheme.primary.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  script.originLabel,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                    color: colorScheme.primary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              script.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                        Divider(
                          height: 1,
                          indent: 14,
                          endIndent: 14,
                          color: colorScheme.outlineVariant.withValues(alpha: 0.3),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              if (Platform.isAndroid)
                                TextButton.icon(
                                  onPressed: () => _exportScript(script),
                                  icon: const Icon(
                                    Icons.file_upload_outlined,
                                    size: 16,
                                  ),
                                  label: const Text('Export'),
                                ),
                              TextButton.icon(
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
                                icon: const Icon(Icons.edit_outlined, size: 16),
                                label: const Text('Edit'),
                              ),
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  foregroundColor: colorScheme.error,
                                ),
                                onPressed: () => _deleteScript(script),
                                icon: const Icon(Icons.delete_outline, size: 16),
                                label: const Text('Delete'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                }),

              // 4. Custom Video Extensions
              const Divider(height: 36),
              const _SectionHeader(
                icon: Icons.extension_outlined,
                title: 'Custom Video Extensions',
                subtitle:
                    'Scan non-standard extensions (e.g. dat, bin, myvid). Separate multiple values with commas or spaces.',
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
              if (settings.customExtensions.isEmpty)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'No custom extensions added yet. Only built-in video formats are scanned.',
                    style: TextStyle(fontSize: 13),
                  ),
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: settings.customExtensions.map((ext) {
                    return InputChip(
                      label: Text('.$ext'),
                      onDeleted: () => settings.removeCustomExtension(ext),
                      deleteIconColor: colorScheme.onSurfaceVariant,
                    );
                  }).toList(),
                ),
              const SizedBox(height: 12),
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  setState(() {
                    _showDefaultExtensions = !_showDefaultExtensions;
                  });
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Icon(
                        _showDefaultExtensions
                            ? Icons.expand_less
                            : Icons.expand_more,
                        size: 20,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Built-in Extensions (${AppSettings.defaultExtensions.length})',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
              ),
              if (_showDefaultExtensions) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: AppSettings.defaultExtensions
                      .map(
                        (ext) => Chip(
                          label: Text('.$ext'),
                          visualDensity: VisualDensity.compact,
                        ),
                      )
                      .toList(),
                ),
              ],

              // 5. About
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
                                  'Version 1.0.0 - com.yin.svplayer',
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
