import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../models/vaulted_file.dart';
import '../encryption_service.dart';
import '../sync_profile_service.dart';
import '../sync_service.dart';

/// One vault file queued for the backup: its content hash and where the
/// as-stored bytes live. The snapshot keeps only this reference; the file
/// is read in chunks while hashing and again while it streams to the
/// receiver, so payloads never pile up in memory.
class DesktopBlob {
  const DesktopBlob({
    required this.sha256,
    required this.path,
    required this.length,
  });

  /// Hex digest of the on-disk bytes; the receiver names the blob with it.
  final String sha256;

  final String path;

  /// On-disk length recorded by the hashing pass.
  final int length;
}

/// Immutable snapshot of the vault, ready to push to a latchd
/// pairing receiver. Blobs reference the on-disk files, as stored, keyed by
/// their sha256 hex digest — the same semantics as the sync push phase
/// ([SyncService]) — so manifest content hashes always match the pushed
/// blobs. Files missing on disk keep their stored remoteHash and are
/// reported to the desktop as unavailable.
class DesktopVaultSnapshot {
  DesktopVaultSnapshot({
    required this.fileCount,
    required this.totalBytes,
    required this.manifestBytes,
    required this.blobs,
    required this.keybundle,
  });

  /// Live (non-deleted) files represented by the manifest.
  final int fileCount;

  /// Total as-stored size of the live files, including hidden-only
  /// plaintext and repeated content.
  final int totalBytes;

  /// Encrypted manifest bytes (RemoteManifest v2, GCM envelope).
  final Uint8List manifestBytes;

  /// Unique blobs to upload, one entry per content hash.
  final List<DesktopBlob> blobs;

  /// Wrapped-key bundle for the desktop, or null for legacy unwrapped
  /// vaults (which cannot be backed up until migrated).
  final Map<String, dynamic>? keybundle;

  bool get keyWrapped => keybundle != null;

  static Future<DesktopVaultSnapshot> fromLiveVault({
    required List<VaultedFile> files,
    required EncryptionService crypto,
    required String deviceId,
  }) async {
    final masterKey = await crypto.getMasterKey();
    final keybundle = await crypto.exportKeybundle();

    // Deleted entries and files missing on disk keep their stored
    // remoteHash and are reported to the desktop as unavailable.
    final result = await hashVaultFiles([
      for (final f in files) (path: f.vaultPath, deleted: f.syncedDeleted),
    ]);

    final adjusted = <VaultedFile>[
      for (var i = 0; i < files.length; i++)
        (result.hashes[i] != null && files[i].remoteHash != result.hashes[i])
            ? files[i].copyWith(remoteHash: result.hashes[i])
            : files[i],
    ];

    final manifest = SyncService.buildManifest(
      adjusted,
      deviceId: deviceId,
      now: DateTime.now().toUtc(),
    );
    final manifestBytes = SyncService.encryptManifest(manifest, masterKey);
    final liveCount = adjusted.where((f) => !f.syncedDeleted).length;

    return DesktopVaultSnapshot(
      fileCount: liveCount,
      totalBytes: result.totalBytes,
      manifestBytes: manifestBytes,
      blobs: result.blobs,
      keybundle: keybundle,
    );
  }

  /// Hashes every live file on a worker isolate, streaming each file in
  /// chunks so only one buffer is resident at a time. Duplicate content
  /// collapses to one [DesktopBlob]; [hashes] stays per entry, with null
  /// for deleted or vanished files. Kept separate from [fromLiveVault] so
  /// tests can exercise the streaming pass without building a vault.
  static Future<
      ({
        List<DesktopBlob> blobs,
        List<String?> hashes,
        int totalBytes,
      })> hashVaultFiles(List<({String path, bool deleted})> entries) async {
    final raw = await Isolate.run(() async {
      final found = <({String sha, String path, int length})>[];
      final seen = <String>{};
      final hashes = List<String?>.filled(entries.length, null);
      var totalBytes = 0;
      for (var i = 0; i < entries.length; i++) {
        final entry = entries[i];
        if (entry.deleted) continue;
        final file = File(entry.path);
        String hash;
        int length;
        try {
          hash = (await sha256.bind(file.openRead()).first).toString();
          length = await file.length();
        } catch (_) {
          continue;
        }
        hashes[i] = hash;
        totalBytes += length;
        if (seen.add(hash)) {
          found.add((sha: hash, path: entry.path, length: length));
        }
      }
      return (blobs: found, hashes: hashes, totalBytes: totalBytes);
    });
    return (
      blobs: [
        for (final blob in raw.blobs)
          DesktopBlob(
            sha256: blob.sha,
            path: blob.path,
            length: blob.length,
          ),
      ],
      hashes: raw.hashes,
      totalBytes: raw.totalBytes,
    );
  }
}

