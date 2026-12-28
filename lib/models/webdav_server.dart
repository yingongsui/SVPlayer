/// Connection metadata for a WebDAV server (credentials stored separately
/// in Android Keystore via [SecretStore]).
class WebDavServer {
  const WebDavServer({
    required this.id,
    required this.name,
    required this.url,
    this.username = '',
    this.allowSelfSigned = false,
    this.indexSubfolders = false,
    this.fetchRemoteThumbnails = false,
  });

  final String id;
  final String name;
  final String url;
  final String username;
  final bool allowSelfSigned;
  final bool indexSubfolders;
  final bool fetchRemoteThumbnails;

  /// Normalized base URL with trailing slash removed.
  String get normalizedUrl {
    final trimmed = url.trim();
    return trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }

  /// Display URL with trailing slash guaranteed for directory requests.
  String get directoryUrl => '$normalizedUrl/';

  bool get hasUsername => username.trim().isNotEmpty;

  WebDavServer copyWith({
    String? id,
    String? name,
    String? url,
    String? username,
    bool? allowSelfSigned,
    bool? indexSubfolders,
    bool? fetchRemoteThumbnails,
  }) {
    return WebDavServer(
      id: id ?? this.id,
      name: name ?? this.name,
      url: url ?? this.url,
      username: username ?? this.username,
      allowSelfSigned: allowSelfSigned ?? this.allowSelfSigned,
      indexSubfolders: indexSubfolders ?? this.indexSubfolders,
      fetchRemoteThumbnails:
          fetchRemoteThumbnails ?? this.fetchRemoteThumbnails,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'url': normalizedUrl,
        'username': username,
        'allowSelfSigned': allowSelfSigned,
        'indexSubfolders': indexSubfolders,
        'fetchRemoteThumbnails': fetchRemoteThumbnails,
      };

  factory WebDavServer.fromJson(Map<String, dynamic> json) {
    return WebDavServer(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? 'WebDAV',
      url: json['url'] as String? ?? '',
      username: json['username'] as String? ?? '',
      allowSelfSigned: json['allowSelfSigned'] as bool? ?? false,
      indexSubfolders: json['indexSubfolders'] as bool? ?? false,
      fetchRemoteThumbnails: json['fetchRemoteThumbnails'] as bool? ?? false,
    );
  }
}
