import 'package:flutter/foundation.dart';

import '../models/unlock_configuration.dart';
import '../models/unlock_result.dart';
import 'auth_service.dart';
import 'decoy_service.dart';
import 'encryption_service.dart';
import 'performance_marks.dart';
import 'session_service.dart';

/// Coordinates the complete unlock transaction across authentication, decoy,
/// key, and session services. Only one attempt may run at a time, records at
/// most one failed attempt, and never exposes decoy state to the UI.
class UnlockCoordinator {
  UnlockCoordinator({
    AuthService? authService,
    SessionService? sessionService,
    DecoyService? decoyService,
    EncryptionService? encryptionService,
  })  : _auth = authService ?? AuthService(),
        _session = sessionService ?? SessionService.instance,
        _decoy = decoyService ?? DecoyService.instance,
        _encryption = encryptionService ?? EncryptionService.instance;

  final AuthService _auth;
  final SessionService _session;
  final DecoyService _decoy;
  final EncryptionService _encryption;

  bool _attemptInProgress = false;

  bool get attemptInProgress => _attemptInProgress;

  Future<UnlockConfiguration> loadConfiguration() =>
      _auth.loadUnlockConfiguration();

  Future<UnlockSecurityState> refreshSecurityState() =>
      _auth.getUnlockSecurityState();

  Future<String> getBiometricDisplayName() async {
    try {
      final biometrics = await _auth.getAvailableBiometrics();
      return _auth.getBiometricDisplayName(biometrics);
    } catch (_) {
      return 'Biometric';
    }
  }

  Future<void> get readyToAuthenticate => _session.readyToAuthenticate;

  bool get hasAuthenticated => _session.hasAuthenticated;

  Future<void> retryCleanup() => _session.retryCleanup();

  Future<UnlockResult> unlockWithPin(String pin) {
    return _guarded(
      UnlockMethod.pin,
      () => _unlockWithCredential(pin, UnlockMethod.pin),
    );
  }

  Future<UnlockResult> unlockWithPassword(String password) {
    return _guarded(
      UnlockMethod.password,
      () => _unlockWithCredential(password, UnlockMethod.password),
    );
  }

  Future<UnlockResult> unlockWithBiometric() {
    return _guarded(UnlockMethod.biometric, _unlockWithBiometric);
  }

  Future<UnlockResult> _guarded(
    UnlockMethod method,
    Future<UnlockResult> Function() action,
  ) {
    if (_attemptInProgress) {
      return Future.value(
        UnlockResult(status: UnlockStatus.busy, method: method),
      );
    }
    _attemptInProgress = true;
    return Future.sync(action).whenComplete(() {
      _attemptInProgress = false;
    });
  }

  Future<bool> _waitForCleanup() async {
    try {
      await _session.readyToAuthenticate;
      return true;
    } catch (_) {
      return false;
    }
  }

  bool _isSessionCurrent(int sessionGeneration, int cacheGeneration) {
    return _session.generation == sessionGeneration &&
        _encryption.isCurrentSession(cacheGeneration);
  }