/// Progress of an in-flight push: [sent] of [total] blobs, [bytes] total.
class DesktopPushProgress {
  const DesktopPushProgress(this.sent, this.total, this.bytes);
  final int sent;
  final int total;
  final int bytes;
}

/// What the receiver reports about the backup already on the computer.
class ReceiverInfo {
  const ReceiverInfo({
    required this.host,
    required this.hasManifest,
    required this.blobCount,
  });
  final String host;
  final bool hasManifest;
  final int blobCount;
}

/// Result of a completed push.
class DesktopPushReport {
  const DesktopPushReport({
    required this.pushed,
    required this.alreadyPresent,
    required this.bytes,
  });
  final int pushed;
  final int alreadyPresent;
  final int bytes;
}

/// The user cancelled the push.
class PushCancelledException implements Exception {
  @override
  String toString() => 'push cancelled';
}

/// The receiver rejected the bearer token (expired or regenerated code).
class PushRejectedException implements Exception {
  @override
  String toString() => 'the computer rejected this pairing code';
}

/// The vault predates key wrapping and cannot be backed up.
class LegacyVaultException implements Exception {
  @override
  String toString() => 'vault key is not wrapped (legacy vault)';
}

/// A vault file changed or vanished after the snapshot hashed it. The
/// receiver rejects a blob whose bytes no longer match its name, so
/// nothing partial lands; retrying rebuilds the snapshot.
class DesktopFileChangedException implements Exception {
  DesktopFileChangedException(this.path, [this.cause]);

  final String path;
  final Object? cause;

  @override
  String toString() => 'file changed while backing up: $path';
}

/// Transport-level failure reaching the receiver.
class DesktopUnreachableException implements Exception {
  DesktopUnreachableException(this.cause);
  final Object cause;
  @override
  String toString() => 'desktop unreachable: $cause';
}

/// Pushes a vault snapshot with as-stored payloads to a latchd pairing receiver.
///
/// Protocol (desktop-backup spec, flipped architecture): the desktop hosts
/// a token-gated HTTP receiver while its pairing window is open. The phone
/// diffs against the receiver's existing blobs ([GET /info]), then uploads
/// the wrapped key, the missing blobs, and finally the manifest — the
/// manifest landing is the completion signal that triggers the desktop's
/// verify pass.
class DesktopPushClient {
  DesktopPushClient() {
    _http.connectionTimeout = const Duration(seconds: 5);
  }

  final _http = HttpClient();
  static final RegExp _tokenHex = RegExp(r'^[0-9a-f]{64}$');

  void close() => _http.close(force: true);

