import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:video_compress/video_compress.dart';

const int videoThumbnailQuality = 70;

/// Candidate frame positions as fractions of the clip duration. Starting at
/// 10% avoids black fade-ins/first-keyframe artifacts; later positions are
/// only tried when the extracted frame is still almost entirely black.
const List<double> _candidateFractions = [0.10, 0.25, 0.50, 0.75];

/// Positions (milliseconds) to try when the duration is unknown.
const List<int> _unknownDurationPositionsMs = [0, 1000, 3000, 5000];

List<int> videoThumbnailCandidatePositionsMs(int? durationMs) {
  if (durationMs == null || durationMs <= 0) {
    return List<int>.of(_unknownDurationPositionsMs);
  }
  final maxPosition = math.max(0, durationMs - 20);
  final positions = <int>[];
  for (final fraction in _candidateFractions) {
    final position = (durationMs * fraction).round().clamp(0, maxPosition);
    if (!positions.contains(position)) positions.add(position);
  }
  return positions;
}

/// `video_compress` 3.1.4 forwards `position` without normalizing units: the
/// Android plugin passes it straight to `MediaMetadataRetriever` (which expects
/// microseconds) while the Apple plugins treat it as seconds. Convert our
/// internal millisecond positions accordingly so the requested frame is real.
int nativeVideoThumbnailPosition(int positionMs, {TargetPlatform? platform}) {
  final target = platform ?? defaultTargetPlatform;
  switch (target) {
    case TargetPlatform.android:
      return math.min(positionMs * 1000, 0x7fffffff);
    case TargetPlatform.iOS:
    case TargetPlatform.macOS:
      return (positionMs / 1000).round();
    default:
      return positionMs;
  }
}

/// Returns true when a decoded frame has no useful picture content: almost all
/// pixels are near black and there are essentially no bright pixels either.
/// A dark but valid scene (for example a night sky with stars) has highlights
/// and is therefore kept.
bool isMostlyBlackVideoFrame(Uint8List bytes) {
  if (bytes.isEmpty) return true;
  try {
    final frame = img.decodeImage(bytes);
    if (frame == null || frame.width == 0 || frame.height == 0) return false;

    final stepX = math.max(1, frame.width ~/ 32);
    final stepY = math.max(1, frame.height ~/ 32);
    var count = 0;
    var totalLuminance = 0.0;
    var brightPixels = 0;
    for (var y = 0; y < frame.height; y += stepY) {
      for (var x = 0; x < frame.width; x += stepX) {
        final pixel = frame.getPixel(x, y);
        final luminance = pixel.luminanceNormalized * 255.0;
        totalLuminance += luminance;
        if (luminance >= 64.0) brightPixels++;
        count++;
      }
    }
    if (count == 0) return false;
    final mean = totalLuminance / count;
    final brightFraction = brightPixels / count;
    // Even a single sampled highlight (a night-sky star, a distant lamp) keeps
    // a dark frame; only an essentially flat black frame is rejected.
    return mean < 14.0 && brightFraction < 0.0005;
  } catch (_) {
    // Let the image decoder decide; an unreadable frame is replaced later by
    // the widget's placeholder instead of being treated as black.
    return false;
  }
}

typedef VideoDurationReader = Future<int?> Function(String path);
typedef VideoFrameExtractorAt = Future<Uint8List?> Function(
    String path, int positionMs);

/// Extracts a representative, non-black video frame.
///
/// Returns null if no candidate produced a usable frame. Dependencies are
/// injectable so selection/retry behavior can be unit tested without platform
/// channels.
Future<Uint8List?> pickVideoThumbnailFrame({
  required String path,
  VideoDurationReader? readDurationMs,
  VideoFrameExtractorAt? extractFrameAtMs,
  bool Function(Uint8List bytes)? isBlackFrame,
  int quality = videoThumbnailQuality,
}) async {
  int? durationMs;
  try {
    durationMs = await (readDurationMs ?? _readVideoDurationMs)(path);
  } catch (e) {
    debugPrint(
        '[Vault] video duration unavailable, using fallback positions: $e');
  }

  final extract = extractFrameAtMs ??
      (String filePath, int positionMs) => _extractVideoFrame(
            filePath,
            positionMs,
            quality: quality,
          );
  final blackCheck = isBlackFrame ?? isMostlyBlackVideoFrame;

  for (final positionMs in videoThumbnailCandidatePositionsMs(durationMs)) {
    Uint8List? bytes;
    try {
      bytes = await extract(path, positionMs);
    } catch (e) {
      debugPrint(
          '[Vault] video frame extraction failed at ${positionMs}ms: $e');
      continue;
    }
    if (bytes == null || bytes.isEmpty) continue;
    if (blackCheck(bytes)) {
      debugPrint('[Vault] skipping black video frame at ${positionMs}ms');
      continue;
    }
    return bytes;
  }
  return null;
}

Future<int?> _readVideoDurationMs(String path) async {
  final info = await VideoCompress.getMediaInfo(path);
  final duration = info.duration;
  if (duration == null || !duration.isFinite || duration <= 0) return null;
  return duration.round();
}

Future<Uint8List?> _extractVideoFrame(
  String path,
  int positionMs, {
  required int quality,
}) {
  final nativePosition = nativeVideoThumbnailPosition(positionMs);
  return VideoCompress.getByteThumbnail(
    path,
    quality: quality,
    position: nativePosition,
  );
}
