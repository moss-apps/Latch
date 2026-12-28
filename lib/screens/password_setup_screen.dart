import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../utils/toast_utils.dart';
import '../widgets/security/current_credential_verifier.dart';
import '../widgets/security/password_strength_meter.dart';
import '../widgets/security/security_components.dart';
import '../widgets/security/security_password_field.dart';
import '../widgets/security/security_setup_scaffold.dart';
import 'fingerprint_setup_screen.dart';
import 'gallery_vault_screen.dart';

class PasswordSetupScreen extends StatefulWidget {
  const PasswordSetupScreen({
    super.key,
    this.authService,
    this.isChange = false,
    this.currentAuthMethod,
  });

  final AuthService? authService;
  final bool isChange;
  final String? currentAuthMethod;

  @override
  State<PasswordSetupScreen> createState() => _PasswordSetupScreenState();
}

class _PasswordSetupScreenState extends State<PasswordSetupScreen> {
  late final AuthService _authService;
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();
  final FocusNode _confirmFocus = FocusNode();

  bool _isInitializing = false;
  bool _showForm = true;
  bool _isSaving = false;
  String? _currentMethod;
  String? _backupMethod;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _authService = widget.authService ?? AuthService();
    if (widget.isChange) {
      _showForm = false;
      _isInitializing = true;
      _loadCurrentCredentialInfo();
    }
  }

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    _confirmFocus.dispose();
    super.dispose();
  }

  Future<void> _loadCurrentCredentialInfo() async {
    try {
      final results = await Future.wait<Object?>([
        widget.currentAuthMethod != null
            ? Future<String?>.value(widget.currentAuthMethod)
            : _authService.getAuthMethod(),
        _authService.getBackupAuthMethod(),
      ]);
      if (!mounted) return;
      final method = results[0] as String?;
      final hasPrimary =
          method == 'pin' || method == 'password' || method == 'biometric';
      setState(() {
        _isInitializing = false;
        _currentMethod = method;
        _backupMethod = results[1] as String?;
        _showForm = !hasPrimary;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isInitializing = false;
        _showForm = true;
      });
    }
  }

  bool get _hasMismatch =>
      _confirmController.text.isNotEmpty &&
      _confirmController.text != _passwordController.text;

  void _handleBack() {
    if (_isSaving || _isInitializing) return;
    if (widget.isChange && !_showForm) {
      Navigator.of(context).maybePop();
      return;
    }
    if (widget.isChange && _currentMethod != null) {
      setState(() {
        _showForm = false;
        _passwordController.clear();
        _confirmController.clear();
        _errorMessage = null;
      });
      return;
    }
    Navigator.of(context).maybePop();
  }

  void _onChanged() {
    setState(() {
      _errorMessage = null;
    });
  }

  Future<void> _submit() async {
    if (_isSaving) return;
    final password = _passwordController.text;
    final strength = AuthService.validatePasswordStrength(password);
    if (strength.isBlocking) {
      setState(() => _errorMessage = strength.label);
      return;
    }
    if (_confirmController.text != password) {
      setState(() => _errorMessage = null);
      _confirmFocus.requestFocus();
      return;
    }

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    bool ok;
    try {
      ok = widget.isChange
          ? await _authService.setPasswordAfterVerification(password)
          : await _authService.createPassword(password);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;

    if (!ok) {
      setState(() {
        _isSaving = false;
        _errorMessage = 'Failed to save password. Please try again.';
      });
      return;
    }

    if (widget.isChange) {
      ToastUtils.showSuccess('Password changed successfully');
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const GalleryVaultScreen()),
        (route) => false,
      );
      return;
    }

    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => FingerprintSetupScreen(
          isOnboarding: true,
          authService: _authService,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isInitializing) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    if (widget.isChange &&
        !_showForm &&
        _currentMethod != null &&
        _currentMethod != 'none') {
      return CurrentCredentialVerifier(
        authService: _authService,
        currentMethod: _currentMethod!,
        backupMethod: _backupMethod,
        onBack: _handleBack,
        onVerified: () {
          setState(() {
            _showForm = true;
            _errorMessage = null;
          });
        },
      );
    }

    final password = _passwordController.text;
    return SecuritySetupScaffold(
      icon: Icons.key_outlined,
      title: 'Create your password',
      subtitle: 'Use a password you can remember.',
      onBack: _handleBack,
      footer: SecurityPrimaryButton(
        key: const ValueKey('set_password_button'),
        label: 'Set password',
        isLoading: _isSaving,
        onPressed: _submit,
      ),
      children: [
        SecurityPasswordField(
          key: const ValueKey('password_field'),
          toggleKey: const ValueKey('password_visibility_toggle'),
          controller: _passwordController,
          label: 'Password',
          hintText: 'Enter your password',
          enabled: !_isSaving,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.newPassword],
          onChanged: (_) => _onChanged(),
          onSubmitted: (_) => _confirmFocus.requestFocus(),
        ),
        const SizedBox(height: 12),
        PasswordStrengthMeter(password: password),
        const SizedBox(height: 10),
        PasswordRequirementRow(
          met: password.length >= AuthService.minPasswordLength,
        ),
        const SizedBox(height: 20),
        SecurityPasswordField(
          key: const ValueKey('confirm_password_field'),
          toggleKey: const ValueKey('confirm_password_visibility_toggle'),
          controller: _confirmController,
          focusNode: _confirmFocus,
          label: 'Confirm password',
          hintText: 'Re-enter your password',
          enabled: !_isSaving,
          textInputAction: TextInputAction.done,
          autofillHints: const [AutofillHints.newPassword],
          errorText: _hasMismatch ? 'Passwords do not match' : null,
          onChanged: (_) => _onChanged(),
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: 14),
        SecurityErrorBanner(message: _errorMessage),
      ],
    );
  }
}
