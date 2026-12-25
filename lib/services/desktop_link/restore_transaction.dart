import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../models/vaulted_file.dart';
import '../vault_store.dart';

final RegExp _hex64 = RegExp(r'^[a-f0-9]{64}$');

/// One staged blob in a durable restore transaction. Paths are stored
/// relative to the vault root so a restored transaction is not tied to an
/// absolute app-container path.
class RestoreTransactionEntry {
  const RestoreTransactionEntry({
    required this.id,
    required this.contentHash,
    required this.stagingRelative,
    required this.destinationRelative,
    required this.supersededRelative,
    required this.fileJson,
  });

  final String id;
  final String contentHash;
  final String stagingRelative;
  final String destinationRelative;
  final String? supersededRelative;
  final Map<String, dynamic> fileJson;

  Map<String, dynamic> toJson() => {
        'id': id,
        'contentHash': contentHash,
        'stagingRelative': stagingRelative,
        'destinationRelative': destinationRelative,
        'supersededRelative': supersededRelative,
        'file': fileJson,
      };

  factory RestoreTransactionEntry.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final hash = json['contentHash'];
    final staging = json['stagingRelative'];
    final destination = json['destinationRelative'];
    final superseded = json['supersededRelative'];
    final file = json['file'];
    if (id is! String ||
        id.isEmpty ||
        hash is! String ||
        !_hex64.hasMatch(hash) ||
        staging is! String ||
        destination is! String ||
        (superseded != null && superseded is! String) ||
        file is! Map<String, dynamic>) {
      throw const FormatException('Malformed restore transaction entry');
    }
    RestoreTransaction._requireSafeRelative(staging, staging: true);
    RestoreTransaction._requireSafeRelative(destination, staging: false);
    if (superseded != null) {
      RestoreTransaction._requireSafeRelative(superseded as String,
          staging: false);
    }
    final fileId = file['id'];
    if (fileId != id) {
      throw const FormatException('Transaction entry/file id mismatch');
    }
    final vaultPath = file['vaultPath'];
    if (vaultPath is! String || vaultPath.isEmpty) {
      throw const FormatException('Transaction entry has no vaultPath');
    }
    return RestoreTransactionEntry(
      id: id,
      contentHash: hash,
      stagingRelative: staging,
      destinationRelative: destination,
      supersededRelative: superseded as String?,
      fileJson: Map<String, dynamic>.from(file),
    );
  }
}

/// A durable restore commit point. Blobs are fully staged and verified before
/// this journal is written. Recovery rolls forward: publish any remaining
/// staged blobs, commit the merged file index to both active backends, remove
/// superseded paths only after the index is durable, then clear the journal.
class RestoreTransaction {
  RestoreTransaction({
    required this.id,
    required this.mode,
    required this.usesPocketBase,
    required this.entries,
    required this.restored,
    required this.skipped,
    required this.bytes,
    required this.fileCount,
  });

  static const int version = 1;
  static const String modeExisting = 'existing';
  static const String modeFresh = 'fresh';
  static const String journalKey = VaultStore.restoreJournalKey;

  final String id;
  final String mode;
  final bool usesPocketBase;
  final List<RestoreTransactionEntry> entries;
  final int restored;
  final int skipped;
  final int bytes;
  final int fileCount;

  bool get isFresh => mode == modeFresh;

  static final RegExp _idPattern = RegExp(r'^[A-Za-z0-9_-]+$');

  static void _requireSafeRelative(String path, {required bool staging}) {
    if (path.isEmpty ||
        path.startsWith('/') ||
        path.contains('\\') ||
        path.split('/').any((s) => s.isEmpty || s == '.' || s == '..')) {
      throw const FormatException('Unsafe path in restore journal');
    }
    if (staging && !path.startsWith('temp/restore_tx_')) {
      throw const FormatException('Unsafe staging path in restore journal');
    }
  }

  static String stagingRelativePath(
      String txId, int index, String contentHash) {
    return 'temp/restore_tx_${txId}_${index}_${contentHash.substring(0, 12)}.partial';
  }

