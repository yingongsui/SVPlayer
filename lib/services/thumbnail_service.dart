import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// In-memory LRU and disk-cached video thumbnail loader backed by Android
/// MediaMetadataRetriever with bounded concurrency and libmpv live-frame fallback.
class ThumbnailService extends ChangeNotifier {
  ThumbnailService._();

  static final ThumbnailService instance = ThumbnailService._();

  static const MethodChannel _channel = MethodChannel('svplayer/thumbnails');
  static const int _maxConcurrent = 2;
  static const int _maxCacheEntries = 180;
  static const int _maxCacheBytes = 12 * 1024 * 1024; // 12 MB.

  final LinkedHashMap<String, Uint8List?> _cache =
      LinkedHashMap<String, Uint8List?>();
  final Map<String, Future<Uint8List?>> _inFlight = {};
  final Map<String, int> _pathVersions = {};
  final Queue<_ThumbnailRequest> _queue = Queue<_ThumbnailRequest>();
  int _activeCount = 0;
  int _cacheBytes = 0;
  int _clearGeneration = 0;

  Uint8List? getCached(String videoPath) {
    if (!_cache.containsKey(videoPath)) return null;
    final value = _cache.remove(videoPath);
    _cache[videoPath] = value;
    return value;
  }

  bool hasCachedEntry(String videoPath) => _cache.containsKey(videoPath);

  void _putCache(String path, Uint8List? bytes) {
    if (_cache.containsKey(path)) {
      final prev = _cache.remove(path);
      if (prev != null) {
        _cacheBytes -= prev.lengthInBytes;
      }
    }
    _cache[path] = bytes;
    if (bytes != null) {
      _cacheBytes += bytes.lengthInBytes;
    }
    while (_cache.length > _maxCacheEntries || _cacheBytes > _maxCacheBytes) {
      final oldestKey = _cache.keys.first;
      final removed = _cache.remove(oldestKey);
      if (removed != null) {
        _cacheBytes -= removed.lengthInBytes;
      }
    }
  }

  Future<Uint8List?> load(String videoPath) {
    if (_cache.containsKey(videoPath)) {
      return Future.value(getCached(videoPath));
    }
    final existing = _inFlight[videoPath];
    if (existing != null) {
      return existing;
    }

    final completer = Completer<Uint8List?>();
    _inFlight[videoPath] = completer.future;
    _queue.add(
      _ThumbnailRequest(
        path: videoPath,
        completer: completer,
        clearGeneration: _clearGeneration,
        pathVersion: _pathVersions[videoPath] ?? 0,
      ),
    );
    _pumpQueue();
    return completer.future;
  }

  /// Stores a fallback thumbnail (for example captured from libmpv during playback)
  /// into both disk and memory cache, then notifies listeners to repaint.
  Future<void> save(String videoPath, Uint8List rawBytes) async {
    if (rawBytes.isEmpty) return;
    _pathVersions[videoPath] = (_pathVersions[videoPath] ?? 0) + 1;
    Uint8List? stored;
    if (Platform.isAndroid) {
      try {
        stored = await _channel.invokeMethod<Uint8List>(
          'saveThumbnail',
          {
            'path': videoPath,
            'bytes': rawBytes,
            'maxWidth': 320,
            'quality': 65,
          },
        );
      } catch (_) {
        stored = null;
      }
    } else {
      stored = rawBytes;
    }
    if (stored != null && stored.isNotEmpty) {
      _putCache(videoPath, stored);
      notifyListeners();
    }
  }

  void clear() {
    _clearGeneration++;
    _cache.clear();
    _cacheBytes = 0;
    _queue.clear();
    notifyListeners();
  }

  void remove(String videoPath) {
    _pathVersions[videoPath] = (_pathVersions[videoPath] ?? 0) + 1;
    final removed = _cache.remove(videoPath);
    if (removed != null) {
      _cacheBytes -= removed.lengthInBytes;
    }
    if (Platform.isAndroid) {
      _channel.invokeMethod<void>(
        'deleteThumbnail',
        {'path': videoPath},
      ).ignore();
    }
    notifyListeners();
  }

  void _pumpQueue() {
    while (_activeCount < _maxConcurrent && _queue.isNotEmpty) {
      final request = _queue.removeFirst();
      if (request.clearGeneration != _clearGeneration ||
          request.pathVersion != (_pathVersions[request.path] ?? 0)) {
        _inFlight.remove(request.path);
        if (!request.completer.isCompleted) {
          request.completer.complete(_cache[request.path]);
        }
        continue;
      }
      _activeCount++;
      _extract(request).whenComplete(() {
        _activeCount--;
        _pumpQueue();
      });
    }
  }

  Future<void> _extract(_ThumbnailRequest request) async {
    Uint8List? bytes;
    if (Platform.isAndroid) {
      try {
        bytes = await _channel.invokeMethod<Uint8List>(
          'getThumbnail',
          {
            'path': request.path,
            'maxWidth': 320,
            'quality': 65,
          },
        );
      } catch (_) {
        bytes = null;
      }
    }
    final isFresh = request.clearGeneration == _clearGeneration &&
        request.pathVersion == (_pathVersions[request.path] ?? 0);
    if (isFresh) {
      _putCache(request.path, bytes);
    }
    _inFlight.remove(request.path);
    if (!request.completer.isCompleted) {
      request.completer.complete(isFresh ? bytes : _cache[request.path]);
    }
  }
}

class _ThumbnailRequest {
  const _ThumbnailRequest({
    required this.path,
    required this.completer,
    required this.clearGeneration,
    required this.pathVersion,
  });

  final String path;
  final Completer<Uint8List?> completer;
  final int clearGeneration;
  final int pathVersion;
}
