import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/crypto/key_derivation.dart';
import 'package:locker/models/remote_manifest.dart';
import 'package:locker/services/desktop_link/restore_controller.dart';
import 'package:locker/services/desktop_link/transfer_client.dart';
import 'package:locker/services/sync_service.dart';

class _BlobRoute {
  _BlobRoute({
    required this.length,
    required this.write,
  });

  final int? length;
  final Future<void> Function(HttpRequest req) write;
}

class _StreamingServer {
  _StreamingServer._(this._server, this.token);

  final HttpServer _server;
  final String token;
  final routes = <String, _BlobRoute>{};

  static Future<_StreamingServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final random = Random.secure();
    final token = List<int>.generate(32, (_) => random.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final stub = _StreamingServer._(server, token);
    server.listen(stub._handle);
    return stub;
  }

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');
  Future<void> close() => _server.close(force: true);

  void serveBytes(String sha, List<int> bytes) {
    routes[sha] = _BlobRoute(
      length: bytes.length,
      write: (req) async {
        req.response.add(bytes);
        await req.response.flush();
      },
    );
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      if (req.headers.value(HttpHeaders.authorizationHeader) !=
          'Bearer $token') {
        req.response
          ..statusCode = HttpStatus.unauthorized
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({'error': 'unauthorized'}));
        await req.response.close();
        return;
      }
      final segments = req.uri.pathSegments;
      if (req.method == 'GET' &&
          segments.length == 2 &&
          segments[0] == 'blob') {
        final route = routes[segments[1]];
        if (route == null) {
          req.response
            ..statusCode = HttpStatus.notFound
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({'error': 'blob not in backup'}));
          await req.response.close();
          return;
        }
        req.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.binary;
        if (route.length != null) req.response.contentLength = route.length!;
        await route.write(req);
        await req.response.close();
        return;
      }
      req.response
        ..statusCode = HttpStatus.notFound
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'error': 'unknown route'}));
      await req.response.close();
    } catch (_) {
      // The client may have aborted a stalled response on cancellation.
    }
  }
}

