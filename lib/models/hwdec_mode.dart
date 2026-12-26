/// Decoding mode mapped to libmpv's `hwdec` property.
enum HwdecMode {
  autoSafe(
    'auto-safe',
    'Auto (Prefer HW)',
    'Uses hardware decoding when supported, falls back to software safely',
  ),
  mediacodec(
    'mediacodec',
    'Hardware (MediaCodec)',
    'Lowest power usage; some rare codecs may fail',
  ),
  mediacodecCopy(
    'mediacodec-copy',
    'Hardware Copy (Copy)',
    'Balances performance and compatibility for filters or glitches',
  ),
  software(
    'no',
    'Software (CPU)',
    'Best compatibility; high bitrate videos may use more battery',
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
