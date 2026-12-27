import 'package:flutter_test/flutter_test.dart';
import 'package:locker/models/vault_settings.dart';
import 'package:locker/services/decoy_service.dart';
import 'package:locker/services/encryption_service.dart';

import 'support/auth_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SecureStorageHarness storage;
  late FakeVaultService vault;
  late DecoyService decoy;

  setUp(() {
    storage = SecureStorageHarness()..install();
    vault = FakeVaultService(
      settings: const VaultSettings(kdfIterations: 1000),
    );
    decoy = DecoyService.test(vaultService: vault);
  });

  tearDown(() async {
    await EncryptionService.instance.evictCachedKeys();
    storage.uninstall();
  });

  test('disabled decoy mode does not read credential metadata', () async {
    final result = await decoy.checkIfDecoyCredential('123456');

    expect(result.isDecoy, false);
    expect(storage.reads, contains('decoy_mode_enabled'));
    expect(storage.reads, isNot(contains('decoy_pin_hash')));
    expect(storage.reads, isNot(contains('decoy_password_hash')));
    expect(storage.reads, isNot(contains('decoy_pin_salt')));
  });

  test('enabled but unconfigured decoy skips salt and iteration reads',
      () async {
    await decoy.enableDecoyMode();
    storage.reads.clear();

    final result = await decoy.checkIfDecoyCredential('123456');

    expect(result.isDecoy, false);
    expect(
        storage.reads, containsAll(['decoy_mode_enabled', 'decoy_pin_hash']));
    expect(storage.reads, contains('decoy_password_hash'));
    expect(storage.reads, isNot(contains('decoy_pin_salt')));
    expect(storage.reads, isNot(contains('decoy_pin_iterations')));
    expect(storage.reads, isNot(contains('decoy_password_salt')));
  });

  test('matches decoy PIN and skips absent password metadata', () async {
    await decoy.enableDecoyMode();
    await decoy.setDecoyPin('123456');
    storage.reads.clear();

    final match = await decoy.checkIfDecoyCredential('123456');
    expect(match.isDecoy, true);
    expect(match.credentialType, CredentialType.pin);

    storage.reads.clear();
    final mismatch = await decoy.checkIfDecoyCredential('654321');
    expect(mismatch.isDecoy, false);
    expect(storage.reads, contains('decoy_password_hash'));
    expect(storage.reads, isNot(contains('decoy_password_salt')));
  });

  test('matches decoy password', () async {
    await decoy.enableDecoyMode();
    await decoy.setDecoyPassword('decoy-password');

    final result = await decoy.checkIfDecoyCredential('decoy-password');
    expect(result.isDecoy, true);
    expect(result.credentialType, CredentialType.password);
  });

  test('ambiguous six-digit credential matches PIN before password', () async {
    await decoy.enableDecoyMode();
    await decoy.setDecoyPin('123456');
    await decoy.setDecoyPassword('123456');

    final result = await decoy.checkIfDecoyCredential('123456');
    expect(result.isDecoy, true);
    expect(result.credentialType, CredentialType.pin);
  });

  test('disabling decoy mode stops credential checks', () async {
    await decoy.enableDecoyMode();
    await decoy.setDecoyPin('123456');
    await decoy.disableDecoyMode();
    storage.reads.clear();

    final result = await decoy.checkIfDecoyCredential('123456');
    expect(result.isDecoy, false);
    expect(storage.reads, isNot(contains('decoy_pin_hash')));
  });
}
