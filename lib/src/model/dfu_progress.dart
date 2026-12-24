/// Snapshot of firmware upload progress for the active DFU part.
class DfuProgress {
  /// Creates a [DfuProgress] snapshot.
  const DfuProgress({
    required this.percent,
    required this.fraction,
    required this.speedBytesPerSecond,
    required this.averageSpeedBytesPerSecond,
    required this.currentPart,
    required this.totalParts,
    required this.bytesSent,
    required this.totalBytes,
  });

  /// Upload progress percentage in the range `0..100` for the current part.
  final int percent;

  /// Normalized upload progress in the range `0.0..1.0` for the current part.
  final double fraction;

  /// Instantaneous transfer throughput in bytes per second.
  final double speedBytesPerSecond;

  /// Average transfer throughput in bytes per second since upload started.
  final double averageSpeedBytesPerSecond;

  /// 1-based index of the firmware part currently being uploaded.
  final int currentPart;

  /// Total number of firmware parts in the distribution package.
  final int totalParts;

  /// Number of bytes transmitted so far for the current part.
  final int bytesSent;

  /// Total number of bytes in the current firmware part.
  final int totalBytes;

  @override
  String toString() {
    return 'DfuProgress($percent%, part $currentPart/$totalParts, '
        '$bytesSent/$totalBytes B, '
        '${speedBytesPerSecond.toStringAsFixed(0)} B/s)';
  }
}
