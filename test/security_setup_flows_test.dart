import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:locker/models/vault_settings.dart';
import 'package:locker/screens/change_security_screen.dart';
import 'package:locker/screens/fingerprint_setup_screen.dart';
import 'package:locker/screens/password_setup_screen.dart';
import 'package:locker/screens/pin_setup_screen.dart';
import 'package:locker/services/auth_service.dart';
import 'package:locker/services/session_service.dart';
import 'package:locker/themes/app_theme.dart';
import 'package:locker/widgets/pin_input_widget.dart';
import 'package:locker/widgets/security/current_credential_verifier.dart';
import 'package:locker/widgets/security/pin_indicator_row.dart';
import 'package:locker/widgets/security/security_password_field.dart';

class _FakeAuthService extends AuthService {
  String? authMethod = 'pin';
  String? backupMethod;
  bool autofillEnabled = false;
  bool biometricEnabled = false;
  bool setAutofillResult = true;
  bool disableQuickUnlockResult = true;

  BiometricAvailability availability = const BiometricAvailability(
    status: BiometricAvailabilityStatus.available,
    types: <BiometricType>[BiometricType.fingerprint],
  );
  String biometricDisplayName = 'Fingerprint';
  int availabilityCalls = 0;

  BiometricAuthenticationResult quickUnlockResult =
      const BiometricAuthenticationResult(
    status: BiometricAuthenticationStatus.success,
  );
  int enableQuickUnlockCalls = 0;
  int disableQuickUnlockCalls = 0;

  String? expectedPin;
  String? expectedPassword;
  bool verifyPinResult = true;
  bool verifyPasswordResult = true;
  bool verifyBackupPinResult = true;
  bool verifyBackupPasswordResult = true;
  int verifyPinCalls = 0;
  int verifyPasswordCalls = 0;
  int verifyBiometricCalls = 0;
  BiometricAuthenticationResult verifyBiometricResult =
      const BiometricAuthenticationResult(
    status: BiometricAuthenticationStatus.canceled,
  );

  bool createPinResult = true;
  bool createPasswordResult = true;
  bool applyPinResult = true;
  bool applyPasswordResult = true;
  final List<String> createdPins = [];
  final List<String> createdPasswords = [];
  final List<String> appliedPins = [];
  final List<String> appliedPasswords = [];

  bool setupBiometricResult = true;

  @override
  Future<String?> getAuthMethod() async => authMethod;

  @override
  Future<String?> getBackupAuthMethod() async => backupMethod;

  @override
  Future<bool> isUnlockAutofillEnabled() async => autofillEnabled;

  @override
  Future<bool> setUnlockAutofillEnabled(bool enabled) async {
    if (!setAutofillResult) return false;
    autofillEnabled = enabled;
    return true;
  }

  @override
  Future<bool> isBiometricEnabled() async => biometricEnabled;

  @override
  Future<BiometricAvailability> getBiometricAvailability() async {
    availabilityCalls++;
    return availability;
  }

  @override
  String getBiometricDisplayName(List<BiometricType> biometrics) =>
      biometricDisplayName;

  @override
  Future<BiometricAuthenticationResult> enableBiometricQuickUnlock() async {
    enableQuickUnlockCalls++;
    if (quickUnlockResult.isSuccess) biometricEnabled = true;
    return quickUnlockResult;
  }

  @override
  Future<bool> disableBiometricQuickUnlock() async {
    disableQuickUnlockCalls++;
    if (!disableQuickUnlockResult) return false;
    biometricEnabled = false;
    return true;
  }

  @override
  Future<bool> createPIN(String pin) async {
    if (!createPinResult) return false;
    createdPins.add(pin);
    authMethod = 'pin';
    return true;
  }

  @override
  Future<bool> createPassword(String password) async {
    if (!createPasswordResult) return false;
    createdPasswords.add(password);
    authMethod = 'password';
    return true;
  }

  @override
  Future<bool> setPINAfterVerification(String newPIN) async {
    appliedPins.add(newPIN);
    if (!applyPinResult) return false;
    authMethod = 'pin';
    return true;
  }

