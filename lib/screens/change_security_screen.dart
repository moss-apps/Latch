import 'dart:async';

import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../themes/app_colors.dart';
import '../utils/toast_utils.dart';
import '../widgets/security/security_components.dart';
import 'fingerprint_setup_screen.dart';
import 'password_setup_screen.dart';
import 'pin_setup_screen.dart';

/// Screen for reviewing the active unlock method and changing security.
class ChangeSecurityScreen extends StatefulWidget {
  const ChangeSecurityScreen({super.key, this.authService});

  final AuthService? authService;

  @override
  State<ChangeSecurityScreen> createState() => _ChangeSecurityScreenState();
}

class _ChangeSecurityScreenState extends State<ChangeSecurityScreen> {
  late final AuthService _authService;
  String? _currentAuthMethod;
  String? _backupAuthMethod;
  BiometricAvailability? _biometricAvailability;
  bool _isLoading = true;
  bool _hasLoadError = false;
  bool _autofillEnabled = false;
  bool _biometricEnabled = false;
  bool _updatingBiometric = false;
  bool _updatingAutofill = false;

  @override
  void initState() {
    super.initState();
    _authService = widget.authService ?? AuthService();
    _loadState();
  }

  Future<void> _loadState() async {
    try {
      final values = await Future.wait<Object?>([
        _authService.getAuthMethod(),
        _authService.isUnlockAutofillEnabled(),
        _authService.isBiometricEnabled(),
        _authService.getBiometricAvailability(),
        _authService.getBackupAuthMethod(),
      ]);
      if (!mounted) return;
      setState(() {
        _currentAuthMethod = values[0] as String?;
        _autofillEnabled = values[1] as bool;
        _biometricEnabled = values[2] as bool;
        _biometricAvailability = values[3] as BiometricAvailability;
        _backupAuthMethod = values[4] as String?;
        _isLoading = false;
        _hasLoadError = false;
        _updatingBiometric = false;
        _updatingAutofill = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _hasLoadError = true;
        _updatingBiometric = false;
        _updatingAutofill = false;
      });
    }
  }

  Future<void> _retryLoad() async {
    setState(() {
      _isLoading = true;
      _hasLoadError = false;
    });
    await _loadState();
  }

  String get _biometricLabel {
    final types = _biometricAvailability?.types ?? const [];
    if (types.isEmpty) return 'Fingerprint';
    return _authService.getBiometricDisplayName(types);
  }

