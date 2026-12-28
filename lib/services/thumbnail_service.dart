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
  static const int _maxRemoteConcurrent = 1;
  static const int _maxCacheEntries = 180;
  static const int _maxCacheBytes = 12 * 1024 * 1024; // 12 MB.

  final LinkedHashMap<String, Uint8List?> _cache =
      LinkedHashMap<String, Uint8List?>();
  final Map<String, Future<Uint8List?>> _inFlight = {};
  final Map<String, int> _pathVersions = {};
  final Queue<_ThumbnailRequest> _queue = Queue<_ThumbnailRequest>();
  final Queue<_ThumbnailRequest> _remoteQueue = Queue<_ThumbnailRequest>();
  int _activeCount = 0;
  int _remoteActiveCount = 0;
  int _cacheBytes = 0;
  int _clearGeneration = 0;

  static String remoteCacheKey({
    required String url,
    required int sizeBytes,
    required DateTime modifiedAt,
  }) =>
      '$url|$sizeBytes|${modifiedAt.millisecondsSinceEpoch}';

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
        cacheKey: videoPath,
        completer: completer,
        clearGeneration: _clearGeneration,
        pathVersion: _pathVersions[videoPath] ?? 0,
      ),
    );
    _pumpQueue();
    return completer.future;
  }

  /// Loads a thumbnail for a remote video URL. When [allowNetwork] is false,
  /// only the local memory/disk cache is consulted (no HTTP requests).
  Future<Uint8List?> loadRemote(
    String url, {
    required String fingerprint,
    Map<String, String>? httpHeaders,
    required bool allowNetwork,
  }) {
    if (_cache.containsKey(fingerprint)) {
      final cached = getCached(fingerprint);
      if (cached != null || !allowNetwork) {
        return Future.value(cached);
      }
      // If cached as null previously with cacheOnly, allow re-trying when
      // network extraction is now enabled.
      _cache.remove(fingerprint);
    }
    final existing = _inFlight[fingerprint];
    if (existing != null) {
      return existing;
    }

    final completer = Completer<Uint8List?>();
    _inFlight[fingerprint] = completer.future;
    final request = _ThumbnailRequest(
      path: url,
      cacheKey: fingerprint,
      headers: httpHeaders,
      cacheOnly: !allowNetwork,
      isRemoteNetwork: allowNetwork,
      completer: completer,
      clearGeneration: _clearGeneration,
      pathVersion: _pathVersions[fingerprint] ?? 0,
    );
    if (allowNetwork) {
      _remoteQueue.add(request);
      _pumpRemoteQueue();
    } else {
      _queue.add(request);
      _pumpQueue();
    }
    return completer.future;
  }

  /// Stores a fallback thumbnail (for example captured from libmpv during playback)
  /// into both disk and memory cache, then notifies listeners to repaint.
  Future<void> save(
    String videoPath,
    Uint8List rawBytes, {
    String? fingerprint,
  }) async {
    if (rawBytes.isEmpty) return;
    final key = (fingerprint != null && fingerprint.isNotEmpty)
        ? fingerprint
        : videoPath;
    _pathVersions[key] = (_pathVersions[key] ?? 0) + 1;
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
            if (fingerprint != null && fingerprint.isNotEmpty)
              'fingerprint': fingerprint,
          },
        );
      } catch (_) {
        stored = null;
      }
    } else {
      stored = rawBytes;
    }
    if (stored != null && stored.isNotEmpty) {
      _putCache(key, stored);
      notifyListeners();
    }
  }

  void clear() {
    _clearGeneration++;
    _cache.clear();
    _cacheBytes = 0;
    _queue.clear();
    _remoteQueue.clear();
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

  /// Removes all cached thumbnails matching a remote URL prefix (plus any
  /// explicit [fingerprints] loaded from a persisted WebDAV index).
  Future<void> removeByUrlPrefix(
    String urlPrefix, {
    Iterable<String> fingerprints = const [],
  }) async {
    final fpSet = <String>{...fingerprints};
    final memKeys = _cache.keys
        .where((key) => key.startsWith(urlPrefix) || fpSet.contains(key))
        .toList();
    fpSet.addAll(memKeys);
    for (final key in memKeys) {
      _pathVersions[key] = (_pathVersions[key] ?? 0) + 1;
      final removed = _cache.remove(key);
      if (removed != null) {
        _cacheBytes -= removed.lengthInBytes;
      }
    }
    for (final fp in fpSet) {
      _pathVersions[fp] = (_pathVersions[fp] ?? 0) + 1;
    }
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod<void>(
          'deleteThumbnailsByPrefix',
          {
            'prefix': urlPrefix,
            'fingerprints': fpSet.toList(),
          },
        );
      } catch (_) {
        // Ignore platform cleanup errors.
      }
    }
    notifyListeners();
  }

  void _pumpQueue() {
    while (_activeCount < _maxConcurrent && _queue.isNotEmpty) {
      final request = _queue.removeFirst();
      if (request.clearGeneration != _clearGeneration ||
          request.pathVersion != (_pathVersions[request.cacheKey] ?? 0)) {
        _inFlight.remove(request.cacheKey);
        if (!request.completer.isCompleted) {
          request.completer.complete(_cache[request.cacheKey]);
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

  void _pumpRemoteQueue() {
    while (_remoteActiveCount < _maxRemoteConcurrent && _remoteQueue.isNotEmpty) {
      final request = _remoteQueue.removeFirst();
      if (request.clearGeneration != _clearGeneration ||
          request.pathVersion != (_pathVersions[request.cacheKey] ?? 0)) {
        _inFlight.remove(request.cacheKey);
        if (!request.completer.isCompleted) {
          request.completer.complete(_cache[request.cacheKey]);
        }
        continue;
      }
      _remoteActiveCount++;
      _extract(request).whenComplete(() {
        _remoteActiveCount--;
        _pumpRemoteQueue();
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
            if (request.cacheKey != request.path)
              'fingerprint': request.cacheKey,
            if (request.cacheOnly) 'cacheOnly': true,
            if (request.headers != null && request.headers!.isNotEmpty)
              'headers': request.headers,
          },
        );
      } catch (_) {
        bytes = null;
      }
    }
    final isFresh = request.clearGeneration == _clearGeneration &&
        request.pathVersion == (_pathVersions[request.cacheKey] ?? 0);
    if (isFresh) {
      // Do not permanently cache null for cache-only misses so later playback
      // or enabling remote fetch can populate the thumbnail seamlessly.
      if (bytes != null || !request.cacheOnly) {
        _putCache(request.cacheKey, bytes);
      }
    }
    _inFlight.remove(request.cacheKey);
    if (!request.completer.isCompleted) {
      request.completer.complete(isFresh ? bytes : _cache[request.cacheKey]);
    }
  }
}

class _ThumbnailRequest {
  const _ThumbnailRequest({
    required this.path,
    required this.cacheKey,
    required this.completer,
    required this.clearGeneration,
    required this.pathVersion,
    this.headers,
    this.cacheOnly = false,
    this.isRemoteNetwork = false,
  });

  final String path;
  final String cacheKey;
  final Map<String, String>? headers;
  final bool cacheOnly;
  final bool isRemoteNetwork;
  final Completer<Uint8List?> completer;
  final int clearGeneration;
  final int pathVersion;
}
