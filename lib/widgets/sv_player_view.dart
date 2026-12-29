import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../models/hwdec_mode.dart';
import '../models/media_item.dart';
import '../scripts/demo_overlay_script.dart';
import '../services/app_settings.dart';
import '../services/device_control_service.dart';
import '../services/script_io_service.dart';
import '../services/thumbnail_service.dart';
import '../services/webdav_service.dart';
import 'floating_pill.dart';
import 'sv_menu_sheet.dart';

/// Reusable video player widget supporting both inline (embedded in library)
/// and fullscreen landscape playback without tearing down the player instance.
class SvPlayerView extends StatefulWidget {
  const SvPlayerView({
    super.key,
    required this.mediaItem,
    required this.settings,
    required this.isFullscreen,
    required this.onToggleFullscreen,
    required this.onClose,
    this.onOpenHistory,
    this.onAspectRatioChanged,
    this.onPrevious,
    this.onNext,
    this.onCompleted,
    this.inlineMode = false,
  });

  final MediaItem mediaItem;
  final AppSettings settings;
  final bool isFullscreen;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onClose;
  final VoidCallback? onOpenHistory;
  final ValueChanged<double>? onAspectRatioChanged;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback? onCompleted;
  final bool inlineMode;

  @override
  State<SvPlayerView> createState() => SvPlayerViewState();
}

