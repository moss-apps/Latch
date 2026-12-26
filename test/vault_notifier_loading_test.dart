import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/models/vaulted_file.dart';
import 'package:locker/providers/vault_providers.dart';
import 'package:locker/services/vault_service.dart';

class _FakeVaultService extends VaultService {
  _FakeVaultService({required this.ready});

  final bool ready;
  int getAllCalls = 0;

  @override
  bool get isFileIndexInitialized => ready;

  @override
  Future<List<VaultedFile>> getAllFiles({bool isDecoy = false}) async {
    getAllCalls++;
    return [file];
  }
}

final file = VaultedFile(
  id: 'photo',
  originalName: 'photo.jpg',
  vaultPath: '/tmp/photo.jpg.enc',
  type: VaultedFileType.image,
  mimeType: 'image/jpeg',
  fileSize: 10,
  dateAdded: DateTime.utc(2024),
  isEncrypted: true,
  encryptionIv: 'iv',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('VaultNotifier waits for explicit load before file index is ready',
      () async {
    final service = _FakeVaultService(ready: false);
    final container = ProviderContainer(overrides: [
      vaultServiceProvider.overrideWithValue(service),
    ]);
    addTearDown(container.dispose);

    container.listen(vaultNotifierProvider, (_, __) {});
    await Future<void>.delayed(Duration.zero);

    expect(container.read(vaultNotifierProvider).isLoading, true);
    expect(service.getAllCalls, 0);

    await container.read(vaultNotifierProvider.notifier).loadFiles();

    expect(container.read(vaultNotifierProvider).value, [file]);
    expect(service.getAllCalls, 1);
  });

  test(
      'VaultNotifier auto-loads after initialization and replaceFiles skips it',
      () async {
    final service = _FakeVaultService(ready: true);
    final container = ProviderContainer(overrides: [
      vaultServiceProvider.overrideWithValue(service),
    ]);
    addTearDown(container.dispose);

    container.listen(vaultNotifierProvider, (_, __) {});
    await Future<void>.delayed(Duration.zero);

    expect(container.read(vaultNotifierProvider).value, [file]);
    expect(service.getAllCalls, 1);

    container.read(vaultNotifierProvider.notifier).replaceFiles(const []);

    expect(container.read(vaultNotifierProvider).value, isEmpty);
    expect(service.getAllCalls, 1);
  });
}
