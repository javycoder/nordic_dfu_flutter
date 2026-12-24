import 'dart:typed_data';

/// Pluggable ZIP archive extractor abstraction for Nordic DFU `.zip` packages.
///
/// By default, `nordic_dfu_flutter` uses its built-in pure Dart extractor
/// (`DartZipArchiveExtractor`). Supply a custom implementation to delegate
/// extraction to a platform-native unzip plugin if desired.
abstract class DfuArchiveExtractor {
  /// Extracts all regular files from a ZIP archive located at [zipFilePath].
  ///
  /// Returns a map from normalized forward-slash relative path to file bytes.
  Future<Map<String, Uint8List>> extractFromFile(String zipFilePath);

  /// Extracts all regular files from in-memory [zipBytes].
  ///
  /// Returns a map from normalized forward-slash relative path to file bytes.
  Future<Map<String, Uint8List>> extractFromBytes(Uint8List zipBytes);
}