  Future<void> _openAndReload(Widget Function() builder) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => builder()),
    );
    if (mounted) await _loadState();
  }

  Future<void> _handleFingerprintToggle(bool value) async {
    if (_updatingBiometric) return;
    if (value) {
      await _openAndReload(
        () => FingerprintSetupScreen(
          isOnboarding: false,
          authService: _authService,
        ),
      );
      return;
    }

    setState(() => _updatingBiometric = true);
    final ok = await _authService.disableBiometricQuickUnlock();
    if (!mounted) return;
    setState(() {
      _updatingBiometric = false;
      if (ok) _biometricEnabled = false;
    });
    if (ok) {
      ToastUtils.showInfo('Quick unlock disabled');
    } else {
      ToastUtils.showError('Unable to disable quick unlock');
    }
  }

  Future<void> _reenrollLegacyBiometric() async {
    if (_updatingBiometric) return;
    setState(() => _updatingBiometric = true);
    final ok = await _authService.setupBiometricAuthentication();
    if (!mounted) return;
    setState(() => _updatingBiometric = false);
    if (ok) {
      ToastUtils.showSuccess('Biometric unlock updated');
      await _loadState();
    } else {
      ToastUtils.showError('Biometric setup failed or was cancelled');
    }
  }

  Future<void> _handleAutofillToggle(bool value) async {
    if (_updatingAutofill) return;

    if (!value) {
      setState(() => _updatingAutofill = true);
      var ok = false;
      try {
        ok = await _authService.setUnlockAutofillEnabled(false);
      } catch (_) {
        ok = false;
      }
      if (!mounted) return;
      setState(() {
        _updatingAutofill = false;
        if (ok) _autofillEnabled = false;
      });
      if (!ok) {
        ToastUtils.showError('Unable to disable credential autofill');
      }
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const _AutofillWarningDialog(),
    );

    if (confirmed == true && mounted) {
      setState(() => _updatingAutofill = true);
      var ok = false;
      try {
        ok = await _authService.setUnlockAutofillEnabled(true);
      } catch (_) {
        ok = false;
      }
      if (!mounted) return;
      setState(() {
        _updatingAutofill = false;
        if (ok) _autofillEnabled = true;
      });
      if (!ok) {
        ToastUtils.showError('Unable to enable credential autofill');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.backgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: Text(
          'Security',
          style: TextStyle(
            fontFamily: 'GoogleSansFlex',
            color: context.textPrimary,
            fontWeight: FontWeight.w600,
          ),
        ),
        iconTheme: IconThemeData(color: context.textPrimary),
      ),
      body: _isLoading
          ? Center(
              child: CircularProgressIndicator(
                color: context.accentColor,
                semanticsLabel: 'Loading security settings',
              ),
            )
          : _hasLoadError
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SecurityErrorBanner(
                          message: 'Unable to load security settings.',
                        ),
                        const SizedBox(height: 16),
                        SecurityPrimaryButton(
                          key: const ValueKey('security_settings_retry'),
                          label: 'Retry',
                          icon: Icons.refresh,
                          onPressed: _retryLoad,
                        ),
                      ],
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                  children: [
                    _sectionTitle('Vault access'),
                    _currentMethodTile(),
                    ..._authOptionTiles(),
                    if (_currentAuthMethod != 'biometric') ...[
                      const SizedBox(height: 4),
                      _fingerprintTile(),
                    ],
                    if (_currentAuthMethod == 'biometric') ...[
                      const SizedBox(height: 12),
                      SecurityInfoBanner(
                        message: _backupAuthMethod == null
                            ? '$_biometricLabel is the only unlock method on this vault. Switch to a PIN or password to add a backup.'
                            : 'Switching to a PIN or password keeps $_biometricLabel available as quick unlock.',
                        icon: Icons.info_outline,
                      ),
                    ],
                    const SizedBox(height: 24),
                    _sectionTitle('Additional security'),
                    SwitchListTile(
                      key: const ValueKey('autofill_switch'),
                      value: _autofillEnabled,
                      onChanged:
                          _updatingAutofill ? null : _handleAutofillToggle,
                      contentPadding: EdgeInsets.zero,
                      secondary: Icon(
                        Icons.password_outlined,
                        color: context.accentColor,
                      ),
                      title: const Text(
                        'Credential autofill',
                        style: TextStyle(
                          fontFamily: 'GoogleSansFlex',
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      subtitle: Text(
                        'Let password managers fill your PIN or password',
                        style: TextStyle(
                          fontFamily: 'GoogleSansFlex',
                          fontSize: 12,
                          color: context.textTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }

  Widget _sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Semantics(
        header: true,
        child: Text(
          title,
          style: TextStyle(
            fontFamily: 'GoogleSansFlex',
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: context.accentColor,
          ),
        ),
      ),
    );
  }

  Widget _currentMethodTile() {
    final method = _currentAuthMethod;
    final (icon, label) = switch (method) {
      'password' => (Icons.key_outlined, 'Password'),
      'pin' => (Icons.pin_outlined, 'PIN'),
      'biometric' => (Icons.fingerprint, 'Biometric'),
      _ => (Icons.security, 'None'),
    };
    final VoidCallback? onTap = switch (method) {
      'password' => () => _openAndReload(
            () => ChangePasswordScreen(
              currentAuthMethod: method,
              authService: _authService,
            ),
          ),
      'pin' => () => _openAndReload(
            () => ChangePINScreen(
              currentAuthMethod: method,
              authService: _authService,
            ),
          ),
      'biometric' => _updatingBiometric ? null : _reenrollLegacyBiometric,
      _ => null,
    };

    return _tile(
      key: const ValueKey('current_unlock_method_tile'),
      icon: icon,
      title: label,
      subtitle: 'Current unlock method',
      onTap: onTap,
      showChevron: onTap != null,
    );
  }

  List<Widget> _authOptionTiles() {
    final method = _currentAuthMethod;
    switch (method) {
      case 'password':
        return [
          _tile(
            icon: Icons.pin_outlined,
            title: 'PIN',
            subtitle: 'Switch to PIN',
            onTap: () => _openAndReload(
              () => ChangePINScreen(
                currentAuthMethod: method,
                authService: _authService,
              ),
            ),
          ),
        ];
      case 'pin':
        return [
          _tile(
            icon: Icons.key_outlined,
            title: 'Password',
            subtitle: 'Switch to password',
            onTap: () => _openAndReload(
              () => ChangePasswordScreen(
                currentAuthMethod: method,
                authService: _authService,
              ),
            ),
          ),
        ];
      case 'biometric':
        return [
          _tile(
            icon: Icons.fingerprint,
            title: 'Change biometric',
            subtitle: 'Verify with your device biometrics again',
            onTap: _updatingBiometric ? null : _reenrollLegacyBiometric,
          ),
          _tile(
            icon: Icons.key_outlined,
            title: 'Password',
            subtitle: 'Switch to password',
            onTap: () => _openAndReload(
              () => ChangePasswordScreen(
                currentAuthMethod: method,
                authService: _authService,
              ),
            ),
          ),
          _tile(
            icon: Icons.pin_outlined,
            title: 'PIN',
            subtitle: 'Switch to PIN',
            onTap: () => _openAndReload(
              () => ChangePINScreen(
                currentAuthMethod: method,
                authService: _authService,
              ),
            ),
          ),
        ];
      default:
        return [
          _tile(
            icon: Icons.key_outlined,
            title: 'Password',
            subtitle: 'Set a password',
            onTap: () => _openAndReload(
              () => ChangePasswordScreen(
                currentAuthMethod: method ?? 'none',
                authService: _authService,
              ),
            ),
          ),
        ];
    }
  }

  Widget _fingerprintTile() {
    final enabled = _biometricEnabled;
    return SwitchListTile(
      key: const ValueKey('fingerprint_quick_unlock_switch'),
      value: enabled,
      onChanged: _updatingBiometric ? null : _handleFingerprintToggle,
      contentPadding: EdgeInsets.zero,
      secondary: Icon(Icons.fingerprint, color: context.accentColor),
      title: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            _biometricLabel,
            style: const TextStyle(
              fontFamily: 'GoogleSansFlex',
              fontWeight: FontWeight.w500,
            ),
          ),
          ExcludeSemantics(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: enabled
                    ? (context.isDarkMode
                            ? AppColors.darkSuccess
                            : AppColors.success)
                        .withValues(alpha: 0.16)
                    : context.backgroundSecondary,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: enabled
                      ? (context.isDarkMode
                              ? AppColors.darkSuccess
                              : AppColors.success)
                          .withValues(alpha: 0.4)
                      : context.borderColor,
                ),
              ),
              child: Text(
                enabled ? 'ON' : 'OFF',
                style: TextStyle(
                  fontFamily: 'GoogleSansFlex',
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: enabled
                      ? (context.isDarkMode
                          ? AppColors.darkSuccess
                          : AppColors.success)
                      : context.textTertiary,
                ),
              ),
            ),
          ),
        ],
      ),
      subtitle: Text(
        enabled ? 'Quick unlock enabled' : 'Quick unlock disabled',
        style: TextStyle(
          fontFamily: 'GoogleSansFlex',
          fontSize: 12,
          color: context.textTertiary,
        ),
      ),
    );
  }

  Widget _tile({
    Key? key,
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
    bool showChevron = true,
  }) {
    return ListTile(
      key: key,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: context.accentColor),
      title: Text(
        title,
        style: const TextStyle(
          fontFamily: 'GoogleSansFlex',
          fontWeight: FontWeight.w500,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          fontFamily: 'GoogleSansFlex',
          fontSize: 12,
          color: context.textTertiary,
        ),
      ),
      trailing: showChevron
          ? Icon(Icons.chevron_right, color: context.textTertiary)
          : null,
      onTap: onTap,
    );
  }
}