  /// Parse a pairing link of the form `http://<ip>:<port>/#<token>`.
  /// Returns the receiver base URI and the token, or null when malformed.
  static (Uri, String)? parsePairingUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.scheme != 'http') return null;
    if (uri.host.isEmpty || uri.port == 0) return null;
    final token = (uri.fragment.startsWith('#'))
        ? uri.fragment.substring(1)
        : uri.fragment;
    if (!_tokenHex.hasMatch(token)) return null;
    return (
      Uri(scheme: 'http', host: uri.host, port: uri.port),
      token,
    );
  }

  /// Asks the receiver for its state without sending anything. Throws
  /// [PushRejectedException] or [DesktopUnreachableException].
  Future<ReceiverInfo> check({required Uri base, required String token}) async {
    try {
      final info = await _getInfo(base, token);
      return ReceiverInfo(
        host: (info['host'] as String?) ?? '',
        hasManifest: info['hasManifest'] == true,
        blobCount: (info['hashes'] as List? ?? const []).length,
      );
    } on PushRejected {
      throw PushRejectedException();
    } on SocketException catch (e) {
      throw DesktopUnreachableException(e);
    } on HttpException catch (e) {
      throw DesktopUnreachableException(e);
    }
  }

  /// Runs the full push. Throws [PushRejectedException],
  /// [LegacyVaultException], [PushCancelledException],
  /// [DesktopFileChangedException] or [DesktopUnreachableException].
  Future<DesktopPushReport> push({
    required Uri base,
    required String token,
    required DesktopVaultSnapshot snapshot,
    void Function(DesktopPushProgress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (!snapshot.keyWrapped) throw LegacyVaultException();
    try {
      final info = await _getInfo(base, token);
      final remoteHashes =
          (info['hashes'] as List? ?? const []).whereType<String>().toSet();
      final unique = <String, DesktopBlob>{
        for (final blob in snapshot.blobs) blob.sha256: blob,
      };
      final missing = unique.values
          .where((blob) => !remoteHashes.contains(blob.sha256))
          .toList()
        ..sort((a, b) => a.sha256.compareTo(b.sha256));

      await _putJson(base, '/keybundle', token, snapshot.keybundle!);

      var sent = 0;
      var bytes = 0;
      for (final blob in missing) {
        if (isCancelled?.call() ?? false) throw const PushCancelled();
        await _putFile(base, '/blob/${blob.sha256}', token, blob, isCancelled);
        sent++;
        bytes += blob.length;
        onProgress?.call(
          DesktopPushProgress(sent, missing.length, bytes),
        );
      }

      await _putBytes(base, '/manifest', token, snapshot.manifestBytes);
      return DesktopPushReport(
        pushed: sent,
        alreadyPresent: unique.length - sent,
        bytes: bytes,
      );
    } on PushRejected {
      throw PushRejectedException();
    } on PushCancelled {
      throw PushCancelledException();
    } on SocketException catch (e) {
      throw DesktopUnreachableException(e);
    } on HttpException catch (e) {
      throw DesktopUnreachableException(e);
    }
  }

  Future<Map<String, dynamic>> _getInfo(Uri base, String token) async {
    final res = await _run('GET', base.resolve('/info'), token);
    if (res.statusCode == HttpStatus.unauthorized) {
      await res.drain<void>();
      throw const PushRejected();
    }
    if (res.statusCode != HttpStatus.ok) {
      await res.drain<void>();
      throw HttpException('GET /info -> ${res.statusCode}');
    }
    final body = await res.transform(utf8.decoder).join();
    try {
      return jsonDecode(body) as Map<String, dynamic>;
    } on FormatException {
      throw const HttpException('receiver sent a malformed /info body');
    }
  }

  Future<void> _putJson(
      Uri base, String path, String token, Map<String, dynamic> json) async {
    final res = await _run(
      'PUT',
      base.resolve(path),
      token,
      body: Uint8List.fromList(utf8.encode(jsonEncode(json))),
      contentType: ContentType.json,
    );
    await res.drain<void>();
    if (res.statusCode == HttpStatus.unauthorized) throw const PushRejected();
    if (res.statusCode != HttpStatus.ok) {
      throw HttpException('PUT $path -> ${res.statusCode}');
    }
  }

  Future<void> _putBytes(
      Uri base, String path, String token, Uint8List bytes) async {
    final res = await _run(
      'PUT',
      base.resolve(path),
      token,
      body: bytes,
      contentType: ContentType.binary,
    );
    await res.drain<void>();
    if (res.statusCode == HttpStatus.unauthorized) throw const PushRejected();
    if (res.statusCode != HttpStatus.ok) {
      throw HttpException('PUT $path -> ${res.statusCode}');
    }
  }

  /// Streams one blob from disk. The length is checked against the hashing
  /// pass first, then the file's chunks are fed straight into the request;
  /// the receiver hashes while writing to a temp file, so a file that
  /// changed since hashing is rejected (422) and retried next attempt.
  Future<void> _putFile(
    Uri base,
    String path,
    String token,
    DesktopBlob blob,
    bool Function()? isCancelled,
  ) async {
    final file = File(blob.path);
    int size;
    try {
      size = await file.length();
    } catch (e) {
      throw DesktopFileChangedException(blob.path, e);
    }
    if (size != blob.length) {
      throw DesktopFileChangedException(blob.path);
    }
    final req = await _http.openUrl('PUT', base.resolve(path));
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    req.headers.contentType = ContentType.binary;
    req.contentLength = blob.length;
    try {
      await req.addStream(_fileChunks(file, isCancelled));
    } on PushCancelled {
      req.abort();
      rethrow;
    } catch (e) {
      // The file shrank or vanished mid-stream. The receiver writes to a
      // temp file and discards it on a short read, so nothing partial lands.
      req.abort();
      throw DesktopFileChangedException(blob.path, e);
    }
    final res = await req.close();
    await res.drain<void>();
    if (res.statusCode == HttpStatus.unauthorized) throw const PushRejected();
    if (res.statusCode == HttpStatus.unprocessableEntity) {
      throw DesktopFileChangedException(blob.path);
    }
    if (res.statusCode != HttpStatus.ok) {
      throw HttpException('PUT $path -> ${res.statusCode}');
    }
  }

  Stream<List<int>> _fileChunks(
      File file, bool Function()? isCancelled) async* {
    await for (final chunk in file.openRead()) {
      if (isCancelled?.call() ?? false) throw const PushCancelled();
      yield chunk;
    }
  }

  Future<HttpClientResponse> _run(
    String method,
    Uri uri,
    String token, {
    Uint8List? body,
    ContentType? contentType,
  }) async {
    final HttpClientRequest req;
    switch (method) {
      case 'GET':
        req = await _http.openUrl('GET', uri);
      case 'PUT':
        req = await _http.openUrl('PUT', uri);
      default:
        throw ArgumentError('unsupported method $method');
    }
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    if (contentType != null) {
      req.headers.contentType = contentType;
    }
    if (body != null) {
      req.contentLength = body.length;
      req.add(body);
    }
    return req.close();
  }
}

/// Internal transport-level rejection marker, unwrapped into
/// [PushRejectedException] by [DesktopPushClient].
class PushRejected implements Exception {
  const PushRejected();
}

/// Internal transport-level cancellation marker, unwrapped into
/// [PushCancelledException] by [DesktopPushClient.push].
class PushCancelled implements Exception {
  const PushCancelled();
}

/// Refreshes the receiver's idle deadline while a long hash or upload runs.
///
/// The receiver drops a session after five minutes without an authenticated
/// request. Hashing a big vault can leave the phone quiet for longer than
/// that, and a single huge blob can outlast it on a slow link, so a periodic
/// `GET /info` keeps the session open until the push or restore finishes.
class PairingKeepalive {
  PairingKeepalive({
    required Uri base,
    required String token,
    Duration interval = const Duration(minutes: 1),
  })  : _base = base,
        _token = token,
        _interval = interval;

  final Uri _base;
  final String _token;
  final Duration _interval;
  Timer? _timer;
  bool _pinging = false;

  void start() {
    _timer ??= Timer.periodic(_interval, (_) => _ping());
  }

  Future<void> _ping() async {
    if (_pinging) return;
    _pinging = true;
    final client = DesktopPushClient();
    try {
      await client.check(base: _base, token: _token);
    } on PushRejectedException {
      // The code expired or the desktop closed the session; nothing left
      // to keep alive.
      stop();
    } catch (_) {
      // Transient network trouble: keep trying. A dead session surfaces on
      // the next real request.
    } finally {
      client.close();
      _pinging = false;
    }
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }
}

/// Convenience: resolve the device id for snapshot building.
Future<String> desktopLinkDeviceId() =>
    SyncProfileService.instance.getDeviceId();
