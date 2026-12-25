import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/crypto/key_derivation.dart';
import 'package:locker/crypto/key_wrap.dart';
import 'package:locker/models/album.dart';
import 'package:locker/models/remote_manifest.dart';
import 'package:locker/models/vault_folder.dart';
import 'package:locker/models/vaulted_file.dart';
import 'package:locker/services/desktop_link/restore_controller.dart';
import 'package:locker/services/desktop_link/restore_transaction.dart';
import 'package:locker/services/encryption_service.dart';
import 'package:locker/services/local_store.dart';
import 'package:locker/services/sync_service.dart';
import 'package:locker/services/vault_store.dart';

class _RestoreTestEnv {
  final storage = <String, String>{};
  bool Function(String key, String value)? failWrite;
  late Directory root;
  late Directory vaultRoot;
  late VaultStore store;

  Future<void> init() async {
    root = await Directory('/tmp/opencode').createTemp('latch_restore_tx_');
    await Directory('${root.path}/documents').create(recursive: true);

    const secureChannel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
      final args = (call.arguments ?? {}) as Map;
      final key = args['key'] as String?;
      switch (call.method) {
        case 'read':
          return storage[key];
        case 'write':
          final value = args['value'] as String;
          if (failWrite?.call(key!, value) ?? false) {
            throw PlatformException(code: 'test-write-failed');
          }
          storage[key!] = value;
          return null;
        case 'delete':
          storage.remove(key);
          return null;
        case 'deleteAll':
          storage.clear();
          return null;
        case 'containsKey':
          return storage.containsKey(key);
        case 'readAll':
          return storage;
        default:
          return null;
      }
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (call) async {
      if (call.method == 'getApplicationDocumentsDirectory') {
        return '${root.path}/documents';
      }
      if (call.method == 'getApplicationSupportDirectory') {
        return '${root.path}/support';
      }
      return null;
    });

    final crypto = EncryptionService.instance;
    await crypto.resetKeys();
    store = VaultStore();
    vaultRoot = await store.ensureVaultDirectory();
  }

  Future<void> dispose() async {
    final crypto = EncryptionService.instance;
    try {
      await crypto.resetKeys();
    } catch (_) {}
    for (final channel in [
      'plugins.it_nomads.com/flutter_secure_storage',
      'plugins.flutter.io/path_provider',
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(channel), null);
    }
    try {
      await root.delete(recursive: true);
    } catch (_) {}
  }
}

class _FakeRestoreClient extends DesktopRestoreClient {
  _FakeRestoreClient({
    this.manifestBytes,
    this.download,
    this.failOnNetwork = false,
  });

  Uint8List? manifestBytes;
  Future<DownloadedBlob?> Function(String sha, File staging)? download;
  bool failOnNetwork;
  int manifestCalls = 0;
  int blobCalls = 0;

  @override
  Future<Uint8List> fetchManifest({
    required Uri base,
    required String token,
  }) async {
    manifestCalls++;
    if (failOnNetwork) {
      throw StateError('network must not be used during recovery');
    }
    return manifestBytes!;
  }

  @override
  Future<DownloadedBlob?> downloadBlob({
    required Uri base,
    required String token,
    required String sha,
    required File destination,
    bool Function()? isCancelled,
  }) async {
    blobCalls++;
    if (failOnNetwork) {
      throw StateError('network must not be used during recovery');
    }
    return download!(sha, destination);
  }
}

class _FakePbStore implements LocalStore {
  List<VaultedFile> persisted = [];
  bool failSave = false;
  bool failLoad = false;
  int saveCalls = 0;

  @override
  List<VaultedFile>? cachedFiles;
  @override
  List<Album>? cachedAlbums;
  @override
  List<VaultFolder>? cachedFolders;
  @override
  List<TagInfo>? cachedTags;

  @override
  Future<List<VaultedFile>> loadFileIndex({
    bool isDecoy = false,
    bool forceReload = false,
  }) async {
    if (isDecoy) throw StateError('no decoy');
    if (failLoad) throw StateError('sidecar read failed');
    return List<VaultedFile>.of(persisted);
  }

  @override
  Future<void> saveFileIndex({bool isDecoy = false}) async {
    if (isDecoy) throw StateError('no decoy');
    saveCalls++;
    if (failSave) throw StateError('sidecar save failed');
    persisted = List<VaultedFile>.of(cachedFiles ?? const []);
  }

