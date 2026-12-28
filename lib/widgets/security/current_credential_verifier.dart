import 'package:flutter/material.dart';

import '../../services/auth_service.dart';
import '../../themes/app_colors.dart';
import '../pin_input_widget.dart';
import 'security_components.dart';
import 'security_password_field.dart';
import 'security_setup_scaffold.dart';

/// Verifies the current PIN, password, or biometric before a change/switch.
///
/// Legacy biometric-only vaults can fall back to their backup credential when
/// one exists.
class CurrentCredentialVerifier extends StatefulWidget {
  const CurrentCredentialVerifier({
    super.key,
    required this.authService,
    required this.currentMethod,
    required this.onVerified,
    required this.onBack,
    this.backupMethod,
    this.title = 'Verify your identity',
    this.subtitle = "Verify it's you before changing your security.",
  });

  final AuthService authService;
  final String currentMethod;
  final String? backupMethod;
  final VoidCallback onVerified;
  final VoidCallback onBack;
  final String title;
  final String subtitle;

  @override
  State<CurrentCredentialVerifier> createState() =>
      _CurrentCredentialVerifierState();
}

class _CurrentCredentialVerifierState extends State<CurrentCredentialVerifier> {
  final TextEditingController _passwordController = TextEditingController();
  String? _errorMessage;
  bool _isVerifying = false;
  bool _useBackup = false;
  int _pinAttempt = 0;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  String? get _backupMethod {
    final method = widget.backupMethod;
    if (method == 'pin' || method == 'password') return method;
    return null;
  }

  String get _effectiveMethod {
    if (_useBackup) return _backupMethod ?? widget.currentMethod;
    return widget.currentMethod;
  }

  void _clearError() {
    if (_errorMessage != null) {
      setState(() => _errorMessage = null);
    }
  }

  Future<void> _verifyPin(String pin, {required bool backup}) async {
    if (_isVerifying) return;
    setState(() {
      _isVerifying = true;
      _errorMessage = null;
    });
    final ok = backup
        ? await widget.authService.verifyBackupPin(pin)
        : await widget.authService.verifyPIN(pin);
    if (!mounted) return;
    if (ok) {
      widget.onVerified();
      return;
    }
    setState(() {
      _isVerifying = false;
      _errorMessage = 'Incorrect PIN. Please try again.';
      _pinAttempt++;
    });
  }

  Future<void> _verifyPassword({required bool backup}) async {
    if (_isVerifying) return;
    final password = _passwordController.text;
    if (password.isEmpty) {
      setState(() => _errorMessage = 'Please enter your password.');
      return;
    }
    setState(() {
      _isVerifying = true;
      _errorMessage = null;
    });
    final ok = backup
        ? await widget.authService.verifyBackupPassword(password)
        : await widget.authService.verifyPassword(password);
    if (!mounted) return;
    if (ok) {
      widget.onVerified();
      return;
    }
    setState(() {
      _isVerifying = false;
      _errorMessage = 'Incorrect password. Please try again.';
    });
  }

  Future<void> _verifyBiometric() async {
    if (_isVerifying) return;
    setState(() {
      _isVerifying = true;
      _errorMessage = null;
    });
    BiometricAuthenticationResult result;
    try {
      result = await widget.authService.performBiometricAuthentication(
        reason: 'Verify your identity to change your security settings',
      );
    } catch (_) {
      result = const BiometricAuthenticationResult(
        status: BiometricAuthenticationStatus.unavailable,
      );
    }
    if (!mounted) return;
    if (result.isSuccess) {
      widget.onVerified();
      return;
    }

    String message;
    switch (result.status) {
      case BiometricAuthenticationStatus.canceled:
        message = 'Biometric verification was cancelled.';
      case BiometricAuthenticationStatus.failed:
        message = 'Biometric verification failed. Please try again.';
      case BiometricAuthenticationStatus.lockedOut:
        message =
            'Biometric verification is temporarily locked. Try again later or use your backup credential.';
      case BiometricAuthenticationStatus.unavailable:
        message = 'Biometric verification is currently unavailable.';
      case BiometricAuthenticationStatus.success:
        message = '';
    }
    setState(() {
      _isVerifying = false;
      _errorMessage = message;
    });
  }

