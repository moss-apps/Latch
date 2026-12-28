import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pointycastle/export.dart';

class _Pbkdf2Args {
  final String credential;
  final Uint8List salt;
  final int iterations;
  final int keyLength;
  const _Pbkdf2Args(
      this.credential, this.salt, this.iterations, this.keyLength);
}

const MethodChannel _pbkdf2Channel =
    MethodChannel('com.mossapps.locker/pbkdf2');

String _computePbkdf2(_Pbkdf2Args args) {
  final pbkdf2 = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
    ..init(Pbkdf2Parameters(args.salt, args.iterations, args.keyLength));
  final hash = pbkdf2.process(Uint8List.fromList(utf8.encode(args.credential)));
  return base64Encode(hash);
}

Future<String> _computePbkdf2Dart(
  String credential,
  Uint8List salt, {
  int iterations = 600000,
  int keyLength = 32,
}) {
  return compute(
    _computePbkdf2,
    _Pbkdf2Args(credential, salt, iterations, keyLength),
  );
}

Future<String?> _computePbkdf2Native(
  String credential,
  Uint8List salt, {
  int iterations = 600000,
  int keyLength = 32,
}) async {
  if (!Platform.isAndroid) return null;
  try {
    final result = await _pbkdf2Channel.invokeMethod<String>('derive', {
      'password': credential,
      'salt': base64Encode(salt),
      'iterations': iterations,
      'keyLength': keyLength,
    });
    if (result == null) return null;
    final decoded = base64Decode(result);
    return decoded.length == keyLength ? result : null;
  } catch (_) {
    return null;
  }
}

Future<String> computePbkdf2Hash(
  String credential,
  Uint8List salt, {
  int iterations = 600000,
  int keyLength = 32,
}) async {
  final native = await _computePbkdf2Native(
    credential,
    salt,
    iterations: iterations,
    keyLength: keyLength,
  );
  if (native != null) return native;
  return _computePbkdf2Dart(
    credential,
    salt,
    iterations: iterations,
    keyLength: keyLength,
  );
}

/// Cross-checks the platform PBKDF2 implementation against the Dart fallback
/// using public test vectors. Used by opt-in timing builds before unlock.
Future<bool> verifyNativePbkdf2() async {
  if (!Platform.isAndroid) return true;
  final salt = Uint8List.fromList(List<int>.generate(16, (i) => i));
  for (final credential in <String>['latch-test', 'pässwörd🔒']) {
    final expected = await _computePbkdf2Dart(
      credential,
      salt,
      iterations: 1000,
    );
    final actual = await _computePbkdf2Native(
      credential,
      salt,
      iterations: 1000,
    );
    if (actual != expected) return false;
  }
  return true;
}
