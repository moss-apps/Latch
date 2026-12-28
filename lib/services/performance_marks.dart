import 'package:flutter/foundation.dart';

/// Opt-in timing marks for on-device perceived-speed measurements.
///
/// Enabled only when built with `--dart-define=LATCH_TIMING=true`. Emits event
/// names and integer millisecond durations only; never credentials, keys,
/// filenames, or other vault content.
class PerformanceMarks {
  PerformanceMarks._();

  static const bool enabled = bool.fromEnvironment('LATCH_TIMING');

  static final Stopwatch _screen = Stopwatch();
  static final Stopwatch _submission = Stopwatch();
  static final Stopwatch _auth = Stopwatch();
  static final Stopwatch _result = Stopwatch();
  static final Stopwatch _vault = Stopwatch();

  static void _log(String event, int millis) {
    if (!enabled) return;
    debugPrint('[Latch][timing] $event=${millis}ms');
  }

  static void _emitWatch(String event, Stopwatch watch) {
    if (!enabled) return;
    _log(event, watch.elapsedMilliseconds);
  }

  static void unlockScreenInit() {
    if (!enabled) return;
    _screen
      ..reset()
      ..start();
  }

  static void unlockScreenReadyFrame() =>
      _emitWatch('unlock_screen.ready_frame', _screen);

  static void unlockSubmitted() {
    if (!enabled) return;
    _submission
      ..reset()
      ..start();
    _auth
      ..reset()
      ..start();
  }

  static void unlockFeedbackFrame() =>
      _emitWatch('unlock.feedback_frame', _submission);

  static void unlockAuthReturned() {
    if (!enabled) return;
    _emitWatch('unlock.auth', _auth);
    _result
      ..reset()
      ..start();
  }

  static void unlockResultFrame() => _emitWatch('unlock.result_frame', _result);

  static void unlockStage(String stage, int millis) =>
      _log('unlock.$stage', millis);

  static void pbkdf2SelfCheck(bool ok) {
    if (!enabled) return;
    debugPrint(
      '[Latch][timing] pbkdf2.native_self_check=${ok ? 'pass' : 'fail'}',
    );
  }

  static void unlockSucceeded() {
    if (!enabled) return;
    _vault
      ..reset()
      ..start();
  }

  static void vaultFirstFrame() =>
      _emitWatch('unlock.to_vault_frame', _submission);

  static void vaultListingFrame() {
    if (!enabled) return;
    _emitWatch('vault.listing_after_auth', _vault);
    _emitWatch('unlock.to_vault', _submission);
  }

  static void vaultIndexInitialized(int millis) =>
      _log('vault.index_init', millis);

  static void vaultFilesLoaded(int millis) => _log('vault.load_files', millis);
}