  void _switchToBackup() {
    if (_isVerifying) return;
    setState(() {
      _useBackup = true;
      _errorMessage = null;
      _passwordController.clear();
      _pinAttempt++;
    });
  }

  void _switchToBiometric() {
    if (_isVerifying) return;
    setState(() {
      _useBackup = false;
      _errorMessage = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final method = _effectiveMethod;
    final backupAvailable = _backupMethod != null;

    return SecuritySetupScaffold(
      icon: switch (method) {
        'pin' => Icons.lock_outline,
        'password' => Icons.key_outlined,
        _ => Icons.fingerprint,
      },
      title: widget.title,
      subtitle: widget.subtitle,
      onBack: _isVerifying ? () {} : widget.onBack,
      children: [
        if (method == 'pin') ...[
          PinInputWidget(
            key: ValueKey('verify_pin_$_pinAttempt'),
            showCard: false,
            showHeader: false,
            focusOnTap: false,
            enabled: !_isVerifying,
            isLoading: _isVerifying,
            loadingLabel: 'Verifying…',
            errorMessage: _errorMessage,
            onPinChanged: _clearError,
            onPinComplete: (pin) => _verifyPin(pin, backup: _useBackup),
          ),
        ] else if (method == 'password') ...[
          SecurityPasswordField(
            controller: _passwordController,
            label: 'Password',
            hintText: _useBackup
                ? 'Enter your backup password'
                : 'Enter your current password',
            enabled: !_isVerifying,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onChanged: (_) => _clearError(),
            onSubmitted: (_) => _verifyPassword(backup: _useBackup),
          ),
          const SizedBox(height: 20),
          SecurityPrimaryButton(
            label: 'Continue',
            isLoading: _isVerifying,
            onPressed: () => _verifyPassword(backup: _useBackup),
          ),
        ] else if (method == 'biometric') ...[
          Center(
            child: SizedBox(
              width: 84,
              height: 84,
              child: FilledButton(
                key: const ValueKey('verify_biometric_button'),
                onPressed: _isVerifying ? null : _verifyBiometric,
                style: FilledButton.styleFrom(
                  shape: const CircleBorder(),
                  padding: EdgeInsets.zero,
                ),
                child: _isVerifying
                    ? SizedBox(
                        width: 26,
                        height: 26,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: context.isDarkMode
                              ? AppColors.darkTextPrimary
                              : Colors.white,
                        ),
                      )
                    : const Icon(
                        Icons.fingerprint,
                        size: 38,
                        semanticLabel: 'Verify with biometrics',
                      ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          if (backupAvailable && !_useBackup)
            Center(
              child: TextButton(
                key: const ValueKey('verify_use_backup_button'),
                onPressed: _isVerifying ? null : _switchToBackup,
                child: Text(
                  'Use backup ${_backupMethod == 'pin' ? 'PIN' : 'password'}',
                  style: const TextStyle(fontFamily: 'GoogleSansFlex'),
                ),
              ),
            ),
        ] else ...[
          Text(
            'Unable to determine your current unlock method.',
            style: TextStyle(
              fontFamily: 'GoogleSansFlex',
              color: context.textSecondary,
            ),
          ),
        ],
        if (_useBackup && widget.currentMethod == 'biometric') ...[
          const SizedBox(height: 12),
          Center(
            child: TextButton(
              onPressed: _isVerifying ? null : _switchToBiometric,
              child: const Text(
                'Use biometrics instead',
                style: TextStyle(fontFamily: 'GoogleSansFlex'),
              ),
            ),
          ),
        ],
        const SizedBox(height: 16),
        SecurityErrorBanner(message: _errorMessage),
      ],
    );
  }
}
