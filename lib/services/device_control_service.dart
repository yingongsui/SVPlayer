import 'dart:io';

import 'package:flutter/services.dart';

class BatteryInfo {
  const BatteryInfo({
    required this.level,
    required this.isCharging,
  });

  /// Battery percentage `0..100`, or `-1` when unavailable.
  final int level;
  final bool isCharging;
}

/// Native Android bridge for screen brightness, media volume, and battery status.
class DeviceControlService {
  DeviceControlService._();

  static const MethodChannel _channel = MethodChannel('svplayer/device');

  static Future<BatteryInfo> getBatteryInfo() async {
    if (!Platform.isAndroid) {
      return const BatteryInfo(level: -1, isCharging: false);
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'getBatteryInfo',
      );
      final level = (raw?['level'] as num?)?.toInt() ?? -1;
      final isCharging = (raw?['isCharging'] as bool?) ?? false;
      return BatteryInfo(level: level, isCharging: isCharging);
    } catch (_) {
      return const BatteryInfo(level: -1, isCharging: false);
    }
  }

  static double _safeClamp(num? value, double fallback, double min, double max) {
    final d = value?.toDouble();
    if (d == null || !d.isFinite) return fallback;
    return d.clamp(min, max).toDouble();
  }

  static Future<double> getVolume() async {
    if (!Platform.isAndroid) return 0.5;
    try {
      final value = await _channel.invokeMethod<num>('getVolume');
      return _safeClamp(value, 0.5, 0.0, 1.0);
    } catch (_) {
      return 0.5;
    }
  }

  static Future<double> setVolume(double normalized) async {
    final clamped = _safeClamp(normalized, 0.5, 0.0, 1.0);
    if (!Platform.isAndroid) return clamped;
    try {
      final value = await _channel.invokeMethod<num>(
        'setVolume',
        {'value': clamped},
      );
      return _safeClamp(value, clamped, 0.0, 1.0);
    } catch (_) {
      return clamped;
    }
  }

  static Future<double> getBrightness() async {
    if (!Platform.isAndroid) return 0.5;
    try {
      final value = await _channel.invokeMethod<num>('getBrightness');
      return _safeClamp(value, 0.5, 0.01, 1.0);
    } catch (_) {
      return 0.5;
    }
  }

  static Future<double> setBrightness(double normalized) async {
    final clamped = _safeClamp(normalized, 0.5, 0.01, 1.0);
    if (!Platform.isAndroid) return clamped;
    try {
      final value = await _channel.invokeMethod<num>(
        'setBrightness',
        {'value': clamped},
      );
      return _safeClamp(value, clamped, 0.01, 1.0);
    } catch (_) {
      return clamped;
    }
  }

  static Future<void> resetBrightness() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('resetBrightness');
    } catch (_) {
      // Ignore cleanup errors on unsupported platforms.
    }
  }
}
