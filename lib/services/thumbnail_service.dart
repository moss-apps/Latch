import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:path_provider/path_provider.dart';

import '../models/vaulted_file.dart';
import 'encryption_service.dart';
import 'file_service.dart';
import 'file_operation_gate.dart';
import 'vault_store.dart';
import 'video_thumbnail_generator.dart';

class StoredThumb {
  final String path;
  final String iv;
  const StoredThumb(this.path, this.iv);
}

/// Encrypted-thumbnail generation, caching, lazy regen. Splits out of
/// `VaultService`.
///
/// late `fileService` back-ref breaks the File↔Thumbnail cycle.
class ThumbnailService {
  final VaultStore _store;
  final EncryptionService _encryptionService;
  late FileService fileService;

  ThumbnailService(this._store, this._encryptionService);

  final Map<String, Uint8List> _cache = {};
  final Map<String, Future<Uint8List?>> _inFlight = {};
  static const int _cacheLimit = 200;
  Future<void> _genLock = Future.value();

  Future<Uint8List?> getThumbnailBytes(VaultedFile file) async {
    if (!FileOperationGate.instance.canRead(file.id)) return null;
    final generation = _encryptionService.cacheGeneration;
    if (!_encryptionService.isCurrentSession(generation)) return null;
    // Encrypted thumbnails cover images/videos; unencrypted media only needs
    // generated frames for videos (unencrypted images render directly).
    if (!file.isEncrypted && file.type != VaultedFileType.video) return null;
    final cached = _cache[file.id];
    if (cached != null) return cached;
    final inFlight = _inFlight[file.id];
    if (inFlight != null) return inFlight;
    final fut = _loadOrRegenerateThumbnail(file);
    _inFlight[file.id] = fut;
    try {
      final bytes = await fut;
      if (!_encryptionService.isCurrentSession(generation) ||
          !FileOperationGate.instance.canRead(file.id)) {
        bytes?.fillRange(0, bytes.length, 0);
        return null;
      }
      if (bytes != null) _cacheThumbnail(file.id, bytes);
      return bytes;
    } finally {
      if (identical(_inFlight[file.id], fut)) _inFlight.remove(file.id);
    }
  }

  void _cacheThumbnail(String id, Uint8List bytes) {
    _cache[id] = bytes;
    if (_cache.length > _cacheLimit) {
      _cache.remove(_cache.keys.first);
    }
  }