class _AutofillWarningDialog extends StatefulWidget {
  const _AutofillWarningDialog();

  @override
  State<_AutofillWarningDialog> createState() => _AutofillWarningDialogState();
}

class _AutofillWarningDialogState extends State<_AutofillWarningDialog> {
  int _countdown = 10;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_countdown > 0) {
        setState(() => _countdown--);
      } else {
        _timer?.cancel();
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final errorColor = Theme.of(context).colorScheme.error;
    return AlertDialog(
      scrollable: true,
      icon: Icon(Icons.warning_amber_rounded, size: 40, color: errorColor),
      title: const Text('Enable Autofill?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'This lets password managers (Google, Bitwarden, Samsung Pass) store and fill your vault PIN or password.',
          ),
          const SizedBox(height: 12),
          Text(
            'Your master credential will be stored outside Latch. If that password manager is ever compromised, your vault is at risk.',
            style: TextStyle(color: errorColor),
          ),
          const SizedBox(height: 12),
          Text(
            'Biometric unlock avoids typing your credential. Android handles biometric matching; Latch uses the unlocked key in memory.',
            style: TextStyle(
              fontSize: 13,
              color: context.textSecondary,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton.tonal(
          onPressed:
              _countdown > 0 ? null : () => Navigator.of(context).pop(true),
          child: Text(_countdown > 0 ? 'Wait ${_countdown}s' : 'Enable'),
        ),
      ],
    );
  }
}

/// Screen for changing or setting the vault password.
class ChangePasswordScreen extends StatelessWidget {
  final String? currentAuthMethod;
  final AuthService? authService;

  const ChangePasswordScreen({
    super.key,
    this.currentAuthMethod,
    this.authService,
  });

  @override
  Widget build(BuildContext context) {
    return PasswordSetupScreen(
      authService: authService,
      isChange: true,
      currentAuthMethod: currentAuthMethod,
    );
  }
}

/// Screen for changing the vault PIN or switching to a PIN.
class ChangePINScreen extends StatelessWidget {
  final String? currentAuthMethod;
  final AuthService? authService;

  const ChangePINScreen({
    super.key,
    this.currentAuthMethod,
    this.authService,
  });

  @override
  Widget build(BuildContext context) {
    return PinSetupScreen(
      authService: authService,
      isChange: true,
      currentAuthMethod: currentAuthMethod,
    );
  }
}
