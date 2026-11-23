import 'dart:async';
import 'dart:io';

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path/path.dart' as p;

/// Display-optimized JPEG for app storage (new memory + GPS import).
/// Gallery / camera originals on the device are never modified.
class MemoryImageDisplayOptimize {
  MemoryImageDisplayOptimize._();

  /// Longest edge; phone fullscreen does not need multi‑MP masters.
  static const int maxEdgePx = 2048;
  /// ~80% JPEG quality (~20% quality reduction vs typical camera masters).
  static const int jpegQuality = 80;

  static const String logTag = '[ImageCompress]';
  static const Duration compressTimeout = Duration(seconds: 20);

  static String _fmtBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  static void _log(String message) {
    // print() so release builds always show these lines.
    print('$logTag $message');
  }

  /// Writes a resized JPEG to [destPath]. Returns false on failure (caller may copy).
  /// [source] is a short label for logs, e.g. `AddMemory` or `MediaGps`.
  static Future<bool> writeOptimizedJpeg({
    required String sourcePath,
    required String destPath,
    String source = 'Memory',
  }) async {
    final name = p.basename(sourcePath);
    var beforeBytes = 0;
    try {
      final src = File(sourcePath);
      if (!await src.exists()) {
        _log('[$source] failed — source missing file=$name');
        return false;
      }

      beforeBytes = await src.length();
      _log(
        '[$source] before=${_fmtBytes(beforeBytes)} ($beforeBytes bytes) '
        'file=$name',
      );

      final destDir = Directory(p.dirname(destPath));
      if (!await destDir.exists()) {
        await destDir.create(recursive: true);
      }
      if (await File(destPath).exists()) {
        await File(destPath).delete();
      }

      // Compress to temp first — writing straight into app docs can hang on
      // some Android devices and never reach the "after" log.
      final tmpPath = p.join(
        Directory.systemTemp.path,
        'spacetime_img_${DateTime.now().millisecondsSinceEpoch}.jpg',
      );

      XFile? out;
      try {
        out = await FlutterImageCompress.compressAndGetFile(
          sourcePath,
          tmpPath,
          minWidth: maxEdgePx,
          minHeight: maxEdgePx,
          quality: jpegQuality,
          format: CompressFormat.jpeg,
          keepExif: false,
        ).timeout(compressTimeout);
      } on TimeoutException {
        _log(
          '[$source] failed — compress timed out after '
          '${compressTimeout.inSeconds}s file=$name '
          'before=${_fmtBytes(beforeBytes)}',
        );
        try {
          await File(tmpPath).delete();
        } catch (_) {}
        return false;
      }

      if (out == null) {
        _log(
          '[$source] failed — compress returned null file=$name '
          'before=${_fmtBytes(beforeBytes)}',
        );
        return false;
      }

      final compressed = File(out.path);
      if (!await compressed.exists() || await compressed.length() == 0) {
        _log(
          '[$source] failed — empty output file=$name '
          'before=${_fmtBytes(beforeBytes)}',
        );
        return false;
      }

      await compressed.copy(destPath);
      if (p.normalize(out.path) != p.normalize(destPath)) {
        try {
          await compressed.delete();
        } catch (_) {}
      }

      if (!await File(destPath).exists()) {
        _log(
          '[$source] failed — dest missing file=$name '
          'before=${_fmtBytes(beforeBytes)}',
        );
        return false;
      }

      final afterBytes = await File(destPath).length();
      final saved = beforeBytes - afterBytes;
      final pct = beforeBytes > 0
          ? ((saved / beforeBytes) * 100).toStringAsFixed(1)
          : '0';
      _log(
        '[$source] after=${_fmtBytes(afterBytes)} ($afterBytes bytes) '
        'saved=${_fmtBytes(saved)} ($pct%) '
        'q=$jpegQuality maxEdge=$maxEdgePx '
        'out=${p.basename(destPath)}',
      );
      return true;
    } catch (e, st) {
      _log(
        '[$source] failed file=$name '
        'before=${_fmtBytes(beforeBytes)} ($beforeBytes bytes): $e\n$st',
      );
      return false;
    }
  }

  /// Log a plain-copy fallback so both flows always show before + after.
  static Future<void> logCopyFallback({
    required String sourcePath,
    required String destPath,
    required String source,
    int? beforeBytes,
  }) async {
    try {
      final before = beforeBytes ??
          (await File(sourcePath).exists()
              ? await File(sourcePath).length()
              : 0);
      final after =
          await File(destPath).exists() ? await File(destPath).length() : 0;
      _log(
        '[$source] after=${_fmtBytes(after)} ($after bytes) '
        'fallback=copy (compress skipped/failed) '
        'before=${_fmtBytes(before)} ($before bytes) '
        'out=${p.basename(destPath)}',
      );
    } catch (e) {
      _log('[$source] fallback log failed: $e');
    }
  }
}
