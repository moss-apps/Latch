import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:locker/models/vaulted_file.dart';
import 'package:locker/services/encryption_service.dart';
import 'package:locker/services/file_service.dart';
import 'package:locker/services/file_operation_gate.dart';
import 'package:locker/services/thumbnail_service.dart';
import 'package:locker/services/vault_store.dart';

class _FakeStore implements VaultStore {
  _FakeStore(this.root, this.files);

  final Directory root;
  List<VaultedFile> files;
  int saveCalls = 0;

  @override
  Future<List<VaultedFile>> loadFileIndex({
    bool isDecoy = false,
    bool forceReload = false,
  }) async =>
      files;

  @override
  Future<void> saveFileIndex({
    bool isDecoy = false,
    bool strict = false,
    bool allowEmpty = false,
    Set<String> removedIds = const {},
  }) async {
    saveCalls++;
  }

  @override
  Future<Directory> ensureVaultDirectory() async => root;

  @override
  Future<Directory> ensureDecoyDirectory() async => root;

  @override
  Future<void> deleteFileIfExists(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeEncryption implements EncryptionService {
  @override
  int get cacheGeneration => 0;

  @override
  bool isCurrentSession(int generation) => true;

  @override
  int detectFileFormat(String filePath) => 1;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestThumbnailService extends ThumbnailService {
  _TestThumbnailService(
    super.store,
    super.encryption,
    this.output,
  );

  final Uint8List output;
  int generateCalls = 0;

  @override
  Future<Uint8List?> generateThumbBytes(
      File plaintext, VaultedFileType type) async {
    generateCalls++;
    return output;
  }
}

Uint8List _frame(int r, int g, int b) {
  final image = img.Image(width: 32, height: 32);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  return Uint8List.fromList(img.encodeJpg(image));
}

void main() {
  test('unencrypted video thumbnail is generated, stored and original kept',
      () async {
    final root = await Directory.systemTemp.createTemp('latch_plain_video');
    addTearDown(() => root.delete(recursive: true));
    final videoFile = File('${root.path}/videos/clip.mp4');
    await videoFile.parent.create(recursive: true);
    await videoFile.writeAsBytes(const [1, 2, 3, 4]);

    final file = VaultedFile(
      id: 'plain-clip',
      originalName: 'clip.mp4',
      vaultPath: videoFile.path,
      type: VaultedFileType.video,
      mimeType: 'video/mp4',
      fileSize: 4,
      dateAdded: DateTime.utc(2024),
      isEncrypted: false,
    );
    final store = _FakeStore(root, [file]);
    final output = _frame(120, 180, 240);
    final thumbnails = _TestThumbnailService(store, _FakeEncryption(), output);
    final fileService = FileService(store, _FakeEncryption(), thumbnails);
    thumbnails.fileService = fileService;

    final bytes = await thumbnails.getThumbnailBytes(file);

    expect(bytes, output);
    expect(thumbnails.generateCalls, 1);
    expect(await videoFile.exists(), isTrue,
        reason: 'thumbnail generation must not delete an unencrypted source');
    final persisted = store.files.single;
    expect(persisted.thumbnailPath, isNotNull);
    expect(await File(persisted.thumbnailPath!).readAsBytes(), output);
    expect(store.saveCalls, 1);

    // A second widget request is served from the in-memory cache.
    expect(await thumbnails.getThumbnailBytes(persisted), output);
    expect(thumbnails.generateCalls, 1);
  });

  test('black stored plain thumbnail is regenerated automatically', () async {
    final root = await Directory.systemTemp.createTemp('latch_plain_black');
    addTearDown(() => root.delete(recursive: true));
    final videoFile = File('${root.path}/videos/clip.mp4');
    await videoFile.parent.create(recursive: true);
    await videoFile.writeAsBytes(const [1, 2, 3, 4]);
    final thumbDir = Directory('${root.path}/thumbnails');
    await thumbDir.create();
    final blackThumb = File('${thumbDir.path}/plain-clip.thumb.jpg');
    await blackThumb.writeAsBytes(_frame(0, 0, 0));

    final file = VaultedFile(
      id: 'plain-clip',
      originalName: 'clip.mp4',
      vaultPath: videoFile.path,
      type: VaultedFileType.video,
      mimeType: 'video/mp4',
      fileSize: 4,
      dateAdded: DateTime.utc(2024),
      isEncrypted: false,
      thumbnailPath: blackThumb.path,
    );
    final store = _FakeStore(root, [file]);
    final output = _frame(120, 180, 240);
    final thumbnails = _TestThumbnailService(store, _FakeEncryption(), output);
    thumbnails.fileService = FileService(store, _FakeEncryption(), thumbnails);

    final bytes = await thumbnails.getThumbnailBytes(file);

    expect(bytes, output);
    expect(thumbnails.generateCalls, 1);
    expect(await File(blackThumb.path).readAsBytes(), output);
    expect(FileOperationGate.instance.isBusy, isFalse);
  });

  test('valid stored plain thumbnail is reused without extraction', () async {
    final root = await Directory.systemTemp.createTemp('latch_plain_valid');
    addTearDown(() => root.delete(recursive: true));
    final videoFile = File('${root.path}/videos/clip.mp4');
    await videoFile.parent.create(recursive: true);
    await videoFile.writeAsBytes(const [1, 2, 3, 4]);
    final thumbDir = Directory('${root.path}/thumbnails');
    await thumbDir.create();
    final existing = _frame(20, 120, 200);
    final thumb = File('${thumbDir.path}/plain-clip.thumb.jpg');
    await thumb.writeAsBytes(existing);

    final file = VaultedFile(
      id: 'plain-clip',
      originalName: 'clip.mp4',
      vaultPath: videoFile.path,
      type: VaultedFileType.video,
      mimeType: 'video/mp4',
      fileSize: 4,
      dateAdded: DateTime.utc(2024),
      isEncrypted: false,
      thumbnailPath: thumb.path,
    );
    final store = _FakeStore(root, [file]);
    final thumbnails =
        _TestThumbnailService(store, _FakeEncryption(), _frame(0, 0, 0));
    thumbnails.fileService = FileService(store, _FakeEncryption(), thumbnails);

    expect(await thumbnails.getThumbnailBytes(file), existing);
    expect(thumbnails.generateCalls, 0);
  });
}