  @override
  Future<List<Album>> loadAlbums({bool forceReload = false}) async => const [];
  @override
  Future<void> saveAlbums() async {}
  @override
  Future<List<VaultFolder>> loadFolders({bool forceReload = false}) async =>
      const [];
  @override
  Future<void> saveFolders() async {}
  @override
  Future<List<TagInfo>> loadTags({bool forceReload = false}) async => const [];
  @override
  Future<void> saveTags() async {}
  @override
  Future<void> reloadAll() async {}
  @override
  Future<void> wipe({bool isDecoy = false}) async {}
}

ManifestEntry _entry(String id, Uint8List content) {
  final sha = sha256.convert(content).toString();
  return ManifestEntry(
    id: id,
    contentHash: sha,
    modifiedAt: DateTime.utc(2026, 9, 1, 12),
    originalName: '$id.bin',
    type: 'document',
    mimeType: 'application/octet-stream',
    fileSize: content.length,
    dateAdded: DateTime.utc(2026, 8, 30),
    dateModified: DateTime.utc(2026, 9, 1, 12),
    isEncrypted: true,
    encryptionIv: base64Encode(KeyDerivation.generateIV()),
    encryptionAlgorithm: 'aes256Ctr',
    keyDerivationSalt: base64Encode(KeyDerivation.generateFileSalt()),
    kdfIterations: 100000,
  );
}

RemoteManifest _manifest(List<ManifestEntry> entries) => RemoteManifest(
      deviceId: 'restore-tx-test',
      generatedAt: DateTime.utc(2026, 9, 7),
      entries: entries,
    );

Uint8List _bytes(int seed, [int length = 64]) => Uint8List.fromList(
      List<int>.generate(length, (i) => (seed * 53 + i * 19 + 7) & 0xff),
    );

VaultedFile _vaultFile(ManifestEntry entry, String vaultPath) =>
    SyncService.vaultedFileFromEntry(entry, vaultPath: vaultPath);

Future<Map<String, dynamic>> _keybundle(
    String password, Uint8List masterKey) async {
  final salt = KeyDerivation.randomBytes(32);
  final iv = KeyDerivation.generateIV();
  final kwk = await KeyDerivation.argon2id(password, salt);
  final wrapped = KeyWrap.wrap(masterKey, kwk, iv);
  return {
    'wrappedKey': base64Encode(wrapped),
    'wrapSalt': base64Encode(salt),
    'wrapIv': base64Encode(iv),
    'argon2': {
      't': KeyDerivation.argon2Iterations,
      'm': 1 << KeyDerivation.argon2MemoryPowerOf2,
      'p': KeyDerivation.argon2Lanes,
    },
  };
}

List<File> _stagingFiles(Directory vaultRoot) {
  final temp = Directory('${vaultRoot.path}/temp');
  if (!temp.existsSync()) return const [];
  return temp
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.partial'))
      .toList();
}

