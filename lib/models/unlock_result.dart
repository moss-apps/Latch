import 'unlock_security.dart';

enum UnlockStatus {
  success,
  invalidCredential,
  lockedOut,
  vaultWiped,
  biometricCanceled,
  biometricFailed,
  biometricUnavailable,
  biometricKeyError,
  busy,
  internalError,
}

enum UnlockMethod { pin, password, biometric }

class UnlockResult {
  final UnlockStatus status;
  final UnlockMethod? method;
  final UnlockSecurityState? securityState;
  final bool vaultWiped;
  final bool enteredLockout;

  const UnlockResult({
    required this.status,
    this.method,
    this.securityState,
    this.vaultWiped = false,
    this.enteredLockout = false,
  });

  bool get isSuccess => status == UnlockStatus.success;

  factory UnlockResult.failure({
    required UnlockStatus status,
    required UnlockMethod method,
    UnlockSecurityState? securityState,
    bool vaultWiped = false,
    bool enteredLockout = false,
  }) {
    return UnlockResult(
      status: status,
      method: method,
      securityState: securityState,
      vaultWiped: vaultWiped,
      enteredLockout: enteredLockout,
    );
  }
}