  Future<UnlockResult> _unlockWithCredential(
    String credential,
    UnlockMethod method,
  ) async {
    final stageWatch = PerformanceMarks.enabled ? (Stopwatch()..start()) : null;
    void markStage(String stage) {
      if (stageWatch == null) return;
      PerformanceMarks.unlockStage(stage, stageWatch.elapsedMilliseconds);
      stageWatch.reset();
    }

    if (!await _waitForCleanup()) {
      return UnlockResult(status: UnlockStatus.internalError, method: method);
    }
    markStage('cleanup');

    final sessionGeneration = _session.generation;
    final cacheGeneration = _encryption.cacheGeneration;

    final UnlockSecuritySnapshot snapshot;
    try {
      snapshot = await _auth.getUnlockSecuritySnapshot();
    } catch (_) {
      return UnlockResult(status: UnlockStatus.internalError, method: method);
    }
    markStage('snapshot');

    if (snapshot.state.isLockedOut) {
      return UnlockResult(
        status: UnlockStatus.lockedOut,
        method: method,
        securityState: snapshot.state,
      );
    }

    DecoyCheckResult decoyCheck;
    try {
      decoyCheck = await _decoy.checkIfDecoyCredential(
        credential,
        kdfIterations: snapshot.kdfIterations,
      );
    } catch (_) {
      return UnlockResult(status: UnlockStatus.internalError, method: method);
    }
    markStage('decoy');

    if (decoyCheck.isDecoy) {
      var decoyKeyUnlocked = false;
      try {
        await _encryption.unlockMasterKey(credential, isDecoy: true);
        decoyKeyUnlocked = true;
      } catch (e) {
        debugPrint('Decoy key unlock failed: $e');
      }
      markStage('master_key');

      if (decoyKeyUnlocked) {
        final result = await _commitUnlock(
          isDecoy: true,
          method: method,
          sessionGeneration: sessionGeneration,
          cacheGeneration: cacheGeneration,
        );
        markStage('commit');
        return result;
      }
      // Preserve the existing behavior: a decoy credential whose key cannot
      // be unwrapped falls through to the normal verification path.
    }

    // A wrapped key only unwraps with the right credential, so its Argon2id
    // derivation can overlap credential verification. This removes the
    // sequential PBKDF2 + Argon2id sum from the unlock path without weakening
    // either check. Legacy/plaintext keys must only be wrapped after verify.
    Future<Object?>? wrappedKeyUnlock;
    try {
      if (await _encryption.isMasterKeyWrapped()) {
        wrappedKeyUnlock = _tryUnlockMasterKey(credential);
      }
    } catch (_) {
      return UnlockResult(status: UnlockStatus.internalError, method: method);
    }

    CredentialVerificationOutcome outcome;
    try {
      outcome = method == UnlockMethod.pin
          ? await _auth.verifyPINForUnlock(credential, snapshot)
          : await _auth.verifyPasswordForUnlock(credential, snapshot);
    } catch (_) {
      outcome = CredentialVerificationOutcome.error;
    }
    markStage('verify');

    if (outcome != CredentialVerificationOutcome.matched) {
      if (wrappedKeyUnlock != null) {
        await wrappedKeyUnlock;
        _encryption.discardCachedMasterKey();
      }
      if (outcome == CredentialVerificationOutcome.error) {
        return UnlockResult(status: UnlockStatus.internalError, method: method);
      }
      return _recordFailure(snapshot, method);
    }

    Object? masterKeyError;
    if (wrappedKeyUnlock != null) {
      masterKeyError = await wrappedKeyUnlock;
      markStage('master_key');
    } else {
      try {
        await _encryption.unlockMasterKey(credential);
      } catch (e) {
        masterKeyError = e;
      }
      markStage('master_key');
    }
    if (masterKeyError != null) {
      debugPrint('Master key unlock failed: $masterKeyError');
      return UnlockResult(status: UnlockStatus.internalError, method: method);
    }

    final result = await _commitUnlock(
      isDecoy: false,
      method: method,
      sessionGeneration: sessionGeneration,
      cacheGeneration: cacheGeneration,
    );
    markStage('commit');
    return result;
  }

  Future<Object?> _tryUnlockMasterKey(String credential) async {
    try {
      await _encryption.unlockMasterKey(credential);
      return null;
    } catch (e) {
      return e;
    }
  }

