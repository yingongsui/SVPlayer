import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

class PickedScriptFile {
  const PickedScriptFile({
    required this.fileName,
    required this.content,
  });

  final String fileName;
  final String content;
}

class ScriptMetadata {
  const ScriptMetadata({
    this.name,
    this.version,
    this.description,
  });

  final String? name;
  final String? version;
  final String? description;
}

class NativeHttpResponse {
  const NativeHttpResponse({
    required this.status,
    required this.finalUrl,
    required this.body,
    this.error,
  });

  final int status;
  final String finalUrl;
  final String body;
  final String? error;

  Map<String, dynamic> toJson() => {
        'status': status,
        'finalUrl': finalUrl,
        'body': body,
        if (error != null) 'error': error,
      };
}

/// Helper for importing/exporting local `.js` files (Android SAF),
/// fetching scripts from URLs, and parsing optional metadata headers.
class ScriptIoService {
  ScriptIoService._();

  static const MethodChannel _channel = MethodChannel('svplayer/scripts');
  static const int _maxHttpBodyBytes = 5 * 1024 * 1024; // 5 MB safety limit.
  static const int _maxScriptBytes = 2 * 1024 * 1024; // 2 MB safety limit.

  /// Performs a CORS-free GET request via Android native HttpURLConnection
  /// (falls back to Dart HttpClient on non-Android platforms).
  static Future<NativeHttpResponse> httpGet(
    String rawUrl, {
    Map<String, String> headers = const {},
  }) async {
    if (Platform.isAndroid) {
      try {
        final raw = await _channel.invokeMapMethod<String, dynamic>(
          'httpGet',
          {
            'url': rawUrl,
            'headers': headers,
          },
        );
        return NativeHttpResponse(
          status: (raw?['status'] as num?)?.toInt() ?? 0,
          finalUrl: (raw?['finalUrl'] as String?) ?? rawUrl,
          body: (raw?['body'] as String?) ?? '',
          error: raw?['error'] as String?,
        );
      } catch (e) {
        return NativeHttpResponse(
          status: 0,
          finalUrl: rawUrl,
          body: '',
          error: '$e',
        );
      }
    }

    return _dartHttpGet(rawUrl, headers: headers);
  }

