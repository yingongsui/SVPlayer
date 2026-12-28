/// Decoding mode mapped to libmpv's `hwdec` property.
enum HwdecMode {
  autoSafe(
    'auto-safe',
    'Auto (Prefer HW)',
    'HW decode when supported; falls back to SW safely.',
  ),
  mediacodec(
    'mediacodec',
    'Hardware (MediaCodec)',
    'Lowest power; rare codecs may fail to decode.',
  ),
  mediacodecCopy(
    'mediacodec-copy',
    'Hardware Copy (Copy)',
    'HW + CPU copy; better filter and sync compatibility.',
  ),
  software(
    'no',
    'Software (CPU)',
    'Best compatibility; higher CPU and battery use.',
  );

  const HwdecMode(this.mpvValue, this.label, this.description);

  final String mpvValue;
  final String label;
  final String description;

  static HwdecMode fromMpvValue(String? value) {
    for (final mode in HwdecMode.values) {
      if (mode.mpvValue == value) {
        return mode;
      }
    }
    return HwdecMode.autoSafe;
  }

  /// Formats libmpv's runtime `hwdec-current` property for display.
  static String formatCurrent(String? hwdecCurrent) {
    final trimmed = hwdecCurrent?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == 'no') {
      return 'SW';
    }
    return 'HW ($trimmed)';
  }

  static bool isHardwareActive(String? hwdecCurrent) {
    final trimmed = hwdecCurrent?.trim() ?? '';
    return trimmed.isNotEmpty && trimmed != 'no';
  }
}
