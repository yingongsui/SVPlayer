import 'package:path/path.dart' as p;

class MediaItem {
  const MediaItem({
    required this.path,
    required this.name,
    required this.extension,
    required this.sizeBytes,
    required this.modifiedAt,
    required this.folderName,
    this.durationMs,
    this.isRemote = false,
    this.httpHeaders = const {},
    this.allowSelfSignedTls = false,
    this.webdavServerId,
  });

  final String path;
  final String name;
  final String extension;
  final int sizeBytes;
  final DateTime modifiedAt;
  final String folderName;
  final int? durationMs;
  final bool isRemote;
  final Map<String, String> httpHeaders;
  final bool allowSelfSignedTls;
  final String? webdavServerId;

  MediaItem copyWith({
    int? durationMs,
  }) {
    return MediaItem(
      path: path,
      name: name,
      extension: extension,
      sizeBytes: sizeBytes,
      modifiedAt: modifiedAt,
      folderName: folderName,
      durationMs: durationMs ?? this.durationMs,
      isRemote: isRemote,
      httpHeaders: httpHeaders,
      allowSelfSignedTls: allowSelfSignedTls,
      webdavServerId: webdavServerId,
    );
  }

  factory MediaItem.fromStat({
    required String path,
    required int sizeBytes,
    required DateTime modifiedAt,
    int? durationMs,
  }) {
    final ext = p.extension(path).replaceFirst('.', '').toLowerCase();
    final parent = p.dirname(path);
    final folder = p.basename(parent);
    return MediaItem(
      path: path,
      name: p.basename(path),
      extension: ext,
      sizeBytes: sizeBytes,
      modifiedAt: modifiedAt,
      folderName: folder.isEmpty ? parent : folder,
      durationMs: (durationMs != null && durationMs > 0) ? durationMs : null,
    );
  }

  factory MediaItem.fromWebDav({
    required String url,
    required String name,
    required int sizeBytes,
    required DateTime modifiedAt,
    required String folderName,
    int? durationMs,
    Map<String, String> httpHeaders = const {},
    bool allowSelfSignedTls = false,
    String? webdavServerId,
  }) {
    final ext = p.extension(name).replaceFirst('.', '').toLowerCase();
    return MediaItem(
      path: url,
      name: name,
      extension: ext,
      sizeBytes: sizeBytes,
      modifiedAt: modifiedAt,
      folderName: folderName,
      durationMs: (durationMs != null && durationMs > 0) ? durationMs : null,
      isRemote: true,
      httpHeaders: httpHeaders,
      allowSelfSignedTls: allowSelfSignedTls,
      webdavServerId: webdavServerId,
    );
  }

  Duration? get duration => (durationMs != null && durationMs! > 0)
      ? Duration(milliseconds: durationMs!)
      : null;

  static String formatDuration(Duration duration) {
    final totalSeconds = duration.inSeconds;
    if (totalSeconds <= 0) return '0:00';
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    final secStr = seconds.toString().padLeft(2, '0');
    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:$secStr';
    }
    return '$minutes:$secStr';
  }

  static String formatBitrate(int sizeBytes, Duration duration) {
    if (sizeBytes <= 0 || duration.inMilliseconds <= 0) return '';
    final bps = (sizeBytes * 8) / (duration.inMilliseconds / 1000.0);
    if (bps >= 1000000) {
      return '${(bps / 1000000).toStringAsFixed(1)} Mbps';
    }
    return '${(bps / 1000).round()} kbps';
  }

  String get formattedSize {
    if (sizeBytes < 1024) return '$sizeBytes B';
    final kb = sizeBytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    final mb = kb / 1024;
    if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
    final gb = mb / 1024;
    return '${gb.toStringAsFixed(2)} GB';
  }

  String get formattedDate {
    final y = modifiedAt.year.toString().padLeft(4, '0');
    final m = modifiedAt.month.toString().padLeft(2, '0');
    final d = modifiedAt.day.toString().padLeft(2, '0');
    final hh = modifiedAt.hour.toString().padLeft(2, '0');
    final mm = modifiedAt.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }
}

