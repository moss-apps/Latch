import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/models/unlock_result.dart';
import 'package:locker/models/vault_settings.dart';
import 'package:locker/services/auth_service.dart';
import 'package:locker/services/decoy_service.dart';
import 'package:locker/services/encryption_service.dart';
import 'package:locker/services/session_service.dart';
import 'package:locker/services/unlock_coordinator.dart';

import 'support/auth_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SecureStorageHarness storage;
  late FakeVaultService vault;
  late FakeLocalAuthentication localAuth;
  late DecoyService decoy;
  late AuthService auth;
  late SessionService session;
  late UnlockCoordinator coordinator;

  void buildCoordinator({
    SessionService? customSession,
  }) {
    session = customSession ?? SessionService(onLock: () async {});
    coordinator = UnlockCoordinator(
      authService: auth,
      sessionService: session,
      decoyService: decoy,
      encryptionService: EncryptionService.instance,
    );
  }

  setUp(() {
    storage = SecureStorageHarness()..install();
    vault = FakeVaultService(
      settings: const VaultSettings(
        kdfIterations: 1000,
        failedUnlockProtectionEnabled: true,
        maxFailedAttemptsBeforeLockout: 5,
        lockoutDurationSeconds: 30,
      ),
    );
    localAuth = FakeLocalAuthentication();
    decoy = DecoyService.test(vaultService: vault);
    auth = AuthService(
      vaultService: vault,
      decoyService: decoy,
      localAuth: localAuth,
    );
    buildCoordinator();
  });

  tearDown(() async {
    await EncryptionService.instance.evictCachedKeys();
    storage.uninstall();
  });

  test('correct PIN unlocks the session and clears attempts + decoy mode',
      () async {
    await auth.createPIN('123456');
    storage.values['failed_unlock_attempts'] = '2';
    storage.values['last_access_mode'] = 'decoy';

    final result = await coordinator.unlockWithPin('123456');

    expect(result.status, UnlockStatus.success);
    expect(result.method, UnlockMethod.pin);
    expect(session.isUnlocked, true);
    expect(storage.values['failed_unlock_attempts'], isNull);
    expect(storage.values['last_access_mode'], 'real');
    expect(decoy.isDecoyModeActive, false);
  });

  test('wrong PIN counts one attempt; correct PIN resets it', () async {
    await auth.createPIN('123456');

    final wrong = await coordinator.unlockWithPin('000000');
    expect(wrong.status, UnlockStatus.invalidCredential);
    expect(wrong.securityState?.failedAttempts, 1);
    expect(session.isUnlocked, false);
    await expectLater(
      EncryptionService.instance.getMasterKey(),
      throwsStateError,
    );

    final right = await coordinator.unlockWithPin('123456');
    expect(right.status, UnlockStatus.success);
    expect(session.isUnlocked, true);
    expect(storage.values['failed_unlock_attempts'], isNull);
  });

  test('password unlock works and wrong password is counted once', () async {
    await auth.createPassword('correct horse battery');

    final wrong = await coordinator.unlockWithPassword('wrong password');
    expect(wrong.status, UnlockStatus.invalidCredential);
    expect(wrong.securityState?.failedAttempts, 1);
    expect(session.isUnlocked, false);

    final right = await coordinator.unlockWithPassword('correct horse battery');
    expect(right.status, UnlockStatus.success);
    expect(session.isUnlocked, true);
  });

  test('duplicate concurrent submissions are rejected as busy and count once',
      () async {
    await auth.createPIN('123456');

    final first = coordinator.unlockWithPin('000000');
    final second = coordinator.unlockWithPin('000000');
    final results = await Future.wait([first, second]);

    expect(
      results.map((r) => r.status).toSet(),
      {UnlockStatus.invalidCredential, UnlockStatus.busy},
    );
    final state = await auth.getUnlockSecurityState();
    expect(state.failedAttempts, 1);
    expect(session.isUnlocked, false);
  });

  test('lockout is authoritative and expires via stored timestamp', () async {
    vault.settings = vault.settings.copyWith(maxFailedAttemptsBeforeLockout: 2);
    await auth.createPIN('123456');

    expect(
      (await coordinator.unlockWithPin('000000')).status,
      UnlockStatus.invalidCredential,
    );
    final locked = await coordinator.unlockWithPin('000000');
    expect(locked.status, UnlockStatus.lockedOut);
    expect(locked.securityState?.isLockedOut, true);

    // Even a correct credential is rejected while locked out.
    final whileLocked = await coordinator.unlockWithPin('123456');
    expect(whileLocked.status, UnlockStatus.lockedOut);
    expect(session.isUnlocked, false);

    storage.values['unlock_lockout_until'] = DateTime.now()
        .subtract(const Duration(seconds: 1))
        .millisecondsSinceEpoch
        .toString();
    final afterExpiry = await coordinator.unlockWithPin('123456');
    expect(afterExpiry.status, UnlockStatus.success);
    expect(session.isUnlocked, true);
  });

  test('wipe threshold wipes real and decoy vaults and records no failure',
      () async {
    vault.settings = const VaultSettings(
      kdfIterations: 1000,
      failedUnlockProtectionEnabled: true,
      maxFailedAttemptsBeforeLockout: 0,
      wipeVaultOnMaxFailedAttempts: true,
      maxFailedAttemptsBeforeWipe: 2,
    );
    await auth.createPIN('123456');

    expect(
      (await coordinator.unlockWithPin('000000')).status,
      UnlockStatus.invalidCredential,
    );
    final wiped = await coordinator.unlockWithPin('000000');

    expect(wiped.status, UnlockStatus.vaultWiped);
    expect(wiped.vaultWiped, true);
    expect(vault.clearedDecoyFlags, [false, true]);
    expect(session.isUnlocked, false);
    expect(storage.values['failed_unlock_attempts'], '0');
    expect(storage.values['total_failed_unlock_attempts'], '0');
  });

  test('decoy credential opens decoy mode with the same success result',
      () async {
    await auth.createPIN('111111');
    await decoy.enableDecoyMode();
    await decoy.setDecoyPin('222222');

    final result = await coordinator.unlockWithPin('222222');

    expect(result.status, UnlockStatus.success);
    expect(result.method, UnlockMethod.pin);
    expect(result.securityState, isNull);
    expect(session.isUnlocked, true);
    expect(decoy.isDecoyModeActive, true);
    expect(storage.values['last_access_mode'], 'decoy');
  });

  test('decoy key failure still falls through to normal verification',
      () async {
    await auth.createPIN('111111');
    await decoy.enableDecoyMode();
    await decoy.setDecoyPin('222222');
    // Force the decoy key to look wrapped but be incomplete.
    storage.values['vault_decoy_key_version'] = '1';

    final result = await coordinator.unlockWithPin('222222');

    expect(result.status, UnlockStatus.invalidCredential);
    expect(result.securityState?.failedAttempts, 1);
    expect(session.isUnlocked, false);
  });

  test('internal storage error stays locked and does not count an attempt',
      () async {
    await auth.createPIN('123456');
    storage.failReadKeys.add('user_pin_hash');

    final result = await coordinator.unlockWithPin('123456');

    expect(result.status, UnlockStatus.internalError);
    expect(session.isUnlocked, false);
    await expectLater(
      EncryptionService.instance.getMasterKey(),
      throwsStateError,
    );
    storage.failReadKeys.clear();
    final state = await auth.getUnlockSecurityState();
    expect(state.failedAttempts, 0);
  });

  test('missing credential slots return internal error without counting',
      () async {
    final result = await coordinator.unlockWithPin('123456');

    expect(result.status, UnlockStatus.internalError);
    expect(session.isUnlocked, false);
    final state = await auth.getUnlockSecurityState();
    expect(state.failedAttempts, 0);
  });

  test('failed session cleanup blocks auth with no failed attempt recorded',
      () async {
    await auth.createPIN('123456');
    final failingSession = SessionService(onLock: () async {
      throw StateError('cleanup failed');
    });
    failingSession.unlock();
    await expectLater(failingSession.lock(), throwsStateError);
    buildCoordinator(customSession: failingSession);

    final result = await coordinator.unlockWithPin('123456');

    expect(result.status, UnlockStatus.internalError);
    expect(failingSession.isUnlocked, false);
    final state = await auth.getUnlockSecurityState();
    expect(state.failedAttempts, 0);
  });

  test('biometric success unlocks the session', () async {
    await auth.createPIN('123456');
    expect(await auth.setupBiometricAuthentication(), true);
    await EncryptionService.instance.evictCachedKeys();
    buildCoordinator();

    final result = await coordinator.unlockWithBiometric();

    expect(result.status, UnlockStatus.success);
    expect(session.isUnlocked, true);
  });

  test('biometric cancel, failure, and unavailability follow failure policy',
      () async {
    await auth.createPIN('123456');
    expect(await auth.setupBiometricAuthentication(), true);
    await EncryptionService.instance.evictCachedKeys();
    buildCoordinator();

    localAuth.onAuthenticate = () async {
      throw PlatformException(code: 'UserCanceled');
    };
    final canceled = await coordinator.unlockWithBiometric();
    expect(canceled.status, UnlockStatus.biometricCanceled);
    expect(session.isUnlocked, false);

    localAuth.onAuthenticate = () async => false;
    final failed = await coordinator.unlockWithBiometric();
    expect(failed.status, UnlockStatus.biometricFailed);
    expect(failed.securityState?.failedAttempts, 1);
    expect(session.isUnlocked, false);

    localAuth.available = false;
    final unavailable = await coordinator.unlockWithBiometric();
    expect(unavailable.status, UnlockStatus.biometricUnavailable);
    final state = await auth.getUnlockSecurityState();
    expect(state.failedAttempts, 1);
  });

  test('biometric key failure requests backup credential without counting',
      () async {
    await auth.createPIN('123456');
    expect(await auth.setupBiometricAuthentication(), true);
    await EncryptionService.instance.evictCachedKeys();
    storage.values.remove('vault_biometric_kwk');
    buildCoordinator();

    final result = await coordinator.unlockWithBiometric();

    expect(result.status, UnlockStatus.biometricKeyError);
    expect(session.isUnlocked, false);
    final state = await auth.getUnlockSecurityState();
    expect(state.failedAttempts, 0);
  });
}
