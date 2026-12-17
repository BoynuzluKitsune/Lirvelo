import 'package:flutter/foundation.dart';

/// Privacy-safe in-memory diagnostic ring buffer for bug reports, paired with
/// debug-only console logging so release builds never leak paths or metadata
/// to device logcat.
class AppLogger {
  AppLogger._();

  static const int _maxEntries = 12;
  static final List<String> _recentErrors = <String>[];

  static final RegExp _uriPathPattern = RegExp(
    r'''file://[^\r\n"']+''',
    caseSensitive: false,
  );
  static final RegExp _unixPathPattern = RegExp(
    r'''/(?:storage|data|sdcard|mnt|emulated|Users|home|tmp|var)/[^\r\n"']+''',
    caseSensitive: false,
  );
  static final RegExp _windowsPathPattern = RegExp(
    r'''[A-Za-z]:[\\/][^\r\n"']+''',
  );
  static final RegExp _whitespacePattern = RegExp(r'\s+');

  /// Strips filesystem paths, URIs, and newlines so diagnostic lines contain
  /// zero personal data, song titles, or local directory structures.
  static String sanitizeDiagnosticLine(String raw) {
    final firstLine = raw.split(RegExp(r'[\r\n]+')).first.trim();
    final scrubbed = firstLine
        .replaceAll(_uriPathPattern, '<path>')
        .replaceAll(_unixPathPattern, '<path>')
        .replaceAll(_windowsPathPattern, '<path>')
        .replaceAll(_whitespacePattern, ' ')
        .trim();
    if (scrubbed.length <= 120) return scrubbed;
    return '${scrubbed.substring(0, 117)}...';
  }

  static void recordDiagnostic(String tag, String message, [Object? error]) {
    final base = sanitizeDiagnosticLine('[$tag] $message');
    if (base.isEmpty) return;
    final clean = error != null
        ? sanitizeDiagnosticLine('$base (${error.runtimeType})')
        : base;
    if (clean.isEmpty) return;
    if (_recentErrors.length >= _maxEntries) {
      _recentErrors.removeAt(0);
    }
    _recentErrors.add(clean);
  }

  static List<String> recentDiagnosticErrors({int maxEntries = 5}) {
    if (_recentErrors.isEmpty || maxEntries <= 0) return const [];
    final start = _recentErrors.length > maxEntries
        ? _recentErrors.length - maxEntries
        : 0;
    return List.unmodifiable(_recentErrors.sublist(start));
  }

  @visibleForTesting
  static void clearDiagnostics() {
    _recentErrors.clear();
  }
}

/// Debug-only logger so release builds never leak user file paths,
/// library metadata, or raw exception stack traces to device logs.
void appLog(
  String tag,
  String message, [
  Object? error,
  StackTrace? stackTrace,
]) {
  final lower = message.toLowerCase();
  if (error != null ||
      lower.contains('fail') ||
      lower.contains('error') ||
      lower.contains('exception')) {
    AppLogger.recordDiagnostic(tag, message, error);
  }

  if (!kDebugMode) return;
  if (error != null && stackTrace != null) {
    debugPrint('[$tag] $message: $error\n$stackTrace');
  } else if (error != null) {
    debugPrint('[$tag] $message: $error');
  } else {
    debugPrint('[$tag] $message');
  }
}
