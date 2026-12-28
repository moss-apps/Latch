import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:locker/models/vault_settings.dart';
import 'package:locker/screens/change_security_screen.dart';
import 'package:locker/screens/password_setup_screen.dart';
import 'package:locker/services/auth_service.dart';
import 'package:locker/services/session_service.dart';
import 'package:locker/themes/app_theme.dart';
import 'package:locker/widgets/pin_input_widget.dart';
import 'package:locker/widgets/security/pin_indicator_row.dart';
import 'package:locker/widgets/security/security_components.dart';
import 'package:locker/widgets/toast_host.dart';

class _FakeAuthService extends AuthService {
  String? authMethod = 'pin';
  String? backupMethod;
  bool autofillEnabled = false;
  bool biometricEnabled = false;
  bool setAutofillResult = true;
  bool failLoad = false;
  int loadCalls = 0;

  BiometricAvailability availability = const BiometricAvailability(
    status: BiometricAvailabilityStatus.available,
    types: <BiometricType>[BiometricType.fingerprint],
  );
  String biometricDisplayName = 'Fingerprint';

  @override
  Future<String?> getAuthMethod() async {
    loadCalls++;
    if (failLoad) throw StateError('storage unavailable');
    return authMethod;
  }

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
  Future<BiometricAvailability> getBiometricAvailability() async =>
      availability;

  @override
  String getBiometricDisplayName(List<BiometricType> biometrics) =>
      biometricDisplayName;

  @override
  Future<bool> verifyPIN(String pin) async => true;

  @override
  Future<bool> verifyPassword(String password) async => true;
}

void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpSecuritySettings(
  WidgetTester tester,
  _FakeAuthService fake, {
  ThemeData? theme,
  Size? surfaceSize,
  double textScale = 1.0,
}) async {
  if (surfaceSize != null) {
    await tester.binding.setSurfaceSize(surfaceSize);
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }
  await tester.pumpWidget(
    MaterialApp(
      theme: theme ?? AppTheme.lightTheme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
        ),
        child: ToastHost(child: child!),
      ),
      home: ChangeSecurityScreen(authService: fake),
    ),
  );
  await tester.pump();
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

  testWidgets('security settings retries after a load failure', (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService()..failLoad = true;

    await _pumpSecuritySettings(tester, fake);

    expect(find.text('Unable to load security settings.'), findsOneWidget);
    final retry = find.byKey(const ValueKey('security_settings_retry'));
    expect(retry, findsOneWidget);

    fake.failLoad = false;
    await tester.tap(retry);
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('Vault access'), findsOneWidget);
    expect(find.text('Unable to load security settings.'), findsNothing);
    expect(fake.loadCalls, 2);
  });

  testWidgets(
      'active method and alternate method open the shared verification flows',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService();

    await _pumpSecuritySettings(tester, fake);

    final currentTile =
        find.byKey(const ValueKey('current_unlock_method_tile'));
    expect(currentTile, findsOneWidget);
    expect(find.text('PIN'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);
    expect(
      find.descendant(
        of: currentTile,
        matching: find.byIcon(Icons.chevron_right),
      ),
      findsOneWidget,
    );
    expect(find.text('Switch to password'), findsOneWidget);
    expect(find.text('Change PIN'), findsNothing);

    await tester.tap(currentTile);
    await tester.pumpAndSettle();
    expect(find.text('Verify your identity'), findsOneWidget);
    expect(find.byType(PinInputWidget), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Switch to password'));
    await tester.pumpAndSettle();
    expect(find.text('Verify your identity'), findsOneWidget);
    expect(find.byType(PinInputWidget), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Vault access'), findsOneWidget);
  });

  testWidgets('failed autofill update keeps switch state and reports an error',
      (tester) async {
    _useTallSurface(tester);
    final fake = _FakeAuthService()
      ..autofillEnabled = true
      ..setAutofillResult = false;

    await _pumpSecuritySettings(tester, fake);

    final autofillSwitch = find.byKey(const ValueKey('autofill_switch'));
    expect(tester.widget<SwitchListTile>(autofillSwitch).value, isTrue);

    await tester.tap(autofillSwitch);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(fake.autofillEnabled, isTrue);
    expect(tester.widget<SwitchListTile>(autofillSwitch).value, isTrue);
    expect(find.text('Unable to disable credential autofill'), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

  testWidgets(
      'security screens remain usable on small screens, large text and dark theme',
      (tester) async {
    for (final theme in [AppTheme.lightTheme, AppTheme.darkTheme]) {
      final fake = _FakeAuthService()..biometricEnabled = true;
      await _pumpSecuritySettings(
        tester,
        fake,
        theme: theme,
        surfaceSize: const Size(320, 568),
        textScale: 2.0,
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Security'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('autofill_switch')),
        200,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('autofill_switch')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Enable Autofill?'), findsOneWidget);
      final dialog = tester.widget<AlertDialog>(find.byType(AlertDialog));
      expect(dialog.scrollable, isTrue);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  });

  testWidgets('PIN keypad and indicators expose accessible semantics',
      (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: PinInputWidget(onPinComplete: (_) {}),
          ),
        ),
      );
      await tester.pump();

      expect(
        tester.getSemantics(find.bySemanticsLabel('1')),
        matchesSemantics(
          label: '1',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Delete last digit')),
        matchesSemantics(
          label: 'Delete last digit',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('0 of 6 digits entered')),
        matchesSemantics(label: '0 of 6 digits entered'),
      );

      await tester.tap(find.bySemanticsLabel('1'));
      await tester.pump();

      expect(
        tester.getSemantics(find.bySemanticsLabel('1 of 6 digits entered')),
        matchesSemantics(label: '1 of 6 digits entered'),
      );
      expect(
        tester
            .widget<PinIndicatorRow>(find.byType(PinIndicatorRow))
            .filledCount,
        1,
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('keypad supports keyboard focus and activation', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: PinInputWidget(onPinComplete: (_) {}),
        ),
      ),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    expect(
      tester.widget<PinIndicatorRow>(find.byType(PinIndicatorRow)).filledCount,
      1,
    );
  });

  testWidgets('password guidance and error banner expose accessible semantics',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final fake = _FakeAuthService();
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: PasswordSetupScreen(authService: fake),
        ),
      );
      await tester.pump();

      expect(
        tester.getSemantics(
          find.bySemanticsLabel('At least 8 characters, not met'),
        ),
        matchesSemantics(label: 'At least 8 characters, not met'),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Password strength')),
        matchesSemantics(label: 'Password strength'),
      );

      final passwordField = find.descendant(
        of: find.byKey(const ValueKey('password_field')),
        matching: find.byType(TextField),
      );
      await tester.enterText(passwordField, 'abcdefgh');
      await tester.pump();

      expect(
        tester.getSemantics(
          find.bySemanticsLabel('At least 8 characters, met'),
        ),
        matchesSemantics(label: 'At least 8 characters, met'),
      );
      expect(
        tester.getSemantics(
          find.bySemanticsLabel(
            'Password strength: Weak — add length or a mix of letters, numbers, symbols',
          ),
        ),
        matchesSemantics(
          label:
              'Password strength: Weak — add length or a mix of letters, numbers, symbols',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Scaffold(
            body: SecurityErrorBanner(message: 'Incorrect PIN.'),
          ),
        ),
      );
      await tester.pump();

      expect(
        tester.getSemantics(find.bySemanticsLabel('Incorrect PIN.')),
        matchesSemantics(label: 'Incorrect PIN.', isLiveRegion: true),
      );
    } finally {
      semantics.dispose();
    }
  });
}
