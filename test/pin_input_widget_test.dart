import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/models/unlock_configuration.dart';
import 'package:locker/models/unlock_result.dart';
import 'package:locker/models/unlock_security.dart';
import 'package:locker/screens/unlock_screen.dart';
import 'package:locker/services/unlock_coordinator.dart';
import 'package:locker/themes/app_theme.dart';
import 'package:locker/widgets/pin_input_widget.dart';
import 'package:locker/widgets/security/security_password_field.dart';
import 'package:locker/widgets/unlock_loading_placeholder.dart';

class _FakeCoordinator extends UnlockCoordinator {
  _FakeCoordinator(this.config);

  UnlockConfiguration config;
  String biometricDisplayName = 'Fingerprint';
  Future<UnlockConfiguration> Function()? onLoad;
  Future<UnlockResult> Function(String)? onPin;
  Future<UnlockResult> Function(String)? onPassword;
  Future<UnlockResult> Function()? onBiometric;
  Future<UnlockSecurityState> Function()? onRefresh;

  @override
  Future<String> getBiometricDisplayName() async => biometricDisplayName;

  int loadCalls = 0;
  int refreshCalls = 0;
  int pinCalls = 0;
  int passwordCalls = 0;
  int biometricCalls = 0;

  @override
  Future<void> get readyToAuthenticate => Future<void>.value();

  @override
  bool get hasAuthenticated => false;

  @override
  Future<void> retryCleanup() async {}

  @override
  Future<UnlockConfiguration> loadConfiguration() async {
    loadCalls++;
    return onLoad?.call() ?? config;
  }

  @override
  Future<UnlockSecurityState> refreshSecurityState() async {
    refreshCalls++;
    return onRefresh?.call() ?? config.securityState;
  }

  @override
  Future<UnlockResult> unlockWithPin(String pin) async {
    pinCalls++;
    return onPin?.call(pin) ??
        const UnlockResult(
            status: UnlockStatus.success, method: UnlockMethod.pin);
  }

  @override
  Future<UnlockResult> unlockWithPassword(String password) async {
    passwordCalls++;
    return onPassword?.call(password) ??
        const UnlockResult(
            status: UnlockStatus.success, method: UnlockMethod.password);
  }

  @override
  Future<UnlockResult> unlockWithBiometric() async {
    biometricCalls++;
    return onBiometric?.call() ??
        const UnlockResult(
            status: UnlockStatus.success, method: UnlockMethod.biometric);
  }
}

UnlockConfiguration _config({
  String? authMethod = 'pin',
  String? backupAuthMethod,
  bool autofill = false,
  bool biometricEnabled = false,
  UnlockSecurityState securityState = const UnlockSecurityState(),
}) {
  return UnlockConfiguration(
    authMethod: authMethod,
    securityState: securityState,
    backupAuthMethod: backupAuthMethod,
    autofillEnabled: autofill,
    biometricEnabled: biometricEnabled,
  );
}

