import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../services/auth_service.dart';
import '../services/auto_kill_service.dart';
import '../services/session_service.dart';
import '../themes/app_colors.dart';
import '../utils/toast_utils.dart';
import '../widgets/security/security_components.dart';
import '../widgets/security/security_setup_scaffold.dart';

/// Optional fingerprint/biometric quick-unlock setup offered after a PIN or
/// password is created and from security settings.
class FingerprintSetupScreen extends StatefulWidget {
  const FingerprintSetupScreen({
    super.key,
    this.isOnboarding = false,
    this.authService,
    this.openSettings,
  });

  final bool isOnboarding;
  final AuthService? authService;
  final Future<bool> Function()? openSettings;

  @override
  State<FingerprintSetupScreen> createState() => _FingerprintSetupScreenState();
}

class _FingerprintSetupScreenState extends State<FingerprintSetupScreen>
    with WidgetsBindingObserver {
  late final AuthService _authService;
  BiometricAvailability? _availability;
  bool _isLoading = true;
  bool _isEnabling = false;
  bool _isOpeningSettings = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _authService = widget.authService ?? AuthService();
    WidgetsBinding.instance.addObserver(this);
    _loadAvailability();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        !_isEnabling &&
        !_isOpeningSettings) {
      _loadAvailability();
    }
  }

  Future<void> _loadAvailability() async {
    BiometricAvailability availability;
    try {
      availability = await _authService.getBiometricAvailability();
    } catch (_) {
      availability = const BiometricAvailability(
        status: BiometricAvailabilityStatus.unavailable,
      );
    }
    if (!mounted) return;
    setState(() {
      _availability = availability;
      _isLoading = false;
    });
  }

  bool get _isAvailable =>
      _availability?.status == BiometricAvailabilityStatus.available;

  String get _displayName {
    final types = _availability?.types ?? const [];
    return types.isEmpty
        ? 'Fingerprint'
        : _authService.getBiometricDisplayName(types);
  }

  String get _title {
    final display = _displayName;
    if (display == 'Fingerprint') return 'Unlock with fingerprint';
    if (display == 'Face ID') return 'Unlock with Face ID';
    if (display == 'Biometric') return 'Unlock with biometrics';
    return 'Unlock with $display';
  }

  String get _subtitle {
    if (_isLoading) return 'Checking biometric availability…';
    final status = _availability?.status;
    if (status == BiometricAvailabilityStatus.notEnrolled) {
      return _displayName == 'Fingerprint'
          ? 'No fingerprint is set up on this device.'
          : 'No biometrics are set up on this device.';
    }
    if (status != BiometricAvailabilityStatus.available) {
      return 'Biometric unlock is not available on this device.';
    }
    final display = _displayName;
    if (display == 'Fingerprint') {
      return "Use your device's fingerprint to quickly open Latch.";
    }
    if (display == 'Biometric') {
      return 'Use your device biometrics to quickly open Latch.';
    }
    return 'Use $display to quickly open Latch.';
  }

  String get _enableLabel {
    final display = _displayName;
    if (display == 'Fingerprint') return 'Enable fingerprint';
    if (display == 'Biometric') return 'Enable biometrics';
    if (display.contains(' or ')) return 'Enable biometrics';
    return 'Enable $display';
  }

  Future<void> _enable() async {
    if (_isEnabling) return;
    setState(() {
      _isEnabling = true;
      _errorMessage = null;
    });

    BiometricAuthenticationResult result;
    try {
      result = await _authService.enableBiometricQuickUnlock();
    } catch (_) {
      result = const BiometricAuthenticationResult(
        status: BiometricAuthenticationStatus.unavailable,
      );
    }
    if (!mounted) return;

    if (result.isSuccess) {
      if (widget.isOnboarding) {
        _completeOnboarding();
      } else {
        ToastUtils.showSuccess(
          _displayName == 'Fingerprint'
              ? 'Fingerprint enabled'
              : 'Biometric unlock enabled',
        );
        Navigator.of(context).pop(true);
      }
      return;
    }

    String message;
    switch (result.status) {
      case BiometricAuthenticationStatus.canceled:
        message = 'Biometric setup was cancelled. You can enable it later.';
      case BiometricAuthenticationStatus.failed:
        message = 'Biometric authentication failed. Please try again.';
      case BiometricAuthenticationStatus.lockedOut:
        message =
            'Biometric authentication is temporarily locked. Try again later.';
      case BiometricAuthenticationStatus.unavailable:
        message = 'Biometric authentication is currently unavailable.';
      case BiometricAuthenticationStatus.success:
        message = '';
    }
    setState(() {
      _isEnabling = false;
      _errorMessage = message;
    });
    if (result.status == BiometricAuthenticationStatus.unavailable) {
      await _loadAvailability();
    }
  }

  void _completeOnboarding() {
    try {
      SessionService.instance.unlock();
      if (mounted && _isEnabling) {
        setState(() => _isEnabling = false);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isEnabling = false;
        _errorMessage = 'Unable to finish setup. Please try again.';
      });
    }
  }

  void _skip() {
    if (_isEnabling || _isOpeningSettings) return;
    if (widget.isOnboarding) {
      _completeOnboarding();
    } else {
      Navigator.of(context).pop(false);
    }
  }

  Future<void> _openSettings() async {
    if (_isOpeningSettings || _isEnabling) return;
    setState(() {
      _isOpeningSettings = true;
      _errorMessage = null;
    });
    try {
      final opened = widget.openSettings != null
          ? await widget.openSettings!()
          : await AutoKillService.runSafe(
              () => openAppSettings(),
              waitForResume: true,
            );
      if (!mounted) return;
      setState(() {
        _isOpeningSettings = false;
        if (!opened) {
          _errorMessage =
              'Unable to open device settings. Open your device settings to set up biometrics.';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isOpeningSettings = false;
        _errorMessage =
            'Unable to open device settings. Open your device settings to set up biometrics.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _availability?.status;
    final notEnrolled = status == BiometricAvailabilityStatus.notEnrolled;
    final unavailable = status == BiometricAvailabilityStatus.unavailable;

    final footer = _isLoading
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_isAvailable)
                SecurityPrimaryButton(
                  key: const ValueKey('enable_fingerprint_button'),
                  label: _enableLabel,
                  icon: Icons.fingerprint,
                  isLoading: _isEnabling,
                  onPressed: _enable,
                )
              else if (notEnrolled)
                SecurityPrimaryButton(
                  key: const ValueKey('open_biometric_settings_button'),
                  label: 'Open settings',
                  icon: Icons.settings_outlined,
                  isLoading: _isOpeningSettings,
                  onPressed: _openSettings,
                )
              else if (unavailable)
                SecurityPrimaryButton(
                  key: const ValueKey('retry_biometric_availability_button'),
                  label: 'Check again',
                  icon: Icons.refresh,
                  onPressed: _loadAvailability,
                ),
              const SizedBox(height: 8),
              TextButton(
                key: const ValueKey('biometric_maybe_later_button'),
                onPressed: _isEnabling || _isOpeningSettings ? null : _skip,
                style: TextButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  foregroundColor: context.textSecondary,
                ),
                child: const Text(
                  'Maybe later',
                  style: TextStyle(
                    fontFamily: 'GoogleSansFlex',
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          );

    return SecuritySetupScaffold(
      icon: Icons.fingerprint,
      title: _title,
      subtitle: _subtitle,
      onBack: _isEnabling || _isOpeningSettings ? () {} : _skip,
      footer: footer,
      children: [
        if (_isLoading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: CircularProgressIndicator(
                color: context.accentColor,
                semanticsLabel: 'Checking biometric availability',
              ),
            ),
          )
        else ...[
          SecurityInfoBanner(
            message: 'Your PIN or password remains available as a backup.',
            icon: Icons.lock_outline,
          ),
          if (notEnrolled) ...[
            const SizedBox(height: 14),
            SecurityInfoBanner(
              message:
                  'Add a fingerprint in your device settings, then return to Latch to enable quick unlock.',
              icon: Icons.info_outline,
            ),
          ] else if (unavailable) ...[
            const SizedBox(height: 14),
            SecurityInfoBanner(
              message:
                  'This device does not support biometric unlock. You can keep using your PIN or password.',
              icon: Icons.info_outline,
            ),
          ],
          const SizedBox(height: 14),
          SecurityErrorBanner(message: _errorMessage),
        ],
      ],
    );
  }
}
