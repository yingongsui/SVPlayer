import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:xml/xml.dart';

import '../models/webdav_server.dart';

class WebDavEntry {
  const WebDavEntry({
    required this.url,
    required this.name,
    required this.isDirectory,
    required this.sizeBytes,
    required this.modifiedAt,
    this.contentType = '',
  });

  final String url;
  final String name;
  final bool isDirectory;
  final int sizeBytes;
  final DateTime modifiedAt;
  final String contentType;

  String get extension =>
      isDirectory ? '' : p.extension(name).replaceFirst('.', '').toLowerCase();

  String get formattedSize {
    if (sizeBytes < 1024) return '$sizeBytes B';
    final kb = sizeBytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    final mb = kb / 1024;
    if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
    return '${(mb / 1024).toStringAsFixed(2)} GB';
  }

  String get formattedDate {
    final y = modifiedAt.year.toString().padLeft(4, '0');
    final m = modifiedAt.month.toString().padLeft(2, '0');
    final d = modifiedAt.day.toString().padLeft(2, '0');
    final hh = modifiedAt.hour.toString().padLeft(2, '0');
    final mm = modifiedAt.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }

  Map<String, dynamic> toJson() => {
        'url': url,
        'name': name,
        'isDirectory': isDirectory,
        'sizeBytes': sizeBytes,
        'modifiedAt': modifiedAt.millisecondsSinceEpoch,
        'contentType': contentType,
      };

  factory WebDavEntry.fromJson(Map<String, dynamic> json) {
    return WebDavEntry(
      url: json['url'] as String? ?? '',
      name: json['name'] as String? ?? '',
      isDirectory: json['isDirectory'] as bool? ?? false,
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      modifiedAt: DateTime.fromMillisecondsSinceEpoch(
        (json['modifiedAt'] as num?)?.toInt() ?? 0,
      ),
      contentType: json['contentType'] as String? ?? '',
    );
  }
}

/// Cached folder record returned by recursive WebDAV indexing.
class WebDavIndexedFolder {
  WebDavIndexedFolder({
    required this.serverId,
    required this.url,
    required this.name,
    required this.displayPath,
    required this.videos,
  })  : totalBytes = videos.fold(0, (sum, item) => sum + item.sizeBytes),
        latestModified = videos.isEmpty
            ? DateTime.fromMillisecondsSinceEpoch(0)
            : videos
                .map((item) => item.modifiedAt)
                .reduce((a, b) => a.isAfter(b) ? a : b);

  final String serverId;
  final String url;
  final String name;
  final String displayPath;
  final List<WebDavEntry> videos;
  final int totalBytes;
  final DateTime latestModified;

  String get formattedTotalSize {
    final bytes = totalBytes;
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    final mb = kb / 1024;
    if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
    return '${(mb / 1024).toStringAsFixed(2)} GB';
  }

  Map<String, dynamic> toJson() => {
        'serverId': serverId,
        'url': url,
        'name': name,
        'displayPath': displayPath,
        'videos': videos.map((v) => v.toJson()).toList(),
      };

  factory WebDavIndexedFolder.fromJson(Map<String, dynamic> json) {
    final rawVideos = json['videos'];
    final videos = <WebDavEntry>[];
    if (rawVideos is List) {
      for (final item in rawVideos) {
        if (item is Map<String, dynamic>) {
          videos.add(WebDavEntry.fromJson(item));
        }
      }
    }
    return WebDavIndexedFolder(
      serverId: json['serverId'] as String? ?? '',
      url: json['url'] as String? ?? '',
      name: json['name'] as String? ?? '',
      displayPath: json['displayPath'] as String? ?? '',
      videos: videos,
    );
  }
}

class WebDavException implements Exception {
  const WebDavException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Lightweight WebDAV client supporting Basic Auth, PROPFIND directory listing,
/// connection testing, and bounded text-file reads (for sibling subtitles/danmaku).
class WebDavService {
  WebDavService._();

  static const int _maxPropfindBytes = 8 * 1024 * 1024; // 8 MB.
  static const String _propfindBody = '''<?xml version="1.0" encoding="utf-8" ?>
<d:propfind xmlns:d="DAV:">
  <d:prop>
    <d:displayname />
    <d:getcontentlength />
    <d:getlastmodified />
    <d:getcontenttype />
    <d:resourcetype />
  </d:prop>
</d:propfind>''';

  static Map<String, String> buildAuthHeaders({
    required String username,
    required String password,
  }) {
    if (username.isEmpty && password.isEmpty) return const {};
    final encoded = base64Encode(utf8.encode('$username:$password'));
    return {'Authorization': 'Basic $encoded'};
  }