Future<void> _pumpUnlock(
  WidgetTester tester,
  _FakeCoordinator coordinator,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.lightTheme,
      home: UnlockScreen(key: UniqueKey(), coordinator: coordinator),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets('PIN widget emits changes, completes at six digits, and clears',
      (tester) async {
    var changes = 0;
    String? completed;
    final controller = PinInputController();

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: PinInputWidget(
            controller: controller,
            onPinChanged: () => changes++,
            onPinComplete: (pin) => completed = pin,
          ),
        ),
      ),
    );

    expect(find.byType(AnimatedScale), findsNWidgets(6));

    for (final value in ['1', '12', '123', '1234', '12345']) {
      await tester.enterText(find.byType(TextField), value);
      await tester.pump();
      expect(completed, isNull);
    }
    await tester.enterText(find.byType(TextField), '123456');
    await tester.pump();

    expect(changes, 6);
    expect(completed, '123456');
    expect(
      tester
          .widgetList<AnimatedScale>(find.byType(AnimatedScale))
          .every((indicator) => indicator.scale == 1),
      true,
    );

    controller.clear();
    await tester.pump();
    expect(
      tester
          .widgetList<AnimatedScale>(find.byType(AnimatedScale))
          .every((indicator) => indicator.scale == 0),
      true,
    );
  });

  testWidgets('disabled PIN widget ignores input', (tester) async {
    var completed = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: PinInputWidget(
            enabled: false,
            onPinComplete: (_) => completed++,
          ),
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), '123456');
    await tester.pump();
    expect(completed, 0);
  });

  testWidgets('tapping blank card area focuses the PIN input', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 340,
              child: PinInputWidget(onPinComplete: (_) {}),
            ),
          ),
        ),
      ),
    );

    final focusNode =
        tester.widget<TextField>(find.byType(TextField)).focusNode!;
    expect(focusNode.hasFocus, isFalse);

    final cardTopLeft = tester.getTopLeft(find.byType(PinInputWidget));
    await tester.tapAt(cardTopLeft + const Offset(4, 4));
    await tester.pump();

    expect(focusNode.hasFocus, isTrue);
  });

  testWidgets(
      'unlock screen shows branded placeholder while configuration loads',
      (tester) async {
    final coordinator = _FakeCoordinator(_config());
    final loadCompleter = Completer<UnlockConfiguration>();
    coordinator.onLoad = () => loadCompleter.future;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: UnlockScreen(key: UniqueKey(), coordinator: coordinator),
      ),
    );
    expect(find.byType(UnlockLoadingPlaceholder), findsOneWidget);
    expect(find.text('Preparing unlock…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    loadCompleter.complete(_config());
    await tester.pump();
    await tester.pump();
    expect(find.byType(UnlockLoadingPlaceholder), findsNothing);
    expect(find.text('Enter your PIN to unlock'), findsOneWidget);
  });

  testWidgets('unlock screen loads config once and submits PIN once',
      (tester) async {
    final coordinator = _FakeCoordinator(_config());
    final completer = Completer<UnlockResult>();
    coordinator.onPin = (_) => completer.future;

    await _pumpUnlock(tester, coordinator);
    expect(coordinator.loadCalls, 1);
    expect(find.text('Enter your PIN to unlock'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '123456');
    await tester.pump();
    expect(coordinator.pinCalls, 1);
    expect(find.text('Unlocking…'), findsOneWidget);

    // A second six-digit callback while authenticating must not resubmit.
    tester.widget<PinInputWidget>(find.byType(PinInputWidget)).onPinComplete(
          '000000',
        );
    await tester.pump();
    expect(coordinator.pinCalls, 1);

    completer.complete(const UnlockResult(
      status: UnlockStatus.invalidCredential,
      method: UnlockMethod.pin,
      securityState: UnlockSecurityState(failedAttempts: 1),
    ));
    await tester.pump();

    expect(find.text('Incorrect PIN.'), findsOneWidget);
    expect(find.text('Unlocking…'), findsNothing);
  });

  testWidgets('successful PIN unlock keeps Unlocking feedback while leaving',
      (tester) async {
    final coordinator = _FakeCoordinator(_config());
    final completer = Completer<UnlockResult>();
    coordinator.onPin = (_) => completer.future;

    await _pumpUnlock(tester, coordinator);
    await tester.enterText(find.byType(TextField), '123456');
    await tester.pump();
    expect(find.text('Unlocking…'), findsOneWidget);

    completer.complete(const UnlockResult(
      status: UnlockStatus.success,
      method: UnlockMethod.pin,
    ));
    await tester.pump();
    await tester.pump();

    expect(find.text('Unlocking…'), findsOneWidget);
    expect(find.text('Incorrect PIN.'), findsNothing);
  });

  testWidgets(
      'password field keeps text on visibility toggle and blocks duplicates',
      (tester) async {
    final coordinator = _FakeCoordinator(_config(authMethod: 'password'));
    final completer = Completer<UnlockResult>();
    coordinator.onPassword = (_) => completer.future;

    await _pumpUnlock(tester, coordinator);
    expect(find.text('Enter your password to unlock'), findsOneWidget);
    expect(find.byType(SecurityPasswordField), findsOneWidget);
    expect(
      find.byKey(const ValueKey('unlock_password_field')),
      findsOneWidget,
    );

    final field = find.byType(TextField);
    await tester.enterText(field, 'secret-password');
    await tester.pump();
    expect(tester.widget<TextField>(field).obscureText, true);

    final toggle = find.byIcon(Icons.visibility_outlined);
    await tester.tap(toggle);
    await tester.pump();
    expect(tester.widget<TextField>(field).obscureText, false);
    expect(
      tester.widget<TextField>(field).controller?.text,
      'secret-password',
    );
    expect(coordinator.passwordCalls, 0);

    await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
    await tester.pump();
    expect(coordinator.passwordCalls, 1);
    expect(find.text('Unlocking…'), findsOneWidget);

    // Button is disabled and keyboard Done is guarded while authenticating.
    final button = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(button.onPressed, isNull);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(coordinator.passwordCalls, 1);

    completer.complete(const UnlockResult(
      status: UnlockStatus.internalError,
      method: UnlockMethod.password,
    ));
    await tester.pump();
    expect(
        find.text('Unable to unlock vault. Please try again.'), findsOneWidget);
    expect(find.text('Unlocking…'), findsNothing);
  });

  testWidgets(
      'lockout countdown does not poll storage and resume refreshes once',
      (tester) async {
    final lockedState = UnlockSecurityState(
      protectionEnabled: true,
      failedAttempts: 0,
      maxFailedAttemptsBeforeLockout: 5,
      lockoutDurationSeconds: 3600,
      lockoutUntil: DateTime.now().add(const Duration(hours: 1)),
    );
    final coordinator = _FakeCoordinator(_config(securityState: lockedState));
    coordinator.onRefresh = () async => const UnlockSecurityState(
          protectionEnabled: true,
          maxFailedAttemptsBeforeLockout: 5,
          lockoutDurationSeconds: 30,
        );

    await _pumpUnlock(tester, coordinator);
    expect(find.textContaining('Too many failed attempts'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    expect(coordinator.refreshCalls, 0);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(coordinator.refreshCalls, 1);
    expect(find.textContaining('Too many failed attempts'), findsNothing);
  });

  testWidgets('biometric auto-trigger runs once and cancel respects showError',
      (tester) async {
    final coordinator = _FakeCoordinator(
      _config(authMethod: 'biometric', backupAuthMethod: 'pin'),
    );
    coordinator.onBiometric = () async => const UnlockResult(
          status: UnlockStatus.biometricCanceled,
          method: UnlockMethod.biometric,
        );

    await _pumpUnlock(tester, coordinator);
    await tester.pump();
    expect(coordinator.biometricCalls, 1);
    expect(find.text('Biometric authentication was cancelled.'), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(coordinator.refreshCalls, 1);
    expect(coordinator.biometricCalls, 1);

    await tester.tap(find.byIcon(Icons.fingerprint));
    await tester.pump();
    expect(coordinator.biometricCalls, 2);
    expect(
      find.text('Biometric authentication was cancelled.'),
      findsOneWidget,
    );
  });

  testWidgets(
      'PIN quick unlock shows fingerprint button alongside PIN fallback',
      (tester) async {
    final coordinator = _FakeCoordinator(_config(biometricEnabled: true));
    coordinator.biometricDisplayName = 'Fingerprint';
    coordinator.onBiometric = () async => const UnlockResult(
          status: UnlockStatus.biometricCanceled,
          method: UnlockMethod.biometric,
        );

    await _pumpUnlock(tester, coordinator);
    await tester.pump();

    expect(find.byKey(const ValueKey('quick_biometric_unlock_button')),
        findsOneWidget);
    expect(find.text('Use fingerprint'), findsOneWidget);
    expect(find.text('Enter your PIN to unlock'), findsOneWidget);
    expect(find.byType(PinInputWidget), findsOneWidget);

    await tester
        .tap(find.byKey(const ValueKey('quick_biometric_unlock_button')));
    await tester.pump();
    expect(coordinator.biometricCalls, 1);
    expect(
      find.text('Biometric authentication was cancelled.'),
      findsOneWidget,
    );
    expect(find.byType(PinInputWidget), findsOneWidget);

    // Primary PIN fallback still works after a biometric cancellation.
    await tester.enterText(find.byType(TextField), '123456');
    await tester.pump();
    expect(coordinator.pinCalls, 1);
  });

  testWidgets(
      'password quick unlock labels biometric type and keeps password fallback',
      (tester) async {
    final coordinator = _FakeCoordinator(
      _config(authMethod: 'password', biometricEnabled: true),
    );
    coordinator.biometricDisplayName = 'Face ID';
    coordinator.onBiometric = () async => const UnlockResult(
          status: UnlockStatus.biometricUnavailable,
          method: UnlockMethod.biometric,
        );

    await _pumpUnlock(tester, coordinator);
    await tester.pump();

    expect(find.text('Use Face ID'), findsOneWidget);
    expect(find.text('Enter your password to unlock'), findsOneWidget);

    await tester
        .tap(find.byKey(const ValueKey('quick_biometric_unlock_button')));
    await tester.pump();
    expect(coordinator.biometricCalls, 1);
    expect(
      find.text('Biometric authentication is currently unavailable.'),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextField), 'secret-password');
    await tester.tap(find.widgetWithText(FilledButton, 'Unlock'));
    await tester.pump();
    expect(coordinator.passwordCalls, 1);
  });

  testWidgets(
      'biometric-only unlock uses enrolled label, icon, and accessible controls',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final coordinator = _FakeCoordinator(
      _config(authMethod: 'biometric', backupAuthMethod: 'pin'),
    );
    coordinator.biometricDisplayName = 'Face ID';
    coordinator.onBiometric = () async => const UnlockResult(
          status: UnlockStatus.biometricCanceled,
          method: UnlockMethod.biometric,
        );

    try {
      await _pumpUnlock(tester, coordinator);
      await tester.pump();

      expect(find.text('Use Face ID to unlock'), findsOneWidget);
      expect(find.byIcon(Icons.face_outlined), findsOneWidget);
      expect(
        find.byKey(const ValueKey('biometric_unlock_button')),
        findsOneWidget,
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Unlock with Face ID')),
        isSemantics(
          label: 'Unlock with Face ID',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      expect(find.text('Use Backup PIN'), findsOneWidget);

      await tester.tap(find.text('Use Backup PIN'));
      await tester.pump();

      expect(find.byType(PinInputWidget), findsOneWidget);
      expect(find.text('Enter your 6-digit PIN'), findsNothing);
      expect(find.text('Enter your backup PIN to unlock'), findsOneWidget);
      expect(find.text('Use Face ID instead'), findsOneWidget);

      await tester.ensureVisible(find.text('Use Face ID instead'));
      await tester.pump();
      await tester.tap(find.text('Use Face ID instead'));
      await tester.pump();
      expect(find.text('Use Face ID to unlock'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('unlock password screen fits a small dark layout with large text',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final coordinator = _FakeCoordinator(
      _config(authMethod: 'password', biometricEnabled: true),
    );
    coordinator.biometricDisplayName = 'Face ID';

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(2.0),
          ),
          child: child!,
        ),
        home: UnlockScreen(key: UniqueKey(), coordinator: coordinator),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(tester.takeException(), isNull);
    expect(find.text('Enter your password to unlock'), findsOneWidget);
    expect(find.text('Use Face ID'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('unlock_password_field')),
      findsOneWidget,
    );
  });

  testWidgets(
      'quick unlock biometric key failure steers to credential fallback',
      (tester) async {
    final coordinator = _FakeCoordinator(_config(biometricEnabled: true));
    coordinator.onBiometric = () async => const UnlockResult(
          status: UnlockStatus.biometricKeyError,
          method: UnlockMethod.biometric,
        );

    await _pumpUnlock(tester, coordinator);
    await tester.pump();

    await tester
        .tap(find.byKey(const ValueKey('quick_biometric_unlock_button')));
    await tester.pump();
    expect(
      find.text('Unable to unlock vault. Please use your PIN or password.'),
      findsOneWidget,
    );
    expect(find.byType(PinInputWidget), findsOneWidget);
  });
}