  @override
  Future<bool> setPasswordAfterVerification(String newPassword) async {
    appliedPasswords.add(newPassword);
    if (!applyPasswordResult) return false;
    authMethod = 'password';
    return true;
  }

  @override
  Future<bool> verifyPIN(String pin) async {
    verifyPinCalls++;
    if (expectedPin != null) return pin == expectedPin;
    return verifyPinResult;
  }

  @override
  Future<bool> verifyPassword(String password) async {
    verifyPasswordCalls++;
    if (expectedPassword != null) return password == expectedPassword;
    return verifyPasswordResult;
  }

  @override
  Future<bool> verifyBackupPin(String pin) async => verifyBackupPinResult;

  @override
  Future<bool> verifyBackupPassword(String password) async =>
      verifyBackupPasswordResult;

  @override
  Future<BiometricAuthenticationResult> performBiometricAuthentication({
    String reason = 'Please authenticate to access your locker',
  }) async {
    verifyBiometricCalls++;
    return verifyBiometricResult;
  }

  @override
  Future<bool> setupBiometricAuthentication() async => setupBiometricResult;
}

void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _enterPin(WidgetTester tester, String pin) async {
  for (final char in pin.split('')) {
    await tester.tap(find.byKey(ValueKey('pin_keypad_$char')));
    await tester.pump();
  }
}

