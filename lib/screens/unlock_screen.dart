import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../themes/app_colors.dart';
import '../models/unlock_configuration.dart';
import '../models/unlock_result.dart';
import '../models/unlock_security.dart';
import '../services/performance_marks.dart';
import '../services/unlock_coordinator.dart';
import '../utils/pbkdf2_isolate.dart';
import '../widgets/adaptive_logo.dart';
import '../widgets/pin_input_widget.dart';
import '../widgets/unlock_loading_placeholder.dart';

// Unlock screen for returning users.
class UnlockScreen extends ConsumerStatefulWidget {
  const UnlockScreen({super.key, this.coordinator});

  final UnlockCoordinator? coordinator;

  @override
  ConsumerState<UnlockScreen> createState() => _UnlockScreenState();
}

class _UnlockScreenState extends ConsumerState<UnlockScreen>
    with WidgetsBindingObserver {
  late final UnlockCoordinator _coordinator;
  String? _authMethod;
  String? _errorMessage;
  bool _isLoading = true;
  bool _isAuthenticating = false;
  bool _autofillEnabled = false;
  bool _biometricEnabled = false;
  bool _isBiometricAuthenticating = false;
  String _biometricLabel = 'Biometric';
  String? _backupAuthMethod;
  bool _showingBackupAuth = false;
  final TextEditingController _passwordController = TextEditingController();
  final PinInputController _pinController = PinInputController();
  UnlockSecurityState _unlockSecurityState = const UnlockSecurityState();
  Timer? _lockoutTimer;

  static const _fast = Duration(milliseconds: 200);
  bool _cleanupFailed = false;
  bool _loadFailed = false;
  bool _autoBiometricAttempted = false;
  bool _stateRefreshInFlight = false;
  int _initRequestId = 0;

  @override
  void initState() {
    super.initState();
    _coordinator = widget.coordinator ?? UnlockCoordinator();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_initializeUnlockState());
  }

  @override
  void dispose() {
    _initRequestId++;
    WidgetsBinding.instance.removeObserver(this);
    _lockoutTimer?.cancel();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        !_isLoading &&
        !_cleanupFailed &&
        !_loadFailed &&
        !_isAuthenticating) {
      unawaited(_refreshSecurityState());
    }
  }

  Future<void> _initializeUnlockState() async {
    PerformanceMarks.unlockScreenInit();
    if (PerformanceMarks.enabled) {
      unawaited(
        verifyNativePbkdf2().then(PerformanceMarks.pbkdf2SelfCheck),
      );
    }
    final requestId = ++_initRequestId;
    try {
      await _coordinator.readyToAuthenticate;
    } catch (_) {
      if (mounted && requestId == _initRequestId) {
        setState(() {
          _cleanupFailed = true;
          _isLoading = false;
          _errorMessage =
              'Could not clear temporary vault content. Retry to unlock.';
        });
      }
      return;
    }
    if (!mounted || requestId != _initRequestId) return;

    final UnlockConfiguration config;
    try {
      config = await _coordinator.loadConfiguration();
    } catch (_) {
      if (mounted && requestId == _initRequestId) {
        setState(() {
          _loadFailed = true;
          _isLoading = false;
          _errorMessage = 'Unable to load unlock settings.';
        });
      }
      return;
    }

    if (!mounted || requestId != _initRequestId) return;

    setState(() {
      _authMethod = config.authMethod;
      _unlockSecurityState = config.securityState;
      _backupAuthMethod = config.backupAuthMethod;
      _autofillEnabled = config.autofillEnabled;
      _biometricEnabled = config.biometricEnabled;
      _isLoading = false;
      _cleanupFailed = false;
      _loadFailed = false;
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) PerformanceMarks.unlockScreenReadyFrame();
    });
    _syncLockoutTimer();
    if (config.biometricEnabled && config.authMethod != 'biometric') {
      unawaited(_loadBiometricLabel());
    }

    // Auto-trigger biometric once if that's the method.
    if (config.authMethod == 'biometric' &&
        !config.securityState.isLockedOut &&
        !_coordinator.hasAuthenticated &&
        !_autoBiometricAttempted) {
      _autoBiometricAttempted = true;
      unawaited(_handleBiometricAuth(showError: false));
    }
  }

  Future<void> _loadBiometricLabel() async {
    try {
      final label = await _coordinator.getBiometricDisplayName();
      if (!mounted || label.isEmpty) return;
      setState(() => _biometricLabel = label);
    } catch (_) {
      // Keep the generic label.
    }
  }

  Future<void> _refreshSecurityState() async {
    if (_stateRefreshInFlight) return;
    _stateRefreshInFlight = true;
    final requestId = _initRequestId;
    try {
      final state = await _coordinator.refreshSecurityState();
      if (!mounted ||
          requestId != _initRequestId ||
          _isLoading ||
          _cleanupFailed ||
          _loadFailed) {
        return;
      }
      setState(() {
        _unlockSecurityState = state;
      });
      _syncLockoutTimer();
    } catch (_) {
      // Keep the last known state; submission re-validates authoritatively.
    } finally {
      _stateRefreshInFlight = false;
    }
  }

  void _syncLockoutTimer() {
    _lockoutTimer?.cancel();
    _lockoutTimer = null;
    if (!_unlockSecurityState.isLockedOut) return;

    _lockoutTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        _lockoutTimer?.cancel();
        return;
      }
      if (_unlockSecurityState.isLockedOut) {
        setState(() {});
      } else {
        _lockoutTimer?.cancel();
        _lockoutTimer = null;
        unawaited(_refreshSecurityState());
      }
    });
  }

  void _applyFailure(UnlockResult result, String defaultMessage) {
    final state = result.securityState;
    final wipeMessage =
        result.vaultWiped ? ' Vault contents were permanently erased.' : '';
    final lockedOut = state?.isLockedOut ?? false;
    final message = lockedOut
        ? 'Too many failed attempts. Unlock is temporarily unavailable.$wipeMessage'
        : '$defaultMessage$wipeMessage';

    setState(() {
      if (state != null) _unlockSecurityState = state;
      _errorMessage = message;
      _isLoading = false;
    });
    _syncLockoutTimer();
  }

  void _scheduleResultFrameMark() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      PerformanceMarks.unlockResultFrame();
    });
  }

  void _applyResult(
    UnlockResult result, {
    required UnlockMethod method,
    required VoidCallback clearCredential,
    bool showBiometricError = true,
  }) {
    _scheduleResultFrameMark();
    final defaultMessage = switch (method) {
      UnlockMethod.pin => 'Incorrect PIN.',
      UnlockMethod.password => 'Incorrect password.',
      UnlockMethod.biometric => 'Biometric authentication failed.',
    };

    switch (result.status) {
      case UnlockStatus.success:
        PerformanceMarks.unlockSucceeded();
        FocusManager.instance.primaryFocus?.unfocus();
        return;
      case UnlockStatus.busy:
        return;
      case UnlockStatus.invalidCredential:
      case UnlockStatus.lockedOut:
      case UnlockStatus.vaultWiped:
      case UnlockStatus.biometricFailed:
        _applyFailure(result, defaultMessage);
        if (method != UnlockMethod.biometric) {
          clearCredential();
        }
        return;
      case UnlockStatus.biometricCanceled:
        if (showBiometricError) {
          setState(() {
            _errorMessage = 'Biometric authentication was cancelled.';
          });
        }
        return;
      case UnlockStatus.biometricUnavailable:
        if (showBiometricError) {
          setState(() {
            _errorMessage =
                'Biometric authentication is currently unavailable.';
          });
        }
        return;
      case UnlockStatus.biometricKeyError:
        setState(() {
          _errorMessage = _authMethod == 'pin' || _authMethod == 'password'
              ? 'Unable to unlock vault. Please use your PIN or password.'
              : 'Unable to unlock vault. Please use your backup credential.';
        });
        return;
      case UnlockStatus.internalError:
        setState(() {
          _errorMessage = 'Unable to unlock vault. Please try again.';
        });
        if (method != UnlockMethod.biometric) {
          clearCredential();
        }
        return;
    }
  }

  String _formatDuration(Duration duration) {
    final safeDuration = duration.isNegative ? Duration.zero : duration;
    final hours = safeDuration.inHours;
    final minutes = safeDuration.inMinutes.remainder(60);
    final seconds = safeDuration.inSeconds.remainder(60);

    if (hours > 0) {
      return '${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }

    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  Future<void> _handlePinComplete(String pin) async {
    if (_unlockSecurityState.isLockedOut || _isAuthenticating) {
      _pinController.clear();
      return;
    }

    setState(() {
      _isAuthenticating = true;
      _errorMessage = null;
    });
    PerformanceMarks.unlockSubmitted();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      PerformanceMarks.unlockFeedbackFrame();
    });

    var unlocked = false;
    try {
      final result = await _coordinator.unlockWithPin(pin);
      PerformanceMarks.unlockAuthReturned();
      if (!mounted) return;
      unlocked = result.isSuccess;
      _applyResult(
        result,
        method: UnlockMethod.pin,
        clearCredential: _pinController.clear,
      );
    } catch (_) {
      PerformanceMarks.unlockAuthReturned();
      if (mounted) {
        setState(() {
          _errorMessage = 'Unable to unlock vault. Please try again.';
        });
        _pinController.clear();
        _scheduleResultFrameMark();
      }
    } finally {
      // Keep the feedback visible while a successful unlock transitions out.
      if (mounted && !unlocked) {
        setState(() {
          _isAuthenticating = false;
        });
      }
    }
  }

  void _handlePinChanged() {
    // Only trigger rebuild if there's an error to clear
    if (_errorMessage != null) {
      setState(() => _errorMessage = null);
    }
  }

  Future<void> _handlePasswordAuth() async {
    if (_unlockSecurityState.isLockedOut || _isAuthenticating) return;

    final password = _passwordController.text;

    if (password.isEmpty) {
      setState(() => _errorMessage = 'Please enter your password');
      return;
    }

    setState(() {
      _isAuthenticating = true;
      _errorMessage = null;
    });
    PerformanceMarks.unlockSubmitted();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      PerformanceMarks.unlockFeedbackFrame();
    });

    var unlocked = false;
    try {
      final result = await _coordinator.unlockWithPassword(password);
      PerformanceMarks.unlockAuthReturned();
      if (!mounted) return;
      unlocked = result.isSuccess;
      _applyResult(
        result,
        method: UnlockMethod.password,
        clearCredential: _passwordController.clear,
      );
    } catch (_) {
      PerformanceMarks.unlockAuthReturned();
      if (mounted) {
        setState(() {
          _errorMessage = 'Unable to unlock vault. Please try again.';
        });
        _passwordController.clear();
        _scheduleResultFrameMark();
      }
    } finally {
      if (mounted && !unlocked) {
        setState(() => _isAuthenticating = false);
      }
    }
  }

  Future<void> _handleBiometricAuth({bool showError = true}) async {
    if (_unlockSecurityState.isLockedOut || _isAuthenticating) return;

    setState(() {
      _isAuthenticating = true;
      _isBiometricAuthenticating = true;
      if (showError) {
        _errorMessage = null;
      }
    });
    PerformanceMarks.unlockSubmitted();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      PerformanceMarks.unlockFeedbackFrame();
    });

    var unlocked = false;
    try {
      final result = await _coordinator.unlockWithBiometric();
      PerformanceMarks.unlockAuthReturned();
      if (!mounted) return;
      unlocked = result.isSuccess;
      _applyResult(
        result,
        method: UnlockMethod.biometric,
        clearCredential: () {},
        showBiometricError: showError,
      );
    } catch (_) {
      PerformanceMarks.unlockAuthReturned();
      if (mounted && showError) {
        setState(() {
          _errorMessage = _authMethod == 'pin' || _authMethod == 'password'
              ? 'Unable to unlock vault. Please use your PIN or password.'
              : 'Unable to unlock vault. Please use your backup credential.';
        });
        _scheduleResultFrameMark();
      }
    } finally {
      if (mounted && !unlocked) {
        setState(() {
          _isAuthenticating = false;
          _isBiometricAuthenticating = false;
        });
      }
    }
  }

  bool get _inputEnabled =>
      !_unlockSecurityState.isLockedOut && !_isAuthenticating;

  @override
  Widget build(BuildContext context) {
    if (_isLoading ||
        (_authMethod == null && !_cleanupFailed && !_loadFailed)) {
      return const UnlockLoadingPlaceholder();
    }

    return Scaffold(
      backgroundColor: context.backgroundColor,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildLogo(),
                  const SizedBox(height: 24),
                  _buildAppName(),
                  const SizedBox(height: 8),
                  _buildInstruction(),
                  const SizedBox(height: 32),
                  _buildAuthWidget(),
                  const SizedBox(height: 16),
                  _buildErrorSlot(),
                  _buildSecuritySlot(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLogo() {
    return Center(
      child: Container(
        width: 88,
        height: 88,
        decoration: BoxDecoration(
          color: context.surfaceColor,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: context.borderColor),
        ),
        child: const Padding(
          padding: EdgeInsets.all(20),
          child: AdaptiveLogo(size: 48),
        ),
      ),
    );
  }

  Widget _buildAppName() {
    return Text(
      'Latch',
      style: TextStyle(
        fontSize: 32,
        fontWeight: FontWeight.w700,
        color: context.textPrimary,
        fontFamily: 'GoogleSansFlex',
        letterSpacing: -0.5,
      ),
      textAlign: TextAlign.center,
    );
  }

  Widget _buildInstruction() {
    final lockedOut = _unlockSecurityState.isLockedOut;
    final String label;

    if (lockedOut) {
      label = 'Vault is temporarily locked';
    } else if (_showingBackupAuth && _backupAuthMethod != null) {
      label = _backupAuthMethod == 'pin'
          ? 'Enter your backup PIN to unlock'
          : 'Enter your backup password to unlock';
    } else {
      label = switch (_authMethod) {
        'pin' => 'Enter your PIN to unlock',
        'password' => 'Enter your password to unlock',
        _ => 'Use biometrics to unlock',
      };
    }

    return Text(
      label,
      style: TextStyle(
        fontSize: 15,
        color: context.textSecondary,
        fontFamily: 'GoogleSansFlex',
      ),
      textAlign: TextAlign.center,
    );
  }

  Widget _buildAuthWidget() {
    if (_cleanupFailed) {
      return FilledButton(
        onPressed: () async {
          setState(() {
            _isLoading = true;
            _cleanupFailed = false;
            _errorMessage = null;
          });
          try {
            await _coordinator.retryCleanup();
          } catch (_) {}
          if (mounted) await _initializeUnlockState();
        },
        child: const Text('Retry cleanup'),
      );
    }
    if (_loadFailed) {
      return FilledButton(
        onPressed: () {
          setState(() {
            _isLoading = true;
            _loadFailed = false;
            _errorMessage = null;
          });
          unawaited(_initializeUnlockState());
        },
        child: const Text('Retry'),
      );
    }
    if (_authMethod == 'biometric' && _showingBackupAuth) {
      return _wrapAutofill(_buildBackupAuthWidget());
    }
    if (_authMethod == 'pin') {
      return _buildCredentialAuth(_wrapAutofill(_buildPinAuth()));
    } else if (_authMethod == 'password') {
      return _buildCredentialAuth(_wrapAutofill(_buildPasswordAuth()));
    } else if (_authMethod == 'biometric') {
      return _buildBiometricAuth();
    }
    return const SizedBox.shrink();
  }

  Widget _buildCredentialAuth(Widget primary) {
    if (!_biometricEnabled) return primary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildQuickBiometricButton(),
        const SizedBox(height: 16),
        primary,
      ],
    );
  }

  String get _quickUnlockLabel {
    switch (_biometricLabel) {
      case 'Fingerprint':
        return 'Use fingerprint';
      case 'Face ID':
        return 'Use Face ID';
      case 'Biometric':
        return 'Use biometrics';
      default:
        return 'Use $_biometricLabel';
    }
  }

  Widget _buildQuickBiometricButton() {
    return OutlinedButton.icon(
      key: const ValueKey('quick_biometric_unlock_button'),
      onPressed: _inputEnabled ? () => _handleBiometricAuth() : null,
      style: OutlinedButton.styleFrom(
        foregroundColor: context.textPrimary,
        minimumSize: const Size.fromHeight(52),
        side: BorderSide(color: context.borderColor),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        textStyle: const TextStyle(
          fontFamily: 'GoogleSansFlex',
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
      ),
      icon: _isBiometricAuthenticating
          ? SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: context.accentColor,
              ),
            )
          : Icon(Icons.fingerprint, color: context.accentColor, size: 22),
      label: Text(_quickUnlockLabel),
    );
  }

  Widget _wrapAutofill(Widget child) {
    if (!_autofillEnabled) return child;
    return AutofillGroup(child: child);
  }

  Widget _buildPinAuth() {
    return PinInputWidget(
      onPinComplete: _handlePinComplete,
      onPinChanged: _handlePinChanged,
      errorMessage: _errorMessage,
      controller: _pinController,
      enabled: _inputEnabled,
      autofillEnabled: _autofillEnabled,
      isLoading: _isAuthenticating,
      loadingLabel: 'Unlocking\u2026',
    );
  }

  Widget _buildPasswordAuth() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PasswordInputField(
          controller: _passwordController,
          enabled: _inputEnabled,
          autofillEnabled: _autofillEnabled,
          onChanged: (_) {
            if (_errorMessage != null) {
              setState(() => _errorMessage = null);
            }
          },
          onSubmitted: _handlePasswordAuth,
        ),
        const SizedBox(height: 16),
        _buildUnlockButton(),
      ],
    );
  }

  Widget _buildBiometricAuth() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(child: _buildFingerprintButton()),
        if (_backupAuthMethod != null) ...[
          const SizedBox(height: 20),
          Center(
            child: TextButton(
              onPressed: _inputEnabled
                  ? () {
                      setState(() {
                        _showingBackupAuth = true;
                        _errorMessage = null;
                      });
                    }
                  : null,
              child: Text(
                _backupAuthMethod == 'pin'
                    ? 'Use Backup PIN'
                    : 'Use Backup Password',
                style: TextStyle(
                  color: context.textSecondary,
                  fontFamily: 'GoogleSansFlex',
                  fontSize: 14,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildFingerprintButton() {
    return Semantics(
      button: true,
      label: 'Unlock with biometrics',
      child: Material(
        color:
            context.accentColor.withValues(alpha: _inputEnabled ? 0.12 : 0.06),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _inputEnabled ? () => _handleBiometricAuth() : null,
          child: SizedBox(
            width: 88,
            height: 88,
            child: Center(
              child: _isAuthenticating
                  ? SizedBox(
                      width: 28,
                      height: 28,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: context.accentColor,
                      ),
                    )
                  : Icon(
                      Icons.fingerprint,
                      size: 44,
                      color: _inputEnabled
                          ? context.accentColor
                          : context.textTertiary,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBackupAuthWidget() {
    final isPin = _backupAuthMethod == 'pin';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isPin) _buildPinAuth() else _buildPasswordAuth(),
        const SizedBox(height: 8),
        Center(
          child: TextButton(
            onPressed: _inputEnabled
                ? () {
                    setState(() {
                      _showingBackupAuth = false;
                      _errorMessage = null;
                      _passwordController.clear();
                      _pinController.clear();
                    });
                  }
                : null,
            child: Text(
              'Use biometric instead',
              style: TextStyle(
                color: context.textSecondary,
                fontFamily: 'GoogleSansFlex',
                fontSize: 14,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildUnlockButton() {
    final onColor = Theme.of(context).colorScheme.onPrimary;

    return FilledButton(
      onPressed: _inputEnabled ? _handlePasswordAuth : null,
      style: FilledButton.styleFrom(
        backgroundColor: context.accentColor,
        foregroundColor: onColor,
        disabledBackgroundColor: context.accentColor.withValues(alpha: 0.35),
        minimumSize: const Size.fromHeight(52),
        textStyle: const TextStyle(
          fontFamily: 'GoogleSansFlex',
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
      ),
      child: _isAuthenticating
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: onColor,
                  ),
                ),
                const SizedBox(width: 12),
                const Text('Unlocking\u2026'),
              ],
            )
          : const Text('Unlock'),
    );
  }

  Widget _buildErrorSlot() {
    if (_errorMessage == null) {
      return const SizedBox(width: double.infinity);
    }
    return Semantics(
      liveRegion: true,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, size: 18, color: AppColors.error),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              _errorMessage!,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.error,
                fontSize: 14,
                height: 1.3,
                fontFamily: 'GoogleSansFlex',
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Lockout countdown / attempts-remaining notice. Only takes space when
  // there is something at stake to tell the user.
  Widget _buildSecuritySlot() {
    final state = _unlockSecurityState;
    final Color color;
    final IconData icon;
    final String message;

    if (state.isLockedOut) {
      color = AppColors.error;
      icon = Icons.lock_clock;
      message =
          'Too many failed attempts. Try again in ${_formatDuration(state.remainingLockout)}.';
    } else if (state.protectionEnabled && state.failedAttempts > 0) {
      final beforeWipe = state.attemptsRemainingBeforeWipe;
      if (beforeWipe != null) {
        color = AppColors.error;
        icon = Icons.warning_amber_rounded;
        message =
            '$beforeWipe attempts remaining before your vault is permanently erased.';
      } else {
        color = context.isDarkMode ? AppColors.darkWarning : AppColors.warning;
        icon = Icons.warning_amber_rounded;
        message =
            '${state.attemptsRemainingBeforeLockout} attempts remaining before temporary lockout.';
      }
    } else {
      return const SizedBox(width: double.infinity);
    }

    return AnimatedSize(
      duration: _fast,
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: color,
                  fontSize: 13,
                  height: 1.3,
                  fontFamily: 'GoogleSansFlex',
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PasswordInputField extends StatefulWidget {
  const _PasswordInputField({
    required this.controller,
    required this.enabled,
    required this.autofillEnabled,
    required this.onChanged,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final bool enabled;
  final bool autofillEnabled;
  final ValueChanged<String> onChanged;
  final VoidCallback onSubmitted;

  @override
  State<_PasswordInputField> createState() => _PasswordInputFieldState();
}

class _PasswordInputFieldState extends State<_PasswordInputField> {
  bool _obscure = true;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: widget.controller,
      autofocus: true,
      enabled: widget.enabled,
      obscureText: _obscure,
      autofillHints:
          widget.autofillEnabled ? const [AutofillHints.password] : null,
      style: TextStyle(
        fontFamily: 'GoogleSansFlex',
        fontSize: 16,
        color: context.textPrimary,
      ),
      decoration: InputDecoration(
        labelText: 'Password',
        hintText: 'Enter your password',
        labelStyle: TextStyle(
          fontFamily: 'GoogleSansFlex',
          color: context.textSecondary,
        ),
        hintStyle: TextStyle(
          fontFamily: 'GoogleSansFlex',
          color: context.textTertiary,
        ),
        suffixIcon: IconButton(
          icon: Icon(
            _obscure
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
            color: context.textTertiary,
          ),
          onPressed: widget.enabled
              ? () => setState(() => _obscure = !_obscure)
              : null,
        ),
        filled: true,
        fillColor: context.backgroundSecondary,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: context.borderColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: context.borderColor),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: context.borderColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: context.accentColor, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: context.isDarkMode ? AppColors.darkError : AppColors.error,
          ),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: context.isDarkMode ? AppColors.darkError : AppColors.error,
            width: 1.6,
          ),
        ),
      ),
      onChanged: widget.onChanged,
      onSubmitted: (_) => widget.onSubmitted(),
    );
  }
}
