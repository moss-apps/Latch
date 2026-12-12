import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/services/desktop_link/transfer_client.dart';

/// Stub latchd pairing receiver: bearer-gated /info, /keybundle,
/// /blob/&lt;sha&gt;, /manifest. Records the request order so tests can
/// assert the manifest lands last.
class StubReceiver {
  StubReceiver._(this._server, this.token);

  final HttpServer _server;
  final String token;

  final uploadedBlobs = <String, Uint8List>{};
  Map<String, dynamic>? uploadedKeybundle;
  Uint8List? uploadedManifest;
  final order = <String>[];
  final Set<String> preexistingHashes = {};
  bool hasManifest = false;
  bool rejectToken = false;
  int infoCount = 0;

  static Future<StubReceiver> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final random = Random.secure();
    final token = List<int>.generate(32, (_) => random.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    final stub = StubReceiver._(server, token);
    server.listen(stub._handle);
    return stub;
  }

  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');
  String get pairingUrl => '${base.toString()}/#$token';
  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final authed =
        req.headers.value(HttpHeaders.authorizationHeader) == 'Bearer $token';
    if (rejectToken || !authed) {
      _json(req, HttpStatus.unauthorized, {'error': 'unauthorized'});
      return;
    }
    final segments = req.uri.pathSegments;
    if (req.method == 'GET' && segments.length == 1 && segments[0] == 'info') {
      infoCount++;
      _json(req, HttpStatus.ok, {
        'app': 'latchd',
        'protocol': 2,
        'hasManifest': hasManifest,
        'hashes': preexistingHashes.toList(),
      });
      return;
    }
    if (req.method == 'PUT' && segments.length == 1) {
      final body = await _readBody(req);
      if (body == null) return;
      final bytes = Uint8List.fromList(body);
      order.add(segments[0]);
      switch (segments[0]) {
        case 'keybundle':
          uploadedKeybundle =
              jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
          _json(req, HttpStatus.ok, {'stored': 'keybundle'});
        case 'manifest':
          uploadedManifest = bytes;
          _json(req, HttpStatus.ok, {'stored': 'manifest'});
        default:
          _json(req, HttpStatus.notFound, {'error': 'unknown route'});
      }
      return;
    }
    if (req.method == 'PUT' && segments.length == 2 && segments[0] == 'blob') {
      final sha = segments[1];
      final body = await _readBody(req);
      if (body == null) return;
      final bytes = Uint8List.fromList(body);
      if (sha256.convert(bytes).toString() != sha) {
        _json(req, HttpStatus.unprocessableEntity, {'error': 'mismatch'});
        return;
      }
      order.add('blob');
      uploadedBlobs[sha] = bytes;
      _json(req, HttpStatus.ok, {'stored': sha});
      return;
    }
    _json(req, HttpStatus.notFound, {'error': 'unknown route'});
  }

  /// Reads a PUT body; null when the client aborted mid-upload (the phone
  /// cancels by tearing the connection down, not by sending a short body).
  Future<List<int>?> _readBody(HttpRequest req) async {
    try {
      return await req.fold<List<int>>([], (acc, c) => acc..addAll(c));
    } on HttpException {
      return null;
    }
  }

  void _json(HttpRequest req, int status, Map<String, dynamic> body) {
    req.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    req.response.close();
  }
}

Directory? _snapshotDir;

DesktopVaultSnapshot snapshotOf({
  required Map<String, Uint8List> blobs,
  Map<String, dynamic>? keybundle,
  Uint8List? manifest,
  Directory? dir,
}) {
  final root = dir ?? _snapshotDir!;
  final refs = <DesktopBlob>[];
  var total = 0;
  for (final entry in blobs.entries) {
    final file = File('${root.path}/${entry.key}.blob')
      ..writeAsBytesSync(entry.value);
    refs.add(DesktopBlob(
      sha256: entry.key,
      path: file.path,
      length: entry.value.length,
    ));
    total += entry.value.length;
  }
  return DesktopVaultSnapshot(
    fileCount: blobs.length,
    totalBytes: total,
    manifestBytes:
        manifest ?? Uint8List.fromList(utf8.encode('manifest-bytes')),
    blobs: refs,
    keybundle: keybundle,
  );
}

