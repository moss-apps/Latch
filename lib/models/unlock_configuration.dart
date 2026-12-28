import 'unlock_security.dart';

/// Everything the unlock screen needs before it can render its first frame.
class UnlockConfiguration {
  final String? authMethod;
  final UnlockSecurityState securityState;
  final String? backupAuthMethod;
  final bool autofillEnabled;
  final bool biometricEnabled;

  const UnlockConfiguration({
    required this.authMethod,
    required this.securityState,
    required this.backupAuthMethod,
    required this.autofillEnabled,
    this.biometricEnabled = false,
  });
}
