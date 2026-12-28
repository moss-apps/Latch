import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/models/accent_color.dart';
import 'package:locker/models/vault_settings.dart';
import 'package:locker/models/vaulted_file.dart';
import 'package:locker/providers/theme_provider.dart';
import 'package:locker/providers/vault_providers.dart';
import 'package:locker/services/vault_service.dart';
import 'package:locker/themes/app_theme.dart';
import 'package:locker/widgets/encrypted_thumbnail.dart';
import 'package:locker/widgets/gallery/gallery_grid_skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PendingThumbnailVaultService extends VaultService {
  final Completer<Uint8List?> completer = Completer<Uint8List?>();

  @override
  Future<Uint8List?> getThumbnailBytes(VaultedFile file) => completer.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('gallery loading uses a lightweight static grid skeleton',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.getDarkTheme(AccentColors.blue),
        home: const Scaffold(body: GalleryGridSkeleton()),
      ),
    );

    expect(find.byType(GalleryGridSkeleton), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    final grid = tester.widget<GridView>(find.byType(GridView));
    expect(grid.physics, isA<NeverScrollableScrollPhysics>());
    expect(
      find.descendant(
        of: find.byType(GalleryGridSkeleton),
        matching: find.byType(DecoratedBox),
      ),
      findsWidgets,
    );
  });

  testWidgets('encrypted thumbnail loading placeholder avoids per-tile spinner',
      (tester) async {
    final service = _PendingThumbnailVaultService();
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

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultServiceProvider.overrideWithValue(service),
          vaultSettingsProvider.overrideWith(
            (_) async => const VaultSettings(),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.getDarkTheme(AccentColors.blue),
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
    await tester.pump();
    await tester.pump();

    expect(find.byType(EncryptedThumbnail), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(service.completer.isCompleted, false);
  });

  test('theme and accent are available synchronously after provider rebuild',
      () async {
    SharedPreferences.setMockInitialValues({
      'theme_mode': ThemeMode.dark.index,
      'accent_color': AccentColors.teal.id,
    });

    final first = ProviderContainer();
    addTearDown(first.dispose);
    expect(first.read(themeModeProvider), ThemeMode.light);
    expect(first.read(accentColorProvider).id, AccentColors.blue.id);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(first.read(themeModeProvider), ThemeMode.dark);
    expect(first.read(accentColorProvider).id, AccentColors.teal.id);

    final rebuilt = ProviderContainer();
    addTearDown(rebuilt.dispose);
    expect(rebuilt.read(themeModeProvider), ThemeMode.dark);
    expect(rebuilt.read(accentColorProvider).id, AccentColors.teal.id);
  });
}
