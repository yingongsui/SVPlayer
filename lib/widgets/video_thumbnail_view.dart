import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../services/thumbnail_service.dart';

class VideoThumbnailView extends StatefulWidget {
  const VideoThumbnailView({
    super.key,
    required this.videoPath,
    required this.extensionLabel,
    this.isCustomExtension = false,
    this.borderRadius = 8,
  });

  final String videoPath;
  final String extensionLabel;
  final bool isCustomExtension;
  final double borderRadius;

  @override
  State<VideoThumbnailView> createState() => _VideoThumbnailViewState();
}

class _VideoThumbnailViewState extends State<VideoThumbnailView> {
  Uint8List? _bytes;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    ThumbnailService.instance.addListener(_handleServiceUpdate);
    _loadThumbnail();
  }

  @override
  void dispose() {
    ThumbnailService.instance.removeListener(_handleServiceUpdate);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant VideoThumbnailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoPath != widget.videoPath) {
      _loadThumbnail();
    }
  }

  void _handleServiceUpdate() {
    if (!mounted) return;
    final cached = ThumbnailService.instance.getCached(widget.videoPath);
    if (cached != _bytes) {
      setState(() {
        _bytes = cached;
        _loaded = ThumbnailService.instance.hasCachedEntry(widget.videoPath);
      });
    }
  }

  void _loadThumbnail() {
    final service = ThumbnailService.instance;
    if (service.hasCachedEntry(widget.videoPath)) {
      _bytes = service.getCached(widget.videoPath);
      _loaded = true;
      return;
    }

    _bytes = null;
    _loaded = false;
    final targetPath = widget.videoPath;
    service.load(targetPath).then((data) {
      if (!mounted || widget.videoPath != targetPath) return;
      setState(() {
        _bytes = data;
        _loaded = true;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final badgeBg = widget.isCustomExtension
        ? colorScheme.tertiaryContainer
        : colorScheme.primaryContainer;
    final badgeFg = widget.isCustomExtension
        ? colorScheme.onTertiaryContainer
        : colorScheme.onPrimaryContainer;

    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_loaded && _bytes != null)
            Image.memory(
              _bytes!,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            )
          else
            ColoredBox(
              color: colorScheme.surfaceContainerHighest,
              child: Center(
                child: Icon(
                  Icons.movie_outlined,
                  color: colorScheme.onSurfaceVariant,
                  size: 24,
                ),
              ),
            ),
          Positioned(
            left: 4,
            bottom: 4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: badgeBg.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                widget.extensionLabel.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color: badgeFg,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