ManifestEntry _entry({
  required String id,
  required Uint8List content,
  String? name,
}) {
  final sha = sha256.convert(content).toString();
  return ManifestEntry(
    id: id,
    contentHash: sha,
    modifiedAt: DateTime.utc(2026, 9, 1, 12),
    originalName: name ?? '$id.bin',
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
      deviceId: 'streaming-test',
      generatedAt: DateTime.utc(2026, 9, 7),
      entries: entries,
    );

List<File> _stagingFiles(Directory vaultRoot) {
  final temp = Directory('${vaultRoot.path}/temp');
  if (!temp.existsSync()) return const [];
  return temp
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.partial'))
      .toList();
}

Future<String> _fileSha(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

Future<File> _waitForStagedBytes(Directory vaultRoot, int bytes) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (DateTime.now().isBefore(deadline)) {
    final files = _stagingFiles(vaultRoot);
    if (files.length == 1 && files.single.lengthSync() >= bytes) {
      return files.single;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('staging file did not receive $bytes bytes in time');
}

Uint8List _chunk(int index, {int size = 64 * 1024}) {
  final bytes = Uint8List(size);
  for (var i = 0; i < size; i++) {
    bytes[i] = (index * 31 + i * 17 + (i >> 8)) & 0xff;
  }
  return bytes;
}

Future<Uint8List> _largePayload(int chunks) async {
  final builder = BytesBuilder(copy: false);
  for (var i = 0; i < chunks; i++) {
    builder.add(_chunk(i));
  }
  return builder.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpClient? client;
  _StreamingServer? server;

  setUp(() async {
    HttpOverrides.global = null;
    server = await _StreamingServer.start();
    client = HttpClient();
  });

  tearDown(() async {
    client?.close(force: true);
    await server?.close();
  });

  test('downloadBlob streams a multi-chunk payload with incremental SHA-256',
      () async {
    const chunks = 160; // 10 MiB
    final payload = await _largePayload(chunks);
    final expectedSha = sha256.convert(payload).toString();
    server!.routes[expectedSha] = _BlobRoute(
      length: payload.length,
      write: (req) async {
        for (var i = 0; i < chunks; i++) {
          req.response.add(
            Uint8List.sublistView(payload, i * 64 * 1024, (i + 1) * 64 * 1024),
          );
          if (i % 16 == 15) await req.response.flush();
        }
      },
    );
    final tmp = await Directory.systemTemp.createTemp('restore_stream_');
    addTearDown(() => tmp.delete(recursive: true));
    final staging = File('${tmp.path}/blob.partial');
    final restore = DesktopRestoreClient(http: client);

    final result = await restore.downloadBlob(
      base: server!.base,
      token: server!.token,
      sha: expectedSha,
      destination: staging,
    );

    expect(result, isNotNull);
    expect(result!.bytes, payload.length);
    expect(result.sha256, expectedSha);
    expect(await staging.length(), payload.length);
    expect(await _fileSha(staging), expectedSha);
  });

  test('downloadBlob handles empty, missing, and unauthorized blobs', () async {
    final empty = Uint8List(0);
    final emptySha = sha256.convert(empty).toString();
    server!.serveBytes(emptySha, empty);

    final tmp = await Directory.systemTemp.createTemp('restore_empty_');
    addTearDown(() => tmp.delete(recursive: true));
    final restore = DesktopRestoreClient(http: client);

    final result = await restore.downloadBlob(
      base: server!.base,
      token: server!.token,
      sha: emptySha,
      destination: File('${tmp.path}/empty.partial'),
    );
    expect(result, isNotNull);
    expect(result!.bytes, 0);
    expect(result.sha256, emptySha);
    expect(File('${tmp.path}/empty.partial').lengthSync(), 0);

    final missing = await restore.downloadBlob(
      base: server!.base,
      token: server!.token,
      sha: 'a' * 64,
      destination: File('${tmp.path}/missing.partial'),
    );
    expect(missing, isNull);
    expect(File('${tmp.path}/missing.partial').existsSync(), isFalse);

    await expectLater(
      restore.downloadBlob(
        base: server!.base,
        token: 'wrong-token',
        sha: emptySha,
        destination: File('${tmp.path}/rejected.partial'),
      ),
      throwsA(isA<PushRejectedException>()),
    );
    expect(File('${tmp.path}/rejected.partial').existsSync(), isFalse);
  });

  test('restore writes incrementally but publishes only after verification',
      () async {
    final content = Uint8List.fromList([
      for (var i = 0; i < 4; i++) ..._chunk(i, size: 32 * 1024),
    ]);
    final sha = sha256.convert(content).toString();
    final firstSent = Completer<void>();
    final resume = Completer<void>();
    const split = 32 * 1024;

    server!.routes[sha] = _BlobRoute(
      length: content.length,
      write: (req) async {
        req.response.add(Uint8List.sublistView(content, 0, split));
        await req.response.flush();
        firstSent.complete();
        await resume.future;
        req.response.add(Uint8List.sublistView(content, split));
        await req.response.flush();
      },
    );

    final vault = await Directory.systemTemp.createTemp('restore_publish_');
    addTearDown(() => vault.delete(recursive: true));
    final entry = _entry(id: 'big', content: content, name: 'big.bin');
    final destination = File(
      SyncService.vaultPathFor(vaultRoot: vault.path, entry: entry),
    );
    final restore = DesktopRestoreClient(http: client);

    final resultFuture = RestoreController.importSnapshot(
      manifest: _manifest([entry]),
      downloadBlob: (hash, staging) => restore.downloadBlob(
        base: server!.base,
        token: server!.token,
        sha: hash,
        destination: staging,
      ),
      vaultRoot: vault.path,
      existingFiles: const [],
    );

    await firstSent.future;
    final staging = await _waitForStagedBytes(vault, split);
    expect(staging.lengthSync(), split);
    expect(destination.existsSync(), isFalse,
        reason: 'destination must stay absent until verification completes');

    resume.complete();
    final result = await resultFuture;
    expect(result.report.restored, 1);
    expect(result.report.bytes, content.length);
    expect(await _fileSha(destination), sha);
    expect(_stagingFiles(vault), isEmpty);
  });

  test('cancellation during a stalled download aborts and removes staging',
      () async {
    final content = Uint8List.fromList([
      for (var i = 0; i < 4; i++) ..._chunk(i, size: 32 * 1024),
    ]);
    final sha = sha256.convert(content).toString();
    final firstSent = Completer<void>();
    final release = Completer<void>();
    const split = 32 * 1024;

    server!.routes[sha] = _BlobRoute(
      length: content.length,
      write: (req) async {
        req.response.add(Uint8List.sublistView(content, 0, split));
        await req.response.flush();
        firstSent.complete();
        await release.future;
        req.response.add(Uint8List.sublistView(content, split));
      },
    );

    final vault = await Directory.systemTemp.createTemp('restore_cancel_');
    addTearDown(() async {
      release.complete();
      await vault.delete(recursive: true);
    });
    final entry = _entry(id: 'stalled', content: content);
    final destination = File(
      SyncService.vaultPathFor(vaultRoot: vault.path, entry: entry),
    );
    final restore = DesktopRestoreClient(http: client);
    var cancelled = false;

    final resultFuture = RestoreController.importSnapshot(
      manifest: _manifest([entry]),
      downloadBlob: (hash, staging) => restore.downloadBlob(
        base: server!.base,
        token: server!.token,
        sha: hash,
        destination: staging,
        isCancelled: () => cancelled,
      ),
      vaultRoot: vault.path,
      existingFiles: const [],
      isCancelled: () => cancelled,
    );

    await firstSent.future;
    final staging = await _waitForStagedBytes(vault, split);
    expect(staging.lengthSync(), split);

    cancelled = true;
    await expectLater(
      resultFuture.timeout(const Duration(seconds: 5)),
      throwsA(isA<RestoreCancelled>()),
    );
    expect(destination.existsSync(), isFalse);
    expect(_stagingFiles(vault), isEmpty);
  });

  test('corrupt payload is rejected before publication and cleaned up',
      () async {
    final intended = Uint8List.fromList(List.generate(4096, (i) => i & 0xff));
    final corrupt = Uint8List.fromList(intended)..[100] ^= 0xff;
    final intendedSha = sha256.convert(intended).toString();
    server!.serveBytes(intendedSha, corrupt);

    final vault = await Directory.systemTemp.createTemp('restore_corrupt_');
    addTearDown(() => vault.delete(recursive: true));
    final entry = _entry(id: 'corrupt', content: intended);
    final destination = File(
      SyncService.vaultPathFor(vaultRoot: vault.path, entry: entry),
    );
    final restore = DesktopRestoreClient(http: client);

    await expectLater(
      RestoreController.importSnapshot(
        manifest: _manifest([entry]),
        downloadBlob: (hash, staging) => restore.downloadBlob(
          base: server!.base,
          token: server!.token,
          sha: hash,
          destination: staging,
        ),
        vaultRoot: vault.path,
        existingFiles: const [],
      ),
      throwsA(isA<StateError>()),
    );
    expect(destination.existsSync(), isFalse);
    expect(_stagingFiles(vault), isEmpty);
  });

  test('failed staged download is cleaned and previous destination preserved',
      () async {
    final vault = await Directory.systemTemp.createTemp('restore_failed_');
    addTearDown(() => vault.delete(recursive: true));
    final existingContent = Uint8List.fromList(List.generate(2048, (i) => i));
    final existingSha = sha256.convert(existingContent).toString();
    final manifestContent =
        Uint8List.fromList(List.generate(2048, (i) => 255 - i));
    final entry = _entry(id: 'mine', content: manifestContent);
    final destination = File(
      SyncService.vaultPathFor(vaultRoot: vault.path, entry: entry),
    );
    destination.parent.createSync(recursive: true);
    destination.writeAsBytesSync(existingContent);

    await expectLater(
      RestoreController.importSnapshot(
        manifest: _manifest([entry]),
        downloadBlob: (hash, staging) async {
          await staging.writeAsBytes(manifestContent.sublist(0, 512),
              flush: true);
          throw FileSystemException('simulated disk failure', staging.path);
        },
        vaultRoot: vault.path,
        existingFiles: const [],
      ),
      throwsA(isA<FileSystemException>()),
    );

    expect(destination.readAsBytesSync(), existingContent);
    expect(
        sha256.convert(destination.readAsBytesSync()).toString(), existingSha);
    expect(_stagingFiles(vault), isEmpty);
  });

  test('existing destination collision is preserved', () async {
    final vault = await Directory.systemTemp.createTemp('restore_collision_');
    addTearDown(() => vault.delete(recursive: true));
    final incoming = Uint8List.fromList(List.generate(1024, (i) => i));
    final existing = Uint8List.fromList(List.generate(1024, (i) => 255 - i));
    server!.serveBytes(sha256.convert(incoming).toString(), incoming);
    final entry = _entry(id: 'collision', content: incoming);
    final destination = File(
      SyncService.vaultPathFor(vaultRoot: vault.path, entry: entry),
    );
    destination.parent.createSync(recursive: true);
    destination.writeAsBytesSync(existing);
    final restore = DesktopRestoreClient(http: client);

    await expectLater(
      RestoreController.importSnapshot(
        manifest: _manifest([entry]),
        downloadBlob: (hash, staging) => restore.downloadBlob(
          base: server!.base,
          token: server!.token,
          sha: hash,
          destination: staging,
        ),
        vaultRoot: vault.path,
        existingFiles: const [],
      ),
      throwsA(isA<StateError>()),
    );
    expect(destination.readAsBytesSync(), existing);
    expect(_stagingFiles(vault), isEmpty);
  });

  test('existing-vault merge keeps unrelated entries and replaces old payload',
      () async {
    final vault = await Directory.systemTemp.createTemp('restore_merge_');
    addTearDown(() => vault.delete(recursive: true));
    final keepContent = Uint8List.fromList(utf8.encode('unrelated entry'));
    final oldContent = Uint8List.fromList(utf8.encode('old ciphertext'));
    final newContent = Uint8List.fromList(utf8.encode('new ciphertext'));
    final otherContent = Uint8List.fromList(utf8.encode('another file'));

    final keepEntry = _entry(id: 'keep', content: keepContent);
    final oldEntry = _entry(id: 'replace', content: oldContent);
    final newEntry = _entry(id: 'replace', content: newContent);
    final otherEntry = _entry(id: 'other', content: otherContent);

    final keepPath =
        SyncService.vaultPathFor(vaultRoot: vault.path, entry: keepEntry);
    final oldPath =
        SyncService.vaultPathFor(vaultRoot: vault.path, entry: oldEntry);
    File(keepPath)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(keepContent);
    File(oldPath)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(oldContent);

    final existingFiles = [
      SyncService.vaultedFileFromEntry(keepEntry, vaultPath: keepPath),
      SyncService.vaultedFileFromEntry(oldEntry, vaultPath: oldPath),
    ];
    final payloads = {
      newEntry.contentHash!: newContent,
      otherEntry.contentHash!: otherContent,
    };
    final progress = <RestoreProgress>[];

    final result = await RestoreController.importSnapshot(
      manifest: _manifest([newEntry, otherEntry]),
      downloadBlob: (hash, staging) async {
        final bytes = payloads[hash]!;
        await staging.writeAsBytes(bytes, flush: true);
        return DownloadedBlob(
          bytes: bytes.length,
          sha256: sha256.convert(bytes).toString(),
        );
      },
      vaultRoot: vault.path,
      existingFiles: existingFiles,
      onProgress: progress.add,
    );

    expect(result.report.restored, 2);
    expect(result.report.skipped, 0);
    expect(result.report.bytes, newContent.length + otherContent.length);
    expect(progress.map((p) => p.restored), [1, 2]);
    expect(File(keepPath).readAsBytesSync(), keepContent);
    expect(File(oldPath).existsSync(), isFalse);
    expect(result.files.map((f) => f.id),
        containsAll(['keep', 'replace', 'other']));
    final newPath =
        SyncService.vaultPathFor(vaultRoot: vault.path, entry: newEntry);
    final otherPath =
        SyncService.vaultPathFor(vaultRoot: vault.path, entry: otherEntry);
    expect(File(newPath).readAsBytesSync(), newContent);
    expect(File(otherPath).readAsBytesSync(), otherContent);
    expect(
        result.files.firstWhere((f) => f.id == 'replace').vaultPath, newPath);
    expect(result.files.firstWhere((f) => f.id == 'keep').vaultPath, keepPath);
    expect(_stagingFiles(vault), isEmpty);
  });
}