const testKeybundle = {
  'wrappedKey': 'eA==',
  'wrapSalt': 'cw==',
  'wrapIv': 'AA==',
  'argon2': {'t': 3, 'm': 16384, 'p': 1},
};

const goodToken =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

void main() {
  late StubReceiver receiver;
  late DesktopPushClient client;
  late Directory tmpDir;

  setUp(() async {
    receiver = await StubReceiver.start();
    client = DesktopPushClient();
    tmpDir = Directory.systemTemp.createTempSync('desktop_push_test');
    _snapshotDir = tmpDir;
  });

  tearDown(() async {
    client.close();
    await receiver.close();
    _snapshotDir = null;
    try {
      tmpDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('parsePairingUrl', () {
    test('accepts http URL with #token fragment', () {
      final parsed = DesktopPushClient.parsePairingUrl(
          'http://192.168.1.24:39371/#$goodToken');
      expect(parsed, isNotNull);
      final (base, token) = parsed!;
      expect(base.host, '192.168.1.24');
      expect(base.port, 39371);
      expect(token, goodToken);
    });

    test('accepts loopback URL for USB-forwarded sessions', () {
      final parsed = DesktopPushClient.parsePairingUrl(
          'http://127.0.0.1:7810/#$goodToken');
      expect(parsed, isNotNull);
      final (base, token) = parsed!;
      expect(base.host, '127.0.0.1');
      expect(base.port, 7810);
      expect(token, goodToken);
    });

    test('rejects missing token, wrong scheme, garbage', () {
      expect(
          DesktopPushClient.parsePairingUrl('http://1.2.3.4:1/#xyz'), isNull);
      expect(DesktopPushClient.parsePairingUrl('https://1.2.3.4:1/#$goodToken'),
          isNull);
      expect(DesktopPushClient.parsePairingUrl(goodToken), isNull);
      expect(DesktopPushClient.parsePairingUrl('  '), isNull);
    });
  });

  test('check reports receiver state and honors token', () async {
    final info = await client.check(base: receiver.base, token: receiver.token);
    expect(info.hasManifest, isFalse);
    expect(info.blobCount, 0);

    receiver.rejectToken = true;
    expect(
      () => client.check(base: receiver.base, token: receiver.token),
      throwsA(isA<PushRejectedException>()),
    );
  });

  test('push uploads keybundle, only missing blobs, manifest last', () async {
    final keep = Uint8List.fromList([1, 2, 3]);
    final fresh = Uint8List.fromList([9, 8, 7, 6]);
    final keepSha = sha256.convert(keep).toString();
    final freshSha = sha256.convert(fresh).toString();
    receiver.preexistingHashes.add(keepSha);
    receiver.hasManifest = true;

    final progress = <DesktopPushProgress>[];
    final report = await client.push(
      base: receiver.base,
      token: receiver.token,
      snapshot: snapshotOf(
        blobs: {keepSha: keep, freshSha: fresh},
        keybundle: testKeybundle,
      ),
      onProgress: progress.add,
    );

    expect(report.pushed, 1);
    expect(report.alreadyPresent, 1);
    expect(report.bytes, fresh.length);
    expect(receiver.uploadedBlobs.keys, [freshSha]);
    expect(receiver.uploadedKeybundle, testKeybundle);
    expect(receiver.uploadedManifest, isNotNull);
    expect(receiver.order.last, 'manifest');
    expect(receiver.order.first, 'keybundle');
    expect(progress.length, 1);
    expect(progress.single.sent, 1);
    expect(progress.single.total, 1);
  });

  test('hashVaultFiles streams, dedups repeated content, skips missing',
      () async {
    final bytes =
        Uint8List.fromList(List<int>.generate((2 << 20) + 3, (i) => i % 251));
    final a = File('${tmpDir.path}/a.bin')..writeAsBytesSync(bytes);
    final b = File('${tmpDir.path}/b.bin')..writeAsBytesSync(bytes);
    final gone = '${tmpDir.path}/missing.bin';
    final result = await DesktopVaultSnapshot.hashVaultFiles([
      (path: a.path, deleted: false),
      (path: b.path, deleted: false),
      (path: gone, deleted: false),
      (path: a.path, deleted: true),
    ]);
    final sha = sha256.convert(bytes).toString();
    expect(result.hashes, [sha, sha, null, null]);
    expect(result.blobs.length, 1);
    expect(result.blobs.single.sha256, sha);
    expect(result.blobs.single.path, a.path);
    expect(result.blobs.single.length, bytes.length);
    expect(result.totalBytes, bytes.length * 2);
  });

  test('a file changed after hashing fails retryably and stores nothing',
      () async {
    final original =
        Uint8List.fromList(List<int>.generate(200000, (i) => i % 251));
    final sha = sha256.convert(original).toString();
    final snapshot =
        snapshotOf(blobs: {sha: original}, keybundle: testKeybundle);
    File('${tmpDir.path}/$sha.blob').writeAsBytesSync(Uint8List.fromList(
        List<int>.generate(original.length, (i) => (i + 1) % 251)));

    await expectLater(
      client.push(
        base: receiver.base,
        token: receiver.token,
        snapshot: snapshot,
      ),
      throwsA(isA<DesktopFileChangedException>()),
    );
    expect(receiver.uploadedBlobs, isEmpty);
  });

  test('a vanished file fails retryably before its blob upload', () async {
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final sha = sha256.convert(bytes).toString();
    final snapshot = snapshotOf(blobs: {sha: bytes}, keybundle: testKeybundle);
    File('${tmpDir.path}/$sha.blob').deleteSync();

    await expectLater(
      client.push(
        base: receiver.base,
        token: receiver.token,
        snapshot: snapshot,
      ),
      throwsA(isA<DesktopFileChangedException>()),
    );
    expect(receiver.uploadedBlobs, isEmpty);
  });

  test('keepalive refreshes the session while preparation runs', () async {
    final keepalive = PairingKeepalive(
      base: receiver.base,
      token: receiver.token,
      interval: const Duration(milliseconds: 40),
    )..start();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    keepalive.stop();
    expect(receiver.infoCount, greaterThanOrEqualTo(2));
  });

  test('push is rejected when the code has expired', () async {
    receiver.rejectToken = true;
    expect(
      () => client.push(
        base: receiver.base,
        token: receiver.token,
        snapshot: snapshotOf(blobs: {}, keybundle: testKeybundle),
      ),
      throwsA(isA<PushRejectedException>()),
    );
    expect(receiver.order, isEmpty);
  });

  test('legacy vault aborts before any network traffic', () async {
    expect(
      () => client.push(
        base: receiver.base,
        token: receiver.token,
        snapshot: snapshotOf(blobs: const {}, keybundle: null),
      ),
      throwsA(isA<LegacyVaultException>()),
    );
    expect(receiver.order, isEmpty);
  });

  test('unreachable desktop maps to DesktopUnreachableException', () async {
    final deadBase = Uri.parse('http://127.0.0.1:9');
    expect(
      () => client.check(base: deadBase, token: receiver.token),
      throwsA(isA<DesktopUnreachableException>()),
    );
  });

  test('cancel during a blob aborts it without a manifest', () async {
    final big = Uint8List.fromList(List<int>.filled(512 * 1024, 7));
    final sha = sha256.convert(big).toString();
    var checks = 0;
    await expectLater(
      client.push(
        base: receiver.base,
        token: receiver.token,
        snapshot: snapshotOf(
          blobs: {sha: big},
          keybundle: testKeybundle,
        ),
        isCancelled: () => ++checks > 2,
      ),
      throwsA(isA<PushCancelledException>()),
    );
    expect(receiver.uploadedBlobs, isEmpty);
    expect(receiver.uploadedManifest, isNull);
  });

  test('cancel flag aborts the push after the first blob', () async {
    final a = Uint8List.fromList(List<int>.filled(8, 1));
    final b = Uint8List.fromList(List<int>.filled(8, 2));
    final shaA = sha256.convert(a).toString();
    final shaB = sha256.convert(b).toString();

    var cancel = false;
    await expectLater(
      client.push(
        base: receiver.base,
        token: receiver.token,
        snapshot: snapshotOf(
          blobs: {shaA: a, shaB: b},
          keybundle: testKeybundle,
        ),
        onProgress: (_) => cancel = true,
        isCancelled: () => cancel,
      ),
      throwsA(isA<PushCancelledException>()),
    );
    expect(receiver.uploadedBlobs.length, 1);
    expect(receiver.uploadedManifest, isNull);
  });
}
