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
    this.isRemote = false,
    this.cacheKey,
    this.httpHeaders,
    this.allowRemoteFetch = false,
    this.progress,
    this.durationLabel,
  });

  final String videoPath;
  final String extensionLabel;
  final bool isCustomExtension;
  final double borderRadius;
  final bool isRemote;
  final String? cacheKey;
  final Map<String, String>? httpHeaders;
  final bool allowRemoteFetch;
  final double? progress;
  final String? durationLabel;

  @override
  State<VideoThumbnailView> createState() => _VideoThumbnailViewState();
}

class _VideoThumbnailViewState extends State<VideoThumbnailView> {
  Uint8List? _bytes;
  bool _loaded = false;

  String get _effectiveKey =>
      (widget.cacheKey != null && widget.cacheKey!.isNotEmpty)
          ? widget.cacheKey!
          : widget.videoPath;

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
    if (oldWidget.videoPath != widget.videoPath ||
        oldWidget.cacheKey != widget.cacheKey ||
        oldWidget.allowRemoteFetch != widget.allowRemoteFetch) {
      _loadThumbnail();
    }
  }

  void _handleServiceUpdate() {
    if (!mounted) return;
    final key = _effectiveKey;
    final cached = ThumbnailService.instance.getCached(key);
    if (cached != _bytes) {
      setState(() {
        _bytes = cached;
        _loaded = ThumbnailService.instance.hasCachedEntry(key);
      });
    }
  }

  void _loadThumbnail() {
    final service = ThumbnailService.instance;
    final key = _effectiveKey;
    if (service.hasCachedEntry(key)) {
      final cached = service.getCached(key);
      if (!widget.isRemote || cached != null || !widget.allowRemoteFetch) {
        _bytes = cached;
        _loaded = true;
        return;
      }
    }

    _bytes = null;
    _loaded = false;
    final targetKey = key;
    final future = widget.isRemote
        ? service.loadRemote(
            widget.videoPath,
            fingerprint: key,
            httpHeaders: widget.httpHeaders,
            allowNetwork: widget.allowRemoteFetch,
          )
        : service.load(widget.videoPath);
    future.then((data) {
      if (!mounted || _effectiveKey != targetKey) return;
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
                  widget.isRemote
                      ? Icons.ondemand_video_outlined
                      : Icons.movie_outlined,
                  color: colorScheme.onSurfaceVariant,
                  size: 24,
                ),
              ),
            ),
          if (_loaded && _bytes != null)
            const Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 26,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Colors.black54, Colors.transparent],
                  ),
                ),
              ),
            ),
          if (widget.extensionLabel.isNotEmpty)
            Positioned(
              left: 5,
              bottom: widget.progress != null && widget.progress! > 0 ? 7 : 5,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeBg.withValues(alpha: 0.92),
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
          if (widget.durationLabel != null && widget.durationLabel!.isNotEmpty)
            Positioned(
              right: 5,
              bottom: widget.progress != null && widget.progress! > 0 ? 7 : 5,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  widget.durationLabel!,
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                    height: 1.1,
                  ),
                ),
              ),
            ),
          if (widget.progress != null && widget.progress! > 0)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 3,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const ColoredBox(color: Colors.black38),
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: widget.progress!.clamp(0.0, 1.0),
                    child: ColoredBox(color: colorScheme.primary),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
