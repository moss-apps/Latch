import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/models/vault_settings.dart';
import 'package:locker/services/auth_service.dart';
import 'package:locker/services/decoy_service.dart';
import 'package:locker/services/encryption_service.dart';

import 'support/auth_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SecureStorageHarness storage;
  late FakeVaultService vault;
  late AuthService auth;

  setUp(() {
    storage = SecureStorageHarness()..install();
    vault = FakeVaultService(
      settings: const VaultSettings(
        kdfIterations: 1000,
        failedUnlockProtectionEnabled: true,
        maxFailedAttemptsBeforeLockout: 3,
        lockoutDurationSeconds: 1,
      ),
    );
    auth = AuthService(
      vaultService: vault,
      decoyService: DecoyService.test(vaultService: vault),
      localAuth: FakeLocalAuthentication(),
    );
  });

  tearDown(() async {
    await EncryptionService.instance.evictCachedKeys();
    storage.uninstall();
  });

  test('loadUnlockConfiguration returns all unlock settings in one snapshot',
      () async {
    await auth.createPIN('123456');
    await auth.setAuthMethod('pin');
    await auth.setUnlockAutofillEnabled(true);
    storage.values['backup_password_hash'] = 'backup-hash';
    storage.values['failed_unlock_attempts'] = '2';

    final config = await auth.loadUnlockConfiguration();

    expect(config.authMethod, 'pin');
    expect(config.backupAuthMethod, 'password');
    expect(config.autofillEnabled, true);
    expect(config.securityState.failedAttempts, 2);
    expect(config.securityState.protectionEnabled, true);
  });

  test('verifyPIN verifies primary and falls back to backup credential',
      () async {
    await auth.createPIN('123456');
    // Copy the credential to the backup slots, then make the primary hash
    // mismatch so only the backup path can succeed.
    for (final key in [
      'user_pin_hash',
      'user_pin_salt',
      'user_pin_iterations',
    ]) {
      storage.values[key.replaceFirst('user_', 'backup_')] =
          storage.values[key]!;
    }
    storage.values['user_pin_hash'] = 'wrong-primary-hash';

    final snapshot = await auth.getUnlockSecuritySnapshot();
    expect(
      await auth.verifyPINForUnlock('123456', snapshot),
      CredentialVerificationOutcome.matched,
    );
    expect(
      await auth.verifyPINForUnlock('000000', snapshot),
      CredentialVerificationOutcome.invalid,
    );
  });

  test('verifyPIN handles password credentials and rejects wrong values',
      () async {
    await auth.createPassword('correct horse battery');
    final snapshot = await auth.getUnlockSecuritySnapshot();

    expect(
      await auth.verifyPasswordForUnlock('wrong password', snapshot),
      CredentialVerificationOutcome.invalid,
    );
    expect(
      await auth.verifyPasswordForUnlock('correct horse battery', snapshot),
      CredentialVerificationOutcome.matched,
    );
  });

  test('one security snapshot is reused for verification and failure counting',
      () async {
    await auth.createPIN('123456');
    storage.values['failed_unlock_attempts'] = '1';
    storage.reads.clear();

    final snapshot = await auth.getUnlockSecuritySnapshot();
    expect(
      await auth.verifyPINForUnlock('000000', snapshot),
      CredentialVerificationOutcome.invalid,
    );
    final failure =
        await auth.registerFailedUnlockAttempt(snapshot: snapshot);

    expect(failure.state.failedAttempts, 2);
    final securityKeys = {
      'failed_unlock_attempts',
      'total_failed_unlock_attempts',
      'unlock_lockout_until',
    };
    final securityReads =
        storage.reads.where(securityKeys.contains).toList();
    expect(securityReads.length, 3);
    expect(securityReads.toSet(), securityKeys);
  });

  test('absent credential slots resolve to an internal error, not invalid',
      () async {
    final snapshot = await auth.getUnlockSecuritySnapshot();

    expect(
      await auth.verifyPINForUnlock('123456', snapshot),
      CredentialVerificationOutcome.error,
    );
  });

  test('storage read failure returns error rather than counting as invalid',
      () async {
    await auth.createPIN('123456');
    final snapshot = await auth.getUnlockSecuritySnapshot();
    storage.failReadKeys.add('user_pin_hash');

    expect(
      await auth.verifyPINForUnlock('123456', snapshot),
      CredentialVerificationOutcome.error,
    );

    storage.failReadKeys.clear();
    final state = await auth.getUnlockSecurityState();
    expect(state.failedAttempts, 0);
  });

  test('legacy SHA-256 PIN is migrated to PBKDF2 on successful verification',
      () async {
    final legacyHash = sha256.convert(utf8.encode('123456')).toString();
    storage.values['user_pin_hash'] = legacyHash;

    final snapshot = await auth.getUnlockSecuritySnapshot();
    expect(
      await auth.verifyPINForUnlock('123456', snapshot),
      CredentialVerificationOutcome.matched,
    );

    expect(storage.values['user_pin_salt'], isNotNull);
    expect(storage.values['user_pin_iterations'], '1000');
    expect(storage.values['user_pin_hash'], isNot(legacyHash));
  });

  test('failed attempts are counted once and lockout expires authoritatively',
      () async {
    await auth.createPIN('123456');

    final first = await auth.registerFailedUnlockAttempt();
    expect(first.state.failedAttempts, 1);
    expect(first.enteredLockout, false);

    final second = await auth.registerFailedUnlockAttempt();
    expect(second.state.failedAttempts, 2);
    expect(second.state.isLockedOut, false);

    final third = await auth.registerFailedUnlockAttempt();
    expect(third.enteredLockout, true);
    expect(third.state.isLockedOut, true);
    expect(await auth.verifyPIN('123456'), false);

    storage.values['unlock_lockout_until'] = DateTime.now()
        .subtract(const Duration(seconds: 1))
        .millisecondsSinceEpoch
        .toString();
    final expired = await auth.getUnlockSecurityState();
    expect(expired.isLockedOut, false);
    expect(expired.failedAttempts, 0);
    expect(await auth.verifyPIN('123456'), true);
  });
}