class SvPlayerViewState extends State<SvPlayerView>
    with WidgetsBindingObserver {
  static const Set<String> _allowedSiblingExtensions = {
    'xml',
    'json',
    'ass',
    'ssa',
    'srt',
    'vtt',
    'lrc',
  };
  static const int _maxSiblingFileBytes = 8 * 1024 * 1024; // 8 MB.

  final Set<Factory<OneSequenceGestureRecognizer>> _webGestureRecognizers = {
    Factory<OneSequenceGestureRecognizer>(() => EagerGestureRecognizer()),
  };

  late final Player _player;
  late final VideoController _controller;
  late final WebViewController _webViewController;

  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final List<File> _tempSubtitleFiles = [];
  static const int _hwHealthyChecksToStop = 5;

  Timer? _syncTimer;
  Timer? _saveProgressTimer;
  Timer? _batteryTimer;
  Timer? _thumbnailTimer;
  Timer? _hwHealthTimer;
  DateTime? _lastSeekTime;
  int _hwDesyncStrikes = 0;
  int _hwHealthyChecks = 0;
  bool _noCorrectPtsForActiveMedia = false;
  bool _swFallbackForActiveMedia = false;
  bool _manualDesyncHintShown = false;
  bool _thumbnailCaptured = false;

  bool _webReady = false;
  bool _jsOverlayEnabled = true;
  bool _controlsVisible = true;
  bool _playing = false;
  bool _isPortrait = true;
  bool _appInForeground = true;
  bool _resumedApplied = false;
  int _loadGeneration = 0;
  int _hostLoadGeneration = 0;
  Duration? _pendingResumePosition;
  final ValueNotifier<Duration> _positionNotifier =
      ValueNotifier<Duration>(Duration.zero);
  final ValueNotifier<double?> _dragPositionNotifier =
      ValueNotifier<double?>(null);
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _rate = 1.0;

  late HwdecMode _hwdecMode;
  String _hwdecCurrent = '';
  String _currentAo = '';
  String _videoCodec = '';
  String _audioCodec = '';
  int? _videoWidth;
  int? _videoHeight;
  double _volume = 0.5;
  double _brightness = 0.5;
  int _batteryLevel = -1;
  bool _batteryCharging = false;
  List<SubtitleTrack> _subtitleTracks = const [];
  SubtitleTrack _currentSubtitleTrack = SubtitleTrack.auto();
  List<AudioTrack> _audioTracks = const [];
  AudioTrack _currentAudioTrack = AudioTrack.auto();
  late String _activePath;

  @override
  void initState() {
    super.initState();
    _activePath = widget.mediaItem.path;
    _hwdecMode = widget.settings.hwdecMode;
    _jsOverlayEnabled = widget.settings.jsOverlayEnabled;
    _pendingResumePosition = widget.settings.getPlaybackPosition(_activePath);

    _player = Player(
      configuration: const PlayerConfiguration(
        logLevel: MPVLogLevel.error,
      ),
    );
    _controller = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: _hwdecMode != HwdecMode.software,
        hwdec: _hwdecMode.mpvValue,
      ),
    );

    _initDeviceState();
    WidgetsBinding.instance.addObserver(this);
    _initWebView();
    _bindPlayerStreams();
    _openMedia(widget.mediaItem);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appInForeground = state == AppLifecycleState.resumed;
    if (!_appInForeground) {
      _persistPlaybackProgress();
    } else if (_jsOverlayEnabled) {
      _refreshBatteryState();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isPortrait = MediaQuery.orientationOf(context) == Orientation.portrait;
  }

  /// Updates the active media path in-place after a file rename so playback
  /// continues without reloading or saving progress back to the deleted path.
  void updateRenamedPath(String oldPath, String newPath) {
    if (_activePath == oldPath) {
      _activePath = newPath;
    }
  }

  @override
  void didUpdateWidget(covariant SvPlayerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mediaItem.path != widget.mediaItem.path) {
      if (_activePath != widget.mediaItem.path) {
        _switchToMedia(_activePath, widget.mediaItem);
      }
    } else if (oldWidget.isFullscreen != widget.isFullscreen) {
      _pushStateToJs();
    }
  }

  void _cleanupTempSubtitles() {
    for (final file in _tempSubtitleFiles) {
      file.delete().ignore();
    }
    _tempSubtitleFiles.clear();
  }

  Future<void> _switchToMedia(String previousPath, MediaItem nextItem) async {
    final gen = ++_loadGeneration;
    final prevPos = _player.state.position;
    final prevDur = _player.state.duration;
    FloatingPill.dismiss();
    _cleanupTempSubtitles();

    _activePath = nextItem.path;
    _resumedApplied = false;
    _hwDesyncStrikes = 0;
    _hwHealthyChecks = 0;
    _noCorrectPtsForActiveMedia = false;
    _swFallbackForActiveMedia = false;
    _manualDesyncHintShown = false;
    _pendingResumePosition = widget.settings.getPlaybackPosition(_activePath);
    _thumbnailTimer?.cancel();
    _thumbnailCaptured = false;

    if (mounted) {
      setState(() {
        _position = Duration.zero;
        _duration = Duration.zero;
        _videoWidth = null;
        _videoHeight = null;
        _hwdecCurrent = '';
        _currentAo = '';
        _videoCodec = '';
        _audioCodec = '';
        _subtitleTracks = const [];
        _currentSubtitleTrack = SubtitleTrack.auto();
        _audioTracks = const [];
        _currentAudioTrack = AudioTrack.auto();
        _controlsVisible = true;
      });
    }

    await widget.settings.savePlaybackPosition(
      mediaPath: previousPath,
      position: prevPos,
      duration: prevDur,
    );
    if (!mounted || gen != _loadGeneration) return;
    await _openMedia(nextItem, generation: gen);
    if (!mounted || gen != _loadGeneration) return;
    if (_jsOverlayEnabled) {
      await _loadOverlayHost();
    }
  }

  Future<void> _initDeviceState() async {
    final vol = await DeviceControlService.getVolume();
    final bright = await DeviceControlService.getBrightness();
    final battery = await DeviceControlService.getBatteryInfo();
    if (!mounted) return;
    _volume = vol;
    _brightness = bright;
    _batteryLevel = battery.level;
    _batteryCharging = battery.isCharging;
    _pushStateToJs();
  }

  Future<void> _refreshBatteryState() async {
    final battery = await DeviceControlService.getBatteryInfo();
    if (!mounted) return;
    _batteryLevel = battery.level;
    _batteryCharging = battery.isCharging;
    _pushStateToJs();
  }

  Future<void> _persistPlaybackProgress() async {
    await widget.settings.savePlaybackPosition(
      mediaPath: _activePath,
      position: _player.state.position,
      duration: _player.state.duration,
    );
  }

  Future<void> _maybeApplyResume(Duration duration) async {
    if (_resumedApplied || duration.inMilliseconds <= 0) return;
    final resumeAt = _pendingResumePosition;
    if (resumeAt == null) {
      _resumedApplied = true;
      return;
    }
    final gen = _loadGeneration;
    final targetPath = _activePath;
    _resumedApplied = true;
    _pendingResumePosition = null;
    if (resumeAt.inMilliseconds < duration.inMilliseconds - 4000) {
      await _player.seek(resumeAt);
      _startHwHealthMonitor(afterSeek: true);
      if (!mounted || gen != _loadGeneration || _activePath != targetPath) {
        return;
      }
      FloatingPill.show(
        context,
        'Resumed from ${_formatDuration(resumeAt)}',
        duration: const Duration(seconds: 4),
        actionLabel: 'Restart',
        onAction: () {
          widget.settings.clearPlaybackPosition(targetPath);
          if (mounted && _activePath == targetPath) {
            _player.seek(Duration.zero);
            _startHwHealthMonitor(afterSeek: true);
          }
        },
      );
    }
  }

  void _initWebView() {
    _webViewController = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0x00000000))
      ..addJavaScriptChannel(
        'SVPlayerBridge',
        onMessageReceived: _handleJsMessage,
      );
    if (_jsOverlayEnabled) {
      _loadOverlayHost();
    }
  }

  Future<void> _loadOverlayHost() async {
    final loadId = ++_hostLoadGeneration;
    _webReady = false;
    final html = await loadOverlayHostHtml();
    if (!mounted || loadId != _hostLoadGeneration || !_jsOverlayEnabled) return;
    await _webViewController.loadHtmlString(html);
  }

  void _emitAspectRatioIfReady() {
    final w = _videoWidth;
    final h = _videoHeight;
    if (w != null && h != null && w > 0 && h > 0) {
      widget.onAspectRatioChanged?.call(w / h);
    }
  }

  void _scheduleFallbackThumbnailCapture() {
    if (_thumbnailCaptured) return;
    final item = widget.mediaItem;
    final targetPath = _activePath;
    final fingerprint = item.isRemote
        ? ThumbnailService.remoteCacheKey(
            url: targetPath,
            sizeBytes: item.sizeBytes,
            modifiedAt: item.modifiedAt,
          )
        : null;
    final cacheKey = fingerprint ?? targetPath;
    if (ThumbnailService.instance.getCached(cacheKey) != null) {
      _thumbnailCaptured = true;
      return;
    }
    _thumbnailTimer?.cancel();
    _thumbnailTimer = Timer(const Duration(milliseconds: 1500), () async {
      if (!mounted || _activePath != targetPath || _thumbnailCaptured) return;
      if (!_player.state.playing) return;
      try {
        final shot = await _player.screenshot(format: 'image/jpeg');
        if (shot != null && shot.isNotEmpty && mounted && _activePath == targetPath) {
          _thumbnailCaptured = true;
          await ThumbnailService.instance.save(
            targetPath,
            shot,
            fingerprint: fingerprint,
          );
        }
      } catch (_) {
        // Ignore unsupported screenshot states silently.
      }
    });
  }

  void _bindPlayerStreams() {
    _subscriptions.add(
      _player.stream.error.listen((error) {
        debugPrint('[SVPlayer mpv error] $error');
        if (!mounted) return;
        FloatingPill.show(
          context,
          'Playback error: $error',
          duration: const Duration(seconds: 4),
        );
      }),
    );
    _subscriptions.add(
      _player.stream.log.listen((log) {
        if (log.level == 'error' || log.level == 'fatal') {
          debugPrint('[mpv ${log.level}] ${log.prefix}: ${log.text}');
        }
      }),
    );
    _subscriptions.add(
      _player.stream.completed.listen((completed) {
        if (!mounted || !completed) return;
        widget.settings.clearPlaybackPosition(_activePath);
        widget.onCompleted?.call();
      }),
    );
    _subscriptions.add(
      _player.stream.playing.listen((playing) {
        if (!mounted) return;
        setState(() => _playing = playing);
        if (playing) {
          _scheduleFallbackThumbnailCapture();
        } else {
          _persistPlaybackProgress();
        }
        _pushStateToJs();
      }),
    );
    _subscriptions.add(
      _player.stream.position.listen((position) {
        if (!mounted) return;
        // Ignore tiny backwards PTS oscillations (< 400ms) during active
        // playback so the displayed second and slider do not flicker.
        final deltaMs = position.inMilliseconds - _position.inMilliseconds;
        if (_playing && deltaMs < 0 && deltaMs > -400) {
          return;
        }
        _position = position;
        if (!_controlsVisible || _dragPositionNotifier.value != null) {
          return;
        }
        final prev = _positionNotifier.value;
        if (position.inSeconds != prev.inSeconds ||
            (position.inMilliseconds - prev.inMilliseconds).abs() >= 250) {
          _positionNotifier.value = position;
        }
      }),
    );
    _subscriptions.add(
      _player.stream.duration.listen((duration) {
        if (!mounted) return;
        setState(() => _duration = duration);
        _maybeApplyResume(duration);
        _pushStateToJs();
      }),
    );
    _subscriptions.add(
      _player.stream.rate.listen((rate) {
        if (!mounted) return;
        setState(() => _rate = rate);
        _pushStateToJs();
      }),
    );
    _subscriptions.add(
      _player.stream.width.listen((w) {
        if (!mounted) return;
        _videoWidth = w;
        _emitAspectRatioIfReady();
      }),
    );
    _subscriptions.add(
      _player.stream.height.listen((h) {
        if (!mounted) return;
        _videoHeight = h;
        _emitAspectRatioIfReady();
      }),
    );
    _subscriptions.add(
      _player.stream.tracks.listen((tracks) {
        if (!mounted) return;
        final subs = tracks.subtitle
            .where((t) => t.id != 'auto' && t.id != 'no')
            .toList();
        final audios = tracks.audio
            .where((t) => t.id != 'auto' && t.id != 'no')
            .toList();
        setState(() {
          _subtitleTracks = subs;
          _audioTracks = audios;
        });
      }),
    );
    _subscriptions.add(
      _player.stream.track.listen((track) {
        if (!mounted) return;
        setState(() {
          _currentSubtitleTrack = track.subtitle;
          _currentAudioTrack = track.audio;
        });
      }),
    );

    final platform = _player.platform;
    if (platform is NativePlayer) {
      platform.observeProperty('hwdec-current', (value) async {
        if (!mounted) return;
        setState(() => _hwdecCurrent = value);
        _pushStateToJs();
      });
      platform.observeProperty('current-ao', (value) async {
        if (!mounted) return;
        setState(() => _currentAo = value);
      });
      platform.observeProperty('video-codec', (value) async {
        if (!mounted) return;
        setState(() => _videoCodec = value);
        _pushStateToJs();
      });
      platform.observeProperty('audio-codec', (value) async {
        if (!mounted) return;
        setState(() => _audioCodec = value);
        _pushStateToJs();
      });
    }

    _syncTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (_appInForeground && _playing && _jsOverlayEnabled && _webReady) {
        _pushStateToJs();
      }
    });
    _saveProgressTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_appInForeground && _player.state.playing) {
        _persistPlaybackProgress();
      }
    });
    _batteryTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_appInForeground && _jsOverlayEnabled) {
        _refreshBatteryState();
      }
    });
    _startHwHealthMonitor();
  }

  void _stopHwHealthMonitor() {
    _hwHealthTimer?.cancel();
    _hwHealthTimer = null;
  }

  void _startHwHealthMonitor({bool afterSeek = false}) {
    _stopHwHealthMonitor();
    if (!widget.settings.effectiveAutoSyncRecovery ||
        _swFallbackForActiveMedia ||
        _hwdecMode == HwdecMode.software ||
        (_noCorrectPtsForActiveMedia && _manualDesyncHintShown)) {
      return;
    }
    _hwDesyncStrikes = 0;
    _hwHealthyChecks = 0;
    if (afterSeek) {
      _lastSeekTime = DateTime.now();
    }
    _hwHealthTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) {
      _checkHwdecSyncHealth();
    });
  }

  Future<void> _checkHwdecSyncHealth() async {
    final plat = _player.platform;
    if (!mounted ||
        !_appInForeground ||
        !_playing ||
        _swFallbackForActiveMedia ||
        _hwdecMode == HwdecMode.software ||
        plat is! NativePlayer) {
      return;
    }
    if (_position.inSeconds < 1) return;
    if (_lastSeekTime != null &&
        DateTime.now().difference(_lastSeekTime!).inMilliseconds < 1500) {
      return;
    }

    try {
      final vals = await Future.wait([
        plat.getProperty('hwdec-current'),
        plat.getProperty('avsync'),
        plat.getProperty('container-fps'),
        plat.getProperty('estimated-vf-fps'),
      ]);
      if (!mounted || _swFallbackForActiveMedia) return;
      final hwCurrent = vals[0].trim();
      if (!HwdecMode.isHardwareActive(hwCurrent)) {
        _hwDesyncStrikes = 0;
        _hwHealthyChecks++;
        if (_hwHealthyChecks >= _hwHealthyChecksToStop) {
          _stopHwHealthMonitor();
        }
        return;
      }

      final avsync = double.tryParse(vals[1]);
      final cfps = double.tryParse(vals[2]);
      final vfps = double.tryParse(vals[3]);
      if (avsync == null || !avsync.isFinite) return;

      final absSync = avsync.abs();
      // At speeds up to 2x, check both A/V sync drift and dropped decode FPS.
      // Above 2x, fast-forward can legitimately exceed GPU/SoC display rate, so
      // check sustained A/V sync drift only.
      final fpsDropped = _rate <= 2.0 &&
          cfps != null &&
          vfps != null &&
          cfps.isFinite &&
          vfps.isFinite &&
          cfps >= 15 &&
          vfps > 0 &&
          vfps < cfps * 0.72;
      final severeDesync = _rate <= 2.0
          ? (absSync > 0.4 && (fpsDropped || absSync > 1.0))
          : (absSync > 0.6);

      if (!severeDesync) {
        _hwDesyncStrikes = 0;
        _hwHealthyChecks++;
        if (_hwHealthyChecks >= _hwHealthyChecksToStop) {
          // Confirmed healthy playback: stop polling until next seek/video.
          _stopHwHealthMonitor();
        }
        return;
      }

      _hwHealthyChecks = 0;
      _hwDesyncStrikes++;
      if (_hwDesyncStrikes < 2) return;
      _hwDesyncStrikes = 0;

      // Stage 1: Fix non-monotonic B-frame PTS ordering emitted by MediaCodec
      // while keeping full hardware decoding (low CPU, full framerate).
      if (!_noCorrectPtsForActiveMedia) {
        _noCorrectPtsForActiveMedia = true;
        await plat.setProperty('correct-pts', 'no');
        final pos = _player.state.position;
        if (pos.inSeconds > 0) {
          await _player.seek(pos);
        }
        _lastSeekTime = DateTime.now();
        if (!mounted) return;
        setState(() {});
        FloatingPill.show(
          context,
          'HW timing adjusted (correct-pts=no)',
          duration: const Duration(seconds: 3),
        );
        return;
      }

      // Stage 2: If HW still desyncs even with correct-pts=no, fall back to SW
      // (in Auto mode at <= 2x) or advise switching modes (when manually locked).
      if (_hwdecMode == HwdecMode.autoSafe && _rate <= 2.0) {
        _swFallbackForActiveMedia = true;
        await plat.setProperty('correct-pts', 'yes');
        await plat.setProperty('hwdec', HwdecMode.software.mpvValue);
        _stopHwHealthMonitor();
        if (!mounted) return;
        FloatingPill.show(
          context,
          'Switched to SW decoding (hwdec=no)',
          duration: const Duration(seconds: 3),
        );
      } else if (!_manualDesyncHintShown) {
        _manualDesyncHintShown = true;
        _stopHwHealthMonitor();
        FloatingPill.show(
          context,
          'HW desync persists. Switch to Auto or SW.',
          duration: const Duration(seconds: 3),
        );
      }
    } catch (_) {
      // Ignore transient property-read failures during state transitions.
    }
  }

  Future<void> _openMedia(MediaItem item, {int? generation}) async {
    final gen = generation ?? _loadGeneration;
    final platform = _player.platform;
    if (platform is NativePlayer) {
      final useCorrectPts = widget.settings.effectiveCorrectPts;
      _noCorrectPtsForActiveMedia = !useCorrectPts;
      // Prefer AudioTrack over deprecated OpenSL ES (which media_kit defaults to
      // on Android) for tighter A/V clock sync on high-bitrate hwdec streams.
      await platform.setProperty('ao', widget.settings.effectiveAudioOutput);
      await platform.setProperty('video-sync', widget.settings.effectiveVideoSync);
      await platform.setProperty('framedrop', widget.settings.effectiveFramedrop);
      await platform.setProperty('autosync', '30');
      await platform.setProperty(
        'hr-seek-framedrop',
        widget.settings.effectiveHrSeekFramedrop ? 'yes' : 'no',
      );
      await platform.setProperty('cache-on-disk', 'no');
      await platform.setProperty(
        'correct-pts',
        useCorrectPts ? 'yes' : 'no',
      );
      await platform.setProperty(
        'hwdec',
        _swFallbackForActiveMedia ? HwdecMode.software.mpvValue : _hwdecMode.mpvValue,
      );
      // Android libmpv (mbedtls) does not ship with a system CA bundle path,
      // so forcing tls-verify=yes fails even on valid public HTTPS certificates.
      await platform.setProperty('tls-verify', 'no');
      if (item.isRemote) {
        final headerList = item.httpHeaders.entries
            .map((e) => '${e.key}: ${e.value}')
            .join(',');
        await platform.setProperty('http-header-fields', headerList);
        await platform.setProperty('sub-auto', 'no');
        await platform.setProperty('sub-file-paths', '');
        await platform.setProperty(
          'user-agent',
          'SVPlayer/1.1 (Android; libmpv)',
        );
      } else {
        await platform.setProperty('http-header-fields', '');
        await platform.setProperty('sub-auto', 'fuzzy');
        await platform.setProperty('sub-file-paths', p.dirname(item.path));
      }
    }
    if (!mounted || gen != _loadGeneration || _activePath != item.path) return;
    debugPrint(
      '[SVPlayer] opening ${item.isRemote ? "remote" : "local"}: ${item.path} '
      '(headers=${item.httpHeaders.keys.toList()})',
    );
    await _player.open(
      Media(
        item.path,
        httpHeaders: item.httpHeaders.isEmpty ? null : item.httpHeaders,
      ),
    );
    _startHwHealthMonitor();
  }

  Future<void> _switchHwdecMode(HwdecMode mode) async {
    final useCorrectPts = widget.settings.effectiveCorrectPts;
    _hwDesyncStrikes = 0;
    _noCorrectPtsForActiveMedia = !useCorrectPts;
    _swFallbackForActiveMedia = false;
    _manualDesyncHintShown = false;
    setState(() => _hwdecMode = mode);
    await widget.settings.setHwdecMode(mode);
    final platform = _player.platform;
    if (platform is NativePlayer) {
      await platform.setProperty('correct-pts', useCorrectPts ? 'yes' : 'no');
      await platform.setProperty('hwdec', mode.mpvValue);
    }
    _startHwHealthMonitor();
    if (!mounted) return;
    FloatingPill.show(
      context,
      'Decoding mode: ${mode.label}',
      duration: const Duration(seconds: 2),
    );
  }

  String _subtitleTrackLabel(SubtitleTrack track) {
    final parts = <String>[];
    if (track.title != null && track.title!.trim().isNotEmpty) {
      parts.add(track.title!.trim());
    }
    if (track.language != null && track.language!.trim().isNotEmpty) {
      parts.add(track.language!.trim().toUpperCase());
    }
    if (parts.isEmpty) {
      return 'Track ${track.id}';
    }
    return parts.join(' - ');
  }

  Future<void> _loadExternalSubtitle() async {
    try {
      final picked = await ScriptIoService.pickLocalScriptFile();
      if (!mounted || picked == null) return;
      if (picked.content.trim().isEmpty) {
        FloatingPill.show(context, 'Selected subtitle file is empty');
        return;
      }

      final safeName = picked.fileName.replaceAll(RegExp(r'[^\w.\-]'), '_');
      final tempFile = File(
        p.join(
          Directory.systemTemp.path,
          'sv_sub_${DateTime.now().microsecondsSinceEpoch}_$safeName',
        ),
      );
      await tempFile.writeAsString(picked.content);
      _tempSubtitleFiles.add(tempFile);

      await _player.setSubtitleTrack(
        SubtitleTrack.uri(
          tempFile.path,
          title: picked.fileName,
        ),
      );
      if (!mounted) return;
      FloatingPill.show(context, 'Subtitle: ${picked.fileName}');
    } catch (e) {
      if (!mounted) return;
      FloatingPill.show(context, 'Subtitle load failed: $e');
    }
  }

  String _audioTrackLabel(AudioTrack track) {
    final parts = <String>[];
    if (track.title != null && track.title!.trim().isNotEmpty) {
      parts.add(track.title!.trim());
    }
    if (track.language != null && track.language!.trim().isNotEmpty) {
      parts.add(track.language!.trim().toUpperCase());
    }
    if (parts.isEmpty) {
      return 'Audio ${track.id}';
    }
    return parts.join(' - ');
  }

  Future<void> _showAudioTracksSheet() async {
    await showSvMenuSheet<void>(
      context: context,
      title: 'Audio Tracks',
      subtitle: _audioTracks.isEmpty
          ? 'No embedded audio tracks detected'
          : '${_audioTracks.length} track${_audioTracks.length == 1 ? '' : 's'} detected',
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SvMenuItemTile(
            icon: Icons.volume_off_outlined,
            title: 'Mute / Off',
            selected: _currentAudioTrack.id == 'no',
            onTap: () {
              _player.setAudioTrack(AudioTrack.no());
              Navigator.of(sheetContext).pop();
            },
          ),
          if (_audioTracks.isNotEmpty) const SvMenuDivider(),
          ..._audioTracks.map((track) {
            final selected = _currentAudioTrack.id == track.id;
            final metaParts = <String>[
              if (track.codec != null && track.codec!.isNotEmpty)
                track.codec!.toUpperCase(),
              if (track.channels != null && track.channels!.isNotEmpty)
                track.channels!,
              if (track.channelscount != null && track.channelscount! > 0)
                '${track.channelscount}ch',
              if (track.samplerate != null && track.samplerate! > 0)
                '${(track.samplerate! / 1000).toStringAsFixed(1)} kHz',
              'ID ${track.id}',
            ];
            return SvMenuItemTile(
              icon: Icons.audiotrack_rounded,
              title: _audioTrackLabel(track),
              subtitle: metaParts.join(' - '),
              selected: selected,
              onTap: () {
                _player.setAudioTrack(track);
                Navigator.of(sheetContext).pop();
              },
            );
          }),
        ],
      ),
    );
  }

  Future<void> _showDecodingModeSheet() async {
    await showSvMenuSheet<void>(
      context: context,
      title: 'Decoding Mode',
      subtitle: 'Current: ${HwdecMode.formatCurrent(_hwdecCurrent)}',
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: HwdecMode.values.map((mode) {
          return SvMenuItemTile(
            icon: Icons.memory_rounded,
            title: mode.label,
            subtitle: mode.description,
            selected: _hwdecMode == mode,
            onTap: () {
              Navigator.of(sheetContext).pop();
              _switchHwdecMode(mode);
            },
          );
        }).toList(),
      ),
    );
  }

  Future<void> _showSubtitlesSheet() async {
    await showSvMenuSheet<void>(
      context: context,
      title: 'Subtitles',
      subtitle: _subtitleTracks.isEmpty
          ? 'Auto-matching same-folder subtitles (sub-auto=fuzzy)'
          : '${_subtitleTracks.length} track${_subtitleTracks.length == 1 ? '' : 's'} detected',
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SvMenuItemTile(
            icon: Icons.subtitles_off_outlined,
            title: 'Off',
            selected: _currentSubtitleTrack.id == 'no',
            onTap: () {
              _player.setSubtitleTrack(SubtitleTrack.no());
              Navigator.of(sheetContext).pop();
            },
          ),
          if (_subtitleTracks.isNotEmpty) const SvMenuDivider(),
          ..._subtitleTracks.map((track) {
            final selected = _currentSubtitleTrack.id == track.id;
            final subtitleMeta = <String>[
              if (track.codec != null && track.codec!.isNotEmpty)
                track.codec!.toUpperCase(),
              'ID ${track.id}',
            ].join(' - ');
            return SvMenuItemTile(
              icon: Icons.closed_caption_outlined,
              title: _subtitleTrackLabel(track),
              subtitle: subtitleMeta,
              selected: selected,
              onTap: () {
                _player.setSubtitleTrack(track);
                Navigator.of(sheetContext).pop();
              },
            );
          }),
          const SvMenuDivider(),
          SvMenuItemTile(
            icon: Icons.file_open_outlined,
            title: 'Load External Subtitle...',
            subtitle: 'Supports ASS, SSA, SRT, VTT',
            selected: false,
            onTap: () async {
              Navigator.of(sheetContext).pop();
              await _loadExternalSubtitle();
            },
          ),
        ],
      ),
    );
  }

  Future<void> _showJsScriptsSheet() async {
    await showSvMenuSheet<void>(
      context: context,
      title: 'JS Scripts',
      subtitle: 'Toggle overlay layer or individual scripts',
      builder: (_) => StatefulBuilder(
        builder: (_, setSheetState) => ListenableBuilder(
          listenable: widget.settings,
          builder: (_, _) {
            final scripts = widget.settings.installedScripts;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SvMenuSwitchTile(
                  icon: Icons.layers_outlined,
                  title: 'JS Overlay Layer',
                  subtitle: _jsOverlayEnabled
                      ? 'Active over video'
                      : 'Hidden (all scripts paused)',
                  value: _jsOverlayEnabled,
                  onChanged: (value) {
                    setState(() {
                      _jsOverlayEnabled = value;
                      if (!value) {
                        _webReady = false;
                        _hostLoadGeneration++;
                      }
                    });
                    setSheetState(() {});
                    widget.settings.setJsOverlayEnabled(value);
                    if (value) {
                      _loadOverlayHost();
                    }
                  },
                ),
                const SvMenuDivider(),
                if (scripts.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'No JS scripts installed.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFF94A3B8)),
                    ),
                  )
                else
                  ...scripts.map((script) {
                    final enabled = widget.settings.isScriptEnabled(script.id);
                    return SvMenuSwitchTile(
                      icon: Icons.javascript_rounded,
                      title: script.name,
                      subtitle: script.description,
                      value: enabled,
                      onChanged: (value) async {
                        await widget.settings.setScriptEnabled(
                          script.id,
                          value,
                        );
                        if (!mounted) return;
                        if (_jsOverlayEnabled) {
                          await _loadOverlayHost();
                        }
                      },
                    );
                  }),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _safeRunJs(String code) async {
    if (!mounted) return;
    try {
      await _webViewController.runJavaScript(code);
    } catch (_) {
      // Ignore WebView teardown or script runtime errors here.
    }
  }

  Future<void> _injectEnabledScripts(int loadId) async {
    if (!mounted || loadId != _hostLoadGeneration || !_jsOverlayEnabled) return;
    final snapshot = jsonEncode(widget.settings.scriptStorageSnapshot);
    await _safeRunJs(
      'window.__svplayerHydrateStorage && window.__svplayerHydrateStorage($snapshot);',
    );
    for (final script in widget.settings.enabledScripts) {
      if (!mounted || loadId != _hostLoadGeneration || !_jsOverlayEnabled) {
        return;
      }
      try {
        await _webViewController.runJavaScript(
          widget.settings.getScriptSource(script),
        );
      } catch (e) {
        if (!mounted) return;
        FloatingPill.show(
          context,
          'Script error (${script.name}): $e',
          duration: const Duration(seconds: 3),
        );
      }
    }
  }

  Future<void> _handleJsMessage(JavaScriptMessage message) async {
    if (!mounted) return;
    Map<String, dynamic> data;
    try {
      final decoded = jsonDecode(message.message);
      if (decoded is! Map<String, dynamic>) return;
      data = decoded;
    } catch (_) {
      return;
    }

    final action = data['action'] as String?;
    switch (action) {
      case 'ready':
        if (!_jsOverlayEnabled) return;
        final loadId = _hostLoadGeneration;
        _webReady = true;
        await _initDeviceState();
        if (!mounted || loadId != _hostLoadGeneration || !_jsOverlayEnabled) {
          return;
        }
        await _injectEnabledScripts(loadId);
        _pushStateToJs();
      case 'syncDevice':
        await _initDeviceState();
      case 'setVolume':
        final raw = (data['value'] as num?)?.toDouble();
        if (raw != null && raw.isFinite) {
          _volume = await DeviceControlService.setVolume(raw);
        }
      case 'setBrightness':
        final raw = (data['value'] as num?)?.toDouble();
        if (raw != null && raw.isFinite) {
          _brightness = await DeviceControlService.setBrightness(raw);
        }
      case 'toggleControls':
        if (mounted) {
          setState(() {
            _controlsVisible = !_controlsVisible;
            if (_controlsVisible) {
              _position = _player.state.position;
              _positionNotifier.value = _position;
            }
          });
        }
        _pushStateToJs();
      case 'toggleFullscreen':
        widget.onToggleFullscreen();
      case 'storageSet':
        final key = data['key'] as String?;
        if (key != null && key.isNotEmpty) {
          await widget.settings.setScriptStorageValue(key, data['value']);
        }
      case 'play':
        await _player.play();
      case 'pause':
        await _player.pause();
      case 'togglePlay':
        await _player.playOrPause();
      case 'seek':
        final rawSeconds = (data['seconds'] as num?)?.toDouble();
        if (rawSeconds == null || !rawSeconds.isFinite) return;
        final maxSec = _player.state.duration.inMilliseconds / 1000.0;
        final clampedSec = maxSec > 0
            ? rawSeconds.clamp(0.0, maxSec)
            : (rawSeconds < 0 ? 0.0 : rawSeconds);
        await _player.seek(Duration(milliseconds: (clampedSec * 1000).round()));
        _startHwHealthMonitor(afterSeek: true);
      case 'setSpeed':
        final rawRate = (data['rate'] as num?)?.toDouble();
        if (rawRate == null || !rawRate.isFinite) return;
        final clamped = rawRate.clamp(0.25, 8.0);
        if (mounted) {
          setState(() => _rate = clamped);
        }
        await _player.setRate(clamped);
        _pushStateToJs();
      case 'pickTextFile':
        final callId = data['callId']?.toString();
        if (callId == null) return;
        try {
          final picked = await ScriptIoService.pickLocalScriptFile();
          final result = picked == null
              ? null
              : {
                  'fileName': picked.fileName,
                  'content': picked.content,
                };
          await _resolveJsCall(callId, true, result);
        } catch (e) {
          await _resolveJsCall(callId, false, '$e');
        }
      case 'readSibling':
        final callId = data['callId']?.toString();
        if (callId == null) return;
        final exts = (data['extensions'] as List<dynamic>?)
                ?.map((e) => e.toString().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), ''))
                .where((e) => _allowedSiblingExtensions.contains(e))
                .toList() ??
            const ['xml', 'json'];
        final sibling = await _findSiblingTextFile(exts);
        await _resolveJsCall(callId, true, sibling);
      case 'saveSibling':
        final callId = data['callId']?.toString();
        if (callId == null) return;
        final ext = ((data['extension'] as String?) ?? 'xml')
            .toLowerCase()
            .replaceAll(RegExp(r'[^a-z0-9]'), '');
        final content = (data['content'] as String?) ?? '';
        final savedResult = await _saveSiblingTextFile(ext, content);
        await _resolveJsCall(callId, true, savedResult);
      case 'httpGet':
        final callId = data['callId']?.toString();
        if (callId == null) return;
        final url = (data['url'] as String?) ?? '';
        final rawHeaders = data['headers'];
        final headers = <String, String>{};
        if (rawHeaders is Map) {
          rawHeaders.forEach((k, v) {
            headers[k.toString()] = v.toString();
          });
        }
        final response = await ScriptIoService.httpGet(url, headers: headers);
        await _resolveJsCall(callId, true, response.toJson());
    }
  }

  Future<File> _remoteSiblingCacheFile(String mediaUrl, String safeExt) async {
    final cacheRoot = await getApplicationCacheDirectory();
    final dir = Directory(p.join(cacheRoot.path, 'sv_remote_danmaku'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final encoded = base64Url
        .encode(utf8.encode(mediaUrl))
        .replaceAll('=', '');
    final key = encoded.length > 120
        ? '${encoded.substring(0, 60)}_${encoded.hashCode.toRadixString(16)}_${mediaUrl.length}'
        : encoded;
    return File(p.join(dir.path, '$key.$safeExt'));
  }

  String? _remoteSiblingUrl(String mediaUrl, String safeExt) {
    final uri = Uri.tryParse(mediaUrl);
    if (uri == null || uri.pathSegments.isEmpty) return null;
    final segs = List<String>.from(uri.pathSegments);
    final last = segs.last;
    final dot = last.lastIndexOf('.');
    final stem = dot > 0 ? last.substring(0, dot) : last;
    segs[segs.length - 1] = '$stem.$safeExt';
    return uri.replace(pathSegments: segs).toString();
  }

  Future<Map<String, String>?> _findSiblingTextFile(
    List<String> extensions,
  ) async {
    try {
      if (widget.mediaItem.isRemote) {
        // 1. Check app-private cache for previously downloaded danmaku.
        for (final ext in extensions) {
          final safeExt =
              ext.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
          if (!_allowedSiblingExtensions.contains(safeExt)) continue;
          final cached = await _remoteSiblingCacheFile(_activePath, safeExt);
          if (await cached.exists()) {
            final len = await cached.length();
            if (len > 0 && len <= _maxSiblingFileBytes) {
              final content = await cached.readAsString();
              if (content.trim().isNotEmpty) {
                return {
                  'fileName': '${p.basenameWithoutExtension(widget.mediaItem.name)}.$safeExt',
                  'content': content,
                };
              }
            }
          }
        }
        // 2. Try loading sibling file directly from the WebDAV server.
        for (final ext in extensions) {
          final safeExt =
              ext.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
          if (!_allowedSiblingExtensions.contains(safeExt)) continue;
          final url = _remoteSiblingUrl(_activePath, safeExt);
          if (url == null) continue;
          final content = await WebDavService.readTextFile(
            url: url,
            headers: widget.mediaItem.httpHeaders,
            allowSelfSigned: widget.mediaItem.allowSelfSignedTls,
            maxBytes: _maxSiblingFileBytes,
          );
          if (content != null && content.trim().isNotEmpty) {
            return {
              'fileName': '${p.basenameWithoutExtension(widget.mediaItem.name)}.$safeExt',
              'content': content,
            };
          }
        }
        return null;
      }

      final dir = p.dirname(_activePath);
      final stem = p.basenameWithoutExtension(_activePath);
      final activeLower = p.normalize(_activePath).toLowerCase();
      for (final ext in extensions) {
        final safeExt = ext.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
        if (!_allowedSiblingExtensions.contains(safeExt)) continue;
        final candidatePath = p.join(dir, '$stem.$safeExt');
        if (p.normalize(candidatePath).toLowerCase() == activeLower) continue;
        final candidate = File(candidatePath);
        if (!await candidate.exists()) continue;
        final len = await candidate.length();
        if (len <= 0 || len > _maxSiblingFileBytes) continue;
        final content = await candidate.readAsString();
        if (content.trim().isNotEmpty) {
          return {
            'fileName': p.basename(candidate.path),
            'content': content,
          };
        }
      }
    } catch (_) {
      // Ignore permission or encoding errors for optional sibling lookup.
    }
    return null;
  }

  Future<Map<String, dynamic>> _saveSiblingTextFile(
    String extension,
    String content,
  ) async {
    try {
      final safeExt = extension.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      if (!_allowedSiblingExtensions.contains(safeExt)) {
        return {
          'saved': false,
          'error': 'Unsupported sibling extension: .$safeExt',
        };
      }
      if (content.trim().isEmpty) {
        return {'saved': false, 'error': 'Empty content'};
      }
      if (utf8.encode(content).length > _maxSiblingFileBytes) {
        return {'saved': false, 'error': 'Content exceeds maximum size limit'};
      }
      if (widget.mediaItem.isRemote) {
        final cacheFile = await _remoteSiblingCacheFile(_activePath, safeExt);
        await cacheFile.writeAsString(content);
        final displayStem = p.basenameWithoutExtension(widget.mediaItem.name);
        return {
          'saved': true,
          'fileName': '$displayStem.$safeExt (cached)',
          'path': cacheFile.path,
        };
      }
      final dir = p.dirname(_activePath);
      final stem = p.basenameWithoutExtension(_activePath);
      final outPath = p.join(dir, '$stem.$safeExt');
      if (p.normalize(outPath).toLowerCase() ==
          p.normalize(_activePath).toLowerCase()) {
        return {'saved': false, 'error': 'Refusing to overwrite active media file'};
      }
      final file = File(outPath);
      await file.writeAsString(content);
      return {
        'saved': true,
        'fileName': p.basename(outPath),
        'path': outPath,
      };
    } catch (e) {
      return {
        'saved': false,
        'error': '$e',
      };
    }
  }

  Future<void> _resolveJsCall(String callId, bool ok, Object? data) async {
    if (!mounted || !_webReady || !_jsOverlayEnabled) return;
    final idJson = jsonEncode(callId);
    final dataJson = jsonEncode(data);
    await _safeRunJs(
      'window.__svplayerResolveCall && window.__svplayerResolveCall($idJson, $ok, $dataJson);',
    );
  }

  void _pushStateToJs() {
    if (!_webReady || !_jsOverlayEnabled || !mounted) return;
    final livePosition = _player.state.position;
    final liveDuration = _player.state.duration;
    final liveRate = _player.state.rate;
    final livePlaying = _player.state.playing;
    final payload = jsonEncode({
      'position': livePosition.inMilliseconds / 1000.0,
      'duration': liveDuration.inMilliseconds / 1000.0,
      'rate': liveRate,
      'playing': livePlaying,
      'hwdecCurrent': _hwdecCurrent,
      'videoCodec': _videoCodec,
      'audioCodec': _audioCodec,
      'title': widget.mediaItem.name,
      'volume': _volume,
      'brightness': _brightness,
      'batteryLevel': _batteryLevel,
      'batteryCharging': _batteryCharging,
      'controlsVisible': _controlsVisible,
      'isFullscreen': widget.isFullscreen,
      'isPortrait': _isPortrait,
    });
    _safeRunJs(
      'window.__svplayerReceiveState && window.__svplayerReceiveState($payload);',
    );
  }

  String _formatDuration(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    if (h > 0) {
      return '${h.toString().padLeft(2, '0')}:$mm:$ss';
    }
    return '$mm:$ss';
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _positionNotifier.dispose();
    _dragPositionNotifier.dispose();
    _syncTimer?.cancel();
    _saveProgressTimer?.cancel();
    _batteryTimer?.cancel();
    _thumbnailTimer?.cancel();
    _hwHealthTimer?.cancel();
    _persistPlaybackProgress();
    for (final sub in _subscriptions) {
      sub.cancel();
    }
    _player.dispose();
    _cleanupTempSubtitles();
    FloatingPill.dismiss();
    DeviceControlService.resetBrightness();
    super.dispose();
  }

  Widget _buildWebViewOverlay() {
    if (Platform.isAndroid) {
      return WebViewWidget.fromPlatformCreationParams(
        params: AndroidWebViewWidgetCreationParams(
          controller: _webViewController.platform,
          displayWithHybridComposition: true,
          gestureRecognizers: _webGestureRecognizers,
        ),
      );
    }

    return WebViewWidget(
      controller: _webViewController,
      gestureRecognizers: _webGestureRecognizers,
    );
  }

  String _formatDecodeParams() {
    final parts = <String>[];
    final codecParts = <String>[
      if (_videoCodec.trim().isNotEmpty) _videoCodec.trim(),
      if (_audioCodec.trim().isNotEmpty) _audioCodec.trim(),
    ];
    if (codecParts.isNotEmpty) {
      parts.add(codecParts.join('/'));
    }
    if (_currentAo.trim().isNotEmpty) {
      parts.add(_currentAo.trim());
    }
    parts.add(_noCorrectPtsForActiveMedia ? 'no-pts' : 'pts');
    return parts.join(' · ');
  }

  Widget _buildDecodeParamsBadge() {
    final text = _formatDecodeParams();
    final isAdjusted = _noCorrectPtsForActiveMedia;
    return Flexible(
      child: Align(
        alignment: Alignment.centerRight,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: isAdjusted
                ? const Color(0xFF1E90FF).withValues(alpha: 0.26)
                : Colors.white12,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: isAdjusted
                  ? const Color(0xFF1E90FF).withValues(alpha: 0.55)
                  : Colors.white24,
              width: 0.6,
            ),
          ),
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isAdjusted ? const Color(0xFF93C5FD) : Colors.white70,
              fontSize: 10,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hwActive = HwdecMode.isHardwareActive(_hwdecCurrent);
    final durationMs = _duration.inMilliseconds.toDouble();

    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              setState(() {
                _controlsVisible = !_controlsVisible;
                if (_controlsVisible) {
                  _position = _player.state.position;
                  _positionNotifier.value = _position;
                }
              });
              _pushStateToJs();
            },
            child: Video(
              controller: _controller,
              controls: NoVideoControls,
            ),
          ),

          if (_jsOverlayEnabled)
            Positioned.fill(
              child: _buildWebViewOverlay(),
            ),

          if (_controlsVisible)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 48,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.black54, Colors.transparent],
                  ),
                ),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'History',
                      icon: const Icon(Icons.history, color: Colors.white),
                      onPressed: widget.onOpenHistory,
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Audio tracks',
                      icon: Icon(
                        _currentAudioTrack.id == 'no'
                            ? Icons.volume_off_outlined
                            : Icons.audiotrack_outlined,
                        color: _currentAudioTrack.id != 'no' &&
                                _audioTracks.length > 1
                            ? const Color(0xFF1E90FF)
                            : Colors.white,
                      ),
                      onPressed: _showAudioTracksSheet,
                    ),
                    IconButton(
                      tooltip: 'Subtitles',
                      icon: Icon(
                        _currentSubtitleTrack.id == 'no'
                            ? Icons.subtitles_off_outlined
                            : Icons.subtitles_outlined,
                        color: _currentSubtitleTrack.id != 'no' &&
                                _subtitleTracks.isNotEmpty
                            ? const Color(0xFF1E90FF)
                            : Colors.white,
                      ),
                      onPressed: _showSubtitlesSheet,
                    ),
                    IconButton(
                      tooltip: 'JS Scripts',
                      iconSize: 34,
                      icon: _JsStatusIcon(enabled: _jsOverlayEnabled),
                      onPressed: _showJsScriptsSheet,
                    ),
                    IconButton(
                      tooltip: 'Decoding mode',
                      icon: const Icon(Icons.memory, color: Colors.white),
                      onPressed: _showDecodingModeSheet,
                    ),
                  ],
                ),
              ),
            ),

          if (_controlsVisible)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: EdgeInsets.fromLTRB(
                  12,
                  widget.inlineMode && !widget.isFullscreen ? 8 : 16,
                  12,
                  widget.inlineMode && !widget.isFullscreen ? 4 : 10,
                ),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Colors.black87, Colors.transparent],
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.mediaItem.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: hwActive
                                ? Colors.green.withValues(alpha: 0.35)
                                : Colors.orange.withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            HwdecMode.formatCurrent(_hwdecCurrent),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                            ),
                          ),
                        ),
                      ],
                    ),
                    SizedBox(
                      height: widget.inlineMode && !widget.isFullscreen ? 26 : 34,
                      child: RepaintBoundary(
                        child: ValueListenableBuilder<double?>(
                          valueListenable: _dragPositionNotifier,
                          builder: (_, dragMs, _) {
                            return ValueListenableBuilder<Duration>(
                              valueListenable: _positionNotifier,
                              builder: (_, pos, _) {
                                final liveMs = pos.inMilliseconds
                                    .toDouble()
                                    .clamp(0.0, durationMs > 0 ? durationMs : 1.0);
                                return Slider(
                                  value: durationMs > 0
                                      ? (dragMs ?? liveMs).clamp(0.0, durationMs)
                                      : 0,
                                  max: durationMs > 0 ? durationMs : 1,
                                  onChangeStart: durationMs > 0
                                      ? (value) =>
                                          _dragPositionNotifier.value = value
                                      : null,
                                  onChanged: durationMs > 0
                                      ? (value) =>
                                          _dragPositionNotifier.value = value
                                      : null,
                                  onChangeEnd: durationMs > 0
                                      ? (value) {
                                          final target = Duration(
                                            milliseconds: value.round(),
                                          );
                                          _position = target;
                                          _positionNotifier.value = target;
                                          _dragPositionNotifier.value = null;
                                          _player.seek(target);
                                          _startHwHealthMonitor(
                                            afterSeek: true,
                                          );
                                        }
                                      : null,
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        if (widget.onPrevious != null)
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: 'Previous video',
                            onPressed: widget.onPrevious,
                            icon: const Icon(
                              Icons.skip_previous,
                              color: Colors.white,
                            ),
                          ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: _player.playOrPause,
                          icon: Icon(
                            _playing ? Icons.pause : Icons.play_arrow,
                            color: Colors.white,
                          ),
                        ),
                        if (widget.onNext != null)
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: 'Next video',
                            onPressed: widget.onNext,
                            icon: const Icon(
                              Icons.skip_next,
                              color: Colors.white,
                            ),
                          ),
                        RepaintBoundary(
                          child: ValueListenableBuilder<double?>(
                            valueListenable: _dragPositionNotifier,
                            builder: (_, dragMs, _) {
                              return ValueListenableBuilder<Duration>(
                                valueListenable: _positionNotifier,
                                builder: (_, pos, _) {
                                  final shown = dragMs != null
                                      ? Duration(milliseconds: dragMs.round())
                                      : pos;
                                  return Text(
                                    '${_formatDuration(shown)} / ${_formatDuration(_duration)}',
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12,
                                      fontFeatures: [FontFeature.tabularFigures()],
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              _buildDecodeParamsBadge(),
                              const SizedBox(width: 8),
                              Text(
                                '${_rate.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}x',
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: widget.isFullscreen
                              ? 'Exit fullscreen'
                              : 'Fullscreen',
                          onPressed: widget.onToggleFullscreen,
                          icon: Icon(
                            widget.isFullscreen
                                ? Icons.fullscreen_exit
                                : Icons.fullscreen,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _JsStatusIcon extends StatelessWidget {
  const _JsStatusIcon({required this.enabled});

  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final iconColor = enabled ? const Color(0xFF1E90FF) : Colors.white60;
    final jsIcon = Icon(Icons.javascript, size: 34, color: iconColor);
    if (enabled) return jsIcon;

    return CustomPaint(
      foregroundPainter: const _DiagonalSlashPainter(color: Colors.white60),
      child: jsIcon,
    );
  }
}

class _DiagonalSlashPainter extends CustomPainter {
  const _DiagonalSlashPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final start = Offset(size.width * 0.2, size.height * 0.22);
    final end = Offset(size.width * 0.8, size.height * 0.78);

    // Subtle dark backing stroke for clean contrast over bright video frames.
    final haloPaint = Paint()
      ..color = Colors.black54
      ..strokeWidth = 4.0
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(start, end, haloPaint);

    final slashPaint = Paint()
      ..color = color
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(start, end, slashPaint);
  }

  @override
  bool shouldRepaint(covariant _DiagonalSlashPainter oldDelegate) =>
      oldDelegate.color != color;
}
