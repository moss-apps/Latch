import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show log;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pointycastle/export.dart';
import '../crypto/aes_ctr_cipher.dart';
import '../crypto/aes_gcm_cipher.dart';
import '../crypto/header_codec.dart';
import '../crypto/key_derivation.dart';
import '../crypto/key_wrap.dart';
import '../models/encryption_algorithm.dart';
import 'crypto_isolate_pool.dart';

// Header/magic constants + chunking now live in lib/crypto/. Crypto primitives
// (AesGcmCipher, AesCtrCipher, KeyDerivation, KeyWrap, HeaderCodec) are pure;
// this class is the stateful facade: it owns the secure-storage key I/O, the
// in-memory key cache, the isolate pool, and the file streaming orchestration.
const int _streamChunkSize = 1024 * 1024;

/// AES-256 Encryption Service for secure file encryption.
/// Default: AES-256-GCM (authenticated); AES-256-CTR is selectable.
/// CBC is decrypt-only legacy for migration. Per-file keys via PBKDF2,
/// master key wrapped with Argon2id.
class EncryptionService {
  EncryptionService._();
  static final EncryptionService instance = EncryptionService._();

  // Using the new secure cipher defaults (RSA OAEP + AES-GCM)
  // instead of deprecated encryptedSharedPreferences
  // migrateOnAlgorithmChange ensures existing data is automatically migrated
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(),
    iOptions:
        IOSOptions(accessibility: KeychainAccessibility.unlocked_this_device),
  );

  static const String _masterKeyKey = 'vault_master_key';
  static const String _decoyKeyKey = 'vault_decoy_key';

  // H1: Key wrapping storage keys (real vault)
  static const String _keyVersionKey = 'vault_key_version';
  static const String _wrappedKeyKey = 'vault_master_key_wrapped';
  static const String _kwkSaltKey = 'vault_kwk_salt';
  static const String _kwkIvKey = 'vault_kwk_iv';
  static const String _biometricKwkKey = 'vault_biometric_kwk';
  static const String _biometricWrappedKeyKey =
      'vault_master_key_wrapped_biometric';
  static const String _biometricIvKey = 'vault_biometric_iv';
  static const String _restoredKeyNeedsRewrapKey =
      'vault_restored_key_needs_rewrap';

  // H1: Key wrapping storage keys (decoy vault)
  static const String _decoyKeyVersionKey = 'vault_decoy_key_version';
  static const String _decoyWrappedKeyKey = 'vault_decoy_key_wrapped';
  static const String _decoyKwkSaltKey = 'vault_decoy_kwk_salt';
  static const String _decoyKwkIvKey = 'vault_decoy_kwk_iv';

  static const int _keySize = KeyDerivation.keySize; // 256 bits

  Uint8List? _cachedMasterKey;
  Uint8List? _cachedDecoyKey;
  String? _pendingCredential;
  String? _pendingDecoyCredential;
  bool _restoredKeyNeedsRewrap = false;

  // A salt can be requested with either vault's master key. Use a weak identity
  // token so cache keys don't retain or contain the master key itself.
  final Expando<int> _masterKeyCacheIds = Expando<int>();
  int _nextMasterKeyCacheId = 0;
  final Map<String, Uint8List> _fileKeyCache = {};
  static const int _fileKeyCacheLimit = 100;

  CryptoIsolatePool? _pool;
  Future<void>? _poolReady;
  int _cacheGeneration = 0;
  bool _keysEvicted = false;

  int get cacheGeneration => _cacheGeneration;
  bool isCurrentSession(int generation) =>
      !_keysEvicted && generation == _cacheGeneration;

  void _requireKeys() {
    if (_keysEvicted) throw StateError('Vault session is locked');
  }

  void _cacheUnlockedKey(Uint8List key, bool isDecoy, int generation) {
    if (generation != _cacheGeneration) {
      key.fillRange(0, key.length, 0);
      throw StateError('Authentication belongs to an expired session');
    }
    _keysEvicted = false;
    if (isDecoy) {
      _cachedDecoyKey = key;
    } else {
      _cachedMasterKey = key;
    }
  }

  Future<void> evictCachedKeys() {
    _cacheGeneration++;
    _keysEvicted = true;
    for (final key in [
      _cachedMasterKey,
      _cachedDecoyKey,
      ..._fileKeyCache.values,
    ]) {
      key?.fillRange(0, key.length, 0);
    }
    _cachedMasterKey = null;
    _cachedDecoyKey = null;
    _pendingCredential = null;
    _pendingDecoyCredential = null;
    _fileKeyCache.clear();
    final pool = _pool;
    _pool = null;
    _poolReady = null;
    return pool?.dispose() ?? Future.value();
  }

  Future<void> initialize() async {
    _requireKeys();
    final generation = _cacheGeneration;
    final version = await _storage.read(key: _keyVersionKey);
    if (version == null) {
      // A marker left before the version flip belongs to an uncommitted
      // keybundle install; there is no wrapped restored key to re-wrap.
      await _storage.delete(key: _restoredKeyNeedsRewrapKey);
      _restoredKeyNeedsRewrap = false;
      await _ensureMasterKey();
    } else if (version == '1') {
      _restoredKeyNeedsRewrap =
          await _storage.read(key: _restoredKeyNeedsRewrapKey) == '1';
    }
    _requireKeys();
    final pool = _pool ??= CryptoIsolatePool();
    await (_poolReady ??= pool.initialize());
    if (!isCurrentSession(generation)) {
      throw StateError('Vault session expired');
    }
    await _checkKeyRotationRecovery();
  }

  Future<void> dispose() async {
    await _pool?.dispose();
    _pool = null;
    _poolReady = null;
  }

  /// Set pending credential for key unlocking (called by AuthService after verify/create).
  /// After a desktop-backup restore the key is still wrapped with the ORIGINAL
  /// vault password; the first non-decoy credential set here re-wraps it with
  /// this device's credential (one-shot).
  Future<void> setPendingCredential(String credential,
      {bool isDecoy = false}) async {
    if (isDecoy) {
      _pendingDecoyCredential = credential;
      return;
    }
    _pendingCredential = credential;
    if (_restoredKeyNeedsRewrap && _cachedMasterKey != null) {
      await _wrapAndStoreKey(_cachedMasterKey!, credential, isDecoy: false);
      await _storage.delete(key: _restoredKeyNeedsRewrapKey);
      _restoredKeyNeedsRewrap = false;
    }
  }

  /// Whether the real vault's master key is wrapped with the credential.
  ///
  /// Only wrapped keys authenticate the credential while unwrapping, so
  /// speculative unlock is limited to this format; legacy and first-time keys
  /// must wait for credential verification before being wrapped.
  Future<bool> isMasterKeyWrapped() async {
    return await _storage.read(key: _keyVersionKey) == '1';
  }

  /// Drop a cached real master key without ending the current session.
  ///
  /// Used when a speculative key unwrap finished before credential verification
  /// rejected or failed the attempt.
  void discardCachedMasterKey() {
    final key = _cachedMasterKey;
    if (key != null) {
      key.fillRange(0, key.length, 0);
    }
    _cachedMasterKey = null;
  }

  /// Unlock master key using user credential (PIN/password).
  /// Handles first-time key creation, legacy migration, and normal unwrap.
  Future<Uint8List> unlockMasterKey(String credential,
      {bool isDecoy = false}) async {
    final generation = _cacheGeneration;
    final cached = isDecoy ? _cachedDecoyKey : _cachedMasterKey;
    if (cached != null) return cached;

    final versionKey = isDecoy ? _decoyKeyVersionKey : _keyVersionKey;
    final rawKeyKey = isDecoy ? _decoyKeyKey : _masterKeyKey;
    final wrappedKeyKey = isDecoy ? _decoyWrappedKeyKey : _wrappedKeyKey;
    final saltKey = isDecoy ? _decoyKwkSaltKey : _kwkSaltKey;
    final ivKey = isDecoy ? _decoyKwkIvKey : _kwkIvKey;

    final version = await _storage.read(key: versionKey);

    if (version == '1') {
      final values = await Future.wait<String?>([
        _storage.read(key: wrappedKeyKey),
        _storage.read(key: saltKey),
        _storage.read(key: ivKey),
      ]);
      final wrappedKeyB64 = values[0];
      final saltB64 = values[1];
      final ivB64 = values[2];

      if (wrappedKeyB64 == null || saltB64 == null || ivB64 == null) {
        throw StateError('Wrapped key data incomplete');
      }

      final kwk =
          await KeyDerivation.argon2id(credential, base64Decode(saltB64));
      final masterKey =
          KeyWrap.unwrap(base64Decode(wrappedKeyB64), kwk, base64Decode(ivB64));

      _cacheUnlockedKey(masterKey, isDecoy, generation);
      return masterKey;
    }

    // Legacy: read raw key, wrap with credential, delete raw (transparent migration)
    final rawKeyB64 = await _storage.read(key: rawKeyKey);
    if (rawKeyB64 != null) {
      final masterKey = base64Decode(rawKeyB64);
      await _wrapAndStoreKey(masterKey, credential, isDecoy: isDecoy);
      await _storage.delete(key: rawKeyKey);
      await _storage.write(key: versionKey, value: '1');

      _cacheUnlockedKey(masterKey, isDecoy, generation);
      debugPrint(
          '[Encryption] Migrated ${isDecoy ? 'decoy' : 'master'} key to wrapped form');
      return masterKey;
    }

    // First-time: generate new key, wrap, store
    final masterKey = KeyDerivation.randomBytes(_keySize);
    await _wrapAndStoreKey(masterKey, credential, isDecoy: isDecoy);
    await _storage.write(key: versionKey, value: '1');

    _cacheUnlockedKey(masterKey, isDecoy, generation);
    return masterKey;
  }

  /// Unlock master key using biometric KWK (stored in secure storage).
  Future<Uint8List> unlockMasterKeyWithBiometric({bool isDecoy = false}) async {
    final generation = _cacheGeneration;
    if (isDecoy) throw StateError('Decoy biometric unlock not supported');
    if (_cachedMasterKey != null) return _cachedMasterKey!;

    final version = await _storage.read(key: _keyVersionKey);

    if (version == '1') {
      final values = await Future.wait<String?>([
        _storage.read(key: _biometricKwkKey),
        _storage.read(key: _biometricWrappedKeyKey),
        _storage.read(key: _biometricIvKey),
      ]);
      final biometricKwkB64 = values[0];
      final wrappedKeyB64 = values[1];
      final ivB64 = values[2];

      if (biometricKwkB64 == null || wrappedKeyB64 == null || ivB64 == null) {
        throw StateError('Biometric key data incomplete');
      }

      final masterKey = KeyWrap.unwrap(base64Decode(wrappedKeyB64),
          base64Decode(biometricKwkB64), base64Decode(ivB64));
      _cacheUnlockedKey(masterKey, false, generation);
      return masterKey;
    }

    // Legacy: read raw key, create biometric wrapping, migrate
    final rawKeyB64 = await _storage.read(key: _masterKeyKey);
    if (rawKeyB64 != null) {
      final masterKey = base64Decode(rawKeyB64);
      await _setupBiometricKwkForKey(masterKey);
      await _storage.delete(key: _masterKeyKey);
      await _storage.write(key: _keyVersionKey, value: '1');
      _cacheUnlockedKey(masterKey, false, generation);
      debugPrint(
          '[Encryption] Migrated master key to wrapped form (biometric)');
      return masterKey;
    }

    throw StateError('No master key found for biometric unlock');
  }

  /// Re-wrap the master key with a new credential (called on password/PIN change).
  Future<void> reWrapKey(String newCredential, {bool isDecoy = false}) async {
    final masterKey = isDecoy ? _cachedDecoyKey : _cachedMasterKey;
    if (masterKey == null) throw StateError('Master key not unlocked');

    await _wrapAndStoreKey(masterKey, newCredential, isDecoy: isDecoy);
    if (!isDecoy && _restoredKeyNeedsRewrap) {
      await _storage.delete(key: _restoredKeyNeedsRewrapKey);
      _restoredKeyNeedsRewrap = false;
    }
  }

  /// Set up biometric KWK for the current master key (called when enabling biometric).
  Future<void> setupBiometricKwk() async {
    if (_cachedMasterKey == null) {
      final version = await _storage.read(key: _keyVersionKey);
      if (version == null) {
        if (_pendingCredential != null) {
          // New onboarding credential: create the master key and wrap it with
          // the user's PIN/password so the primary credential remains a valid
          // fallback after biometric quick unlock is enabled.
          _cachedMasterKey = KeyDerivation.randomBytes(_keySize);
          await _wrapAndStoreKey(
            _cachedMasterKey!,
            _pendingCredential!,
            isDecoy: false,
          );
          await _storage.write(key: _keyVersionKey, value: '1');
          _pendingCredential = null;
        } else {
          // Legacy biometric-only onboarding without a primary credential.
          _cachedMasterKey = KeyDerivation.randomBytes(_keySize);
          await _storage.write(
              key: _masterKeyKey, value: base64Encode(_cachedMasterKey!));
        }
      } else {
        throw StateError(
            'Master key not unlocked. Call unlockMasterKey first.');
      }
    }

    await _setupBiometricKwkForKey(_cachedMasterKey!);

    final version = await _storage.read(key: _keyVersionKey);
    if (version == null) {
      await _storage.write(key: _keyVersionKey, value: '1');
      await _storage.delete(key: _masterKeyKey);
    }
  }

  /// Remove biometric KWK (called when disabling biometric).
  Future<void> removeBiometricKwk() async {
    await _storage.delete(key: _biometricKwkKey);
    await _storage.delete(key: _biometricWrappedKeyKey);
    await _storage.delete(key: _biometricIvKey);
  }

  /// Check if biometric KWK is set up.
  Future<bool> hasBiometricKwk() async {
    final kwk = await _storage.read(key: _biometricKwkKey);
    return kwk != null;
  }

  Future<void> _wrapAndStoreKey(
    Uint8List masterKey,
    String credential, {
    required bool isDecoy,
  }) async {
    final salt = KeyDerivation.randomBytes(32);
    final iv = generateIV();
    final kwk = await KeyDerivation.argon2id(credential, salt);
    final wrappedKey = KeyWrap.wrap(masterKey, kwk, iv);

    final wrappedKeyKey = isDecoy ? _decoyWrappedKeyKey : _wrappedKeyKey;
    final saltKey = isDecoy ? _decoyKwkSaltKey : _kwkSaltKey;
    final ivKey = isDecoy ? _decoyKwkIvKey : _kwkIvKey;

    await _storage.write(key: wrappedKeyKey, value: base64Encode(wrappedKey));
    await _storage.write(key: saltKey, value: base64Encode(salt));
    await _storage.write(key: ivKey, value: base64Encode(iv));
  }

  Future<void> _setupBiometricKwkForKey(Uint8List masterKey) async {
    final biometricKwk = KeyDerivation.randomBytes(_keySize);
    final iv = generateIV();
    final wrappedKey = KeyWrap.wrap(masterKey, biometricKwk, iv);

    await _storage.write(
        key: _biometricKwkKey, value: base64Encode(biometricKwk));
    await _storage.write(
        key: _biometricWrappedKeyKey, value: base64Encode(wrappedKey));
    await _storage.write(key: _biometricIvKey, value: base64Encode(iv));
  }

  /// Ensure master key exists, create if not
  Future<Uint8List> _ensureMasterKey() async {
    _requireKeys();
    if (_cachedMasterKey != null) return _cachedMasterKey!;

    final version = await _storage.read(key: _keyVersionKey);
    _requireKeys();
    if (version == '1') {
      throw StateError('Master key is wrapped. Call unlockMasterKey first.');
    }

    try {
      final storedKey = await _storage.read(key: _masterKeyKey);
      _requireKeys();
      if (storedKey != null) {
        _cachedMasterKey = base64Decode(storedKey);
        return _cachedMasterKey!;
      }
    } catch (e) {
      debugPrint('Error reading master key: $e');
    }

    _requireKeys();
    _cachedMasterKey = KeyDerivation.randomBytes(_keySize);
    if (_pendingCredential != null) {
      await _wrapAndStoreKey(_cachedMasterKey!, _pendingCredential!,
          isDecoy: false);
      await _storage.write(key: _keyVersionKey, value: '1');
      _pendingCredential = null;
    } else {
      await _storage.write(
          key: _masterKeyKey, value: base64Encode(_cachedMasterKey!));
    }
    return _cachedMasterKey!;
  }

  Future<Uint8List> getMasterKey({bool isDecoy = false}) async {
    return isDecoy ? await _ensureDecoyKey() : await _ensureMasterKey();
  }

  /// Export the wrapped master-key bundle for desktop backup (P6.1).
  ///
  /// Returns null for legacy unwrapped vaults (keyVersion != '1') — those
  /// vaults must be migrated (unlock once) before desktop backup can serve
  /// them. The bundle never contains the master key itself: latchd re-derives
  /// the KWK via Argon2id(credential, wrapSalt, t/m/p) and unwraps wrappedKey.
  Future<Map<String, dynamic>?> exportKeybundle({bool isDecoy = false}) async {
    final versionKey = isDecoy ? _decoyKeyVersionKey : _keyVersionKey;
    final wrappedKeyKey = isDecoy ? _decoyWrappedKeyKey : _wrappedKeyKey;
    final saltKey = isDecoy ? _decoyKwkSaltKey : _kwkSaltKey;
    final ivKey = isDecoy ? _decoyKwkIvKey : _kwkIvKey;
    if (await _storage.read(key: versionKey) != '1') return null;
    final wrapped = await _storage.read(key: wrappedKeyKey);
    final salt = await _storage.read(key: saltKey);
    final iv = await _storage.read(key: ivKey);
    if (wrapped == null || salt == null || iv == null) return null;
    return {
      'wrappedKey': wrapped,
      'wrapSalt': salt,
      'wrapIv': iv,
      'argon2': {
        't': KeyDerivation.argon2Iterations,
        'm': 1 << KeyDerivation.argon2MemoryPowerOf2,
        'p': KeyDerivation.argon2Lanes,
      },
    };
  }

  /// Install a keybundle received during restore-before-setup (P6.3). The ONLY
  /// path that installs a received keybundle. [originalPassword] is verified by
  /// unwrapping first — a wrong password fails the GCM tag BEFORE anything is
  /// written. On success the received bundle becomes this vault's key material
  /// verbatim, and a one-shot re-wrap is armed so the credential chosen in the
  /// resumed setup flow wraps the restored key for this device.
  Future<Uint8List> unwrapRestoredKeybundle(
    Map<String, dynamic> bundle,
    String originalPassword,
  ) async {
    final wrappedB64 = bundle['wrappedKey'] as String?;
    final saltB64 = bundle['wrapSalt'] as String?;
    final ivB64 = bundle['wrapIv'] as String?;
    final params = bundle['argon2'] as Map<String, dynamic>?;
    if (wrappedB64 == null ||
        saltB64 == null ||
        ivB64 == null ||
        params == null) {
      throw StateError('Malformed keybundle');
    }

    final t = (params['t'] as num?)?.toInt() ?? KeyDerivation.argon2Iterations;
    final m = (params['m'] as num?)?.toInt() ??
        (1 << KeyDerivation.argon2MemoryPowerOf2);
    final p = (params['p'] as num?)?.toInt() ?? KeyDerivation.argon2Lanes;
    final memoryPowerOf2 = (log(m) / log(2)).round();

    final kwk = await KeyDerivation.argon2id(
      originalPassword,
      base64Decode(saltB64),
      iterations: t,
      memoryPowerOf2: memoryPowerOf2,
      lanes: p,
    );
    return KeyWrap.unwrap(base64Decode(wrappedB64), kwk, base64Decode(ivB64));
  }

  /// Durably install an already unwrapped restored keybundle. Writes the
  /// wrapped material and the pending re-wrap marker before flipping the key
  /// version; a crash before the version flip leaves no committed key.
  Future<void> installRestoredKeybundleWithKey(
    Map<String, dynamic> bundle,
    Uint8List masterKey,
  ) async {
    final wrappedB64 = bundle['wrappedKey'] as String?;
    final saltB64 = bundle['wrapSalt'] as String?;
    final ivB64 = bundle['wrapIv'] as String?;
    if (wrappedB64 == null || saltB64 == null || ivB64 == null) {
      throw StateError('Malformed keybundle');
    }

    await _storage.write(key: _wrappedKeyKey, value: wrappedB64);
    await _storage.write(key: _kwkSaltKey, value: saltB64);
    await _storage.write(key: _kwkIvKey, value: ivB64);
    await _storage.write(key: _restoredKeyNeedsRewrapKey, value: '1');
    await _storage.write(key: _keyVersionKey, value: '1');
    // A fresh install may have parked a throwaway raw key; it is not the real
    // key anymore once the restored bundle is installed.
    await _storage.delete(key: _masterKeyKey);

    _cachedMasterKey = masterKey;
    _restoredKeyNeedsRewrap = true;
  }

  Future<Uint8List> installRestoredKeybundle(
    Map<String, dynamic> bundle,
    String originalPassword,
  ) async {
    final masterKey = await unwrapRestoredKeybundle(bundle, originalPassword);
    await installRestoredKeybundleWithKey(bundle, masterKey);
    return masterKey;
  }

  /// Get or create decoy key (for decoy mode)
  Future<Uint8List> _ensureDecoyKey() async {
    _requireKeys();
    if (_cachedDecoyKey != null) return _cachedDecoyKey!;

    final version = await _storage.read(key: _decoyKeyVersionKey);
    _requireKeys();
    if (version == '1') {
      throw StateError(
          'Decoy key is wrapped. Call unlockMasterKey(isDecoy: true) first.');
    }

    try {
      final storedKey = await _storage.read(key: _decoyKeyKey);
      _requireKeys();
      if (storedKey != null) {
        _cachedDecoyKey = base64Decode(storedKey);
        return _cachedDecoyKey!;
      }
    } catch (e) {
      debugPrint('Error reading decoy key: $e');
    }

    _requireKeys();
    _cachedDecoyKey = KeyDerivation.randomBytes(_keySize);
    if (_pendingDecoyCredential != null) {
      await _wrapAndStoreKey(_cachedDecoyKey!, _pendingDecoyCredential!,
          isDecoy: true);
      await _storage.write(key: _decoyKeyVersionKey, value: '1');
      _pendingDecoyCredential = null;
    } else {
      await _storage.write(
          key: _decoyKeyKey, value: base64Encode(_cachedDecoyKey!));
    }
    return _cachedDecoyKey!;
  }

  /// Generate a random IV (Initialization Vector)
  Uint8List generateIV() => KeyDerivation.generateIV();

  /// Generate a random 32-byte salt for per-file key derivation
  Uint8List generateFileSalt() => KeyDerivation.generateFileSalt();

  /// Derive a per-file encryption key from the master key + salt using PBKDF2
  Uint8List deriveFileKey(
          Uint8List masterKey, Uint8List salt, int iterations) =>
      KeyDerivation.deriveFileKey(masterKey, salt, iterations);

  Future<Uint8List> deriveFileKeyAsync(
      Uint8List masterKey, Uint8List salt, int iterations) async {
    _requireKeys();
    final generation = _cacheGeneration;
    final masterKeyId =
        _masterKeyCacheIds[masterKey] ??= _nextMasterKeyCacheId++;
    final cacheKey = '$masterKeyId:${base64Encode(salt)}:$iterations';
    final cached = _fileKeyCache[cacheKey];
    if (cached != null) return cached;
    final key =
        await KeyDerivation.deriveFileKeyAsync(masterKey, salt, iterations);
    if (!isCurrentSession(generation)) {
      key.fillRange(0, key.length, 0);
      throw StateError('Vault session expired during key derivation');
    }
    if (_fileKeyCache.length >= _fileKeyCacheLimit) {
      _fileKeyCache.remove(_fileKeyCache.keys.first);
    }
    _fileKeyCache[cacheKey] = key;
    return key;
  }

  /// Derive key from password using PBKDF2
  Uint8List deriveKeyFromPassword(String password,
          {Uint8List? salt, int iterations = 100000}) =>
      KeyDerivation.deriveKeyFromPassword(password,
          salt: salt, iterations: iterations);

  /// Legacy AES-256-CBC cipher (decrypt-only path for old vault files).
  PaddedBlockCipher _getCipher(
      Uint8List key, Uint8List iv, bool forEncryption) {
    final cipher = PaddedBlockCipherImpl(
      PKCS7Padding(),
      CBCBlockCipher(AESEngine()),
    );

    cipher.init(
      forEncryption,
      PaddedBlockCipherParameters<CipherParameters, CipherParameters>(
        ParametersWithIV<KeyParameter>(KeyParameter(key), iv),
        null,
      ),
    );

    return cipher;
  }

  Future<Uint8List> _resolveKey(
      {bool isDecoy = false, Uint8List? derivedKey}) async {
    _requireKeys();
    if (derivedKey != null) return derivedKey;
    return isDecoy ? await _ensureDecoyKey() : await _ensureMasterKey();
  }

  Stream<Uint8List> _createChunkedStream(Stream<List<int>> input) {
    return input.transform(_ChunkedStreamTransformer(_streamChunkSize));
  }

  int detectEncryptionFormat(List<int> bytes) =>
      HeaderCodec.detectFormat(bytes);

  /// Decrypt data using AES-256-CBC
  Future<DecryptionResult> decryptData(
    Uint8List encryptedData,
    String ivBase64, {
    bool isDecoy = false,
    Uint8List? customKey,
  }) async {
    try {
      debugPrint(
          '[Encryption] decryptData called with ${encryptedData.length} bytes');

      final key = await _resolveKey(isDecoy: isDecoy, derivedKey: customKey);
      final iv = base64Decode(ivBase64);

      // Validate input data length for CBC mode
      if (encryptedData.length % 16 != 0) {
        return DecryptionResult(
          success: false,
          error:
              'Invalid data length ${encryptedData.length} (not multiple of 16). File may be corrupted.',
        );
      }

      final cipher = _getCipher(key, iv, false);
      final decrypted = cipher.process(encryptedData);

      return DecryptionResult(
        success: true,
        data: decrypted,
      );
    } catch (e) {
      debugPrint('Decryption error: $e');
      return DecryptionResult(
        success: false,
        error: 'Decryption failed.',
      );
    }
  }

  /// Encrypt a file using chunked streaming (memory-efficient for large files)
  /// Processes file in chunks to avoid loading entire file into memory
  /// Uses CTR mode for streaming (CBC requires full blocks, not suitable for streaming)
  Future<FileEncryptionResult> encryptFileStreamed(
    String sourcePath,
    String destinationPath, {
    bool isDecoy = false,
    Uint8List? derivedKey,
    Function(int bytesProcessed, int totalBytes)? onProgress,
  }) async {
    try {
      final sourceFile = File(sourcePath);
      if (!await sourceFile.exists()) {
        return FileEncryptionResult(
          success: false,
          error: 'Source file does not exist',
        );
      }

      final key = await _resolveKey(isDecoy: isDecoy, derivedKey: derivedKey);
      final iv = generateIV();
      final totalBytes = await sourceFile.length();

      // Use CTR mode for streaming - it's a stream cipher that doesn't require padding
      final ctr = AesCtrCipher.cipher(key, iv, true);

      final destFile = File(destinationPath);
      final sink = destFile.openWrite();

      // Write 8-byte header: 4 bytes magic + 4 bytes original file size
      // Magic bytes help identify streamed encrypted files
      final header = Uint8List(8);
      header[0] = 0x4C; // 'L'
      header[1] = 0x4B; // 'K'
      header[2] = 0x52; // 'R'
      header[3] = 0x53; // 'S' (Latch Streamed)
      // Store original file size (little-endian)
      header[4] = (totalBytes & 0xFF);
      header[5] = ((totalBytes >> 8) & 0xFF);
      header[6] = ((totalBytes >> 16) & 0xFF);
      header[7] = ((totalBytes >> 24) & 0xFF);
      sink.add(header);

      int bytesProcessed = 0;

      final inputStream = _createChunkedStream(sourceFile.openRead());
      await for (final chunk in inputStream) {
        final encrypted = ctr.process(chunk);
        sink.add(encrypted);

        bytesProcessed += chunk.length;
        onProgress?.call(bytesProcessed, totalBytes);
      }

      await sink.flush();
      await sink.close();

      final encryptedSize = await destFile.length();

      return FileEncryptionResult(
        success: true,
        encryptedPath: destinationPath,
        iv: base64Encode(iv),
        originalSize: totalBytes,
        encryptedSize: encryptedSize,
      );
    } catch (e) {
      debugPrint('File streaming encryption error: $e');
      return FileEncryptionResult(
        success: false,
        error: 'File streaming encryption failed.',
      );
    }
  }

  /// Encrypt in-memory bytes using CTR streaming and write to file
  /// Avoids temp file I/O when data is already in memory (e.g. compressed images)
  Future<FileEncryptionResult> encryptBytesStreamed(
    Uint8List data,
    String destinationPath, {
    bool isDecoy = false,
    Uint8List? derivedKey,
    Function(int bytesProcessed, int totalBytes)? onProgress,
  }) async {
    try {
      final key = await _resolveKey(isDecoy: isDecoy, derivedKey: derivedKey);
      final iv = generateIV();
      final totalBytes = data.length;

      onProgress?.call(0, totalBytes);

      final ctr = AesCtrCipher.cipher(key, iv, true);

      final encrypted = ctr.process(data);

      onProgress?.call(totalBytes, totalBytes);

      final header = Uint8List(8);
      header[0] = 0x4C;
      header[1] = 0x4B;
      header[2] = 0x52;
      header[3] = 0x53;
      header[4] = (totalBytes & 0xFF);
      header[5] = ((totalBytes >> 8) & 0xFF);
      header[6] = ((totalBytes >> 16) & 0xFF);
      header[7] = ((totalBytes >> 24) & 0xFF);

      final destFile = File(destinationPath);
      final sink = destFile.openWrite();
      sink.add(header);
      sink.add(encrypted);
      await sink.flush();
      await sink.close();

      final encryptedSize = await destFile.length();

      return FileEncryptionResult(
        success: true,
        encryptedPath: destinationPath,
        iv: base64Encode(iv),
        originalSize: totalBytes,
        encryptedSize: encryptedSize,
      );
    } catch (e) {
      debugPrint('Bytes streaming encryption error: $e');
      return FileEncryptionResult(
        success: false,
        error: 'Bytes streaming encryption failed.',
      );
    }
  }

  /// Encrypt in-memory bytes using GCM v2 and write to file
  Future<FileEncryptionResult> encryptBytesStreamedGcm(
    Uint8List data,
    String destinationPath, {
    bool isDecoy = false,
    Uint8List? derivedKey,
  }) async {
    try {
      final key = await _resolveKey(isDecoy: isDecoy, derivedKey: derivedKey);
      final iv = generateIV();

      final gcm = GCMBlockCipher(AESEngine())
        ..init(true, AEADParameters(KeyParameter(key), 128, iv, Uint8List(0)));

      final encrypted = gcm.process(data);

      final header = HeaderCodec.encodeV2Header(data.length);

      final destFile = File(destinationPath);
      final sink = destFile.openWrite();
      sink.add(header);
      sink.add(encrypted);
      await sink.flush();
      await sink.close();

      final encryptedSize = await destFile.length();

      return FileEncryptionResult(
        success: true,
        encryptedPath: destinationPath,
        iv: base64Encode(iv),
        originalSize: data.length,
        encryptedSize: encryptedSize,
      );
    } catch (e) {
      debugPrint('Bytes GCM streaming encryption error: $e');
      return FileEncryptionResult(
        success: false,
        error: 'Bytes GCM streaming encryption failed.',
      );
    }
  }

  void _checkSession(int generation) {
    if (!isCurrentSession(generation)) {
      throw StateError('Vault session is locked');
    }
  }

  Future<void> _writeDecryptedBytes(
      Uint8List data, String destinationPath, int generation) async {
    var started = false;
    try {
      _checkSession(generation);
      started = true;
      await File(destinationPath).writeAsBytes(data);
      _checkSession(generation);
    } finally {
      data.fillRange(0, data.length, 0);
      if (started && !isCurrentSession(generation)) {
        final file = File(destinationPath);
        if (await file.exists()) await file.delete();
      }
    }
  }

  /// Decrypt a file and return the decrypted file path
  /// Automatically detects format (CTR streamed or CBC)
  Future<FileDecryptionResult> decryptFile(
    String encryptedPath,
    String destinationPath,
    String ivBase64, {
    bool isDecoy = false,
    Uint8List? derivedKey,
    Function(int current, int total)? onProgress,
  }) async {
    final generation = _cacheGeneration;
    try {
      _checkSession(generation);
      final encryptedFile = File(encryptedPath);
      if (!await encryptedFile.exists()) {
        return FileDecryptionResult(
          success: false,
          error: 'Encrypted file does not exist',
        );
      }

      // Check magic bytes to determine format
      final raf = await encryptedFile.open();
      final header = await raf.read(8);
      await raf.close();

      if (header.length >= 4 &&
          header[0] == 0x4C &&
          header[1] == 0x4B &&
          header[2] == 0x52 &&
          (header[3] == 0x47 || header[3] == 0x32)) {
        // GCM-encrypted file (v1 legacy or v2 authenticated)
        debugPrint(
            '[Encryption] Using GCM format for decryptFile (byte3=0x${header[3].toRadixString(16)})');
        onProgress?.call(1, 3);

        final result = await decryptStreamedFileToMemoryGcm(
          encryptedPath,
          ivBase64,
          isDecoy: isDecoy,
          derivedKey: derivedKey,
        );
        onProgress?.call(2, 3);

        if (!result.success || result.data == null) {
          return FileDecryptionResult(
            success: false,
            error: result.error ?? 'GCM decryption failed',
          );
        }

        await _writeDecryptedBytes(result.data!, destinationPath, generation);
        onProgress?.call(3, 3);

        return FileDecryptionResult(
          success: true,
          decryptedPath: destinationPath,
          decryptedSize: result.data!.length,
          needsMigration: result.needsMigration,
        );
      } else if (header.length >= 4 &&
          header[0] == 0x4C &&
          header[1] == 0x4B &&
          header[2] == 0x52 &&
          header[3] == 0x53) {
        // CTR-encrypted streamed file - use streaming decryption
        debugPrint('[Encryption] Using CTR format for decryptFile');
        onProgress?.call(1, 3);

        final result = await decryptFileStreamed(
          encryptedPath,
          destinationPath,
          ivBase64,
          isDecoy: isDecoy,
          derivedKey: derivedKey,
        );

        onProgress?.call(3, 3);
        return result;
      } else {
        // CBC-encrypted file (with or without header)
        onProgress?.call(1, 3);
        late final Uint8List encryptedData;

        if (header.length >= 4 &&
            header[0] == 0x4C &&
            header[1] == 0x4B &&
            header[2] == 0x52 &&
            header[3] == 0x44) {
          // CBC with header - skip the 8-byte header
          debugPrint(
              '[Encryption] Using CBC-with-header format for decryptFile');
          final raf2 = await encryptedFile.open();
          await raf2.setPosition(8);
          encryptedData = Uint8List.fromList(
              await raf2.read(await encryptedFile.length() - 8));
          await raf2.close();
        } else {
          // Legacy CBC without header
          encryptedData = await encryptedFile.readAsBytes();
        }

        final result = await decryptData(
          encryptedData,
          ivBase64,
          isDecoy: isDecoy,
          customKey: derivedKey,
        );
        onProgress?.call(2, 3);

        if (!result.success || result.data == null) {
          return FileDecryptionResult(
            success: false,
            error: result.error ?? 'Decryption failed',
          );
        }

        await _writeDecryptedBytes(result.data!, destinationPath, generation);
        onProgress?.call(3, 3);

        return FileDecryptionResult(
          success: true,
          decryptedPath: destinationPath,
          decryptedSize: result.data!.length,
        );
      }
    } catch (e) {
      debugPrint('File decryption error: $e');
      return FileDecryptionResult(
        success: false,
        error: 'File decryption failed.',
      );
    }
  }

  /// Decrypt a file using chunked streaming (memory-efficient for large files)
  /// Handles CTR, GCM v2 (authenticated), and GCM v1 (legacy unauthenticated) formats
  Future<FileDecryptionResult> decryptFileStreamed(
    String encryptedPath,
    String destinationPath,
    String ivBase64, {
    bool isDecoy = false,
    Uint8List? derivedKey,
    Function(int bytesProcessed, int totalBytes)? onProgress,
  }) async {
    final generation = _cacheGeneration;
    IOSink? output;
    File? temporary;
    bool renamed = false;
    try {
      _checkSession(generation);
      final encryptedFile = File(encryptedPath);
      if (!await encryptedFile.exists()) {
        return FileDecryptionResult(
          success: false,
          error: 'Encrypted file does not exist',
        );
      }

      final key = await _resolveKey(isDecoy: isDecoy, derivedKey: derivedKey);
      final iv = base64Decode(ivBase64);
      final encryptedSize = await encryptedFile.length();

      final raf = await encryptedFile.open();
      final header = await raf.read(8);

      if (header.length < 8 ||
          header[0] != 0x4C ||
          header[1] != 0x4B ||
          header[2] != 0x52) {
        await raf.close();
        return FileDecryptionResult(
          success: false,
          error: 'Invalid encrypted file format (not a streamed file)',
        );
      }

      final bool isGcmV2 = header[3] == 0x32;
      final bool isGcmV1 = header[3] == 0x47;
      final bool isCtr = header[3] == 0x53;

      if (!isGcmV2 && !isGcmV1 && !isCtr) {
        await raf.close();
        return FileDecryptionResult(
          success: false,
          error: 'Unsupported streamed format',
        );
      }

      int headerSize;
      int originalSize;

      if (isGcmV2) {
        await raf.read(1);
        headerSize = kV2HeaderSize;
        final sizeBytes = await raf.read(4);
        originalSize = sizeBytes[0] |
            (sizeBytes[1] << 8) |
            (sizeBytes[2] << 16) |
            (sizeBytes[3] << 24);
      } else {
        headerSize = 8;
        originalSize = header[4] |
            (header[5] << 8) |
            (header[6] << 16) |
            (header[7] << 24);
      }

      await raf.close();

      final totalBytes =
          encryptedSize - headerSize - (isGcmV2 ? kGcmTagSize : 0);
      int bytesProcessed = 0;

      onProgress?.call(0, totalBytes);
      _checkSession(generation);

      if (isCtr) {
        final tempCtrPath = '$destinationPath.tmp';
        final tempCtrFile = File(tempCtrPath);
        final sink = tempCtrFile.openWrite();
        output = sink;
        temporary = tempCtrFile;

        final ctr = AesCtrCipher.cipher(key, iv, false);

        final inputStream =
            _createChunkedStream(encryptedFile.openRead(headerSize));

        try {
          await for (final chunk in inputStream) {
            _checkSession(generation);
            sink.add(ctr.process(chunk));
            bytesProcessed += chunk.length;
            onProgress?.call(bytesProcessed, totalBytes);
          }
        } catch (e) {
          await sink.flush();
          await sink.close();
          try {
            await tempCtrFile.delete();
          } catch (_) {}
          rethrow;
        }

        onProgress?.call(totalBytes, totalBytes);
        await sink.flush();
        await sink.close();
        _checkSession(generation);
        await tempCtrFile.rename(destinationPath);
        renamed = true;
        _checkSession(generation);

        return FileDecryptionResult(
          success: true,
          decryptedPath: destinationPath,
          decryptedSize: originalSize,
        );
      }

      // GCM path (v2 authenticated or v1 legacy)
      final tempPath = '$destinationPath.tmp';
      final tempFile = File(tempPath);
      final sink = tempFile.openWrite();
      output = sink;
      temporary = tempFile;

      final gcm = GCMBlockCipher(AESEngine())
        ..init(false, AEADParameters(KeyParameter(key), 128, iv, Uint8List(0)));

      final inputStream =
          _createChunkedStream(encryptedFile.openRead(headerSize));
      final outBuf = Uint8List(_streamChunkSize + 16);
      bool authFailed = false;

      try {
        await for (final chunk in inputStream) {
          _checkSession(generation);
          final outLen = gcm.processBytes(chunk, 0, chunk.length, outBuf, 0);
          if (outLen > 0) {
            sink.add(
                Uint8List.fromList(Uint8List.view(outBuf.buffer, 0, outLen)));
          }
          bytesProcessed += chunk.length;
          onProgress?.call(bytesProcessed, totalBytes);
        }

        final finalBuf = Uint8List(32);
        _checkSession(generation);
        final finalLen = gcm.doFinal(finalBuf, 0);
        if (finalLen > 0) {
          sink.add(Uint8List.view(finalBuf.buffer, 0, finalLen));
        }
      } on InvalidCipherTextException {
        authFailed = true;
      }

      await sink.flush();
      await sink.close();
      _checkSession(generation);

      if (authFailed) {
        try {
          await tempFile.delete();
        } catch (_) {}
        return FileDecryptionResult(
          success: false,
          error:
              'GCM authentication failed — file may be tampered or encrypted with a legacy broken implementation',
        );
      }

      await tempFile.rename(destinationPath);
      renamed = true;
      _checkSession(generation);

      onProgress?.call(totalBytes, totalBytes);

      return FileDecryptionResult(
        success: true,
        decryptedPath: destinationPath,
        decryptedSize: originalSize,
        needsMigration: isGcmV1,
      );
    } catch (e) {
      try {
        await output?.close();
      } catch (_) {}
      try {
        if (temporary != null && await temporary.exists()) {
          await temporary.delete();
        }
        if (renamed && !isCurrentSession(generation)) {
          await File(destinationPath).delete();
        }
      } catch (_) {}
      debugPrint('File streaming decryption error: $e');
      return FileDecryptionResult(
        success: false,
        error: 'File streaming decryption failed.',
      );
    }
  }

  /// Decrypt streamed file to memory (for viewing without writing to disk)
  /// Supports both CBC-encrypted files (legacy) and CTR-encrypted streamed files
  Future<DecryptionResult> decryptStreamedFileToMemory(
    String encryptedPath,
    String ivBase64, {
    bool isDecoy = false,
    Uint8List? derivedKey,
  }) async {
    final generation = _cacheGeneration;
    try {
      _checkSession(generation);
      final encryptedFile = File(encryptedPath);
      if (!await encryptedFile.exists()) {
        return DecryptionResult(
          success: false,
          error: 'Encrypted file does not exist',
        );
      }

      final fileSize = await encryptedFile.length();

      // Check magic bytes first (without loading entire file)
      final raf = await encryptedFile.open();
      final header = await raf.read(8);
      await raf.close();

      if (header.length >= 4 &&
          header[0] == 0x4C &&
          header[1] == 0x4B &&
          header[2] == 0x52 &&
          (header[3] == 0x47 || header[3] == 0x32)) {
        // GCM-encrypted streamed file (v1 legacy or v2 authenticated)
        debugPrint(
            '[Encryption] Detected GCM format (byte3=0x${header[3].toRadixString(16)})');
        return await decryptStreamedFileToMemoryGcm(
          encryptedPath,
          ivBase64,
          isDecoy: isDecoy,
          derivedKey: derivedKey,
        );
      } else if (header.length >= 4 &&
          header[0] == 0x4C &&
          header[1] == 0x4B &&
          header[2] == 0x52 &&
          header[3] == 0x53) {
        // CTR-encrypted streamed file - use streaming decryption
        debugPrint('[Encryption] Detected CTR streamed format');
        final key = await _resolveKey(isDecoy: isDecoy, derivedKey: derivedKey);
        final iv = base64Decode(ivBase64);

        final ctr = AesCtrCipher.cipher(key, iv, false);

        // Stream decryption without loading entire file
        final inputStream = _createChunkedStream(encryptedFile.openRead(8));
        final decryptedBytes = <int>[];

        await for (final chunk in inputStream) {
          _checkSession(generation);
          final decrypted = ctr.process(chunk);
          decryptedBytes.addAll(decrypted);
        }

        _checkSession(generation);
        return DecryptionResult(
          success: true,
          data: Uint8List.fromList(decryptedBytes),
        );
      } else if (header.length >= 4 &&
          header[0] == 0x4C &&
          header[1] == 0x4B &&
          header[2] == 0x52 &&
          header[3] == 0x44) {
        // CBC-encrypted file with header - skip the 8-byte header
        debugPrint('[Encryption] Detected CBC format with header');
        final raf2 = await encryptedFile.open();
        await raf2.setPosition(8); // Skip header
        final encryptedData = await raf2.read(fileSize - 8);
        await raf2.close();

        // Validate data length
        if (encryptedData.length % 16 != 0) {
          debugPrint(
              '[Encryption] Invalid CBC data length: ${encryptedData.length}');
          return DecryptionResult(
            success: false,
            error: 'Corrupted encrypted file: invalid data length',
          );
        }

        return await decryptData(
          Uint8List.fromList(encryptedData),
          ivBase64,
          isDecoy: isDecoy,
          customKey: derivedKey,
        );
      } else {
        // Legacy CBC file without header - decrypt entire file
        debugPrint('[Encryption] Detected legacy CBC format (no header)');
        final encryptedData = await encryptedFile.readAsBytes();

        // Validate data length
        if (encryptedData.length % 16 != 0) {
          debugPrint(
              '[Encryption] Invalid CBC data length: ${encryptedData.length}');
          debugPrint(
              '[Encryption] File size: $fileSize, Remainder: ${encryptedData.length % 16}');
          return DecryptionResult(
            success: false,
            error:
                'Corrupted encrypted file: data length ${encryptedData.length} is not a multiple of 16 bytes',
          );
        }

        return await decryptData(
          encryptedData,
          ivBase64,
          isDecoy: isDecoy,
          customKey: derivedKey,
        );
      }
    } catch (e) {
      debugPrint('Streamed file decryption to memory error: $e');
      return DecryptionResult(
        success: false,
        error: 'File decryption failed.',
      );
    }
  }

  /// Decrypt file to memory (for viewing without writing to disk)
  /// Automatically detects format (CTR streamed or CBC) and decrypts accordingly
  Future<DecryptionResult> decryptFileToMemory(
    String encryptedPath,
    String ivBase64, {
    bool isDecoy = false,
    Uint8List? derivedKey,
  }) async {
    // Delegate to the format-detecting function
    return decryptStreamedFileToMemory(
      encryptedPath,
      ivBase64,
      isDecoy: isDecoy,
      derivedKey: derivedKey,
    );
  }

  /// Decrypt data using AES-256-GCM (faster + authenticated)
  Future<DecryptionResult> decryptDataGcm(
    Uint8List encryptedData,
    String ivBase64, {
    bool isDecoy = false,
    Uint8List? customKey,
  }) async {
    try {
      final key = await _resolveKey(isDecoy: isDecoy, derivedKey: customKey);
      final iv = base64Decode(ivBase64);

      final cipher = AesGcmCipher.cipher(key, iv, false);
      final decrypted = cipher.process(encryptedData);

      return DecryptionResult(
        success: true,
        data: decrypted,
      );
    } catch (e) {
      debugPrint('GCM Decryption error: $e');
      return DecryptionResult(
        success: false,
        error: 'GCM Decryption failed.',
      );
    }
  }

  /// Decrypt file using AES-256-GCM (faster + authenticated)
  /// Handles both v2 (LKR2) and v1 legacy (LKRG) formats
  Future<FileDecryptionResult> decryptFileGcm(
    String encryptedPath,
    String destinationPath,
    String ivBase64, {
    bool isDecoy = false,
    Function(int current, int total)? onProgress,
  }) async {
    final generation = _cacheGeneration;
    try {
      _checkSession(generation);
      final encryptedFile = File(encryptedPath);
      if (!await encryptedFile.exists()) {
        return FileDecryptionResult(
          success: false,
          error: 'Encrypted file does not exist',
        );
      }

      final raf = await encryptedFile.open();
      final magic = await raf.read(4);

      if (magic.length < 4 ||
          magic[0] != 0x4C ||
          magic[1] != 0x4B ||
          magic[2] != 0x52 ||
          (magic[3] != 0x47 && magic[3] != 0x32)) {
        await raf.close();
        return FileDecryptionResult(
          success: false,
          error: 'Not a GCM-encrypted file',
        );
      }

      final bool isV2 = magic[3] == 0x32;
      int headerSize;
      int originalSize;

      if (isV2) {
        final rest = await raf.read(5);
        headerSize = kV2HeaderSize;
        originalSize =
            rest[1] | (rest[2] << 8) | (rest[3] << 16) | (rest[4] << 24);
      } else {
        final rest = await raf.read(4);
        headerSize = 8;
        originalSize =
            rest[0] | (rest[1] << 8) | (rest[2] << 16) | (rest[3] << 24);
      }

      final encryptedData =
          await raf.read(await encryptedFile.length() - headerSize);
      await raf.close();

      onProgress?.call(1, 2);

      final result = await decryptDataGcm(
        encryptedData,
        ivBase64,
        isDecoy: isDecoy,
      );
      onProgress?.call(2, 2);

      if (!result.success || result.data == null) {
        return FileDecryptionResult(
          success: false,
          error: result.error ?? 'GCM Decryption failed',
        );
      }

      await _writeDecryptedBytes(result.data!, destinationPath, generation);

      return FileDecryptionResult(
        success: true,
        decryptedPath: destinationPath,
        decryptedSize: originalSize,
        needsMigration: !isV2,
      );
    } catch (e) {
      debugPrint('GCM File decryption error: $e');
      return FileDecryptionResult(
        success: false,
        error: 'GCM File decryption failed.',
      );
    }
  }

  /// Encrypt file using GCM v2 with streaming (memory-efficient for large files)
  /// Uses processBytes per chunk + doFinal once at end for correct GCM authentication
  Future<FileEncryptionResult> encryptFileStreamedGcm(
    String sourcePath,
    String destinationPath, {
    bool isDecoy = false,
    Uint8List? derivedKey,
    Function(int bytesProcessed, int totalBytes)? onProgress,
  }) async {
    try {
      final sourceFile = File(sourcePath);
      if (!await sourceFile.exists()) {
        return FileEncryptionResult(
          success: false,
          error: 'Source file does not exist',
        );
      }

      final key = await _resolveKey(isDecoy: isDecoy, derivedKey: derivedKey);
      final iv = generateIV();
      final totalBytes = await sourceFile.length();

      final gcm = GCMBlockCipher(AESEngine())
        ..init(true, AEADParameters(KeyParameter(key), 128, iv, Uint8List(0)));

      final destFile = File(destinationPath);
      final sink = destFile.openWrite();

      final header = HeaderCodec.encodeV2Header(totalBytes);
      sink.add(header);

      int bytesProcessed = 0;
      final inputStream = _createChunkedStream(sourceFile.openRead());
      final outBuf = Uint8List(_streamChunkSize + 16);

      await for (final chunk in inputStream) {
        final outLen = gcm.processBytes(chunk, 0, chunk.length, outBuf, 0);
        if (outLen > 0) {
          sink.add(
              Uint8List.fromList(Uint8List.view(outBuf.buffer, 0, outLen)));
        }

        bytesProcessed += chunk.length;
        onProgress?.call(bytesProcessed, totalBytes);
      }

      final finalBuf = Uint8List(32);
      final finalLen = gcm.doFinal(finalBuf, 0);
      if (finalLen > 0) {
        sink.add(Uint8List.view(finalBuf.buffer, 0, finalLen));
      }

      await sink.flush();
      await sink.close();

      return FileEncryptionResult(
        success: true,
        encryptedPath: destinationPath,
        iv: base64Encode(iv),
        originalSize: totalBytes,
        encryptedSize: await destFile.length(),
      );
    } catch (e) {
      debugPrint('GCM v2 streaming encryption error: $e');
      return FileEncryptionResult(
        success: false,
        error: 'GCM streaming encryption failed.',
      );
    }
  }

  /// Decrypt GCM streamed file to memory
  /// Handles both v2 (authenticated) and v1 (legacy) GCM formats
  Future<DecryptionResult> decryptStreamedFileToMemoryGcm(
    String encryptedPath,
    String ivBase64, {
    bool isDecoy = false,
    Uint8List? derivedKey,
  }) async {
    final generation = _cacheGeneration;
    try {
      _checkSession(generation);
      final encryptedFile = File(encryptedPath);
      if (!await encryptedFile.exists()) {
        return DecryptionResult(
          success: false,
          error: 'Encrypted file does not exist',
        );
      }

      final key = await _resolveKey(isDecoy: isDecoy, derivedKey: derivedKey);
      final iv = base64Decode(ivBase64);

      final raf = await encryptedFile.open();
      final magic = await raf.read(4);
      final bool isV2 = magic.length >= 4 && magic[3] == 0x32;

      int dataOffset;
      if (isV2) {
        await raf.read(5);
        dataOffset = kV2HeaderSize;
      } else {
        await raf.read(4);
        dataOffset = 8;
      }

      final fileSize = await encryptedFile.length();
      final dataLen = fileSize - dataOffset;
      final encryptedData = await raf.read(dataLen);
      await raf.close();
      _checkSession(generation);

      final gcm = GCMBlockCipher(AESEngine())
        ..init(false, AEADParameters(KeyParameter(key), 128, iv, Uint8List(0)));

      final outBuf = Uint8List(dataLen);
      final outLen =
          gcm.processBytes(encryptedData, 0, encryptedData.length, outBuf, 0);

      try {
        final finalBuf = Uint8List(32);
        final finalLen = gcm.doFinal(finalBuf, 0);

        final result = Uint8List(outLen + finalLen);
        result.setRange(0, outLen, outBuf);
        if (finalLen > 0) {
          result.setRange(outLen, outLen + finalLen, finalBuf);
        }

        return DecryptionResult(
          success: true,
          data: result,
          needsMigration: !isV2,
        );
      } on InvalidCipherTextException {
        return DecryptionResult(
          success: false,
          error:
              'GCM authentication failed — file may be tampered or encrypted with a legacy broken implementation',
          needsMigration: true,
        );
      }
    } catch (e) {
      debugPrint('GCM streamed decryption error: $e');
      return DecryptionResult(
        success: false,
        error: 'GCM decryption failed.',
      );
    }
  }

  /// Encrypt file in isolate pool (for large files, with real progress)
  Future<FileEncryptionResult> encryptFileInIsolate(
    String sourcePath,
    String destinationPath, {
    bool isDecoy = false,
    bool useGcm = true,
    Uint8List? derivedKey,
    Function(int bytesProcessed, int totalBytes)? onProgress,
  }) async {
    try {
      final sourceFile = File(sourcePath);
      if (!await sourceFile.exists()) {
        return FileEncryptionResult(
          success: false,
          error: 'Source file does not exist',
        );
      }

      final key = await _resolveKey(isDecoy: isDecoy, derivedKey: derivedKey);

      final job = _pool!.encryptFile(
        sourcePath: sourcePath,
        destinationPath: destinationPath,
        key: key,
        useGcm: useGcm,
        onProgress: onProgress,
      );

      final result = await job.future;

      if (result.success) {
        return FileEncryptionResult(
          success: true,
          encryptedPath: destinationPath,
          iv: result.ivBase64,
          originalSize: result.originalSize,
          encryptedSize: result.encryptedSize,
        );
      } else {
        return FileEncryptionResult(
          success: false,
          error: result.error,
        );
      }
    } catch (e) {
      debugPrint('Isolate pool encryption error: $e');
      return FileEncryptionResult(
        success: false,
        error: 'Isolate encryption failed.',
      );
    }
  }

  /// Decrypt file in isolate pool (for large files, with real progress).
  ///
  /// [cancelToken], if provided, is bound to the isolate job's kill handle as
  /// soon as the job dispatches, so the caller can cancel it. Cancellation is
  /// safe: the worker writes to `destinationPath.tmp` and only renames to
  /// `destinationPath` on success, so killing it leaves no partial final file —
  /// only an orphaned `.tmp` that VaultService.cleanupTemp reaps. The source
  /// encrypted file is read-only.
  Future<FileDecryptionResult> decryptFileInIsolate(
    String encryptedPath,
    String destinationPath,
    String ivBase64, {
    bool isDecoy = false,
    Uint8List? derivedKey,
    Function(int bytesProcessed, int totalBytes)? onProgress,
    CancelToken? cancelToken,
  }) async {
    try {
      final encryptedFile = File(encryptedPath);
      if (!await encryptedFile.exists()) {
        return FileDecryptionResult(
          success: false,
          error: 'Encrypted file does not exist',
        );
      }

      if (cancelToken?.isCancelled == true) {
        return FileDecryptionResult(success: false, error: 'Cancelled');
      }

      final key = await _resolveKey(isDecoy: isDecoy, derivedKey: derivedKey);

      if (cancelToken?.isCancelled == true) {
        return FileDecryptionResult(success: false, error: 'Cancelled');
      }

      final job = _pool!.decryptFile(
        encryptedPath: encryptedPath,
        destinationPath: destinationPath,
        key: key,
        ivBase64: ivBase64,
        onProgress: onProgress,
      );
      cancelToken?.bind(job.cancel);

      final result = await job.future;

      if (result.success) {
        return FileDecryptionResult(
          success: true,
          decryptedPath: destinationPath,
          decryptedSize: result.decryptedSize,
          needsMigration: result.needsMigration,
        );
      } else {
        return FileDecryptionResult(
          success: false,
          error: result.error,
        );
      }
    } catch (e) {
      debugPrint('Isolate pool decryption error: $e');
      return FileDecryptionResult(
        success: false,
        error: 'Isolate decryption failed.',
      );
    }
  }

  /// Generate a hash of the data (for integrity verification)
  String generateHash(Uint8List data) {
    return sha256.convert(data).toString();
  }

  /// Verify data integrity using hash
  bool verifyHash(Uint8List data, String expectedHash) {
    return generateHash(data) == expectedHash;
  }

  /// Securely delete a file (overwrite before delete) - optimized for large files
  Future<bool> secureDelete(String filePath) async {
    try {
      final file = File(filePath);
      if (!await file.exists()) return true;

      // Get file size
      final length = await file.length();

      // Open file for random access
      final raf = await file.open(mode: FileMode.write);

      try {
        // Use 1MB chunks for processing
        const int chunkSize = 1024 * 1024;

        // Generate one chunk of random data to reuse (much faster/lighter than generating unique for whole file)
        // While theoretically less secure than unique random bytes for every byte,
        // it serves the purpose of destorying the original data structure.
        final randomChunk = KeyDerivation.randomBytes(chunkSize);
        final zeroChunk = Uint8List(chunkSize); // Default initialized to 0

        // Pass 1: Overwrite with random data
        int written = 0;
        await raf.setPosition(0);
        while (written < length) {
          final remaining = length - written;
          final toWrite = remaining < chunkSize ? remaining : chunkSize;

          if (toWrite == chunkSize) {
            await raf.writeFrom(randomChunk);
          } else {
            await raf.writeFrom(randomChunk, 0, toWrite.toInt());
          }
          written += toWrite;
        }

        // Pass 2: Overwrite with zeros
        written = 0;
        await raf.setPosition(0);
        while (written < length) {
          final remaining = length - written;
          final toWrite = remaining < chunkSize ? remaining : chunkSize;

          if (toWrite == chunkSize) {
            await raf.writeFrom(zeroChunk);
          } else {
            await raf.writeFrom(zeroChunk, 0, toWrite.toInt());
          }
          written += toWrite;
        }
      } finally {
        await raf.close();
      }

      // Delete the file
      await file.delete();
      return true;
    } catch (e) {
      debugPrint('Secure delete error: $e');
      try {
        // Try regular delete as fallback
        await File(filePath).delete();
        return true;
      } catch (_) {
        return false;
      }
    }
  }

  /// App-private temp dir for plaintext intermediates (never system temp).
  /// keeps decrypted scratch out of shared system temp.
  Future<Directory> _createAppPrivateTemp(String prefix) async {
    final docs = await getApplicationDocumentsDirectory();
    final root = Directory('${docs.path}/.locker_temp');
    await root.create(recursive: true);
    return root.createTemp(prefix);
  }

  Future<String> reEncryptFile(
    String filePath,
    String oldIvBase64, {
    required EncryptionAlgorithm targetAlgorithm,
    bool isDecoy = false,
    Uint8List? oldDerivedKey,
    Uint8List? newDerivedKey,
    void Function(int bytesProcessed, int totalBytes, bool isEncrypt)?
        onProgress,
  }) async {
    final isLegacyCbc = _isLegacyCbcFile(filePath);

    final key = await _resolveKey(isDecoy: isDecoy, derivedKey: oldDerivedKey);
    final tempDir = await _createAppPrivateTemp('lkr_reencrypt_');
    final tempDecPath = '${tempDir.path}/decrypted';

    try {
      try {
        await File('$filePath.tmp').delete();
      } catch (_) {}

      if (isLegacyCbc) {
        final decrypted = await decryptFileToMemory(filePath, oldIvBase64,
            isDecoy: isDecoy, derivedKey: oldDerivedKey);
        if (!decrypted.success || decrypted.data == null) {
          throw Exception(
              'Failed to decrypt CBC file for re-encryption: ${decrypted.error}');
        }
        await File(tempDecPath).writeAsBytes(decrypted.data!);
      } else {
        final decJob = _pool!.decryptFile(
          encryptedPath: filePath,
          destinationPath: tempDecPath,
          key: key,
          ivBase64: oldIvBase64,
          onProgress:
              onProgress == null ? null : (p, t) => onProgress(p, t, false),
        );
        final decResult = await decJob.future;
        if (decResult.needsMigration) {
          debugPrint(
              'reEncryptFile: v1 GCM decrypted (will be upgraded to v2)');
        }
      }

      final newKey =
          await _resolveKey(isDecoy: isDecoy, derivedKey: newDerivedKey);
      final useGcm = targetAlgorithm == EncryptionAlgorithm.aes256Gcm;
      final encJob = _pool!.encryptFile(
        sourcePath: tempDecPath,
        destinationPath: filePath,
        key: newKey,
        useGcm: useGcm,
        onProgress:
            onProgress == null ? null : (p, t) => onProgress(p, t, true),
      );
      final encResult = await encJob.future;

      final outFile = File(filePath);
      if (!await outFile.exists() || await outFile.length() == 0) {
        throw Exception('Re-encrypted output file is missing or empty');
      }

      return encResult.ivBase64!;
    } finally {
      try {
        await secureDelete(tempDecPath);
      } catch (_) {}
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// Encrypt a plaintext file in place, overwriting [filePath] with ciphertext.
  /// Atomic: the pool writes a temp file, then we rename it onto [filePath].
  /// Adds encryption to an already-vaulted plaintext file. Returns the new IV (base64).
  Future<String> encryptFileInPlace(
    String filePath, {
    required bool useGcm,
    bool isDecoy = false,
    required Uint8List derivedKey,
    void Function(int bytesProcessed, int totalBytes)? onProgress,
  }) async {
    final tempDir = await _createAppPrivateTemp('lkr_encrypt_');
    final tempEncPath = '${tempDir.path}/encrypted';
    try {
      try {
        await File('$filePath.tmp').delete();
      } catch (_) {}

      final key = await _resolveKey(isDecoy: isDecoy, derivedKey: derivedKey);
      final encJob = _pool!.encryptFile(
        sourcePath: filePath,
        destinationPath: tempEncPath,
        key: key,
        useGcm: useGcm,
        onProgress: onProgress,
      );
      final encResult = await encJob.future;

      // pool wrote tempEncPath.tmp -> tempEncPath; atomically replace the original.
      await File(tempEncPath).rename(filePath);
      return encResult.ivBase64!;
    } finally {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// Decrypt a file in place, overwriting [filePath] with plaintext and thus
  /// removing its encryption. Atomic via temp + rename. Legacy CBC is decrypted
  /// to memory (like reEncryptFile); GCM/CTR go through the isolate pool.
  Future<void> decryptFileInPlace(
    String filePath,
    String ivBase64, {
    bool isDecoy = false,
    Uint8List? derivedKey,
    void Function(int bytesProcessed, int totalBytes)? onProgress,
  }) async {
    final isLegacyCbc = _isLegacyCbcFile(filePath);
    final tempDir = await _createAppPrivateTemp('lkr_decrypt_');
    final tempDecPath = '${tempDir.path}/decrypted';
    try {
      try {
        await File('$filePath.tmp').delete();
      } catch (_) {}

      if (isLegacyCbc) {
        final decrypted = await decryptFileToMemory(
          filePath,
          ivBase64,
          isDecoy: isDecoy,
          derivedKey: derivedKey,
        );
        if (!decrypted.success || decrypted.data == null) {
          throw Exception('Failed to decrypt CBC file: ${decrypted.error}');
        }
        await File(tempDecPath).writeAsBytes(decrypted.data!);
      } else {
        final key = await _resolveKey(isDecoy: isDecoy, derivedKey: derivedKey);
        final decJob = _pool!.decryptFile(
          encryptedPath: filePath,
          destinationPath: tempDecPath,
          key: key,
          ivBase64: ivBase64,
          onProgress: onProgress,
        );
        await decJob.future;
      }

      await File(tempDecPath).rename(filePath);
    } finally {
      try {
        await tempDir.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// Check what encryption format a file uses
  /// Returns: 0=unknown/legacy CBC, 1=GCM, 2=CTR, 3=CBC with header
  int detectFileFormat(String filePath) =>
      HeaderCodec.detectFormatFromFile(filePath);

  // direct magic-byte check; single read, no format-int indirection on the hot path.
  bool _isLegacyCbcFile(String path) {
    try {
      final f = File(path).openSync(mode: FileMode.read);
      final b = f.readSync(4);
      f.closeSync();
      if (b.length < 4) return true;
      // On-disk prefix is always 0x4C,0x4B,0x52,X. X: 0x47=GCMv1,0x32=GCMv2,0x53=CTR,0x44=CBC.
      final tag = b[3];
      return tag != 0x47 && tag != 0x32 && tag != 0x53;
    } catch (_) {
      return true;
    }
  }

  static const String _rotationJournalKey = 'key_rotation_journal';
  static const String _oldMasterKeyKey = 'vault_master_key_old';

  Future<void> _checkKeyRotationRecovery() async {
    try {
      final journalStr = await _storage.read(key: _rotationJournalKey);
      if (journalStr == null) return;

      debugPrint('Key rotation recovery: found journal');
      final journal = jsonDecode(journalStr) as Map<String, dynamic>;
      final oldKeyB64 = await _storage.read(key: _oldMasterKeyKey);
      if (oldKeyB64 == null) {
        await _storage.delete(key: _rotationJournalKey);
        return;
      }

      final oldKey = base64Decode(oldKeyB64);
      final newKey = await _ensureMasterKey();
      final files = (journal['files'] as List).cast<String>();
      final doneSet = (journal['done'] as List).cast<String>().toSet();
      final ivs =
          (journal['ivs'] as Map<String, dynamic>).cast<String, String>();

      final tempDir = await _createAppPrivateTemp('lkr_rot_recovery_');
      try {
        for (final path in files) {
          if (doneSet.contains(path)) continue;
          if (!await File(path).exists()) continue;

          final format = detectFileFormat(path);
          final isLegacyCbc = (format == 0 || format == 3);
          final oldIv = ivs[path] ?? '';

          final tempDecPath = '${tempDir.path}/recovery_dec';
          if (isLegacyCbc) {
            final dec = await decryptFileToMemory(path, oldIv);
            if (!dec.success || dec.data == null) continue;
            await File(tempDecPath).writeAsBytes(dec.data!);
          } else {
            final decJob = _pool!.decryptFile(
              encryptedPath: path,
              destinationPath: tempDecPath,
              key: oldKey,
              ivBase64: oldIv,
            );
            try {
              await decJob.future;
            } catch (_) {
              final decJob2 = _pool!.decryptFile(
                encryptedPath: path,
                destinationPath: tempDecPath,
                key: newKey,
                ivBase64: oldIv,
              );
              await decJob2.future;
            }
          }

          final useGcm = (format == 1 || format == 4);
          final encJob = _pool!.encryptFile(
            sourcePath: tempDecPath,
            destinationPath: path,
            key: newKey,
            useGcm: useGcm,
          );
          await encJob.future;

          try {
            await secureDelete(tempDecPath);
          } catch (_) {}
        }
      } finally {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }

      await _storage.delete(key: _oldMasterKeyKey);
      await _storage.delete(key: _rotationJournalKey);
      debugPrint('Key rotation recovery: complete');
    } catch (e) {
      debugPrint('Key rotation recovery error: $e');
    }
  }

  Future<KeyRotationResult> rotateKey({
    required List<String> encryptedFilePaths,
    required List<String> ivs,
    required String tempDirectory,
    Function(int current, int total)? onProgress,
  }) async {
    try {
      if (encryptedFilePaths.length != ivs.length) {
        return KeyRotationResult(
          success: false,
          error: 'File paths and IVs count mismatch',
        );
      }

      await _checkKeyRotationRecovery();

      final oldKey = await _ensureMasterKey();
      final newKey = KeyDerivation.randomBytes(_keySize);
      final newIvs = <String>[];

      final ivMap = <String, String>{};
      for (int i = 0; i < encryptedFilePaths.length; i++) {
        ivMap[encryptedFilePaths[i]] = ivs[i];
      }

      await _storage.write(key: _oldMasterKeyKey, value: base64Encode(oldKey));
      _cachedMasterKey = newKey;
      await _storage.write(key: _masterKeyKey, value: base64Encode(newKey));

      final journal = {
        'files': encryptedFilePaths,
        'ivs': ivMap,
        'done': <String>[],
      };
      await _storage.write(
          key: _rotationJournalKey, value: jsonEncode(journal));

      final tempDir = await _createAppPrivateTemp('lkr_rotate_');
      try {
        for (int i = 0; i < encryptedFilePaths.length; i++) {
          onProgress?.call(i + 1, encryptedFilePaths.length);

          final path = encryptedFilePaths[i];
          final oldIv = ivs[i];

          if (!await File(path).exists()) {
            newIvs.add(oldIv);
            continue;
          }

          final format = detectFileFormat(path);
          final isLegacyCbc = (format == 0 || format == 3);
          final tempDecPath = '${tempDir.path}/dec_$i';

          if (isLegacyCbc) {
            final dec = await decryptFileToMemory(path, oldIv);
            if (!dec.success || dec.data == null) {
              return KeyRotationResult(
                success: false,
                error: 'Failed to decrypt file at index $i',
                processedCount: i,
              );
            }
            await File(tempDecPath).writeAsBytes(dec.data!);
          } else {
            final decJob = _pool!.decryptFile(
              encryptedPath: path,
              destinationPath: tempDecPath,
              key: oldKey,
              ivBase64: oldIv,
            );
            try {
              await decJob.future;
            } catch (e) {
              return KeyRotationResult(
                success: false,
                error: 'Failed to decrypt file at index $i.',
                processedCount: i,
              );
            }
          }

          final useGcm = (format == 1 || format == 4);
          final encJob = _pool!.encryptFile(
            sourcePath: tempDecPath,
            destinationPath: path,
            key: newKey,
            useGcm: useGcm,
          );
          final encResult = await encJob.future;
          newIvs.add(encResult.ivBase64!);

          try {
            await secureDelete(tempDecPath);
          } catch (_) {}

          journal['done'] = encryptedFilePaths.sublist(0, i + 1);
          await _storage.write(
              key: _rotationJournalKey, value: jsonEncode(journal));
        }
      } finally {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }

      await _storage.delete(key: _oldMasterKeyKey);
      await _storage.delete(key: _rotationJournalKey);

      return KeyRotationResult(
        success: true,
        newIvs: newIvs,
        processedCount: encryptedFilePaths.length,
      );
    } catch (e) {
      debugPrint('Key rotation error: $e');
      return KeyRotationResult(
        success: false,
        error: 'Key rotation failed.',
      );
    }
  }

  /// Check if encryption is enabled
  Future<bool> hasEncryptionKey() async {
    try {
      final version = await _storage.read(key: _keyVersionKey);
      if (version == '1') {
        final wrappedKey = await _storage.read(key: _wrappedKeyKey);
        return wrappedKey != null;
      }
      final key = await _storage.read(key: _masterKeyKey);
      return key != null;
    } catch (e) {
      return false;
    }
  }

  Future<void> resetKeys() async {
    _cachedMasterKey = null;
    _cachedDecoyKey = null;
    _fileKeyCache.clear();
    _pendingCredential = null;
    _pendingDecoyCredential = null;
    _restoredKeyNeedsRewrap = false;

    await _storage.delete(key: _masterKeyKey);
    await _storage.delete(key: _restoredKeyNeedsRewrapKey);
    await _storage.delete(key: _decoyKeyKey);
    await _storage.delete(key: _oldMasterKeyKey);
    await _storage.delete(key: _rotationJournalKey);

    await _storage.delete(key: _keyVersionKey);
    await _storage.delete(key: _wrappedKeyKey);
    await _storage.delete(key: _kwkSaltKey);
    await _storage.delete(key: _kwkIvKey);
    await _storage.delete(key: _biometricKwkKey);
    await _storage.delete(key: _biometricWrappedKeyKey);
    await _storage.delete(key: _biometricIvKey);

    await _storage.delete(key: _decoyKeyVersionKey);
    await _storage.delete(key: _decoyWrappedKeyKey);
    await _storage.delete(key: _decoyKwkSaltKey);
    await _storage.delete(key: _decoyKwkIvKey);
  }
}

/// Result of data encryption
class EncryptionResult {
  final bool success;
  final Uint8List? data;
  final String? iv;
  final String? error;

  const EncryptionResult({
    required this.success,
    this.data,
    this.iv,
    this.error,
  });
}

/// Result of data decryption
class DecryptionResult {
  final bool success;
  final Uint8List? data;
  final String? error;
  final bool needsMigration;

  const DecryptionResult({
    required this.success,
    this.data,
    this.error,
    this.needsMigration = false,
  });
}

/// Result of file encryption
class FileEncryptionResult {
  final bool success;
  final String? encryptedPath;
  final String? iv;
  final int? originalSize;
  final int? encryptedSize;
  final String? error;

  const FileEncryptionResult({
    required this.success,
    this.encryptedPath,
    this.iv,
    this.originalSize,
    this.encryptedSize,
    this.error,
  });
}

/// Result of file decryption
class FileDecryptionResult {
  final bool success;
  final String? decryptedPath;
  final int? decryptedSize;
  final String? error;
  final bool needsMigration;

  const FileDecryptionResult({
    required this.success,
    this.decryptedPath,
    this.decryptedSize,
    this.error,
    this.needsMigration = false,
  });
}

/// Result of key rotation
class KeyRotationResult {
  final bool success;
  final List<String>? newIvs;
  final int processedCount;
  final String? error;

  const KeyRotationResult({
    required this.success,
    this.newIvs,
    this.processedCount = 0,
    this.error,
  });
}

class _ChunkedStreamTransformer
    extends StreamTransformerBase<List<int>, Uint8List> {
  final int chunkSize;

  _ChunkedStreamTransformer(this.chunkSize);

  @override
  Stream<Uint8List> bind(Stream<List<int>> stream) {
    final controller = StreamController<Uint8List>();
    var buf = Uint8List(0);
    int fill = 0;

    stream.listen(
      (data) {
        if (data.isEmpty) return;

        final newFill = fill + data.length;
        if (newFill > buf.length) {
          final grown = Uint8List((newFill * 1.5).ceil());
          if (fill > 0) grown.setRange(0, fill, buf);
          buf = grown;
        }
        buf.setAll(fill, data);
        fill = newFill;

        while (fill >= chunkSize) {
          controller.add(Uint8List.sublistView(buf, 0, chunkSize));
          fill -= chunkSize;
          if (fill > 0) {
            buf = Uint8List.fromList(
                Uint8List.sublistView(buf, chunkSize, chunkSize + fill));
          } else {
            buf = Uint8List(0);
          }
        }
      },
      onDone: () {
        if (fill > 0) {
          controller.add(Uint8List.sublistView(buf, 0, fill));
        }
        controller.close();
      },
      onError: controller.addError,
    );

    return controller.stream;
  }
}