  Future<Uint8List?> _loadOrRegenerateThumbnail(VaultedFile file) {
    final generation = _encryptionService.cacheGeneration;
    final prev = _genLock;
    final result = prev.then((_) =>
        _encryptionService.isCurrentSession(generation)
            ? _loadOrRegenerateThumbnailLocked(file)
            : null);
    _genLock = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<Uint8List?> _loadOrRegenerateThumbnailLocked(VaultedFile file) async {
    if (!FileOperationGate.instance.canRead(file.id)) return null;
    final thumbPath = file.thumbnailPath;
    final canLoadStored =
        thumbPath != null && (!file.isEncrypted || file.thumbnailIv != null);
    if (canLoadStored) {
      final thumbFile = File(thumbPath);
      if (await thumbFile.exists()) {
        Uint8List? bytes;
        if (file.isEncrypted) {
          final derivedKey = await fileService.deriveKeyForFile(file);
          final res = await _encryptionService.decryptStreamedFileToMemoryGcm(
            thumbPath,
            file.thumbnailIv!,
            isDecoy: file.isDecoy,
            derivedKey: derivedKey,
          );
          if (res.success) bytes = res.data;
        } else {
          try {
            bytes = await thumbFile.readAsBytes();
          } catch (_) {}
        }
        if (bytes != null && bytes.isNotEmpty) {
          // Older video thumbnails were extracted at position -1 and came out
          // black. Treat those as missing so they regenerate automatically.
          final isBadVideoFrame = file.type == VaultedFileType.video &&
              isMostlyBlackVideoFrame(bytes);
          if (!isBadVideoFrame) return bytes;
          debugPrint(
              '[Vault] black stored video thumbnail detected; regenerating ${file.id}');
          bytes.fillRange(0, bytes.length, 0);
        }
      }
    }
    return _regenerateThumbnail(file);
  }

  Future<Uint8List?> _regenerateThumbnail(VaultedFile file) =>
      // The global lease already blocks deletions/re-encryption while the
      // source is being read. Do not reserve the source file id: video frame
      // extraction can take seconds, and reserving it makes a concurrent
      // viewer's getVaultedFile return null instead of decrypting the file.
      FileOperationGate.instance.mutate(() async {
        final current =
            await fileService.getFileById(file.id, isDecoy: file.isDecoy);
        if (current == null || !FileOperationGate.instance.allowsMutation) {
          return null;
        }
        return _regenerateThumbnailReserved(current);
      }, blockedResult: null);

  Future<Uint8List?> _regenerateThumbnailReserved(VaultedFile file) async {
    final plaintext =
        await fileService.getVaultedFile(file.id, isDecoy: file.isDecoy);
    if (plaintext == null) return null;
    // For unencrypted files getVaultedFile returns the vault payload itself.
    // Never delete that original; only encrypted temp plaintexts are ours.
    final deletePlaintext =
        file.isEncrypted && plaintext.path != file.vaultPath;
    try {
      final thumbBytes = await generateThumbBytes(plaintext, file.type);
      if (thumbBytes == null) return null;
      if (!FileOperationGate.instance.canRead(file.id)) return null;
      if (file.isEncrypted) {
        final derivedKey = await fileService.deriveKeyForFile(file);
        if (!FileOperationGate.instance.canRead(file.id)) return null;
        if (derivedKey != null) {
          final stored = await encryptAndStoreThumbnail(
            thumbBytes,
            fileId: file.id,
            derivedKey: derivedKey,
            isDecoy: file.isDecoy,
          );
          if (stored != null) {
            await _persistThumbnailRecord(
              file.id,
              stored.path,
              stored.iv,
              isDecoy: file.isDecoy,
            );
          }
        }
      } else {
        final storedPath = await storePlainThumbnail(
          thumbBytes,
          fileId: file.id,
          isDecoy: file.isDecoy,
        );
        if (storedPath != null) {
          await _persistThumbnailRecord(
            file.id,
            storedPath,
            null,
            isDecoy: file.isDecoy,
          );
        }
      }
      return thumbBytes;
    } finally {
      if (deletePlaintext) {
        try {
          if (await plaintext.exists()) await plaintext.delete();
        } catch (_) {}
      }
    }
  }

  Future<Uint8List?> generateThumbBytes(
      File plaintext, VaultedFileType type) async {
    try {
      if (type == VaultedFileType.video) {
        return await pickVideoThumbnailFrame(
          path: plaintext.path,
          quality: videoThumbnailQuality,
        );
      }
      return await FlutterImageCompress.compressWithFile(
        plaintext.path,
        minWidth: 300,
        minHeight: 300,
        quality: 70,
      );
    } catch (e) {
      debugPrint('[Vault] thumbnail generation failed: $e');
      return null;
    }
  }

  /// Stores a plaintext frame thumbnail for an unencrypted video. The
  /// unencrypted payload itself already lives in plaintext in the vault.
  Future<String?> storePlainThumbnail(
    Uint8List thumbBytes, {
    required String fileId,
    required bool isDecoy,
  }) async {
    try {
      final dir = isDecoy
          ? await _store.ensureDecoyDirectory()
          : await _store.ensureVaultDirectory();
      final thumbnailDir = Directory('${dir.path}/thumbnails');
      await thumbnailDir.create(recursive: true);
      final thumbPath = '${thumbnailDir.path}/$fileId.thumb.jpg';
      final tempPath =
          '${thumbnailDir.path}/$fileId.thumb.${DateTime.now().microsecondsSinceEpoch}.tmp';
      await File(tempPath).writeAsBytes(thumbBytes, flush: true);
      try {
        await File(tempPath).rename(thumbPath);
      } catch (_) {
        await _store.deleteFileIfExists(thumbPath);
        await File(tempPath).rename(thumbPath);
      }
      return thumbPath;
    } catch (e) {
      debugPrint('[Vault] plain thumbnail store failed: $e');
      return null;
    }
  }

  Future<StoredThumb?> encryptAndStoreThumbnail(
    Uint8List thumbBytes, {
    required String fileId,
    required Uint8List derivedKey,
    required bool isDecoy,
  }) async {
    final dir = isDecoy
        ? await _store.ensureDecoyDirectory()
        : await _store.ensureVaultDirectory();
    await Directory('${dir.path}/thumbnails').create(recursive: true);
    final thumbPath = '${dir.path}/thumbnails/$fileId.thumb.enc';
    final tempDir = await getTemporaryDirectory();
    final tempPath =
        '${tempDir.path}/lkr_thumb_${DateTime.now().microsecondsSinceEpoch}';
    await File(tempPath).writeAsBytes(thumbBytes);
    try {
      final res = await _encryptionService.encryptFileInIsolate(
        tempPath,
        thumbPath,
        isDecoy: isDecoy,
        useGcm: true,
        derivedKey: derivedKey,
      );
      if (!res.success || res.iv == null) return null;
      return StoredThumb(thumbPath, res.iv!);
    } catch (e) {
      debugPrint('[Vault] thumbnail encrypt failed: $e');
      return null;
    } finally {
      await _store.deleteFileIfExists(tempPath);
    }
  }

  Future<void> _persistThumbnailRecord(
    String fileId,
    String path,
    String? iv, {
    required bool isDecoy,
  }) async {
    final files = await _store.loadFileIndex(isDecoy: isDecoy);
    if (!FileOperationGate.instance.canRead(fileId)) return;
    final idx = files.indexWhere((f) => f.id == fileId);
    if (idx == -1) return;
    files[idx] = files[idx].copyWith(thumbnailPath: path, thumbnailIv: iv);
    await _store.saveFileIndex(isDecoy: isDecoy);
  }

  void clearCache() {
    for (final bytes in _cache.values) {
      bytes.fillRange(0, bytes.length, 0);
    }
    _cache.clear();
    _inFlight.clear();
  }
}