  /// Relative path under [vaultRoot], or null when [absolutePath] is outside
  /// this vault (the journal must never delete outside its own vault).
  static String? relativePathUnder(String vaultRoot, String absolutePath) {
    final root = Directory(vaultRoot).absolute.path;
    final absolute = File(absolutePath).absolute.path;
    final prefix = root.endsWith(Platform.pathSeparator)
        ? root
        : '$root${Platform.pathSeparator}';
    if (!absolute.startsWith(prefix)) return null;
    return absolute.substring(prefix.length).replaceAll('\\', '/');
  }

  static String resolveRelative(String vaultRoot, String relative) {
    final segments = relative.split('/');
    return [vaultRoot, ...segments].join(Platform.pathSeparator);
  }

  static String _normalizePath(String path) => File(path).absolute.path;

  Map<String, dynamic> toJson() => {
        'version': version,
        'id': id,
        'mode': mode,
        'usesPocketBase': usesPocketBase,
        'restored': restored,
        'skipped': skipped,
        'bytes': bytes,
        'fileCount': fileCount,
        'entries': entries.map((e) => e.toJson()).toList(),
      };

  factory RestoreTransaction.fromJson(Map<String, dynamic> json) {
    if (json['version'] != version) {
      throw const FormatException('Unsupported restore journal version');
    }
    final id = json['id'];
    final mode = json['mode'];
    final usesPb = json['usesPocketBase'];
    final restored = json['restored'];
    final skipped = json['skipped'];
    final bytes = json['bytes'];
    final fileCount = json['fileCount'];
    final entriesRaw = json['entries'];
    if (id is! String ||
        !_idPattern.hasMatch(id) ||
        (mode != modeExisting && mode != modeFresh) ||
        usesPb is! bool ||
        restored is! int ||
        skipped is! int ||
        bytes is! int ||
        fileCount is! int ||
        entriesRaw is! List<dynamic>) {
      throw const FormatException('Malformed restore journal');
    }
    final entries = entriesRaw
        .map((e) => RestoreTransactionEntry.fromJson(
            Map<String, dynamic>.from(e as Map)))
        .toList();
    return RestoreTransaction(
      id: id,
      mode: mode as String,
      usesPocketBase: usesPb,
      entries: entries,
      restored: restored,
      skipped: skipped,
      bytes: bytes,
      fileCount: fileCount,
    );
  }

  /// Persist the commit point and verify it reads back before any vault file
  /// is published. A journal that cannot be durably stored aborts the restore
  /// while the existing vault is still untouched.
  Future<void> save(VaultStore store) async {
    final encoded = jsonEncode(toJson());
    await store.write(journalKey, encoded);
    final readBack = await store.read(journalKey);
    if (readBack != encoded) {
      throw StateError('Restore journal could not be verified');
    }
  }

  static Future<RestoreTransaction?> load(VaultStore store) async {
    final raw = await store.read(journalKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return RestoreTransaction.fromJson(
          Map<String, dynamic>.from(jsonDecode(raw) as Map));
    } catch (e) {
      throw StateError('Stored restore journal is invalid: $e');
    }
  }

  static Future<void> clear(VaultStore store) => store.delete(journalKey);

  /// Publish staged blobs to their destinations. Existing destination bytes
  /// are accepted only when they already match the expected hash. This is
  /// idempotent across crashes: already-published entries pass the hash check
  /// while the remaining staged entries continue.
  Future<void> publishStaged({
    required String vaultRoot,
    bool verifyStaged = true,
  }) async {
    for (final entry in entries) {
      final destination =
          File(resolveRelative(vaultRoot, entry.destinationRelative));
      await destination.parent.create(recursive: true);
      if (await destination.exists()) {
        if (await _sha256File(destination) != entry.contentHash) {
          throw StateError('Destination collision for ${entry.id}');
        }
        continue;
      }
      final staging = File(resolveRelative(vaultRoot, entry.stagingRelative));
      if (!await staging.exists()) {
        throw StateError('Staged blob missing for ${entry.id}');
      }
      if (verifyStaged && await _sha256File(staging) != entry.contentHash) {
        throw StateError('Staged blob hash mismatch for ${entry.id}');
      }
      await staging.rename(destination.path);
    }
  }

