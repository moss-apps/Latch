import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/models/vault_settings.dart';
import 'package:locker/models/vaulted_file.dart';
import 'package:locker/providers/vault_providers.dart';
import 'package:locker/services/vault_service.dart';
import 'package:locker/widgets/encrypted_thumbnail.dart';

class _FakeVaultService extends VaultService {
  int thumbnailCalls = 0;
  final List<String> requestedIds = [];

  @override
  Future<Uint8List?> getThumbnailBytes(VaultedFile file) async {
    thumbnailCalls++;
    requestedIds.add(file.id);
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  Future<_FakeVaultService> pumpThumbnail(
    WidgetTester tester, {
    required bool hideEncryptedThumbnails,
  }) async {
    final service = _FakeVaultService();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultServiceProvider.overrideWithValue(service),
          vaultSettingsProvider.overrideWith(
            (_) async => VaultSettings(
              hideEncryptedThumbnails: hideEncryptedThumbnails,
            ),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 100,
              height: 100,
              child: EncryptedThumbnail(file: file),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return service;
  }

  testWidgets('hidden encrypted thumbnails show a type icon without decrypting',
      (tester) async {
    final service = await pumpThumbnail(tester, hideEncryptedThumbnails: true);

    expect(find.byIcon(Icons.image), findsOneWidget);
    expect(service.thumbnailCalls, 0);
  });

  testWidgets('visible encrypted thumbnails still request decrypted bytes',
      (tester) async {
    final service = await pumpThumbnail(tester, hideEncryptedThumbnails: false);

    expect(service.thumbnailCalls, 1);
  });

  testWidgets(
      'offscreen encrypted thumbnails load only once scrolled into view',
      (tester) async {
    tester.view.physicalSize = const Size(400, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final service = _FakeVaultService();
    final files = List.generate(
      10,
      (i) => VaultedFile(
        id: 'item-$i',
        originalName: 'item-$i.jpg',
        vaultPath: '/tmp/item-$i.jpg.enc',
        type: VaultedFileType.image,
        mimeType: 'image/jpeg',
        fileSize: 10,
        dateAdded: DateTime.utc(2024),
        isEncrypted: true,
        encryptionIv: 'iv',
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultServiceProvider.overrideWithValue(service),
          vaultSettingsProvider.overrideWith(
            (_) async => const VaultSettings(),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  for (final item in files)
                    SizedBox(
                      width: 400,
                      height: 100,
                      child: EncryptedThumbnail(file: item),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(service.thumbnailCalls, greaterThan(0));
    expect(service.thumbnailCalls, lessThan(files.length));
    expect(service.requestedIds, contains('item-0'));
    expect(service.requestedIds, isNot(contains('item-9')));

    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -650),
    );
    await tester.pumpAndSettle();

    expect(service.requestedIds, contains('item-9'));
    expect(service.thumbnailCalls, greaterThan(files.length - 4));
  });

  final video = VaultedFile(
    id: 'clip',
    originalName: 'clip.mp4',
    vaultPath: '/tmp/clip.mp4',
    type: VaultedFileType.video,
    mimeType: 'video/mp4',
    fileSize: 10,
    dateAdded: DateTime.utc(2024),
    isEncrypted: false,
  );

  testWidgets('hidden unencrypted video thumbnails do not extract frames',
      (tester) async {
    final service = _FakeVaultService();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultServiceProvider.overrideWithValue(service),
          vaultSettingsProvider.overrideWith(
            (_) async => const VaultSettings(hideUnencryptedThumbnails: true),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 100,
              height: 100,
              child: VaultThumbnail(file: video),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(service.thumbnailCalls, 0);
  });

  testWidgets('visible unencrypted videos request a generated thumbnail frame',
      (tester) async {
    final service = _FakeVaultService();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultServiceProvider.overrideWithValue(service),
          vaultSettingsProvider.overrideWith(
            (_) async => const VaultSettings(),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 100,
              height: 100,
              child: VaultThumbnail(file: video),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(service.thumbnailCalls, 1);
  });

  test('hideEncryptedThumbnails survives settings JSON round-trip', () {
    final settings =
        const VaultSettings().copyWith(hideEncryptedThumbnails: true);

    expect(
      VaultSettings.fromJson(settings.toJson()).hideEncryptedThumbnails,
      isTrue,
    );
    expect(
      VaultSettings.fromJson(const VaultSettings().toJson())
          .hideEncryptedThumbnails,
      isFalse,
    );
  });
}
