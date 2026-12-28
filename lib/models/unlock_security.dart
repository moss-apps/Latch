import 'package:local_auth/local_auth.dart';

enum BiometricAuthenticationStatus {
  success,
  failed,
  canceled,
  lockedOut,
  unavailable,
}

class BiometricAuthenticationResult {
  final BiometricAuthenticationStatus status;

  const BiometricAuthenticationResult({required this.status});

  bool get isSuccess => status == BiometricAuthenticationStatus.success;

  bool get shouldCountAsFailedUnlock =>
      status == BiometricAuthenticationStatus.failed ||
      status == BiometricAuthenticationStatus.lockedOut;
}

enum BiometricAvailabilityStatus {
  available,
  notEnrolled,
  unavailable,
}

class BiometricAvailability {
  final BiometricAvailabilityStatus status;
  final List<BiometricType> types;

  const BiometricAvailability({
    required this.status,
    this.types = const [],
  });

  bool get isAvailable => status == BiometricAvailabilityStatus.available;
  bool get isNotEnrolled => status == BiometricAvailabilityStatus.notEnrolled;
  bool get isUnavailable => status == BiometricAvailabilityStatus.unavailable;
}

class UnlockSecurityState {
  final bool protectionEnabled;
  final int failedAttempts;
  final int totalFailedAttempts;
  final int maxFailedAttemptsBeforeLockout;
  final int lockoutDurationSeconds;
  final bool wipeVaultOnMaxFailedAttempts;
  final int maxFailedAttemptsBeforeWipe;
  final DateTime? lockoutUntil;

  const UnlockSecurityState({
    this.protectionEnabled = false,
    this.failedAttempts = 0,
    this.totalFailedAttempts = 0,
    this.maxFailedAttemptsBeforeLockout = 5,
    this.lockoutDurationSeconds = 30,
    this.wipeVaultOnMaxFailedAttempts = false,
    this.maxFailedAttemptsBeforeWipe = 12,
    this.lockoutUntil,
  });

  bool get isLockedOut => lockoutUntil?.isAfter(DateTime.now()) ?? false;

  Duration get remainingLockout {
    if (!isLockedOut || lockoutUntil == null) return Duration.zero;
    return lockoutUntil!.difference(DateTime.now());
  }

  int get attemptsRemainingBeforeLockout {
    if (!protectionEnabled || maxFailedAttemptsBeforeLockout <= 0) {
      return 0;
    }

    final remaining = maxFailedAttemptsBeforeLockout - failedAttempts;
    return remaining < 0 ? 0 : remaining;
  }

  int? get attemptsRemainingBeforeWipe {
    if (!protectionEnabled || !wipeVaultOnMaxFailedAttempts) {
      return null;
    }

    final remaining = maxFailedAttemptsBeforeWipe - totalFailedAttempts;
    return remaining < 0 ? 0 : remaining;
  }
}

class UnlockFailureResult {
  final UnlockSecurityState state;
  final bool enteredLockout;
  final bool vaultWiped;

  const UnlockFailureResult({
    required this.state,
    this.enteredLockout = false,
    this.vaultWiped = false,
  });
}
