import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:svplayer/main.dart';
import 'package:svplayer/models/hwdec_mode.dart';
import 'package:svplayer/models/js_script.dart';
import 'package:svplayer/models/media_item.dart';
import 'package:svplayer/models/webdav_server.dart';
import 'package:svplayer/pages/media_library_page.dart';
import 'package:svplayer/services/app_settings.dart';
import 'package:svplayer/services/media_scanner.dart';
import 'package:svplayer/services/script_io_service.dart';
import 'package:svplayer/services/webdav_service.dart';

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

      // Removing a built-in extension hides it and persists across reloads.
      final hidBuiltIn = await settings.removeExtension('.RMVB');
      expect(hidBuiltIn, isTrue);
      expect(settings.allExtensions.contains('rmvb'), isFalse);
      expect(settings.disabledDefaultExtensions, {'rmvb'});

      final reloaded = AppSettings.fromPrefs(prefs);
      expect(reloaded.allExtensions.contains('rmvb'), isFalse);
      expect(reloaded.disabledDefaultExtensions, {'rmvb'});

      // Re-adding a removed built-in extension restores it.
      final reAdded = await reloaded.addCustomExtensions('rmvb');
      expect(reAdded, ['rmvb']);
      expect(reloaded.allExtensions.contains('rmvb'), isTrue);
      expect(reloaded.customExtensions.contains('rmvb'), isFalse);

      // Removing multiple built-ins and restoring all works.
      await reloaded.removeExtension('ts');
      await reloaded.removeExtension('avi');
      expect(await reloaded.restoreDefaultExtensions(), 2);
      expect(reloaded.allExtensions.contains('ts'), isTrue);
      expect(reloaded.allExtensions.contains('avi'), isTrue);
    });

    test('persists grid view, folder view, sort mode, and script toggles', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettings.fromPrefs(
        prefs,
        initialScripts: _sampleScripts(),
      );

      expect(settings.isGridView, isTrue);
      await settings.setGridView(false);
      expect(settings.isGridView, isFalse);

      expect(settings.isFolderView, isTrue);
      await settings.setFolderView(false);
      expect(settings.isFolderView, isFalse);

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

    expect(find.text('SVPlayer'), findsOneWidget);
    expect(find.byIcon(Icons.search), findsOneWidget);
    expect(find.byIcon(Icons.grid_view), findsOneWidget);
    expect(find.text('All Folders'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.grid_view));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Folders'), findsOneWidget);
    expect(find.text('Files'), findsOneWidget);
    expect(find.text('Grid'), findsOneWidget);
    expect(find.text('List'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Folders')).dy,
      lessThan(tester.getTopLeft(find.text('Files')).dy),
    );
    expect(
      tester.getTopLeft(find.text('Grid')).dy,
      lessThan(tester.getTopLeft(find.text('List')).dy),
    );
    expect(find.text('Name (A-Z)'), findsOneWidget);
    expect(find.text('Size (Largest)'), findsOneWidget);
    await tester.tap(find.text('Files'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('All Storage'), findsOneWidget);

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
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Delete'), findsNothing);
    expect(find.byIcon(Icons.edit_outlined), findsWidgets);
    expect(find.byIcon(Icons.delete_outline), findsWidgets);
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
      find.text('Video Extensions'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Video Extensions'), findsOneWidget);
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
    expect(find.text('SVPlayer'), findsOneWidget);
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

  group('WebDAV', () {
    test('parses PROPFIND XML responses and skips requested directory', () {
      const xml = '''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/dav/Movies/</D:href>
    <D:propstat>
      <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/Movies/Anime%20S1/</D:href>
    <D:propstat>
      <D:prop>
        <D:displayname>Anime S1</D:displayname>
        <D:resourcetype><D:collection/></D:resourcetype>
        <D:getlastmodified>Sat, 26 Dec 2026 10:00:00 GMT</D:getlastmodified>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>/dav/Movies/demo%2001.mkv</D:href>
    <D:propstat>
      <D:prop>
        <D:getcontentlength>1048576</D:getcontentlength>
        <D:getcontenttype>video/x-matroska</D:getcontenttype>
        <D:getlastmodified>Sun, 27 Dec 2026 08:30:00 GMT</D:getlastmodified>
      </D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>''';

      final entries = WebDavService.parsePropfindXml(
        xml,
        Uri.parse('https://nas.local/dav/Movies/'),
      );
      expect(entries.length, 2);
      expect(entries[0].isDirectory, isTrue);
      expect(entries[0].name, 'Anime S1');
      expect(entries[1].isDirectory, isFalse);
      expect(entries[1].name, 'demo 01.mkv');
      expect(entries[1].sizeBytes, 1048576);
      expect(entries[1].extension, 'mkv');
    });

    test('preserves non-default port when server omits it in absolute href', () {
      const xml = '''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>http://192.168.8.1/disk1_part1/ONE/</D:href>
    <D:propstat>
      <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
  <D:response>
    <D:href>http://192.168.8.1/disk1_part1/ONE/video%2001.mp4</D:href>
    <D:propstat>
      <D:prop><D:getcontentlength>2048</D:getcontentlength></D:prop>
      <D:status>HTTP/1.1 200 OK</D:status>
    </D:propstat>
  </D:response>
</D:multistatus>''';

      final entries = WebDavService.parsePropfindXml(
        xml,
        Uri.parse('http://192.168.8.1:6008/disk1_part1/ONE/'),
      );
      expect(entries.length, 1);
      expect(
        entries.first.url,
        'http://192.168.8.1:6008/disk1_part1/ONE/video%2001.mp4',
      );
    });

    test('persists WebDAV server metadata without passwords', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettings.fromPrefs(prefs);

      const server = WebDavServer(
        id: 'webdav.test',
        name: 'Home NAS',
        url: 'https://nas.local:5006/dav/',
        username: 'alice',
        allowSelfSigned: true,
      );
      await settings.addWebDavServer(server);
      expect(settings.webDavServers.length, 1);
      expect(settings.getWebDavServer('webdav.test')?.normalizedUrl,
          'https://nas.local:5006/dav');
      expect(settings.webDavServers.first.toJson().containsKey('password'),
          isFalse);

      await settings.updateWebDavServer(server.copyWith(name: 'Office NAS'));
      expect(settings.getWebDavServer('webdav.test')?.name, 'Office NAS');

      await settings.deleteWebDavServer('webdav.test');
      expect(settings.webDavServers, isEmpty);
    });

    testWidgets('shows WebDAV servers in All Folders without AppBar cloud icon', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettings.fromPrefs(
        prefs,
        initialScripts: _sampleScripts(),
      );
      await settings.setFolderView(true);
      await settings.addWebDavServer(
        const WebDavServer(
          id: 'webdav.router',
          name: 'OpenWrt WebDAV',
          url: 'http://192.168.8.1:6008/disk1_part1/ONE',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaLibraryPage(
            settings: settings,
            scanner: const _FakeMediaScanner(items: []),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
      expect(find.text('OpenWrt WebDAV'), findsOneWidget);
      expect(find.text('WEBDAV'), findsNothing);
    });

    test('persists indexSubfolders and fetchRemoteThumbnails toggles', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettings.fromPrefs(
        prefs,
        initialScripts: _sampleScripts(),
      );

      await settings.addWebDavServer(
        const WebDavServer(
          id: 'webdav.lan',
          name: 'LAN Router',
          url: 'http://192.168.8.1:6008/disk1_part1/ONE',
          indexSubfolders: true,
          fetchRemoteThumbnails: true,
        ),
      );

      final reloaded = AppSettings.fromPrefs(
        prefs,
        initialScripts: _sampleScripts(),
      );
      final server = reloaded.getWebDavServer('webdav.lan');
      expect(server, isNotNull);
      expect(server!.indexSubfolders, isTrue);
      expect(server.fetchRemoteThumbnails, isTrue);

      final defaults = WebDavServer.fromJson(const {
        'id': 'webdav.old',
        'name': 'Old',
        'url': 'https://example.com/dav',
      });
      expect(defaults.indexSubfolders, isFalse);
      expect(defaults.fetchRemoteThumbnails, isFalse);
    });
  });

  test('AppSettings tracks playback progress ratio safely', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettings.fromPrefs(
      prefs,
      initialScripts: _sampleScripts(),
    );

    await settings.savePlaybackPosition(
      mediaPath: '/storage/emulated/0/Movies/sample.mp4',
      position: const Duration(seconds: 30),
      duration: const Duration(seconds: 120),
    );
    expect(
      settings.getPlaybackProgress('/storage/emulated/0/Movies/sample.mp4'),
      closeTo(0.25, 0.001),
    );

    await settings.movePlaybackPosition(
      '/storage/emulated/0/Movies/sample.mp4',
      '/storage/emulated/0/Movies/renamed.mp4',
    );
    expect(
      settings.getPlaybackProgress('/storage/emulated/0/Movies/sample.mp4'),
      isNull,
    );
    expect(
      settings.getPlaybackProgress('/storage/emulated/0/Movies/renamed.mp4'),
      closeTo(0.25, 0.001),
    );
  });

  test('AppSettings records recent 30 playback history items without secrets',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettings.fromPrefs(prefs);

    for (var i = 0; i < 35; i++) {
      await settings.recordPlaybackHistory(
        MediaItem(
          path: '/storage/emulated/0/Movies/v$i.mp4',
          name: 'v$i.mp4',
          extension: 'mp4',
          sizeBytes: 1024 * (i + 1),
          modifiedAt: DateTime(2026, 1, 1),
          folderName: 'Movies',
        ),
      );
    }

    expect(settings.playbackHistory.length, AppSettings.maxPlaybackHistory);
    expect(settings.playbackHistory.first.name, 'v34.mp4');
    expect(settings.playbackHistory.last.name, 'v5.mp4');

    // Replaying an older item moves it to the top without duplicating.
    await settings.recordPlaybackHistory(
      MediaItem(
        path: '/storage/emulated/0/Movies/v10.mp4',
        name: 'v10.mp4',
        extension: 'mp4',
        sizeBytes: 1024 * 11,
        modifiedAt: DateTime(2026, 1, 1),
        folderName: 'Movies',
      ),
    );
    expect(settings.playbackHistory.length, AppSettings.maxPlaybackHistory);
    expect(settings.playbackHistory.first.name, 'v10.mp4');

    // Remote WebDAV entry omits headers/passwords and clears by prefix.
    await settings.recordPlaybackHistory(
      MediaItem.fromWebDav(
        url: 'http://nas.local:6008/dav/ep1.mp4',
        name: 'ep1.mp4',
        sizeBytes: 2048,
        modifiedAt: DateTime(2026, 1, 2),
        folderName: 'dav',
        httpHeaders: const {'Authorization': 'Basic c2VjcmV0'},
        webdavServerId: 'dav1',
      ),
    );
    final raw = prefs.getString('playback_history_json') ?? '';
    expect(raw.contains('c2VjcmV0'), isFalse);
    expect(raw.contains('Authorization'), isFalse);

    final reloaded = AppSettings.fromPrefs(prefs);
    expect(reloaded.playbackHistory.first.name, 'ep1.mp4');

    await reloaded.clearPlaybackPositionsByPrefix('http://nas.local:6008/dav/');
    expect(
      reloaded.playbackHistory.any((e) => e.name == 'ep1.mp4'),
      isFalse,
    );

    await reloaded.removePlaybackHistoryEntry(
      '/storage/emulated/0/Movies/v10.mp4',
    );
    expect(
      reloaded.playbackHistory.any((e) => e.name == 'v10.mp4'),
      isFalse,
    );

    await reloaded.clearPlaybackHistory();
    expect(reloaded.playbackHistory, isEmpty);
  });

  test('AppSettings custom decode parameters stay defaulted until enabled',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = AppSettings.fromPrefs(prefs);

    expect(settings.customDecodeParamsEnabled, isFalse);
    await settings.setDecodeCorrectPts(false);
    await settings.setDecodeAudioOutput('opensles');
    await settings.setDecodeVideoSync('display-resample');
    await settings.setDecodeFramedrop('no');
    await settings.setDecodeAutoSyncRecovery(false);

    // Master switch off => effective getters stick to built-in defaults.
    expect(settings.effectiveCorrectPts, isTrue);
    expect(settings.effectiveAudioOutput, 'audiotrack,opensles');
    expect(settings.effectiveVideoSync, 'audio');
    expect(settings.effectiveFramedrop, 'vo');
    expect(settings.effectiveAutoSyncRecovery, isTrue);

    // Master switch on => user values take effect and persist.
    await settings.setCustomDecodeParamsEnabled(true);
    final reloaded = AppSettings.fromPrefs(prefs);
    expect(reloaded.customDecodeParamsEnabled, isTrue);
    expect(reloaded.effectiveCorrectPts, isFalse);
    expect(reloaded.effectiveAudioOutput, 'opensles');
    expect(reloaded.effectiveVideoSync, 'display-resample');
    expect(reloaded.effectiveFramedrop, 'no');
    expect(reloaded.effectiveAutoSyncRecovery, isFalse);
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
