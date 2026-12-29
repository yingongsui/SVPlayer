import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/media_item.dart';

class StorageVolumeInfo {
  const StorageVolumeInfo({
    required this.path,
    required this.label,
    required this.isRemovable,
    required this.canList,
  });

  final String path;
  final String label;
  final bool isRemovable;
  final bool canList;
}

class MediaScanner {
  const MediaScanner();

  static const MethodChannel _storageChannel =
      MethodChannel('svplayer/storage');

  static const Set<String> _skipDirNames = {
    '.thumbnails',
    '.cache',
    '.trashed',
    'lost.dir',
  };

  /// Checks whether a file path matches one of the lowercase dot-free extensions.
  static bool matchesExtension(String filePath, Set<String> extensions) {
    final ext = p.extension(filePath).replaceFirst('.', '').toLowerCase();
    if (ext.isEmpty) return false;
    return extensions.contains(ext);
  }

  /// Discovers internal storage and removable SD card volumes with metadata.
  Future<List<StorageVolumeInfo>> discoverStorageVolumes() async {
    if (Platform.isAndroid) {
      try {
        final rawList = await _storageChannel.invokeListMethod<dynamic>(
          'getStorageRoots',
        );
        if (rawList != null && rawList.isNotEmpty) {
          return rawList
              .whereType<Map<dynamic, dynamic>>()
              .map(
                (m) => StorageVolumeInfo(
                  path: (m['path'] as String?) ?? '',
                  label: (m['label'] as String?) ?? 'Storage',
                  isRemovable: (m['isRemovable'] as bool?) ?? false,
                  canList: (m['canList'] as bool?) ?? false,
                ),
              )
              .where((v) => v.path.isNotEmpty)
              .toList();
        }
      } catch (_) {
        // Fall through to default internal storage fallback.
      }

      final internal = Directory('/storage/emulated/0');
      var canList = false;
      try {
        canList = await internal.exists();
      } catch (_) {
        canList = false;
      }
      return [
        StorageVolumeInfo(
          path: '/storage/emulated/0',
          label: 'Internal Storage',
          isRemovable: false,
          canList: canList,
        ),
      ];
    }

    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      return [
        StorageVolumeInfo(
          path: p.join(home, 'Movies'),
          label: 'Movies',
          isRemovable: false,
          canList: true,
        ),
        StorageVolumeInfo(
          path: p.join(home, 'Downloads'),
          label: 'Downloads',
          isRemovable: false,
          canList: true,
        ),
      ];
    }
    return const [];
  }

  /// Scans local internal storage, removable SD cards, and Android MediaStore.
  Future<List<MediaItem>> scanLocalMedia({
    required Set<String> extensions,
    List<String>? roots,
    bool? includeMediaStore,
    int maxDepth = 6,
  }) async {
    final normalizedExts = extensions
        .map((e) => e.trim().replaceFirst('.', '').toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    if (normalizedExts.isEmpty) return const [];

    final scanRoots = roots ??
        (await discoverStorageVolumes()).map((v) => v.path).toList();
    final seenPaths = <String>{};
    final items = <MediaItem>[];

    // 1. Walk file system directly (picks up custom extensions when permitted).
    for (final rootPath in scanRoots) {
      final dir = Directory(rootPath);
      try {
        if (!await dir.exists()) continue;
      } catch (_) {
        continue;
      }
      await _walkDirectory(
        dir: dir,
        extensions: normalizedExts,
        depth: 0,
        maxDepth: maxDepth,
        seenPaths: seenPaths,
        results: items,
      );
    }

    // 2. Merge Android MediaStore entries across all mounted volumes (including SD cards).
    final shouldMergeMediaStore = includeMediaStore ?? (roots == null);
    if (Platform.isAndroid && shouldMergeMediaStore) {
      await _mergeMediaStoreVideos(
        extensions: normalizedExts,
        seenPaths: seenPaths,
        results: items,
      );
    }

    items.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
    return items;
  }

  Future<void> _mergeMediaStoreVideos({
    required Set<String> extensions,
    required Set<String> seenPaths,
    required List<MediaItem> results,
  }) async {
    try {
      final rawList = await _storageChannel.invokeListMethod<dynamic>(
        'listMediaStoreVideos',
      );
      if (rawList == null) return;
      final indexByPath = <String, int>{
        for (var i = 0; i < results.length; i++) results[i].path: i,
      };
      for (final entry in rawList) {
        if (entry is! Map<dynamic, dynamic>) continue;
        final rawPath = (entry['path'] as String?) ?? '';
        if (rawPath.isEmpty) continue;
        final path = p.normalize(rawPath);
        if (!matchesExtension(path, extensions)) continue;
        final size = (entry['size'] as num?)?.toInt() ?? 0;
        if (size <= 0) continue;
        final durationMs = (entry['durationMs'] as num?)?.toInt() ?? 0;
        if (!seenPaths.add(path)) {
          final existingIndex = indexByPath[path];
          if (existingIndex != null &&
              durationMs > 0 &&
              results[existingIndex].durationMs == null) {
            results[existingIndex] =
                results[existingIndex].copyWith(durationMs: durationMs);
          }
          continue;
        }

        final modifiedMillis =
            (entry['modifiedMillis'] as num?)?.toInt() ?? 0;
        final modifiedAt = modifiedMillis > 0
            ? DateTime.fromMillisecondsSinceEpoch(modifiedMillis)
            : DateTime.fromMillisecondsSinceEpoch(0);
        indexByPath[path] = results.length;
        results.add(
          MediaItem.fromStat(
            path: path,
            sizeBytes: size,
            modifiedAt: modifiedAt,
            durationMs: durationMs > 0 ? durationMs : null,
          ),
        );
      }
    } catch (_) {
      // Ignore MediaStore errors on unsupported platforms or tests.
    }
  }

  Future<void> _walkDirectory({
    required Directory dir,
    required Set<String> extensions,
    required int depth,
    required int maxDepth,
    required Set<String> seenPaths,
    required List<MediaItem> results,
  }) async {
    if (depth > maxDepth) return;

    List<FileSystemEntity> entries;
    try {
      entries = await dir.list(followLinks: false).toList();
    } catch (_) {
      // Skip restricted system directories (for example Android/data).
      return;
    }

    final fileCandidates = <File>[];
    for (final entity in entries) {
      final name = p.basename(entity.path);
      if (entity is Directory) {
        final lowerName = name.toLowerCase();
        if (lowerName.startsWith('.') || _skipDirNames.contains(lowerName)) {
          continue;
        }
        final normalizedLower = entity.path.replaceAll('\\', '/').toLowerCase();
        if (normalizedLower.endsWith('/android/data') ||
            normalizedLower.endsWith('/android/obb')) {
          continue;
        }
        await _walkDirectory(
          dir: entity,
          extensions: extensions,
          depth: depth + 1,
          maxDepth: maxDepth,
          seenPaths: seenPaths,
          results: results,
        );
      } else if (entity is File) {
        if (!matchesExtension(entity.path, extensions)) continue;
        final norm = p.normalize(entity.path);
        if (!seenPaths.add(norm)) continue;
        fileCandidates.add(File(norm));
      }
    }

    // Stat files in small bounded batches to speed up large folders/SD cards.
    const batchSize = 12;
    for (var i = 0; i < fileCandidates.length; i += batchSize) {
      final end = i + batchSize < fileCandidates.length
          ? i + batchSize
          : fileCandidates.length;
      final batch = fileCandidates.sublist(i, end);
      final resolved = await Future.wait(
        batch.map((file) async {
          try {
            final stat = await file.stat();
            if (stat.size <= 0) return null;
            return MediaItem.fromStat(
              path: file.path,
              sizeBytes: stat.size,
              modifiedAt: stat.modified,
            );
          } catch (_) {
            return null;
          }
        }),
      );
      for (final item in resolved) {
        if (item != null) {
          results.add(item);
        }
      }
    }
  }
}