Future<String> _sha(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

Future<_FakeRestoreClient> _existingVaultSetup(
  _RestoreTestEnv env, {
  required ManifestEntry oldEntry,
  required Uint8List oldBytes,
  required List<ManifestEntry> manifestEntries,
  required Map<String, Uint8List> blobs,
  VaultedFile? keepFile,
}) async {
  final crypto = EncryptionService.instance;
  final master = await crypto.getMasterKey();
  final oldPath =
      SyncService.vaultPathFor(vaultRoot: env.vaultRoot.path, entry: oldEntry);
  await File(oldPath).writeAsBytes(oldBytes);
  final files = <VaultedFile>[_vaultFile(oldEntry, oldPath)];
  if (keepFile != null) files.add(keepFile);
  env.store.cachedFiles = List.of(files);
  await env.store.saveFileIndex(strict: true, allowEmpty: true);

  final manifest =
      SyncService.encryptManifest(_manifest(manifestEntries), master);
  final client = _FakeRestoreClient(
    manifestBytes: manifest,
    download: (sha, staging) async {
      final content = blobs[sha];
      if (content == null) return null;
      await staging.writeAsBytes(content, flush: true);
      return DownloadedBlob(
          bytes: content.length, sha256: sha256.convert(content).toString());
    },
  );
  return client;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'cancellation after an earlier replacement leaves old payload and index intact',
      () async {
    final env = _RestoreTestEnv();
    await env.init();
    addTearDown(env.dispose);

    final oldBytes = _bytes(1);
    final oldEntry = _entry('replaced', oldBytes);
    final newReplaced = _bytes(2);
    final newOther = _bytes(3);
    final e1 = _entry('replaced', newReplaced);
    final e2 = _entry('other', newOther);
    final client = await _existingVaultSetup(
      env,
      oldEntry: oldEntry,
      oldBytes: oldBytes,
      manifestEntries: [e1, e2],
      blobs: {
        e1.contentHash!: newReplaced,
        e2.contentHash!: newOther,
      },
    );
    final authur = env.vaultRoot.path;
    final oldPath =
        SyncService.vaultPathFor(vaultRoot: authur, entry: oldEntry);
    final newPath = SyncService.vaultPathFor(vaultRoot: authur, entry: e1);

    var cancelled = false;
    await expectLater(
      RestoreController(env.store, EncryptionService.instance).restoreIntoVault(
        client: client,
        base: Uri.parse('http://127.0.0.1:1'),
        token: 'token',
        onProgress: (p) {
          if (p.restored == 1) cancelled = true;
        },
        isCancelled: () => cancelled,
      ),
      throwsA(isA<RestoreCancelledException>()),
    );

    expect(client.blobCalls, 1, reason: 'second blob is never downloaded');
    expect(File(oldPath).readAsBytesSync(), oldBytes);
    expect(File(newPath).existsSync(), isFalse);
    expect(_stagingFiles(env.vaultRoot), isEmpty);
    expect(env.storage.containsKey(VaultStore.restoreJournalKey), isFalse);
    final index = await VaultStore().loadFileIndex(forceReload: true);
    final old = index.singleWhere((f) => f.id == 'replaced');
    expect(old.vaultPath, oldPath);
    expect(old.remoteHash, oldEntry.contentHash);
    expect(index.any((f) => f.id == 'other'), isFalse);
  });

  test('a corrupt later blob aborts before publishing and preserves old files',
      () async {
    final env = _RestoreTestEnv();
    await env.init();
    addTearDown(env.dispose);

    final oldBytes = _bytes(4);
    final oldEntry = _entry('first', oldBytes);
    final good = _bytes(5);
    final e1 = _entry('first', good);
    final e2 = _entry('second', _bytes(6));
    final corrupt = _bytes(99);
    final client = await _existingVaultSetup(
      env,
      oldEntry: oldEntry,
      oldBytes: oldBytes,
      manifestEntries: [e1, e2],
      blobs: {
        e1.contentHash!: good,
        e2.contentHash!: corrupt,
      },
    );
    final oldPath = SyncService.vaultPathFor(
        vaultRoot: env.vaultRoot.path, entry: oldEntry);
    final newPath =
        SyncService.vaultPathFor(vaultRoot: env.vaultRoot.path, entry: e1);

    await expectLater(
      RestoreController(env.store, EncryptionService.instance).restoreIntoVault(
        client: client,
        base: Uri.parse('http://127.0.0.1:1'),
        token: 'token',
      ),
      throwsA(isA<StateError>()),
    );

    expect(File(oldPath).readAsBytesSync(), oldBytes);
    expect(File(newPath).existsSync(), isFalse);
    expect(_stagingFiles(env.vaultRoot), isEmpty);
    expect(env.storage.containsKey(VaultStore.restoreJournalKey), isFalse);
    final index = await VaultStore().loadFileIndex(forceReload: true);
    expect(index.map((f) => f.id), ['first']);
    expect(index.single.vaultPath, oldPath);
  });

  test(
      'a failed staged write removes all prior staging and keeps the vault intact',
      () async {
    final env = _RestoreTestEnv();
    await env.init();
    addTearDown(env.dispose);

    final oldBytes = _bytes(7);
    final oldEntry = _entry('one', oldBytes);
    final good = _bytes(8);
    final e1 = _entry('one', good);
    final e2 = _entry('two', _bytes(9));
    final client = await _existingVaultSetup(
      env,
      oldEntry: oldEntry,
      oldBytes: oldBytes,
      manifestEntries: [e1, e2],
      blobs: {e1.contentHash!: good, e2.contentHash!: _bytes(9)},
    );
    final originalDownload = client.download!;
    var calls = 0;
    client.download = (sha, staging) async {
      calls++;
      if (calls == 2) {
        await staging.writeAsBytes([1, 2, 3]);
        throw const FileSystemException('disk full');
      }
      return originalDownload(sha, staging);
    };
    final oldPath = SyncService.vaultPathFor(
        vaultRoot: env.vaultRoot.path, entry: oldEntry);
    final newPath =
        SyncService.vaultPathFor(vaultRoot: env.vaultRoot.path, entry: e1);

    await expectLater(
      RestoreController(env.store, EncryptionService.instance).restoreIntoVault(
        client: client,
        base: Uri.parse('http://127.0.0.1:1'),
        token: 'token',
      ),
      throwsA(isA<FileSystemException>()),
    );

    expect(_stagingFiles(env.vaultRoot), isEmpty);
    expect(File(oldPath).readAsBytesSync(), oldBytes);
    expect(File(newPath).existsSync(), isFalse);
    expect(env.storage.containsKey(VaultStore.restoreJournalKey), isFalse);
    final index = await VaultStore().loadFileIndex(forceReload: true);
    expect(index.single.vaultPath, oldPath);
  });

  test(
      'partial publish failure rolls forward on restart after fixing the write obstacle',
      () async {
    final env = _RestoreTestEnv();
    await env.init();
    addTearDown(env.dispose);

    final oldBytes = _bytes(21);
    final oldEntry = _entry('first', oldBytes);
    final new1 = _bytes(22);
    final new2 = _bytes(23);
    final e1 = _entry('first', new1);
    final e2 = _entry('second', new2);
    final keepBytes = _bytes(24);
    final keepPath = '${env.vaultRoot.path}/documents/keep-publish.bin';
    await File(keepPath).writeAsBytes(keepBytes);
    final keepFile = _vaultFile(_entry('keep', keepBytes), keepPath);
    final client = await _existingVaultSetup(
      env,
      oldEntry: oldEntry,
      oldBytes: oldBytes,
      keepFile: keepFile,
      manifestEntries: [e1, e2],
      blobs: {e1.contentHash!: new1, e2.contentHash!: new2},
    );
    final oldPath = SyncService.vaultPathFor(
        vaultRoot: env.vaultRoot.path, entry: oldEntry);
    final firstDest =
        SyncService.vaultPathFor(vaultRoot: env.vaultRoot.path, entry: e1);
    final secondDest =
        SyncService.vaultPathFor(vaultRoot: env.vaultRoot.path, entry: e2);
    final originalDownload = client.download!;
    var downloadCalls = 0;
    client.download = (sha, staging) async {
      downloadCalls++;
      if (downloadCalls == 1) {
        // Make the second rename fail after the first payload is published.
        await Directory(secondDest).create(recursive: true);
      }
      return originalDownload(sha, staging);
    };

    await expectLater(
      RestoreController(env.store, EncryptionService.instance).restoreIntoVault(
        client: client,
        base: Uri.parse('http://127.0.0.1:1'),
        token: 'token',
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(env.storage[VaultStore.restoreJournalKey], isNotNull);
    expect(File(firstDest).existsSync(), isTrue,
        reason: 'first payload was already published');
    expect(Directory(secondDest).existsSync(), isTrue);
    expect(File(oldPath).readAsBytesSync(), oldBytes,
        reason: 'old payload must survive a partially published transaction');
    expect(File(keepPath).readAsBytesSync(), keepBytes);
    final oldIndex = await VaultStore().loadFileIndex(forceReload: true);
    expect(oldIndex.map((f) => f.id).toSet(), {'first', 'keep'});
    expect(oldIndex.singleWhere((f) => f.id == 'first').vaultPath, oldPath);

    await Directory(secondDest).delete();
    final fresh = VaultStore();
    final recoveryClient = _FakeRestoreClient(failOnNetwork: true);
    final report = await RestoreController(fresh, EncryptionService.instance)
        .restoreIntoVault(
      client: recoveryClient,
      base: Uri.parse('http://127.0.0.1:1'),
      token: 'token',
    );
    expect(report.restored, 2);
    expect(recoveryClient.manifestCalls, 0);
    expect(recoveryClient.blobCalls, 0);
    expect(env.storage.containsKey(VaultStore.restoreJournalKey), isFalse);
    expect(File(oldPath).existsSync(), isFalse);
    expect(File(keepPath).readAsBytesSync(), keepBytes);
    expect(_stagingFiles(env.vaultRoot), isEmpty);
    final recovered = await VaultStore().loadFileIndex(forceReload: true);
    expect(recovered.map((f) => f.id).toSet(), {'first', 'second', 'keep'});
    expect(recovered.singleWhere((f) => f.id == 'first').vaultPath, firstDest);
    expect(
        recovered.singleWhere((f) => f.id == 'second').vaultPath, secondDest);
    expect(await _sha(File(firstDest)), e1.contentHash);
    expect(await _sha(File(secondDest)), e2.contentHash);
  });

  test(
      'failed legacy index save keeps journal; retry on restart recovers and preserves unrelated entries',
      () async {
    final env = _RestoreTestEnv();
    await env.init();
    addTearDown(env.dispose);

    final oldBytes = _bytes(10);
    final oldEntry = _entry('replaced', oldBytes);
    final newBytes = _bytes(11);
    final otherBytes = _bytes(12);
    final e1 = _entry('replaced', newBytes);
    final e2 = _entry('added', otherBytes);
    final keepBytes = _bytes(13);
    final keepPath = '${env.vaultRoot.path}/documents/keep.bin';
    await File(keepPath).writeAsBytes(keepBytes);
    final keepEntry = _entry('keep', keepBytes);
    final keepFile = _vaultFile(keepEntry, keepPath);
    final client = await _existingVaultSetup(
      env,
      oldEntry: oldEntry,
      oldBytes: oldBytes,
      keepFile: keepFile,
      manifestEntries: [e1, e2],
      blobs: {e1.contentHash!: newBytes, e2.contentHash!: otherBytes},
    );
    final oldPath = SyncService.vaultPathFor(
        vaultRoot: env.vaultRoot.path, entry: oldEntry);
    final newPath =
        SyncService.vaultPathFor(vaultRoot: env.vaultRoot.path, entry: e1);
    final addedPath =
        SyncService.vaultPathFor(vaultRoot: env.vaultRoot.path, entry: e2);

    env.failWrite = (key, _) => key == VaultStore.vaultIndexKey;
    await expectLater(
      RestoreController(env.store, EncryptionService.instance).restoreIntoVault(
        client: client,
        base: Uri.parse('http://127.0.0.1:1'),
        token: 'token',
      ),
      throwsA(isA<PlatformException>()),
    );
    env.failWrite = null;

    expect(env.storage[VaultStore.restoreJournalKey], isNotNull);
    expect(File(oldPath).readAsBytesSync(), oldBytes,
        reason: 'superseded path is deleted only after index commit');
    expect(File(newPath).existsSync(), isTrue);
    expect(File(addedPath).existsSync(), isTrue);
    expect(File(keepPath).readAsBytesSync(), keepBytes);
    final oldSaved = await VaultStore().loadFileIndex(forceReload: true);
    expect(oldSaved.map((f) => f.id).toSet(), {'replaced', 'keep'});
    expect(oldSaved.singleWhere((f) => f.id == 'replaced').vaultPath, oldPath);

    // Restart/retry: recovery runs without touching the network and commits
    // the journal to a fresh store.
    final freshStore = VaultStore();
    final recoveryClient = _FakeRestoreClient(failOnNetwork: true);
    final report =
        await RestoreController(freshStore, EncryptionService.instance)
            .restoreIntoVault(
      client: recoveryClient,
      base: Uri.parse('http://127.0.0.1:1'),
      token: 'token',
    );
    expect(report.restored, 2);
    expect(recoveryClient.manifestCalls, 0);
    expect(recoveryClient.blobCalls, 0);
    expect(env.storage.containsKey(VaultStore.restoreJournalKey), isFalse);
    expect(File(oldPath).existsSync(), isFalse);
    expect(File(keepPath).readAsBytesSync(), keepBytes);

    final recovered = await VaultStore().loadFileIndex(forceReload: true);
    expect(recovered.map((f) => f.id).toSet(), {'replaced', 'added', 'keep'});
    final newFile = recovered.singleWhere((f) => f.id == 'replaced');
    expect(newFile.vaultPath, newPath);
    expect(newFile.remoteHash, e1.contentHash);
    expect(recovered.singleWhere((f) => f.id == 'keep').vaultPath, keepPath);
    expect(await _sha(File(newFile.vaultPath)), e1.contentHash);
    final added = recovered.singleWhere((f) => f.id == 'added');
    expect(await _sha(File(added.vaultPath)), e2.contentHash);
    expect(_stagingFiles(env.vaultRoot), isEmpty);

    // Recovery is idempotent once the journal has been cleared.
    expect(await RestoreTransaction.recoverPending(VaultStore()), isNull);
  });

  test('PocketBase commit failure defers recovery until sidecar is attached',
      () async {
    final env = _RestoreTestEnv();
    await env.init();
    addTearDown(env.dispose);

    final oldBytes = _bytes(14);
    final oldEntry = _entry('replaced', oldBytes);
    final newBytes = _bytes(15);
    final e1 = _entry('replaced', newBytes);
    final keepBytes = _bytes(16);
    final keepPath = '${env.vaultRoot.path}/documents/keep-pb.bin';
    await File(keepPath).writeAsBytes(keepBytes);
    final keepFile = _vaultFile(_entry('keep', keepBytes), keepPath);
    final pbOnlyBytes = _bytes(17);
    final pbOnlyPath = '${env.vaultRoot.path}/documents/pb-only.bin';
    await File(pbOnlyPath).writeAsBytes(pbOnlyBytes);
    final pbOnlyFile = _vaultFile(_entry('pb-only', pbOnlyBytes), pbOnlyPath);

    final client = await _existingVaultSetup(
      env,
      oldEntry: oldEntry,
      oldBytes: oldBytes,
      keepFile: keepFile,
      manifestEntries: [e1],
      blobs: {e1.contentHash!: newBytes},
    );
    final pb = _FakePbStore()
      ..persisted = [
        _vaultFile(
            oldEntry,
            SyncService.vaultPathFor(
                vaultRoot: env.vaultRoot.path, entry: oldEntry)),
        keepFile,
        pbOnlyFile,
      ]
      ..failSave = true;
    env.store.pbStore = pb;
    final oldPath = SyncService.vaultPathFor(
        vaultRoot: env.vaultRoot.path, entry: oldEntry);
    final newPath =
        SyncService.vaultPathFor(vaultRoot: env.vaultRoot.path, entry: e1);

    await expectLater(
      RestoreController(env.store, EncryptionService.instance).restoreIntoVault(
        client: client,
        base: Uri.parse('http://127.0.0.1:1'),
        token: 'token',
      ),
      throwsA(isA<StateError>()),
    );
    expect(env.storage[VaultStore.restoreJournalKey], isNotNull);
    expect(File(oldPath).readAsBytesSync(), oldBytes);
    expect(File(keepPath).existsSync(), isTrue);
    expect(File(pbOnlyPath).existsSync(), isTrue);
    final journal = RestoreTransaction.fromJson(
        jsonDecode(env.storage[VaultStore.restoreJournalKey]!)
            as Map<String, dynamic>);
    expect(journal.usesPocketBase, isTrue);
    expect(File(newPath).existsSync(), isTrue);

    final fresh = VaultStore();
    expect(
        await RestoreTransaction.recoverPending(fresh, deferPocketBase: true),
        isNull);
    expect(env.storage.containsKey(VaultStore.restoreJournalKey), isTrue);
    expect(File(oldPath).existsSync(), isTrue,
        reason: 'cleanup waits until both metadata backends are durable');

    pb.failSave = false;
    fresh.pbStore = pb;
    final recovered = await RestoreTransaction.recoverPending(fresh);
    expect(recovered, isNotNull);
    expect(recovered!.id, journal.id);
    expect(env.storage.containsKey(VaultStore.restoreJournalKey), isFalse);
    expect(File(oldPath).existsSync(), isFalse);
    expect(File(newPath).existsSync(), isTrue);
    expect(File(pbOnlyPath).existsSync(), isTrue);

    final ids = pb.persisted.map((f) => f.id).toSet();
    expect(ids, {'replaced', 'keep', 'pb-only'});
    final replaced = pb.persisted.singleWhere((f) => f.id == 'replaced');
    expect(replaced.vaultPath, newPath);
    expect(pb.persisted.singleWhere((f) => f.id == 'pb-only').vaultPath,
        pbOnlyPath);
    final freshIndex = await fresh.loadFileIndex(forceReload: true);
    expect(freshIndex.map((f) => f.id).toSet(), ids);
  });

  test(
      'fresh-install failure after key install recovers with the original credential and keeps rewrap armed',
      () async {
    final env = _RestoreTestEnv();
    await env.init();
    addTearDown(env.dispose);

    const originalPassword = 'original password';
    final master = _bytes(18, 32);
    final keybundle = await _keybundle(originalPassword, master);
    final content1 = _bytes(19);
    final content2 = _bytes(20);
    final e1 = _entry('fresh-1', content1);
    final e2 = _entry('fresh-2', content2);
    final manifest = SyncService.encryptManifest(
      _manifest([e1, e2]),
      master,
    );
    final client = _FakeRestoreClient(
      manifestBytes: manifest,
      download: (sha, staging) async {
        final content = sha == e1.contentHash ? content1 : content2;
        await staging.writeAsBytes(content, flush: true);
        return DownloadedBlob(bytes: content.length, sha256: sha);
      },
    );

    env.failWrite = (key, _) => key == VaultStore.vaultIndexKey;
    await expectLater(
      RestoreController(env.store, EncryptionService.instance).restoreFresh(
        client: client,
        base: Uri.parse('http://127.0.0.1:1'),
        token: 'token',
        keybundle: keybundle,
        originalPassword: originalPassword,
      ),
      throwsA(isA<PlatformException>()),
    );
    env.failWrite = null;

    expect(env.storage[VaultStore.restoreJournalKey], isNotNull);
    expect(env.storage['vault_key_version'], '1');
    expect(env.storage['vault_restored_key_needs_rewrap'], '1');
    expect(env.storage['vault_master_key_wrapped'], isNotNull);
    expect(env.storage['vault_master_key'], isNull);
    final journal = RestoreTransaction.fromJson(
        jsonDecode(env.storage[VaultStore.restoreJournalKey]!)
            as Map<String, dynamic>);
    expect(journal.isFresh, isTrue);
    for (final entry in journal.entries) {
      expect(
          File('${env.vaultRoot.path}/${entry.destinationRelative}')
              .existsSync(),
          isTrue);
    }

    // Simulate process restart: drop memory, re-initialize crypto from secure
    // storage, then resume restore. Recovery must not require the network or
    // re-unwrapping the keybundle.
    final crypto = EncryptionService.instance;
    await crypto.evictCachedKeys();
    final recoveryClient = _FakeRestoreClient(failOnNetwork: true);
    final freshStore = VaultStore();
    final report = await RestoreController(freshStore, crypto).restoreFresh(
      client: recoveryClient,
      base: Uri.parse('http://127.0.0.1:1'),
      token: 'token',
      keybundle: keybundle,
      originalPassword: 'still not needed for roll-forward',
    );
    expect(report.restored, 2);
    expect(recoveryClient.manifestCalls, 0);
    expect(recoveryClient.blobCalls, 0);
    expect(env.storage.containsKey(VaultStore.restoreJournalKey), isFalse);
    expect(_stagingFiles(env.vaultRoot), isEmpty);

    final index = await VaultStore().loadFileIndex(forceReload: true);
    expect(index.map((f) => f.id).toSet(), {'fresh-1', 'fresh-2'});
    for (final file in index) {
      expect(await _sha(File(file.vaultPath)), file.remoteHash);
    }

    // The restored vault still unlocks with the original credential.
    final unlocked = await crypto.unlockMasterKey(originalPassword);
    expect(unlocked, master);
    expect(env.storage['vault_restored_key_needs_rewrap'], '1');

    // Choosing the new device credential during setup consumes the durable
    // rewrap marker and wraps the same master key under the new credential.
    final oldSalt = env.storage['vault_kwk_salt'];
    await crypto.setPendingCredential('new device pin');
    expect(env.storage['vault_kwk_salt'], isNot(oldSalt));
    expect(env.storage.containsKey('vault_restored_key_needs_rewrap'), isFalse);
    final kwk = await KeyDerivation.argon2id(
        'new device pin', base64Decode(env.storage['vault_kwk_salt']!));
    expect(
      KeyWrap.unwrap(
        base64Decode(env.storage['vault_master_key_wrapped']!),
        kwk,
        base64Decode(env.storage['vault_kwk_iv']!),
      ),
      master,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
