import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../models/js_script.dart';
import '../services/app_settings.dart';
import '../services/script_io_service.dart';
import '../widgets/floating_pill.dart';

class ScriptEditorPage extends StatefulWidget {
  const ScriptEditorPage({
    super.key,
    required this.settings,
    required this.script,
  });

  final AppSettings settings;
  final JsScript script;

  @override
  State<ScriptEditorPage> createState() => _ScriptEditorPageState();
}

class _ScriptEditorPageState extends State<ScriptEditorPage> {
  late final TextEditingController _controller;
  late String _savedSource;
  late String _displayName;
  late String _displayVersion;
  bool _dirty = false;
  bool _confirmingDiscard = false;

  @override
  void initState() {
    super.initState();
    _savedSource = widget.settings.getScriptSource(widget.script);
    _displayName = widget.script.name;
    _displayVersion = widget.script.version;
    _controller = TextEditingController(text: _savedSource);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _handleTextChanged(String text) {
    final nextDirty =
        text.length != _savedSource.length || text != _savedSource;
    if (nextDirty != _dirty) {
      setState(() => _dirty = nextDirty);
    }
  }

  Future<void> _save() async {
    final source = _controller.text;
    final updated =
        await widget.settings.updateScriptSource(widget.script.id, source);
    if (!mounted) return;
    if (!updated) {
      FloatingPill.show(context, 'Script no longer exists');
      return;
    }
    final meta = ScriptIoService.parseMetadata(source);
    final currentText = _controller.text;
    setState(() {
      _savedSource = source;
      _displayName = meta.name ?? _displayName;
      _displayVersion = meta.version ?? _displayVersion;
      _dirty = currentText.length != source.length || currentText != source;
    });
    FloatingPill.show(context, 'Saved $_displayName');
  }

  Future<void> _export() async {
    try {
      final ok = await ScriptIoService.exportScriptFile(
        fileName: ScriptIoService.deriveFileName(_displayName),
        content: _controller.text,
      );
      if (!mounted) return;
      if (ok) {
        FloatingPill.show(context, 'Exported $_displayName');
      }
    } catch (e) {
      if (!mounted) return;
      FloatingPill.show(context, 'Export failed: $e');
    }
  }

  Future<void> _delete() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete Script'),
        content: Text('Delete "$_displayName"?'),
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
    await widget.settings.deleteScript(widget.script.id);
    if (!mounted) return;
    _dirty = false;
    FloatingPill.show(context, 'Deleted $_displayName');
    Navigator.of(context).pop();
  }

  Future<bool> _confirmDiscardIfNeeded() async {
    if (!_dirty) return true;
    if (_confirmingDiscard) return false;
    _confirmingDiscard = true;
    try {
      final discard = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Unsaved Changes'),
          content: const Text('Discard unsaved edits to this JS script?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Keep Editing'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Discard'),
            ),
          ],
        ),
      );
      return discard == true;
    } finally {
      _confirmingDiscard = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final navigator = Navigator.of(context);
        final shouldDiscard = await _confirmDiscardIfNeeded();
        if (shouldDiscard && mounted) {
          navigator.pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 16),
              ),
              Text(
                '${widget.script.originLabel} - v$_displayVersion',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
            ],
          ),
          actions: [
            if (Platform.isAndroid)
              IconButton(
                tooltip: 'Export .js file',
                onPressed: _export,
                icon: const Icon(Icons.file_upload_outlined),
              ),
            IconButton(
              tooltip: 'Delete script',
              onPressed: _delete,
              icon: const Icon(Icons.delete_outline),
            ),
            TextButton.icon(
              onPressed: _save,
              icon: const Icon(Icons.save_outlined),
              label: const Text('Save'),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Container(
            color: const Color(0xFF0F172A),
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _controller,
              onChanged: _handleTextChanged,
              expands: true,
            maxLines: null,
            minLines: null,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.multiline,
            textAlignVertical: TextAlignVertical.top,
            style: const TextStyle(
              color: Color(0xFFE2E8F0),
              fontFamily: 'monospace',
              fontSize: 13,
              height: 1.45,
            ),
              decoration: const InputDecoration(
                border: InputBorder.none,
                hintText: '// Write browser-side JS using window.SVPlayer',
                hintStyle: TextStyle(color: Color(0xFF64748B)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