  static Uri _parseAndValidateUri(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      throw const WebDavException('Enter a valid http:// or https:// WebDAV URL');
    }
    return uri;
  }

  static HttpClient _createClient(bool allowSelfSigned) {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    if (allowSelfSigned) {
      client.badCertificateCallback = (_, _, _) => true;
    }
    return client;
  }

  static String _normalizePath(String path) {
    var decoded = path;
    try {
      decoded = Uri.decodeFull(path);
    } catch (_) {
      decoded = path;
    }
    if (decoded.length > 1 && decoded.endsWith('/')) {
      return decoded.substring(0, decoded.length - 1);
    }
    return decoded;
  }

  static Future<List<int>> _readBounded(
    Stream<List<int>> stream,
    int maxBytes,
    Duration timeout,
  ) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream.timeout(timeout)) {
      if (builder.length + chunk.length > maxBytes) {
        throw const WebDavException('Server response exceeded maximum size');
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Tests connectivity and credentials with a Depth: 0 PROPFIND request.
  static Future<void> testConnection(
    WebDavServer server, {
    required String password,
  }) async {
    final uri = _parseAndValidateUri(server.directoryUrl);
    final client = _createClient(server.allowSelfSigned);
    try {
      final request = await client.openUrl('PROPFIND', uri);
      request.followRedirects = true;
      request.headers.set('Depth', '0');
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/xml; charset=utf-8',
      );
      buildAuthHeaders(username: server.username, password: password)
          .forEach(request.headers.set);
      request.add(utf8.encode(_propfindBody));

      final response = await request.close().timeout(
            const Duration(seconds: 15),
          );
      await response.drain<void>().timeout(const Duration(seconds: 5));
      if (response.statusCode == 401 || response.statusCode == 403) {
        throw WebDavException(
          'Authentication failed (HTTP ${response.statusCode})',
        );
      }
      if (response.statusCode != 207 &&
          (response.statusCode < 200 || response.statusCode >= 300)) {
        throw WebDavException(
          'Unexpected response (HTTP ${response.statusCode})',
        );
      }
    } on WebDavException {
      rethrow;
    } catch (e) {
      throw WebDavException('Connection failed: $e');
    } finally {
      client.close(force: true);
    }
  }

  /// Lists immediate children of [directoryUrl] via WebDAV PROPFIND (Depth: 1).
  static Future<List<WebDavEntry>> listDirectory(
    WebDavServer server, {
    String? directoryUrl,
    required String password,
  }) async {
    final target = directoryUrl ?? server.directoryUrl;
    final ensuredDir = target.endsWith('/') ? target : '$target/';
    final uri = _parseAndValidateUri(ensuredDir);
    final client = _createClient(server.allowSelfSigned);

    try {
      final request = await client.openUrl('PROPFIND', uri);
      request.followRedirects = true;
      request.headers.set('Depth', '1');
      request.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/xml; charset=utf-8',
      );
      buildAuthHeaders(username: server.username, password: password)
          .forEach(request.headers.set);
      request.add(utf8.encode(_propfindBody));

      final response = await request.close().timeout(
            const Duration(seconds: 20),
          );
      if (response.statusCode == 401 || response.statusCode == 403) {
        await response.drain<void>();
        throw WebDavException(
          'Authentication failed (HTTP ${response.statusCode})',
        );
      }
      if (response.statusCode != 207 &&
          (response.statusCode < 200 || response.statusCode >= 300)) {
        await response.drain<void>();
        throw WebDavException(
          'Failed to list directory (HTTP ${response.statusCode})',
        );
      }

      final bytes = await _readBounded(
        response,
        _maxPropfindBytes,
        const Duration(seconds: 20),
      );
      final xmlText = utf8.decode(bytes, allowMalformed: true);
      return parsePropfindXml(xmlText, uri);
    } on WebDavException {
      rethrow;
    } catch (e) {
      throw WebDavException('Directory load failed: $e');
    } finally {
      client.close(force: true);
    }
  }

  /// Parses a WebDAV 207 Multi-Status XML response, excluding the directory itself.
  static List<WebDavEntry> parsePropfindXml(String xmlText, Uri baseUri) {
    final document = XmlDocument.parse(xmlText);
    final requestedNorm = _normalizePath(baseUri.path);
    final entries = <WebDavEntry>[];

    for (final responseEl in document.descendants.whereType<XmlElement>()) {
      if (responseEl.name.local.toLowerCase() != 'response') continue;

      String? href;
      String? displayName;
      int sizeBytes = 0;
      DateTime modifiedAt = DateTime.fromMillisecondsSinceEpoch(0);
      String contentType = '';
      bool isDirectory = false;

      for (final child in responseEl.childElements) {
        final local = child.name.local.toLowerCase();
        if (local == 'href') {
          href = child.innerText.trim();
        } else if (local == 'propstat') {
          final statusEl = child.childElements
              .where((e) => e.name.local.toLowerCase() == 'status')
              .firstOrNull;
          if (statusEl != null &&
              !statusEl.innerText.contains(' 200 ') &&
              !statusEl.innerText.contains(' 200')) {
            continue;
          }
          final propEl = child.childElements
              .where((e) => e.name.local.toLowerCase() == 'prop')
              .firstOrNull;
          if (propEl == null) continue;
          for (final prop in propEl.childElements) {
            switch (prop.name.local.toLowerCase()) {
              case 'displayname':
                final text = prop.innerText.trim();
                if (text.isNotEmpty) displayName = text;
              case 'getcontentlength':
                sizeBytes = int.tryParse(prop.innerText.trim()) ?? sizeBytes;
              case 'getlastmodified':
                final rawDate = prop.innerText.trim();
                if (rawDate.isNotEmpty) {
                  try {
                    modifiedAt = HttpDate.parse(rawDate).toLocal();
                  } catch (_) {
                    modifiedAt =
                        DateTime.tryParse(rawDate)?.toLocal() ?? modifiedAt;
                  }
                }
              case 'getcontenttype':
                contentType = prop.innerText.trim();
              case 'resourcetype':
                if (prop.childElements.any(
                  (rt) => rt.name.local.toLowerCase() == 'collection',
                )) {
                  isDirectory = true;
                }
            }
          }
        }
      }

      if (href == null || href.isEmpty) continue;
      var resolvedUri = baseUri.resolve(href);
      // Embedded/proxied WebDAV servers (e.g. GL.iNet webdav_httpd) often emit
      // absolute <href> URLs without the non-default port or with a local
      // scheme/host. Always preserve the configured server origin.
      if (resolvedUri.scheme != baseUri.scheme ||
          resolvedUri.host.toLowerCase() != baseUri.host.toLowerCase() ||
          resolvedUri.port != baseUri.port) {
        resolvedUri = resolvedUri.replace(
          scheme: baseUri.scheme,
          host: baseUri.host,
          port: baseUri.port,
        );
      }
      final entryNorm = _normalizePath(resolvedUri.path);
      if (entryNorm == requestedNorm) continue;

      if (resolvedUri.path.endsWith('/')) {
        isDirectory = true;
      }

      final segments = resolvedUri.pathSegments.where((s) => s.isNotEmpty);
      String fallbackName = segments.isNotEmpty ? segments.last : href;
      try {
        fallbackName = Uri.decodeComponent(fallbackName);
      } catch (_) {
        // Keep raw segment if percent-encoding is malformed.
      }
      final name = (displayName != null && displayName.isNotEmpty)
          ? displayName
          : fallbackName;
      if (name.isEmpty) continue;

      entries.add(
        WebDavEntry(
          url: resolvedUri.toString(),
          name: name,
          isDirectory: isDirectory,
          sizeBytes: sizeBytes < 0 ? 0 : sizeBytes,
          modifiedAt: modifiedAt,
          contentType: contentType,
        ),
      );
    }

    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) {
        return a.isDirectory ? -1 : 1;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }

  /// Reads a remote sibling text file (for example `.xml`/`.json` danmaku).
  /// Returns `null` if the file does not exist or exceeds [maxBytes].
  static Future<String?> readTextFile({
    required String url,
    required Map<String, String> headers,
    bool allowSelfSigned = false,
    int maxBytes = 8 * 1024 * 1024,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    final client = _createClient(allowSelfSigned);
    try {
      final request = await client.getUrl(uri);
      request.followRedirects = true;
      headers.forEach(request.headers.set);
      final response = await request.close().timeout(
            const Duration(seconds: 12),
          );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        return null;
      }
      final bytes = await _readBounded(
        response,
        maxBytes,
        const Duration(seconds: 15),
      );
      final text = utf8.decode(bytes, allowMalformed: true);
      return text.trim().isEmpty ? null : text;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static String _normalizeDirKey(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url.replaceAll(RegExp(r'/+$'), '');
    final cleanPath = uri.path.replaceAll(RegExp(r'/+$'), '');
    return uri.replace(path: cleanPath, query: '', fragment: '').toString();
  }

  static String _formatRemoteDisplayPath(WebDavServer server, String dirUrl) {
    final baseUri = Uri.tryParse(server.directoryUrl);
    final curUri = Uri.tryParse(dirUrl);
    if (baseUri == null || curUri == null) return server.name;
    final baseSegs = baseUri.pathSegments.where((s) => s.isNotEmpty).toList();
    final curSegs = curUri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (curSegs.length <= baseSegs.length) return server.name;
    final relParts = <String>[];
    for (var i = baseSegs.length; i < curSegs.length; i++) {
      try {
        relParts.add(Uri.decodeComponent(curSegs[i]));
      } catch (_) {
        relParts.add(curSegs[i]);
      }
    }
    return '${server.name} > ${relParts.join(' > ')}';
  }

  static String _folderNameForUrl(WebDavServer server, String dirUrl) {
    final baseUri = Uri.tryParse(server.directoryUrl);
    final curUri = Uri.tryParse(dirUrl);
    if (baseUri == null || curUri == null) return server.name;
    final baseSegs = baseUri.pathSegments.where((s) => s.isNotEmpty).toList();
    final curSegs = curUri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (curSegs.length <= baseSegs.length) return server.name;
    try {
      return Uri.decodeComponent(curSegs.last);
    } catch (_) {
      return curSegs.last;
    }
  }

  static bool _isVideoEntry(WebDavEntry entry, Set<String> extensions) {
    if (entry.isDirectory) return false;
    if (entry.contentType.toLowerCase().startsWith('video/')) return true;
    final ext = entry.extension;
    return ext.isNotEmpty && extensions.contains(ext);
  }

  /// Recursively scans a WebDAV server for folders directly containing videos.
  /// Bounded by [maxDepth] and [maxDirectories] with cycle protection.
  static Future<List<WebDavIndexedFolder>> scanRecursive(
    WebDavServer server, {
    required String password,
    required Set<String> extensions,
    int maxDepth = 5,
    int maxDirectories = 120,
  }) async {
    final rootUrl = server.directoryUrl;
    final visited = <String>{_normalizeDirKey(rootUrl)};
    final queue = Queue<({String url, int depth})>()
      ..add((url: rootUrl, depth: 0));
    final folders = <WebDavIndexedFolder>[];
    var scannedCount = 0;

    while (queue.isNotEmpty && scannedCount < maxDirectories) {
      final current = queue.removeFirst();
      scannedCount++;
      List<WebDavEntry> entries;
      try {
        entries = await listDirectory(
          server,
          directoryUrl: current.url,
          password: password,
        );
      } catch (_) {
        if (current.depth == 0) rethrow;
        continue;
      }

      final videos = <WebDavEntry>[];
      for (final entry in entries) {
        if (entry.isDirectory) {
          if (current.depth >= maxDepth) continue;
          final key = _normalizeDirKey(entry.url);
          if (visited.add(key)) {
            queue.add((
              url: entry.url.endsWith('/') ? entry.url : '${entry.url}/',
              depth: current.depth + 1,
            ));
          }
        } else if (_isVideoEntry(entry, extensions)) {
          videos.add(entry);
        }
      }

      if (videos.isNotEmpty) {
        folders.add(
          WebDavIndexedFolder(
            serverId: server.id,
            url: current.url.endsWith('/') ? current.url : '${current.url}/',
            name: _folderNameForUrl(server, current.url),
            displayPath: _formatRemoteDisplayPath(server, current.url),
            videos: videos,
          ),
        );
      }
    }

    return folders;
  }

  static Future<File> _indexCacheFile(String serverId) async {
    final dir = await getTemporaryDirectory();
    final safeId = serverId.replaceAll(RegExp(r'[^\w.\-]'), '_');
    final folder = Directory(p.join(dir.path, 'sv_webdav_index'));
    if (!await folder.exists()) {
      await folder.create(recursive: true);
    }
    return File(p.join(folder.path, '$safeId.json'));
  }

  static Future<List<WebDavIndexedFolder>?> loadCachedIndex(
    WebDavServer server,
  ) async {
    try {
      final file = await _indexCacheFile(server.id);
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['serverUrl'] != server.normalizedUrl) return null;
      final rawFolders = decoded['folders'];
      if (rawFolders is! List) return null;
      return rawFolders
          .whereType<Map<String, dynamic>>()
          .map(WebDavIndexedFolder.fromJson)
          .toList();
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveCachedIndex(
    WebDavServer server,
    List<WebDavIndexedFolder> folders,
  ) async {
    try {
      final file = await _indexCacheFile(server.id);
      final payload = jsonEncode({
        'serverUrl': server.normalizedUrl,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
        'folders': folders.map((f) => f.toJson()).toList(),
      });
      await file.writeAsString(payload, flush: true);
    } catch (_) {
      // Ignore cache write failures.
    }
  }

  static Future<void> deleteCachedIndex(String serverId) async {
    try {
      final file = await _indexCacheFile(serverId);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Ignore cache cleanup failures.
    }
  }
}
