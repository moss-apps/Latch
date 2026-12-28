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
  bool _autofillEnabled = false;
  bool _biometricEnabled = false;
  bool _updatingBiometric = false;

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
        _updatingBiometric = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _updatingBiometric = false;
      });
    }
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
    if (!value) {
      await _authService.setUnlockAutofillEnabled(false);
      if (mounted) setState(() => _autofillEnabled = false);
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const _AutofillWarningDialog(),
    );

    if (confirmed == true && mounted) {
      await _authService.setUnlockAutofillEnabled(true);
      setState(() => _autofillEnabled = true);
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
              child: CircularProgressIndicator(color: context.accentColor),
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
                        ? 'Fingerprint is the only unlock method on this vault. Switch to a PIN or password to add a backup.'
                        : 'Switching to a PIN or password keeps fingerprint available as quick unlock.',
                    icon: Icons.info_outline,
                  ),
                ],
                const SizedBox(height: 24),
                _sectionTitle('Additional security'),
                SwitchListTile(
                  key: const ValueKey('autofill_switch'),
                  value: _autofillEnabled,
                  onChanged: _handleAutofillToggle,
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
      child: Text(
        title,
        style: TextStyle(
          fontFamily: 'GoogleSansFlex',
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: context.accentColor,
        ),
      ),
    );
  }

  Widget _currentMethodTile() {
    final (icon, label) = switch (_currentAuthMethod) {
      'password' => (Icons.key_outlined, 'Password'),
      'pin' => (Icons.pin_outlined, 'PIN'),
      'biometric' => (Icons.fingerprint, 'Biometric'),
      _ => (Icons.security, 'None'),
    };

    return ListTile(
      key: const ValueKey('current_unlock_method_tile'),
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: context.accentColor),
      title: Text(
        label,
        style: const TextStyle(
          fontFamily: 'GoogleSansFlex',
          fontWeight: FontWeight.w500,
        ),
      ),
      subtitle: Text(
        'Current unlock method',
        style: TextStyle(
          fontFamily: 'GoogleSansFlex',
          fontSize: 12,
          color: context.textTertiary,
        ),
      ),
    );
  }

  List<Widget> _authOptionTiles() {
    final method = _currentAuthMethod;
    switch (method) {
      case 'password':
        return [
          _tile(
            icon: Icons.key_outlined,
            title: 'Change password',
            subtitle: 'Use a new password',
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
      case 'pin':
        return [
          _tile(
            icon: Icons.pin_outlined,
            title: 'Change PIN',
            subtitle: 'Use a new 6-digit PIN',
            onTap: () => _openAndReload(
              () => ChangePINScreen(
                currentAuthMethod: method,
                authService: _authService,
              ),
            ),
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
      title: Row(
        children: [
          Text(
            _biometricLabel,
            style: const TextStyle(
              fontFamily: 'GoogleSansFlex',
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(width: 8),
          Container(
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
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
  }) {
    return ListTile(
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
      trailing: Icon(Icons.chevron_right, color: context.textTertiary),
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
