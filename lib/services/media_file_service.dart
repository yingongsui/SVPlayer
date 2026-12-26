import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/media_item.dart';
import 'thumbnail_service.dart';

class VideoDetails {
  const VideoDetails({
    required this.item,
    this.width,
    this.height,
    this.durationMs,
    this.bitrate,
    this.mimeType,
    this.rotation,
    this.frameRate,
    this.hasAudio,
    this.hasVideo,
  });

  final MediaItem item;
  final int? width;
  final int? height;
  final int? durationMs;
  final int? bitrate;
  final String? mimeType;
  final int? rotation;
  final double? frameRate;
  final bool? hasAudio;
  final bool? hasVideo;

  String get formattedResolution {
    if (width == null || height == null || width! <= 0 || height! <= 0) {
      return 'N/A';
    }
    return '$width x $height';
  }

  String get formattedDuration {
    if (durationMs == null || durationMs! <= 0) return 'N/A';
    final total = durationMs! ~/ 1000;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    if (h > 0) return '${h.toString().padLeft(2, '0')}:$mm:$ss';
    return '$mm:$ss';
  }

  String get formattedBitrate {
    if (bitrate == null || bitrate! <= 0) return 'N/A';
    final mbps = bitrate! / 1000000.0;
    if (mbps >= 1.0) return '${mbps.toStringAsFixed(2)} Mbps';
    final kbps = bitrate! / 1000.0;
    return '${kbps.toStringAsFixed(0)} kbps';
  }

  String get formattedFrameRate {
    if (frameRate == null || frameRate! <= 0) return 'N/A';
    return '${frameRate!.toStringAsFixed(2)} fps';
  }
}

class MediaFileService {
  MediaFileService._();

  static const MethodChannel _storageChannel =
      MethodChannel('svplayer/storage');

  /// Validates and renames a local video file (including extension changes).
  static Future<MediaItem> renameFile(MediaItem item, String rawNewName) async {
    final newName = rawNewName.trim();
    if (newName.isEmpty) {
      throw const FormatException('File name cannot be empty');
    }
    if (newName == '.' ||
        newName == '..' ||
        newName.contains('/') ||
        newName.contains('\\') ||
        newName.contains('\x00')) {
      throw const FormatException('File name contains invalid characters');
    }
    if (newName == item.name) {
      return item;
    }

    final dir = p.dirname(item.path);
    final newPath = p.join(dir, newName);
    if (await FileSystemEntity.type(newPath) != FileSystemEntityType.notFound) {
      throw FileSystemException('A file or folder with that name already exists', newPath);
    }

    final original = File(item.path);
    final renamed = await original.rename(newPath);
    ThumbnailService.instance.remove(item.path);

    if (Platform.isAndroid) {
      try {
        await _storageChannel.invokeMethod<void>(
          'notifyMediaChanged',
          {
            'paths': [renamed.path],
            'deletedPaths': [item.path],
          },
        );
      } catch (_) {
        // Non-fatal if MediaStore update fails.
      }
    }

    final stat = await renamed.stat();
    return MediaItem.fromStat(
      path: renamed.path,
      sizeBytes: stat.size,
      modifiedAt: stat.modified,
    );
  }

  /// Permanently deletes a local video file and clears its cached thumbnail.
  static Future<void> deleteFile(MediaItem item) async {
    final file = File(item.path);
    if (await file.exists()) {
      await file.delete();
    }
    ThumbnailService.instance.remove(item.path);

    if (Platform.isAndroid) {
      try {
        await _storageChannel.invokeMethod<void>(
          'notifyMediaChanged',
          {
            'paths': const <String>[],
            'deletedPaths': [item.path],
          },
        );
      } catch (_) {
        // Non-fatal if MediaStore cleanup fails.
      }
    }
  }

  static Future<VideoDetails> getVideoDetails(MediaItem item) async {
    if (!Platform.isAndroid) {
      return VideoDetails(item: item);
    }
    try {
      final raw = await _storageChannel.invokeMapMethod<String, dynamic>(
        'getVideoDetails',
        {'path': item.path},
      );
      if (raw == null) return VideoDetails(item: item);
      return VideoDetails(
        item: item,
        width: (raw['width'] as num?)?.toInt(),
        height: (raw['height'] as num?)?.toInt(),
        durationMs: (raw['durationMs'] as num?)?.toInt(),
        bitrate: (raw['bitrate'] as num?)?.toInt(),
        mimeType: raw['mimeType'] as String?,
        rotation: (raw['rotation'] as num?)?.toInt(),
        frameRate: (raw['frameRate'] as num?)?.toDouble(),
        hasAudio: raw['hasAudio'] as bool?,
        hasVideo: raw['hasVideo'] as bool?,
      );
    } catch (_) {
      return VideoDetails(item: item);
    }
  }
}
