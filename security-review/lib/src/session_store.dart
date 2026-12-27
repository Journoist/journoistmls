import 'crypto_error.dart';

/// Storage boundary for opaque protocol session state.
///
/// Implementations belong to the host application and must use an appropriate
/// secure storage design. This interface does not encrypt or secure storage by
/// itself. Do not implement it with ordinary preferences or plaintext files.
abstract interface class SessionStore {
  /// Reads serialized opaque state for [sessionId], or returns null if absent.
  Future<List<int>?> read(String sessionId);

  /// Atomically replaces serialized state for [sessionId].
  Future<void> write(String sessionId, List<int> state);

  /// Deletes state for [sessionId].
  Future<void> delete(String sessionId);

  /// Deletes every locally stored session. Use only for explicit account/device
  /// reset flows; implementations should make this operation atomic if possible.
  Future<void> deleteAll();
}

/// Validates identifiers before passing them to a [SessionStore].
void validateSessionId(String sessionId) {
  if (sessionId.isEmpty ||
      sessionId.length > 256 ||
      !RegExp(r'^[A-Za-z0-9._:-]+$').hasMatch(sessionId)) {
    throw const CryptoException(
      CryptoErrorCode.invalidInput,
      message: 'Session identifier is invalid.',
    );
  }
}
