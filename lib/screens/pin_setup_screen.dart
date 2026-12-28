import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../utils/toast_utils.dart';
import '../widgets/pin_input_widget.dart';
import '../widgets/security/current_credential_verifier.dart';
import '../widgets/security/security_components.dart';
import '../widgets/security/security_setup_scaffold.dart';
import 'fingerprint_setup_screen.dart';
import 'gallery_vault_screen.dart';

enum _PinSetupStep { verify, create, confirm }

class PinSetupScreen extends StatefulWidget {
  const PinSetupScreen({
    super.key,
    this.authService,
    this.isChange = false,
    this.currentAuthMethod,
  });

  final AuthService? authService;
  final bool isChange;
  final String? currentAuthMethod;

  @override
  State<PinSetupScreen> createState() => _PinSetupScreenState();
}

class _PinSetupScreenState extends State<PinSetupScreen> {
  late final AuthService _authService;
  _PinSetupStep _step = _PinSetupStep.create;
  bool _isInitializing = false;
  bool _isSaving = false;
  String? _currentMethod;
  String? _backupMethod;
  String? _firstPin;
  String? _errorMessage;
  int _attempt = 0;

  @override
  void initState() {
    super.initState();
    _authService = widget.authService ?? AuthService();
    if (widget.isChange) {
      _step = _PinSetupStep.verify;
      _isInitializing = true;
      _loadCurrentCredentialInfo();
    }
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
        _step = hasPrimary ? _PinSetupStep.verify : _PinSetupStep.create;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isInitializing = false;
        _step = _PinSetupStep.create;
      });
    }
  }

  void _handleBack() {
    if (_isSaving || _isInitializing) return;
    switch (_step) {
      case _PinSetupStep.confirm:
        setState(() {
          _step = _PinSetupStep.create;
          _firstPin = null;
          _errorMessage = null;
          _attempt++;
        });
      case _PinSetupStep.create:
        if (widget.isChange && _currentMethod != null) {
          setState(() {
            _step = _PinSetupStep.verify;
            _firstPin = null;
            _errorMessage = null;
            _attempt++;
          });
        } else {
          Navigator.of(context).maybePop();
        }
      case _PinSetupStep.verify:
        Navigator.of(context).maybePop();
    }
  }

  void _clearError() {
    if (_errorMessage != null) {
      setState(() => _errorMessage = null);
    }
  }

  void _handlePinComplete(String pin) {
    if (_isSaving) return;
    if (_step == _PinSetupStep.create) {
      setState(() {
        _firstPin = pin;
        _step = _PinSetupStep.confirm;
        _errorMessage = null;
        _attempt++;
      });
      return;
    }
    if (_step != _PinSetupStep.confirm) return;

    if (pin != _firstPin) {
      setState(() {
        _firstPin = null;
        _step = _PinSetupStep.create;
        _errorMessage = 'PINs do not match. Please try again.';
        _attempt++;
      });
      return;
    }
    _savePin(pin);
  }

  Future<void> _savePin(String pin) async {
    if (_isSaving) return;
    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    bool ok;
    try {
      ok = widget.isChange
          ? await _authService.setPINAfterVerification(pin)
          : await _authService.createPIN(pin);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;

    if (!ok) {
      setState(() {
        _isSaving = false;
        _errorMessage = 'Failed to save PIN. Please try again.';
        _attempt++;
      });
      return;
    }

    if (widget.isChange) {
      ToastUtils.showSuccess('PIN changed successfully');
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
        _step == _PinSetupStep.verify &&
        _currentMethod != null) {
      return CurrentCredentialVerifier(
        authService: _authService,
        currentMethod: _currentMethod!,
        backupMethod: _backupMethod,
        onBack: _handleBack,
        onVerified: () {
          setState(() {
            _step = _PinSetupStep.create;
            _errorMessage = null;
            _firstPin = null;
            _attempt++;
          });
        },
      );
    }

    final isConfirm = _step == _PinSetupStep.confirm;
    return SecuritySetupScaffold(
      icon: Icons.lock_outline,
      title: isConfirm ? 'Confirm your PIN' : 'Create your PIN',
      subtitle: isConfirm
          ? 'Enter your 6-digit PIN again to confirm.'
          : 'Enter a 6-digit PIN to secure your vault.',
      onBack: _handleBack,
      children: [
        PinInputWidget(
          key: ValueKey('${_step.name}-$_attempt'),
          showCard: false,
          showHeader: false,
          focusOnTap: false,
          enabled: !_isSaving,
          isLoading: _isSaving,
          loadingLabel: 'Saving PIN…',
          errorMessage: _errorMessage,
          onPinChanged: _clearError,
          onPinComplete: _handlePinComplete,
        ),
        const SizedBox(height: 16),
        SecurityErrorBanner(message: _errorMessage),
      ],
    );
  }
}
