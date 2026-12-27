import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart';
import 'package:local_auth_darwin/local_auth_darwin.dart';
import 'package:locker/models/vault_settings.dart';
import 'package:locker/services/vault_service.dart';

const _secureStorageChannel =
    MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
const _autoKillChannel = MethodChannel('com.mossapps.locker/autokill');

class SecureStorageHarness {
  final Map<String, String> values = {};
  final List<String> reads = [];
  final List<String> writes = [];
  final Set<String> failReadKeys = {};
  final Set<String> failWriteKeys = {};

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, (call) async {
      final args = (call.arguments ?? {}) as Map;
      final key = args['key'] as String?;
      switch (call.method) {
        case 'read':
          if (key != null) reads.add(key);
          if (key != null && failReadKeys.contains(key)) {
            throw PlatformException(
              code: 'storage_error',
              message: 'simulated read failure',
            );
          }
          return values[key];
        case 'write':
          if (key != null) writes.add(key);
          if (key != null && failWriteKeys.contains(key)) {
            throw PlatformException(
              code: 'storage_error',
              message: 'simulated write failure',
            );
          }
          if (key != null) values[key] = args['value'] as String;
          return null;
        case 'delete':
          if (key != null) values.remove(key);
          return null;
        case 'deleteAll':
          values.clear();
          return null;
        case 'containsKey':
          return values.containsKey(key);
        case 'readAll':
          return Map<String, String>.from(values);
        default:
          return null;
      }
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_autoKillChannel, (call) async => null);
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_autoKillChannel, null);
  }
}

class FakeVaultService extends VaultService {
  FakeVaultService({
    this.settings = const VaultSettings(kdfIterations: 1000),
  });

  VaultSettings settings;
  final List<bool> clearedDecoyFlags = [];

  @override
  Future<VaultSettings> getSettings() async => settings;

  @override
  Future<void> clearVault({bool isDecoy = false}) async {
    clearedDecoyFlags.add(isDecoy);
  }
}

class FakeLocalAuthentication extends LocalAuthentication {
  bool available = true;
  Future<bool> Function()? onAuthenticate;

  @override
  Future<bool> get canCheckBiometrics async => available;

  @override
  Future<bool> isDeviceSupported() async => available;

  @override
  Future<List<BiometricType>> getAvailableBiometrics() async =>
      available ? <BiometricType>[BiometricType.fingerprint] : const [];

  @override
  Future<bool> authenticate({
    required String localizedReason,
    Iterable<AuthMessages> authMessages = const <AuthMessages>[
      IOSAuthMessages(),
      AndroidAuthMessages(),
    ],
    bool biometricOnly = false,
    bool sensitiveTransaction = true,
    bool persistAcrossBackgrounding = false,
  }) {
    final callback = onAuthenticate;
    if (callback == null) return Future.value(true);
    return callback();
  }
}
