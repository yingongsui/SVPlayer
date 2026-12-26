/// Standalone JS script installed in SVPlayer.
///
/// Both seeded default scripts and user-added scripts are stored as independent
/// entries so every script can be edited, toggled, exported, or deleted.
class JsScript {
  const JsScript({
    required this.id,
    required this.name,
    required this.version,
    required this.description,
    required this.source,
    this.origin = 'user',
    this.sourceUrl,
  });

  final String id;
  final String name;
  final String version;
  final String description;
  final String source;

  /// One of: `default`, `user`, `file`, `url`.
  final String origin;
  final String? sourceUrl;

  String get originLabel {
    switch (origin) {
      case 'default':
        return 'Default';
      case 'file':
        return 'File';
      case 'url':
        return 'URL';
      default:
        return 'User';
    }
  }

  JsScript copyWith({
    String? id,
    String? name,
    String? version,
    String? description,
    String? source,
    String? origin,
    String? sourceUrl,
  }) {
    return JsScript(
      id: id ?? this.id,
      name: name ?? this.name,
      version: version ?? this.version,
      description: description ?? this.description,
      source: source ?? this.source,
      origin: origin ?? this.origin,
      sourceUrl: sourceUrl ?? this.sourceUrl,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'version': version,
      'description': description,
      'source': source,
      'origin': origin,
      if (sourceUrl != null) 'sourceUrl': sourceUrl,
    };
  }

  factory JsScript.fromJson(Map<String, dynamic> json) {
    return JsScript(
      id: (json['id'] as String?) ?? 'user.unknown',
      name: (json['name'] as String?) ?? 'Untitled Script',
      version: (json['version'] as String?) ?? '1.0.0',
      description: (json['description'] as String?) ?? '',
      source: (json['source'] as String?) ?? '',
      origin: (json['origin'] as String?) ?? 'user',
      sourceUrl: json['sourceUrl'] as String?,
    );
  }
}