Future<void> _pumpRouteHost(
  WidgetTester tester, {
  required WidgetBuilder builder,
  required ValueChanged<bool?> onResult,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.lightTheme,
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async {
                final result = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(builder: builder),
                );
                onResult(result);
              },
              child: const Text('Launch'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Launch'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    SessionService.instance.configure(
      const VaultSettings(
        inactivityLockSeconds: 0,
        backgroundLockDelaySeconds: 0,
      ),
    );
  });

  testWidgets('PIN indicator row shakes when an error is shown',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: const Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: PinIndicatorRow(
                filledCount: 0,
                errorMessage: 'PINs do not match',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    final transforms = tester.widgetList<Transform>(
      find.descendant(
        of: find.byType(PinIndicatorRow),
        matching: find.byType(Transform),
      ),
    );
    expect(
      transforms.any((t) => t.transform.getTranslation().x.abs() > 0.01),
      isTrue,
    );
    await tester.pumpAndSettle();
  });

  testWidgets(
      'PIN setup uses keypad, confirms, recovers from mismatch, offers fingerprint',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService();
    final generationBefore = SessionService.instance.generation;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: PinSetupScreen(authService: fake),
      ),
    );
    await tester.pump();

    expect(find.text('Create your PIN'), findsOneWidget);
    expect(
      find.text('Enter a 6-digit PIN to secure your vault.'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.lock_outline), findsWidgets);
    expect(find.byType(PinInputWidget), findsOneWidget);
    expect(find.byKey(const ValueKey('pin_keypad_1')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('pin_keypad_1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('pin_keypad_2')));
    await tester.pump();
    expect(
        tester
            .widget<PinIndicatorRow>(find.byType(PinIndicatorRow))
            .filledCount,
        2);
    await tester.tap(find.byKey(const ValueKey('pin_keypad_backspace')));
    await tester.pump();
    expect(
        tester
            .widget<PinIndicatorRow>(find.byType(PinIndicatorRow))
            .filledCount,
        1);
    await tester.tap(find.byKey(const ValueKey('pin_keypad_backspace')));
    await tester.pump();
    expect(
        tester
            .widget<PinIndicatorRow>(find.byType(PinIndicatorRow))
            .filledCount,
        0);

    await _enterPin(tester, '123456');
    expect(find.text('Confirm your PIN'), findsOneWidget);

    await _enterPin(tester, '654321');
    expect(find.text('Create your PIN'), findsOneWidget);
    expect(
      find.text('PINs do not match. Please try again.'),
      findsOneWidget,
    );
    expect(
        tester
            .widget<PinIndicatorRow>(find.byType(PinIndicatorRow))
            .filledCount,
        0);
    expect(fake.createdPins, isEmpty);

    await _enterPin(tester, '112233');
    expect(find.text('Confirm your PIN'), findsOneWidget);
    await _enterPin(tester, '112233');
    await tester.pumpAndSettle();

    expect(fake.createdPins, ['112233']);
    expect(find.text('Unlock with fingerprint'), findsOneWidget);
    // Onboarding stays locked until the fingerprint step is completed.
    expect(SessionService.instance.generation, generationBefore);

    await tester.tap(
      find.byKey(const ValueKey('biometric_maybe_later_button')),
    );
    await tester.pump();
    expect(SessionService.instance.generation, generationBefore + 1);
    expect(SessionService.instance.isUnlocked, isTrue);
  });

  testWidgets('PIN change verifies current PIN before create and confirm',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService()..expectedPin = '111111';
    fake.applyPinResult = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: PinSetupScreen(
          authService: fake,
          isChange: true,
          currentAuthMethod: 'pin',
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Verify your identity'), findsOneWidget);
    await _enterPin(tester, '000000');
    await tester.pump();
    expect(find.text('Incorrect PIN. Please try again.'), findsOneWidget);

    await _enterPin(tester, '111111');
    await tester.pump();
    expect(find.text('Create your PIN'), findsOneWidget);

    await _enterPin(tester, '654321');
    expect(find.text('Confirm your PIN'), findsOneWidget);
    await _enterPin(tester, '654321');
    await tester.pump();
    await tester.pump();

    expect(fake.verifyPinCalls, 2);
    expect(fake.appliedPins, ['654321']);
    expect(find.text('Failed to save PIN. Please try again.'), findsOneWidget);
  });

  testWidgets('password setup shows live strength, requirement and mismatch',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: PasswordSetupScreen(authService: fake),
      ),
    );
    await tester.pump();

    expect(find.text('Create your password'), findsOneWidget);
    expect(find.text('Use a password you can remember.'), findsOneWidget);
    expect(find.byIcon(Icons.key_outlined), findsWidgets);
    expect(find.byType(SecurityPasswordField), findsNWidgets(2));
    expect(find.text('At least 8 characters'), findsOneWidget);
    expect(find.text('Password strength'), findsOneWidget);
    expect(find.text('Set password'), findsOneWidget);

    final passwordField = find.descendant(
      of: find.byKey(const ValueKey('password_field')),
      matching: find.byType(TextField),
    );
    final confirmField = find.descendant(
      of: find.byKey(const ValueKey('confirm_password_field')),
      matching: find.byType(TextField),
    );

    await tester.enterText(passwordField, 'abcdefgh');
    await tester.pump();
    expect(
      find.text('Weak — add length or a mix of letters, numbers, symbols'),
      findsOneWidget,
    );
    // Eight characters satisfies the length requirement even when weak.
    expect(find.byIcon(Icons.check_circle), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked), findsNothing);

    await tester.enterText(passwordField, 'Abcd1234');
    await tester.pump();
    expect(find.text('Strong password'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsOneWidget);

    await tester.enterText(confirmField, 'Abcd123');
    await tester.pump();
    expect(find.text('Passwords do not match'), findsOneWidget);

    await tester.enterText(confirmField, 'Abcd1234');
    await tester.pump();
    expect(find.text('Passwords do not match'), findsNothing);

    await tester.enterText(passwordField, 'Abc');
    await tester.enterText(confirmField, 'Abc');
    await tester.pump();
    expect(find.text('Too short'), findsOneWidget);
    await tester
        .ensureVisible(find.byKey(const ValueKey('set_password_button')));
    await tester.tap(find.byKey(const ValueKey('set_password_button')));
    await tester.pumpAndSettle();
    expect(find.text('Use at least 8 characters'), findsOneWidget);
    expect(fake.createdPasswords, isEmpty);
  });

  testWidgets(
      'password fields toggle independently and support keyboard Next/Done',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: PasswordSetupScreen(authService: fake),
      ),
    );
    await tester.pump();

    final passwordField = find.descendant(
      of: find.byKey(const ValueKey('password_field')),
      matching: find.byType(TextField),
    );
    final confirmField = find.descendant(
      of: find.byKey(const ValueKey('confirm_password_field')),
      matching: find.byType(TextField),
    );

    await tester.enterText(passwordField, 'Abcd1234');
    await tester.pump();
    expect(tester.widget<TextField>(passwordField).obscureText, isTrue);
    expect(tester.widget<TextField>(confirmField).obscureText, isTrue);

    final passwordTextController =
        tester.widget<TextField>(passwordField).controller;
    await tester.tap(
      find.byKey(const ValueKey('password_visibility_toggle')),
    );
    await tester.pump();
    expect(tester.widget<TextField>(passwordField).obscureText, isFalse);
    expect(tester.widget<TextField>(confirmField).obscureText, isTrue);
    expect(passwordTextController?.text, 'Abcd1234');

    await tester.tap(
      find.byKey(const ValueKey('confirm_password_visibility_toggle')),
    );
    await tester.pump();
    expect(tester.widget<TextField>(passwordField).obscureText, isFalse);
    expect(tester.widget<TextField>(confirmField).obscureText, isFalse);

    // Return focus to the first field and advance with Next.
    await tester.enterText(passwordField, 'Abcd1234');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    expect(
      tester.widget<TextField>(confirmField).focusNode?.hasFocus,
      isTrue,
    );

    await tester.enterText(confirmField, 'Abcd1234');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(fake.createdPasswords, ['Abcd1234']);
    expect(find.text('Unlock with fingerprint'), findsOneWidget);
  });

  testWidgets('password change verifies current password before form',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService()..expectedPassword = 'oldpass123';
    fake.applyPasswordResult = false;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: PasswordSetupScreen(
          authService: fake,
          isChange: true,
          currentAuthMethod: 'password',
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Verify your identity'), findsOneWidget);
    final verifyField = find.descendant(
      of: find.byType(SecurityPasswordField),
      matching: find.byType(TextField),
    );
    await tester.enterText(verifyField, 'wrong');
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pump();
    expect(find.text('Incorrect password. Please try again.'), findsOneWidget);

    await tester.enterText(verifyField, 'oldpass123');
    await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
    await tester.pump();
    expect(find.text('Create your password'), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('password_field')),
        matching: find.byType(TextField),
      ),
      'NewPass1',
    );
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('confirm_password_field')),
        matching: find.byType(TextField),
      ),
      'NewPass1',
    );
    await tester.tap(find.byKey(const ValueKey('set_password_button')));
    await tester.pump();
    await tester.pump();

    expect(fake.appliedPasswords, ['NewPass1']);
    expect(
      find.text('Failed to save password. Please try again.'),
      findsOneWidget,
    );
  });

  testWidgets('fingerprint setup enables quick unlock and returns true',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService();
    bool? result;

    await _pumpRouteHost(
      tester,
      onResult: (value) => result = value,
      builder: (_) => FingerprintSetupScreen(authService: fake),
    );

    expect(find.text('Unlock with fingerprint'), findsOneWidget);
    expect(
      find.text("Use your device's fingerprint to quickly open Latch."),
      findsOneWidget,
    );
    expect(
      find.text('Your PIN or password remains available as a backup.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('enable_fingerprint_button')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('biometric_maybe_later_button')),
        findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('enable_fingerprint_button')));
    await tester.pumpAndSettle();

    expect(fake.enableQuickUnlockCalls, 1);
    expect(fake.biometricEnabled, isTrue);
    expect(result, isTrue);
  });

  testWidgets(
      'fingerprint setup distinguishes cancel, failure, lockout and unavailable',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService();
    bool? result;

    await _pumpRouteHost(
      tester,
      onResult: (value) => result = value,
      builder: (_) => FingerprintSetupScreen(authService: fake),
    );

    final cases = <BiometricAuthenticationStatus, String>{
      BiometricAuthenticationStatus.canceled:
          'Biometric setup was cancelled. You can enable it later.',
      BiometricAuthenticationStatus.failed:
          'Biometric authentication failed. Please try again.',
      BiometricAuthenticationStatus.lockedOut:
          'Biometric authentication is temporarily locked. Try again later.',
      BiometricAuthenticationStatus.unavailable:
          'Biometric authentication is currently unavailable.',
    };

    for (final entry in cases.entries) {
      fake.quickUnlockResult = BiometricAuthenticationResult(status: entry.key);
      await tester.tap(find.byKey(const ValueKey('enable_fingerprint_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text(entry.value), findsOneWidget);
      expect(fake.biometricEnabled, isFalse);
    }

    await tester
        .tap(find.byKey(const ValueKey('biometric_maybe_later_button')));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });

  testWidgets(
      'fingerprint setup explains not-enrolled state and opens settings',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService()
      ..availability = const BiometricAvailability(
        status: BiometricAvailabilityStatus.notEnrolled,
        types: <BiometricType>[],
      );
    var openSettingsCalls = 0;
    bool? result;

    await _pumpRouteHost(
      tester,
      onResult: (value) => result = value,
      builder: (_) => FingerprintSetupScreen(
        authService: fake,
        openSettings: () async {
          openSettingsCalls++;
          return true;
        },
      ),
    );

    expect(
        find.text('No fingerprint is set up on this device.'), findsOneWidget);
    expect(
      find.text(
        'Add a fingerprint in your device settings, then return to Latch to enable quick unlock.',
      ),
      findsOneWidget,
    );
    expect(
        find.byKey(const ValueKey('enable_fingerprint_button')), findsNothing);

    await tester
        .tap(find.byKey(const ValueKey('open_biometric_settings_button')));
    await tester.pump();
    expect(openSettingsCalls, 1);

    await tester
        .tap(find.byKey(const ValueKey('biometric_maybe_later_button')));
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });

  testWidgets('fingerprint setup unavailable state can recheck availability',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService()
      ..availability = const BiometricAvailability(
        status: BiometricAvailabilityStatus.unavailable,
        types: <BiometricType>[],
      );
    bool? result;

    await _pumpRouteHost(
      tester,
      onResult: (value) => result = value,
      builder: (_) => FingerprintSetupScreen(authService: fake),
    );

    expect(
      find.text('Biometric unlock is not available on this device.'),
      findsOneWidget,
    );
    expect(
      find.text(
        'This device does not support biometric unlock. You can keep using your PIN or password.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('retry_biometric_availability_button')),
        findsOneWidget);

    final callsBeforeRecheck = fake.availabilityCalls;
    fake.availability = const BiometricAvailability(
      status: BiometricAvailabilityStatus.available,
      types: <BiometricType>[BiometricType.face],
    );
    fake.biometricDisplayName = 'Face ID';
    await tester.tap(
      find.byKey(const ValueKey('retry_biometric_availability_button')),
    );
    await tester.pump();
    await tester.pump();

    expect(fake.availabilityCalls, greaterThan(callsBeforeRecheck));
    expect(find.text('Enable Face ID'), findsOneWidget);

    await tester
        .tap(find.byKey(const ValueKey('biometric_maybe_later_button')));
    await tester.pump();
    expect(result, isFalse);
  });

  testWidgets('onboarding fingerprint step unlocks session only after enable',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService();
    final generationBefore = SessionService.instance.generation;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: FingerprintSetupScreen(isOnboarding: true, authService: fake),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(SessionService.instance.generation, generationBefore);
    await tester.tap(find.byKey(const ValueKey('enable_fingerprint_button')));
    await tester.pump();
    await tester.pump();

    expect(fake.enableQuickUnlockCalls, 1);
    expect(SessionService.instance.generation, generationBefore + 1);
    expect(SessionService.instance.isUnlocked, isTrue);
  });

  testWidgets(
      'current credential verifier distinguishes biometric errors and backup',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService()
      ..verifyBiometricResult = const BiometricAuthenticationResult(
        status: BiometricAuthenticationStatus.canceled,
      );
    var verified = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: CurrentCredentialVerifier(
          authService: fake,
          currentMethod: 'biometric',
          backupMethod: 'pin',
          onVerified: () => verified++,
          onBack: () {},
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('verify_biometric_button')));
    await tester.pump();
    expect(find.text('Biometric verification was cancelled.'), findsOneWidget);
    expect(verified, 0);

    fake.verifyBiometricResult = const BiometricAuthenticationResult(
      status: BiometricAuthenticationStatus.failed,
    );
    await tester.tap(find.byKey(const ValueKey('verify_biometric_button')));
    await tester.pump();
    expect(
      find.text('Biometric verification failed. Please try again.'),
      findsOneWidget,
    );

    fake.verifyBiometricResult = const BiometricAuthenticationResult(
      status: BiometricAuthenticationStatus.success,
    );
    await tester.tap(find.byKey(const ValueKey('verify_biometric_button')));
    await tester.pump();
    expect(verified, 1);
  });

  testWidgets('current credential verifier can fall back to backup PIN',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService();
    var verified = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: CurrentCredentialVerifier(
          authService: fake,
          currentMethod: 'biometric',
          backupMethod: 'pin',
          onVerified: () => verified++,
          onBack: () {},
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('verify_use_backup_button')));
    await tester.pump();
    expect(find.byType(PinInputWidget), findsOneWidget);

    final backupCallsBefore = fake.verifyPinCalls;
    await _enterPin(tester, '123456');
    await tester.pump();
    expect(verified, 1);
    // Backup verification uses verifyBackupPin, not the primary verifier.
    expect(fake.verifyPinCalls, backupCallsBefore);
  });

  testWidgets(
      'security settings shows method, toggles fingerprint state at a glance',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService()..biometricEnabled = true;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: ChangeSecurityScreen(authService: fake),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('Security'), findsOneWidget);
    expect(find.text('Vault access'), findsOneWidget);
    expect(find.text('Current unlock method'), findsOneWidget);
    expect(find.text('PIN'), findsWidgets);
    expect(find.text('Switch to password'), findsOneWidget);
    expect(find.text('Additional security'), findsOneWidget);
    expect(find.text('Credential autofill'), findsOneWidget);
    expect(find.text('ON'), findsOneWidget);
    expect(find.text('Quick unlock enabled'), findsOneWidget);

    final fingerprintSwitch = find.byKey(
      const ValueKey('fingerprint_quick_unlock_switch'),
    );
    expect(tester.widget<SwitchListTile>(fingerprintSwitch).value, isTrue);

    await tester.tap(fingerprintSwitch);
    await tester.pumpAndSettle();
    expect(fake.disableQuickUnlockCalls, 1);
    expect(fake.biometricEnabled, isFalse);
    expect(find.text('OFF'), findsOneWidget);
    expect(find.text('Quick unlock disabled'), findsOneWidget);

    await tester.tap(fingerprintSwitch);
    await tester.pumpAndSettle();
    expect(find.text('Unlock with fingerprint'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('enable_fingerprint_button')));
    await tester.pumpAndSettle();
    expect(fake.enableQuickUnlockCalls, 1);
    expect(find.text('ON'), findsOneWidget);
    expect(find.text('Quick unlock enabled'), findsOneWidget);
  });

  testWidgets('security settings shows legacy biometric migration guidance',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService()
      ..authMethod = 'biometric'
      ..backupMethod = null;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: ChangeSecurityScreen(authService: fake),
      ),
    );
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('Biometric'), findsOneWidget);
    expect(find.text('Change biometric'), findsOneWidget);
    expect(find.text('Switch to password'), findsOneWidget);
    expect(find.text('Switch to PIN'), findsOneWidget);
    expect(
      find.text(
        'Fingerprint is the only unlock method on this vault. Switch to a PIN or password to add a backup.',
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('fingerprint_quick_unlock_switch')),
      findsNothing,
    );
  });
}
