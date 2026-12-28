import 'package:path/path.dart' as p;

class MediaItem {
  const MediaItem({
    required this.path,
    required this.name,
    required this.extension,
    required this.sizeBytes,
    required this.modifiedAt,
    required this.folderName,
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
  final bool isRemote;
  final Map<String, String> httpHeaders;
  final bool allowSelfSignedTls;
  final String? webdavServerId;

  factory MediaItem.fromStat({
    required String path,
    required int sizeBytes,
    required DateTime modifiedAt,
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
    );
  }

  factory MediaItem.fromWebDav({
    required String url,
    required String name,
    required int sizeBytes,
    required DateTime modifiedAt,
    required String folderName,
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
      isRemote: true,
      httpHeaders: httpHeaders,
      allowSelfSignedTls: allowSelfSignedTls,
      webdavServerId: webdavServerId,
    );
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
