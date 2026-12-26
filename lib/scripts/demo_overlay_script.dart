import 'package:flutter/services.dart';

import '../models/js_script.dart';

const String kOverlayHostAssetPath = 'assets/scripts/svplayer_host.html';

class DefaultScriptAsset {
  const DefaultScriptAsset({
    required this.id,
    required this.name,
    required this.version,
    required this.description,
    required this.assetPath,
  });

  final String id;
  final String name;
  final String version;
  final String description;
  final String assetPath;
}

/// Decoupled default scripts shipped as standalone `.js` assets.
///
/// They are copied once into user-managed storage on first launch and are
/// completely removable/editable thereafter.
const List<DefaultScriptAsset> kDefaultScriptAssets = [
  DefaultScriptAsset(
    id: 'builtin.speed-ball',
    name: 'Speed Ball (0.25x-8x)',
    version: '1.0.0',
    description:
        'Edge-docked auto-hiding floating ball for 0.25x-8x speed control with persistent memory.',
    assetPath: 'assets/scripts/speed_ball.js',
  ),
  DefaultScriptAsset(
    id: 'builtin.top-status-bar',
    name: 'Top Status Bar',
    version: '1.0.0',
    description:
        'Shows video progress/duration on top-left and current clock/battery on top-right.',
    assetPath: 'assets/scripts/top_status_bar.js',
  ),
  DefaultScriptAsset(
    id: 'builtin.touch-gestures',
    name: 'Touch Gestures',
    version: '1.1.0',
    description:
        'Swipe to seek/brightness/volume, double-tap left/right +/-10s, center double-tap fullscreen (portrait) or play/pause, long-press 2x.',
    assetPath: 'assets/scripts/touch_gestures.js',
  ),
  DefaultScriptAsset(
    id: 'builtin.danmaku',
    name: 'Danmaku Overlay',
    version: '1.3.0',
    description:
        'Smooth Canvas danmaku with display area setting, local SAF picker, auto sibling save/load, Bilibili/XML URL fetch, font size, and offset.',
    assetPath: 'assets/scripts/danmaku.js',
  ),
];

/// Starter template used when creating a new blank user script.
const String kNewScriptTemplate = r'''// @name My Custom Script
// @version 1.0.0
// @description Describe what this script does.
(function () {
  const sv = window.SVPlayer;
  if (!sv || !sv.root) return;

  // Example: mount a custom button into sv.root
  // const btn = document.createElement('button');
  // btn.textContent = 'Hi';
  // btn.style.cssText = 'position:fixed;bottom:84px;right:16px;pointer-events:auto;';
  // btn.addEventListener('click', (e) => {
  //   e.stopPropagation();
  //   sv.player.setSpeed(1.5);
  // });
  // sv.root.appendChild(btn);
})();
''';

String? _cachedHostHtml;

Future<String> loadOverlayHostHtml() async {
  final cached = _cachedHostHtml;
  if (cached != null) return cached;
  final loaded = await rootBundle.loadString(kOverlayHostAssetPath);
  _cachedHostHtml = loaded;
  return loaded;
}

Future<List<JsScript>> loadDefaultScriptsFromAssets() {
  return Future.wait(
    kDefaultScriptAssets.map((asset) async {
      final source = await rootBundle.loadString(asset.assetPath);
      return JsScript(
        id: asset.id,
        name: asset.name,
        version: asset.version,
        description: asset.description,
        source: source,
        origin: 'default',
      );
    }),
  );
}