  static Future<NativeHttpResponse> _dartHttpGet(
    String rawUrl, {
    Map<String, String> headers = const {},
  }) async {
    var currentUri = Uri.tryParse(rawUrl.trim());
    if (currentUri == null ||
        !(currentUri.scheme == 'http' || currentUri.scheme == 'https') ||
        currentUri.host.isEmpty) {
      return NativeHttpResponse(
        status: 0,
        finalUrl: rawUrl,
        body: '',
        error: 'Enter a valid http:// or https:// URL',
      );
    }

    final initialOrigin = currentUri.origin;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12);
    try {
      for (var redirects = 0; redirects < 6; redirects++) {
        final request = await client.getUrl(currentUri!);
        request.followRedirects = false;
        final sameOrigin = currentUri.origin == initialOrigin;
        headers.forEach((k, v) {
          final lower = k.toLowerCase();
          if (!sameOrigin && (lower == 'authorization' || lower == 'cookie')) {
            return;
          }
          request.headers.set(k, v);
        });
        final response = await request.close().timeout(
              const Duration(seconds: 20),
            );
        final code = response.statusCode;
        if (code == 301 || code == 302 || code == 303 || code == 307 || code == 308) {
          final loc = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>().timeout(const Duration(seconds: 5));
          if (loc == null || loc.isEmpty) {
            return NativeHttpResponse(
              status: code,
              finalUrl: currentUri.toString(),
              body: '',
              error: 'Empty redirect',
            );
          }
          final next = currentUri.resolve(loc);
          if (!(next.scheme == 'http' || next.scheme == 'https') || next.host.isEmpty) {
            return NativeHttpResponse(
              status: code,
              finalUrl: currentUri.toString(),
              body: '',
              error: 'Unsupported redirect scheme',
            );
          }
          currentUri = next;
          continue;
        }
        final bytes = await _readBoundedBytes(
          response,
          maxBytes: _maxHttpBodyBytes,
          timeout: const Duration(seconds: 20),
        );
        final body = utf8.decode(bytes, allowMalformed: true);
        return NativeHttpResponse(
          status: code,
          finalUrl: currentUri.toString(),
          body: body,
        );
      }
      return NativeHttpResponse(
        status: 0,
        finalUrl: currentUri.toString(),
        body: '',
        error: 'Too many redirects',
      );
    } catch (e) {
      return NativeHttpResponse(
        status: 0,
        finalUrl: currentUri?.toString() ?? rawUrl,
        body: '',
        error: '$e',
      );
    } finally {
      client.close(force: true);
    }
  }

  static Future<List<int>> _readBoundedBytes(
    Stream<List<int>> stream, {
    required int maxBytes,
    required Duration timeout,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream.timeout(timeout)) {
      if (builder.length + chunk.length > maxBytes) {
        throw const FormatException('Response exceeds maximum allowed size');
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Parses optional Tampermonkey-style metadata comments (`// @name`, `// @version`, `// @description`).
  static ScriptMetadata parseMetadata(String source) {
    String? findTag(String tag) {
      final match = RegExp(
        r'^\s*//\s*@' + tag + r'\s+(.+)$',
        multiLine: true,
      ).firstMatch(source);
      final value = match?.group(1)?.trim();
      return (value != null && value.isNotEmpty) ? value : null;
    }

    return ScriptMetadata(
      name: findTag('name'),
      version: findTag('version'),
      description: findTag('description'),
    );
  }

  static Future<PickedScriptFile?> pickLocalScriptFile() async {
    if (!Platform.isAndroid) return null;
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'pickScriptFile',
    );
    if (raw == null) return null;
    final fileName = (raw['fileName'] as String?) ?? 'imported.js';
    final content = (raw['content'] as String?) ?? '';
    return PickedScriptFile(fileName: fileName, content: content);
  }

  static Future<bool> exportScriptFile({
    required String fileName,
    required String content,
  }) async {
    if (!Platform.isAndroid) return false;
    final ok = await _channel.invokeMethod<bool>(
      'exportScriptFile',
      {
        'fileName': fileName,
        'content': content,
      },
    );
    return ok ?? false;
  }

  static Future<String> fetchScriptFromUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      throw const FormatException('Enter a valid http:// or https:// URL');
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.acceptHeader, 'text/javascript, text/plain, */*');
      final response = await request.close().timeout(
            const Duration(seconds: 15),
          );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('HTTP ${response.statusCode} while downloading script');
      }
      final bytes = await _readBoundedBytes(
        response,
        maxBytes: _maxScriptBytes,
        timeout: const Duration(seconds: 15),
      );
      final content = utf8.decode(bytes, allowMalformed: true);
      if (content.trim().isEmpty) {
        throw const FormatException('Downloaded script is empty');
      }
      return content;
    } finally {
      client.close(force: true);
    }
  }

  static String deriveFileName(String name) {
    final sanitized = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return '${sanitized.isEmpty ? 'svplayer_script' : sanitized}.js';
  }

  static String deriveNameFromUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.pathSegments.isEmpty) return 'Remote Script';
    final rawLast = uri.pathSegments.last.trim();
    if (rawLast.isEmpty) return 'Remote Script';
    String decoded;
    try {
      decoded = Uri.decodeComponent(rawLast);
    } catch (_) {
      decoded = rawLast;
    }
    final stripped = decoded.endsWith('.js')
        ? decoded.substring(0, decoded.length - 3).trim()
        : decoded.trim();
    return stripped.isEmpty ? 'Remote Script' : stripped;
  }
}
