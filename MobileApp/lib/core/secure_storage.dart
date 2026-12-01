import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Human-readable, catchable secure-storage failures.
///
/// This exception is intentionally not cleared from authentication state.
/// Storage becoming locked or unavailable must not be mistaken for a token
/// having been rejected by the Trivia server.
class SecureStorageException implements Exception {
  const SecureStorageException(this.message, {this.code = 'storage_unavailable'});

  final String message;
  final String code;

  @override
  String toString() => 'SecureStorageException($code: $message)';
}

SecureStorageException secureStorageException(Object error) {
  if (error is SecureStorageException) return error;
  if (error is PlatformException) {
    final code = error.code;
    return SecureStorageException(
      code == 'KeyringLocked'
          ? 'The Linux keyring is locked. Unlock it and try again.'
          : code == 'KeyringUnavailable'
          ? 'Linux Secret Service is unavailable. Enable a keyring service and try again.'
          : 'Secure storage is unavailable: ${error.message ?? code}',
      code: code,
    );
  }
  return SecureStorageException(
    'Secure storage could not be accessed. $error',
  );
}

/// Platform-native secure storage only. Authentication values are never
/// written to SharedPreferences or plain-text files.
FlutterSecureStorage createTriviaSecureStorage() => const FlutterSecureStorage(
  aOptions: AndroidOptions(
    resetOnError: true,
    migrateOnAlgorithmChange: true,
  ),
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
  lOptions: LinuxOptions.defaultOptions,
);

Future<String?> secureRead(
  FlutterSecureStorage storage, {
  required String key,
}) async {
  try {
    return await storage.read(key: key);
  } catch (error) {
    throw secureStorageException(error);
  }
}

Future<void> secureWrite(
  FlutterSecureStorage storage, {
  required String key,
  required String value,
}) async {
  try {
    await storage.write(key: key, value: value);
  } catch (error) {
    throw secureStorageException(error);
  }
}

Future<void> secureDelete(
  FlutterSecureStorage storage, {
  required String key,
}) async {
  try {
    await storage.delete(key: key);
  } catch (error) {
    throw secureStorageException(error);
  }
}