  /// Remove staging files left behind after publication or rollback.
  Future<void> cleanupStaging(String vaultRoot) async {
    for (final entry in entries) {
      final staging = File(resolveRelative(vaultRoot, entry.stagingRelative));
      try {
        if (await staging.exists()) await staging.delete();
      } catch (e) {
        debugPrint('[restore] staging cleanup failed: $e');
      }
    }
  }

  /// Delete paths that were replaced by restored entries, but only after the
  /// new index has been committed and only when the path is no longer
  /// referenced by any committed file.
  Future<void> cleanupSuperseded(
    String vaultRoot,
    List<VaultedFile> committedFiles,
  ) async {
    final referenced =
        committedFiles.map((f) => _normalizePath(f.vaultPath)).toSet();
    for (final entry in entries) {
      final relative = entry.supersededRelative;
      if (relative == null) continue;
      final path = resolveRelative(vaultRoot, relative);
      if (referenced.contains(_normalizePath(path))) continue;
      try {
        final old = File(path);
        if (await old.exists()) await old.delete();
      } catch (e) {
        debugPrint('[restore] superseded blob cleanup failed: $e');
      }
    }
  }

  /// Merge restored entries into [existing] by id, preserving unrelated rows.
  static List<VaultedFile> applyChanges(
    List<VaultedFile> existing,
    List<RestoreTransactionEntry> entries, {
    required String vaultRoot,
  }) {
    final result = List<VaultedFile>.from(existing);
    for (final entry in entries) {
      final file =
          VaultedFile.fromJson(Map<String, dynamic>.from(entry.fileJson))
              .copyWith(
        vaultPath: resolveRelative(vaultRoot, entry.destinationRelative),
        remoteHash: entry.contentHash,
      );
      final index = result.indexWhere((f) => f.id == entry.id);
      if (index >= 0) {
        result[index] = file;
      } else {
        result.add(file);
      }
    }
    return result;
  }

  /// Complete a saved transaction (or retry a partially committed one).
  Future<void> recover(VaultStore store) async {
    final dir = await store.ensureVaultDirectory();
    final root = dir.path;
    await publishStaged(vaultRoot: root, verifyStaged: true);
    final changes = entries.map((entry) {
      return VaultedFile.fromJson(Map<String, dynamic>.from(entry.fileJson))
          .copyWith(
        vaultPath: resolveRelative(root, entry.destinationRelative),
        remoteHash: entry.contentHash,
      );
    }).toList();
    final committed = await store.commitRestoredFiles(changes);
    await cleanupSuperseded(root, committed);
    await cleanupStaging(root);
    await clear(store);
  }

  /// Recover a journal left by an interrupted restore. When
  /// [deferPocketBase] is true a PB-backed transaction is left pending until
  /// [PocketBaseStore] is attached; the legacy index remains usable and old
  /// payloads are preserved until both backends are committed.
  static Future<RestoreTransaction?> recoverPending(
    VaultStore store, {
    bool deferPocketBase = false,
  }) async {
    final tx = await load(store);
    final dir = await store.ensureVaultDirectory();
    await _cleanupOrphanStaging(dir.path, keep: tx);
    if (tx == null) return null;
    if (tx.usesPocketBase && store.pbStore == null) {
      if (deferPocketBase) return null;
      throw StateError(
          'A pending restore requires the metadata sidecar to finish');
    }
    await tx.recover(store);
    return tx;
  }

  static Future<void> _cleanupOrphanStaging(
    String vaultRoot, {
    RestoreTransaction? keep,
  }) async {
    final temp = Directory(resolveRelative(vaultRoot, 'temp'));
    if (!await temp.exists()) return;
    final keepNames = <String>{
      if (keep != null)
        for (final entry in keep.entries) entry.stagingRelative.split('/').last,
    };
    try {
      await for (final entity in temp.list()) {
        if (entity is! File) continue;
        final name = entity.path.split(Platform.pathSeparator).last;
        if (!name.startsWith('restore_') || !name.endsWith('.partial')) {
          continue;
        }
        if (keepNames.contains(name)) continue;
        try {
          await entity.delete();
        } catch (e) {
          debugPrint('[restore] orphan staging cleanup failed: $e');
        }
      }
    } catch (e) {
      debugPrint('[restore] staging directory scan failed: $e');
    }
  }

  static Future<String> _sha256File(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();
}
