import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:locker/services/video_thumbnail_generator.dart';

Uint8List _solidFrame(int r, int g, int b) {
  final image = img.Image(width: 64, height: 64);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  final encoded = img.encodeJpg(image);
  return Uint8List.fromList(encoded);
}

void main() {
  final blackFrame = _solidFrame(0, 0, 0);
  final brightFrame = _solidFrame(120, 180, 240);

  test('candidate positions start at 10 percent and progress later', () {
    expect(
      videoThumbnailCandidatePositionsMs(10000),
      [1000, 2500, 5000, 7500],
    );
    expect(
      videoThumbnailCandidatePositionsMs(null),
      [0, 1000, 3000, 5000],
    );
    expect(videoThumbnailCandidatePositionsMs(0), [0, 1000, 3000, 5000]);
  });

  test('native positions compensate for plugin platform unit mismatch', () {
    expect(
      nativeVideoThumbnailPosition(1000, platform: TargetPlatform.android),
      1000000,
    );
    expect(
      nativeVideoThumbnailPosition(1000, platform: TargetPlatform.iOS),
      1,
    );
    expect(
      nativeVideoThumbnailPosition(2500, platform: TargetPlatform.macOS),
      3,
    );
  });

  test('detects mostly black frames but keeps dark detailed scenes', () {
    expect(isMostlyBlackVideoFrame(blackFrame), isTrue);
    expect(isMostlyBlackVideoFrame(brightFrame), isFalse);
    expect(
      isMostlyBlackVideoFrame(Uint8List.fromList(const [1, 2, 3])),
      isFalse,
      reason: 'undecodable bytes are left to the widget error fallback',
    );
  });

  test('retries later positions when the first extracted frame is black',
      () async {
    final calls = <int>[];
    final result = await pickVideoThumbnailFrame(
      path: '/tmp/clip.mp4',
      readDurationMs: (_) async => 10000,
      extractFrameAtMs: (_, positionMs) async {
        calls.add(positionMs);
        return calls.length == 1 ? blackFrame : brightFrame;
      },
    );

    expect(calls, [1000, 2500]);
    expect(result, brightFrame);
  });

  test('returns null rather than a black frame when all candidates are black',
      () async {
    final calls = <int>[];
    final result = await pickVideoThumbnailFrame(
      path: '/tmp/clip.mp4',
      readDurationMs: (_) async => 10000,
      extractFrameAtMs: (_, positionMs) async {
        calls.add(positionMs);
        return blackFrame;
      },
    );

    expect(result, isNull);
    expect(calls, [1000, 2500, 5000, 7500]);
  });

  test('falls back to fixed positions when duration lookup fails', () async {
    final calls = <int>[];
    final result = await pickVideoThumbnailFrame(
      path: '/tmp/clip.mp4',
      readDurationMs: (_) async => throw StateError('unsupported'),
      extractFrameAtMs: (_, positionMs) async {
        calls.add(positionMs);
        return positionMs == 1000 ? brightFrame : blackFrame;
      },
    );

    expect(calls, [0, 1000]);
    expect(result, brightFrame);
  });
}