/// Persisted recent playback record (never stores passwords or auth headers).
class PlaybackHistoryEntry {
  const PlaybackHistoryEntry({
    required this.path,
    required this.name,
    required this.extension,
    required this.sizeBytes,
    required this.modifiedAtMs,
    required this.folderName,
    this.durationMs,
    this.isRemote = false,
    this.allowSelfSignedTls = false,
    this.webdavServerId,
    required this.playedAtMs,
  });

  final String path;
  final String name;
  final String extension;
  final int sizeBytes;
  final int modifiedAtMs;
  final String folderName;
  final int? durationMs;
  final bool isRemote;
  final bool allowSelfSignedTls;
  final String? webdavServerId;
  final int playedAtMs;

  factory PlaybackHistoryEntry.fromMediaItem(
    MediaItem item, {
    int? playedAtMs,
  }) {
    return PlaybackHistoryEntry(
      path: item.path,
      name: item.name,
      extension: item.extension,
      sizeBytes: item.sizeBytes,
      modifiedAtMs: item.modifiedAt.millisecondsSinceEpoch,
      folderName: item.folderName,
      durationMs: item.durationMs,
      isRemote: item.isRemote,
      allowSelfSignedTls: item.allowSelfSignedTls,
      webdavServerId: item.webdavServerId,
      playedAtMs: playedAtMs ?? DateTime.now().millisecondsSinceEpoch,
    );
  }

  MediaItem toMediaItem({
    Map<String, String> httpHeaders = const {},
    bool? allowSelfSignedTls,
  }) {
    return MediaItem(
      path: path,
      name: name,
      extension: extension,
      sizeBytes: sizeBytes,
      modifiedAt: DateTime.fromMillisecondsSinceEpoch(modifiedAtMs),
      folderName: folderName,
      durationMs: durationMs,
      isRemote: isRemote,
      httpHeaders: httpHeaders,
      allowSelfSignedTls: allowSelfSignedTls ?? this.allowSelfSignedTls,
      webdavServerId: webdavServerId,
    );
  }

  String get formattedSize {
    if (sizeBytes < 1024) return '$sizeBytes B';
    final kb = sizeBytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    final mb = kb / 1024;
    if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
    return '${(mb / 1024).toStringAsFixed(2)} GB';
  }

  String get formattedPlayedAt {
    final dt = DateTime.fromMillisecondsSinceEpoch(playedAtMs).toLocal();
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$m-$d $hh:$mm';
  }

  Map<String, dynamic> toJson() => {
        'path': path,
        'name': name,
        'extension': extension,
        'sizeBytes': sizeBytes,
        'modifiedAtMs': modifiedAtMs,
        'folderName': folderName,
        if (durationMs != null) 'durationMs': durationMs,
        'isRemote': isRemote,
        'allowSelfSignedTls': allowSelfSignedTls,
        if (webdavServerId != null) 'webdavServerId': webdavServerId,
        'playedAtMs': playedAtMs,
      };

  factory PlaybackHistoryEntry.fromJson(Map<String, dynamic> json) {
    return PlaybackHistoryEntry(
      path: json['path'] as String? ?? '',
      name: json['name'] as String? ?? '',
      extension: json['extension'] as String? ?? '',
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      modifiedAtMs: (json['modifiedAtMs'] as num?)?.toInt() ?? 0,
      folderName: json['folderName'] as String? ?? '',
      durationMs: (json['durationMs'] as num?)?.toInt(),
      isRemote: json['isRemote'] as bool? ?? false,
      allowSelfSignedTls: json['allowSelfSignedTls'] as bool? ?? false,
      webdavServerId: json['webdavServerId'] as String?,
      playedAtMs: (json['playedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}