  Future<UnlockResult> _unlockWithBiometric() async {
    const method = UnlockMethod.biometric;
    if (!await _waitForCleanup()) {
      return const UnlockResult(
          status: UnlockStatus.internalError, method: method);
    }

    final sessionGeneration = _session.generation;
    final cacheGeneration = _encryption.cacheGeneration;

    final UnlockSecuritySnapshot snapshot;
    try {
      snapshot = await _auth.getUnlockSecuritySnapshot();
    } catch (_) {
      return const UnlockResult(
          status: UnlockStatus.internalError, method: method);
    }

    if (snapshot.state.isLockedOut) {
      return UnlockResult(
        status: UnlockStatus.lockedOut,
        method: method,
        securityState: snapshot.state,
      );
    }

    final BiometricAuthenticationResult biometricResult;
    try {
      biometricResult = await _auth.performBiometricAuthentication();
    } catch (_) {
      return const UnlockResult(
          status: UnlockStatus.biometricUnavailable, method: method);
    }

    if (!biometricResult.isSuccess) {
      switch (biometricResult.status) {
        case BiometricAuthenticationStatus.canceled:
          return const UnlockResult(
              status: UnlockStatus.biometricCanceled, method: method);
        case BiometricAuthenticationStatus.unavailable:
          return const UnlockResult(
              status: UnlockStatus.biometricUnavailable, method: method);
        case BiometricAuthenticationStatus.failed:
        case BiometricAuthenticationStatus.lockedOut:
          if (biometricResult.shouldCountAsFailedUnlock) {
            return _recordFailure(snapshot, method);
          }
          return const UnlockResult(
              status: UnlockStatus.biometricFailed, method: method);
        case BiometricAuthenticationStatus.success:
          break;
      }
    }

    try {
      await _encryption.unlockMasterKeyWithBiometric();
    } catch (e) {
      debugPrint('Biometric key unlock failed: $e');
      return const UnlockResult(
        status: UnlockStatus.biometricKeyError,
        method: method,
      );
    }

    return _commitUnlock(
      isDecoy: false,
      method: method,
      sessionGeneration: sessionGeneration,
      cacheGeneration: cacheGeneration,
    );
  }

  Future<UnlockResult> _recordFailure(
    UnlockSecuritySnapshot snapshot,
    UnlockMethod method,
  ) async {
    final UnlockFailureResult failure;
    try {
      failure = await _auth.registerFailedUnlockAttempt(snapshot: snapshot);
    } catch (_) {
      return UnlockResult(status: UnlockStatus.internalError, method: method);
    }

    final UnlockStatus status;
    if (failure.vaultWiped) {
      status = UnlockStatus.vaultWiped;
    } else if (failure.state.isLockedOut) {
      status = UnlockStatus.lockedOut;
    } else {
      status = method == UnlockMethod.biometric
          ? UnlockStatus.biometricFailed
          : UnlockStatus.invalidCredential;
    }

    return UnlockResult.failure(
      status: status,
      method: method,
      securityState: failure.state,
      vaultWiped: failure.vaultWiped,
      enteredLockout: failure.enteredLockout,
    );
  }

  Future<UnlockResult> _commitUnlock({
    required bool isDecoy,
    required UnlockMethod method,
    required int sessionGeneration,
    required int cacheGeneration,
  }) async {
    if (!_isSessionCurrent(sessionGeneration, cacheGeneration)) {
      return UnlockResult(status: UnlockStatus.internalError, method: method);
    }

    var modeApplied = false;
    try {
      if (isDecoy) {
        await _decoy.activateDecoyMode();
      } else {
        await _decoy.deactivateDecoyMode();
      }
      modeApplied = true;
    } catch (_) {
      return UnlockResult(status: UnlockStatus.internalError, method: method);
    }

    try {
      await _auth.resetUnlockAttempts();
      if (!_isSessionCurrent(sessionGeneration, cacheGeneration)) {
        await _rollbackMode(isDecoy, modeApplied);
        return UnlockResult(status: UnlockStatus.internalError, method: method);
      }
      _session.unlock();
    } catch (_) {
      await _rollbackMode(isDecoy, modeApplied);
      return UnlockResult(status: UnlockStatus.internalError, method: method);
    }

    return UnlockResult(status: UnlockStatus.success, method: method);
  }

  Future<void> _rollbackMode(bool isDecoy, bool modeApplied) async {
    if (!isDecoy || !modeApplied) return;
    try {
      await _decoy.deactivateDecoyMode();
    } catch (_) {
      // The session remains locked; the next successful real unlock will
      // explicitly deactivate decoy mode.
    }
  }
}
