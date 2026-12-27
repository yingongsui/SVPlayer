import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:svplayer/main.dart';
import 'package:svplayer/models/hwdec_mode.dart';
import 'package:svplayer/models/js_script.dart';
import 'package:svplayer/models/media_item.dart';
import 'package:svplayer/pages/media_library_page.dart';
import 'package:svplayer/services/app_settings.dart';
import 'package:svplayer/services/media_scanner.dart';
import 'package:svplayer/services/script_io_service.dart';

List<JsScript> _sampleScripts() => const [
      JsScript(
        id: 'builtin.speed-ball',
        name: 'Speed Ball (0.25x-8x)',
        version: '1.0.0',
        description: 'Speed control ball.',
        source: '// speed ball',
        origin: 'default',
      ),
      JsScript(
        id: 'builtin.top-status-bar',
        name: 'Top Status Bar',
        version: '1.0.0',
        description: 'Top status bar.',
        source: '// status bar',
        origin: 'default',
      ),
      JsScript(
        id: 'builtin.touch-gestures',
        name: 'Touch Gestures',
        version: '1.0.0',
        description: 'Touch gestures.',
        source: '// gestures',
        origin: 'default',
      ),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppSettings', () {
    test('normalizes, deduplicates, adds, and removes extensions', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettings.fromPrefs(prefs);

      final added = await settings.addCustomExtensions('.DAT, myvid; mp4  ..BIN');
      expect(added, ['dat', 'myvid', 'bin']);
      expect(settings.customExtensions, ['dat', 'myvid', 'bin']);
      expect(settings.allExtensions.contains('dat'), isTrue);
      expect(settings.allExtensions.contains('myvid'), isTrue);

      final addedAgain = await settings.addCustomExtensions('dat .BIN');
      expect(addedAgain, isEmpty);

      final removed = await settings.removeCustomExtension('.MYVID');
      expect(removed, isTrue);
      expect(settings.customExtensions, ['dat', 'bin']);
    });

    test('persists grid view, folder view, sort mode, and script toggles', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettings.fromPrefs(
        prefs,
        initialScripts: _sampleScripts(),
      );

      expect(settings.isGridView, isFalse);
      await settings.setGridView(true);
      expect(settings.isGridView, isTrue);

      expect(settings.isFolderView, isFalse);
      await settings.setFolderView(true);
      expect(settings.isFolderView, isTrue);

      expect(settings.sortMode, LibrarySortMode.dateDesc);
      await settings.setSortMode(LibrarySortMode.nameAsc);
      expect(settings.sortMode, LibrarySortMode.nameAsc);

      expect(settings.installedScripts.length, 3);
      final firstScript = settings.installedScripts.first;
      expect(settings.isScriptEnabled(firstScript.id), isTrue);
      await settings.setScriptEnabled(firstScript.id, false);
      expect(settings.isScriptEnabled(firstScript.id), isFalse);
      expect(settings.enabledScripts.length, 2);
      expect(
        settings.enabledScripts.map((s) => s.id),
        contains('builtin.top-status-bar'),
      );
      expect(
        settings.enabledScripts.map((s) => s.id),
        contains('builtin.touch-gestures'),
      );
    });

    test('supports adding, editing, deleting, and restoring scripts', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final defaults = _sampleScripts();
      final settings = AppSettings.fromPrefs(
        prefs,
        initialScripts: defaults,
      );

      final custom = await settings.addScript(
        name: 'Custom Overlay',
        source: '// @name Custom Overlay\n// @version 2.1.0\n// @description My test\nconsole.log(1);',
        origin: 'file',
      );
      expect(custom.name, 'Custom Overlay');
      expect(custom.version, '2.1.0');
      expect(custom.originLabel, 'File');
      expect(settings.installedScripts.length, 4);

      await settings.updateScriptSource(
        custom.id,
        '// @name Renamed Script\n// @version 2.2.0\nconsole.log(2);',
      );
      final updated =
          settings.installedScripts.firstWhere((s) => s.id == custom.id);
      expect(updated.name, 'Renamed Script');
      expect(updated.version, '2.2.0');

      // Deleting a default script removes it completely.
      final deleted = await settings.deleteScript('builtin.speed-ball');
      expect(deleted, isTrue);
      expect(
        settings.installedScripts.any((s) => s.id == 'builtin.speed-ball'),
        isFalse,
      );

      // Restoring brings back only the missing default script.
      final restoredCount = await settings.restoreDefaultScripts(
        defaultsOverride: defaults,
      );
      expect(restoredCount, 1);
      expect(
        settings.installedScripts.any((s) => s.id == 'builtin.speed-ball'),
        isTrue,
      );
    });

    test('parses metadata comments and derives names', () {
      final meta = ScriptIoService.parseMetadata(
        '// @name Danmaku\n// @version 1.2.3\n// @description Bullet comments',
      );
      expect(meta.name, 'Danmaku');
      expect(meta.version, '1.2.3');
      expect(meta.description, 'Bullet comments');
      expect(
        ScriptIoService.deriveNameFromUrl('https://example.com/danmaku_v2.js'),
        'danmaku_v2',
      );
    });

    test('persists playback position and script KV storage', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettings.fromPrefs(prefs);

      const videoPath = '/Movies/sample.mp4';
      await settings.savePlaybackPosition(
        mediaPath: videoPath,
        position: const Duration(seconds: 42),
        duration: const Duration(minutes: 5),
      );
      expect(
        settings.getPlaybackPosition(videoPath),
        const Duration(seconds: 42),
      );

      await settings.savePlaybackPosition(
        mediaPath: videoPath,
        position: const Duration(seconds: 298),
        duration: const Duration(minutes: 5),
      );
      expect(settings.getPlaybackPosition(videoPath), isNull);

      await settings.setScriptStorageValue('speedBall.rate', 2.5);
      expect(settings.getScriptStorageValue('speedBall.rate'), 2.5);
    });

    test('matchesExtension checks case-insensitively', () {
      final exts = {'mp4', 'dat', 'rmvb'};
      expect(MediaScanner.matchesExtension('/Movies/demo.MP4', exts), isTrue);
      expect(MediaScanner.matchesExtension('/Download/raw.dat', exts), isTrue);
      expect(MediaScanner.matchesExtension('/Download/readme.txt', exts), isFalse);
      expect(MediaScanner.matchesExtension('/Download/noext', exts), isFalse);
    });
  });

  group('HwdecMode', () {
    test('distinguishes hardware and software decoding', () {
      expect(HwdecMode.isHardwareActive('mediacodec'), isTrue);
      expect(HwdecMode.isHardwareActive('mediacodec-copy'), isTrue);
      expect(HwdecMode.isHardwareActive('no'), isFalse);
      expect(HwdecMode.isHardwareActive(''), isFalse);
      expect(HwdecMode.formatCurrent('no'), 'SW');
      expect(HwdecMode.formatCurrent('mediacodec-copy'), contains('HW'));
    });
  });

  testWidgets('starts on media library and opens settings with JS Scripts', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettings.fromPrefs(
      prefs,
      initialScripts: _sampleScripts(),
    );

    await tester.pumpWidget(SvPlayerApp(settings: settings));
    await tester.pump();

    expect(find.text('SVPlayer Library'), findsOneWidget);
    expect(find.byIcon(Icons.search), findsOneWidget);
    expect(find.byIcon(Icons.view_list), findsOneWidget);
    expect(find.text('All Storage'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.view_list));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('All Files'), findsOneWidget);
    expect(find.text('Folders'), findsOneWidget);
    expect(find.text('List'), findsOneWidget);
    expect(find.text('Grid'), findsOneWidget);
    expect(find.text('Name (A-Z)'), findsOneWidget);
    expect(find.text('Size (Largest)'), findsOneWidget);
    await tester.tap(find.text('Folders'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('All Folders'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.settings_outlined).first);
    await tester.pumpAndSettle();

    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Default Decoding Mode'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('JS Scripts'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('JS Scripts'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Speed Ball (0.25x-8x)'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Speed Ball (0.25x-8x)'), findsOneWidget);
    expect(find.text('Edit'), findsWidgets);
    expect(find.text('Delete'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('Top Status Bar'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Top Status Bar'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Touch Gestures'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Touch Gestures'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Custom Video Extensions'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Custom Video Extensions'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('About'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('About'), findsOneWidget);
  });

  testWidgets('builds safely in compact landscape viewport (sw384dp)', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettings.fromPrefs(
      prefs,
      initialScripts: _sampleScripts(),
    );

    tester.view.devicePixelRatio = 3.75;
    tester.view.physicalSize = const Size(3120, 1440);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(SvPlayerApp(settings: settings));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('SVPlayer Library'), findsOneWidget);
  });

  testWidgets('back from nested folder returns directly to All Folders', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettings.fromPrefs(
      prefs,
      initialScripts: _sampleScripts(),
    );
    await settings.setFolderView(true);

    final scanner = _FakeMediaScanner(
      items: [
        MediaItem.fromStat(
          path: '/storage/emulated/0/Movies/Anime/S1/ep01.mp4',
          sizeBytes: 1024 * 1024,
          modifiedAt: DateTime(2026, 12, 1),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: MediaLibraryPage(settings: settings, scanner: scanner),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('S1'), findsOneWidget);
    await tester.tap(find.text('S1'));
    await tester.pump();
    expect(find.text('ep01.mp4'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump();

    expect(find.text('S1'), findsOneWidget);
    expect(find.text('ep01.mp4'), findsNothing);
  });
}

class _FakeMediaScanner extends MediaScanner {
  const _FakeMediaScanner({required this.items});

  final List<MediaItem> items;

  @override
  Future<List<StorageVolumeInfo>> discoverStorageVolumes() async => const [
        StorageVolumeInfo(
          path: '/storage/emulated/0',
          label: 'Internal Storage',
          isRemovable: false,
          canList: true,
        ),
      ];

  @override
  Future<List<MediaItem>> scanLocalMedia({
    required Set<String> extensions,
    List<String>? roots,
    bool? includeMediaStore,
    int maxDepth = 6,
  }) async =>
      items;
}
