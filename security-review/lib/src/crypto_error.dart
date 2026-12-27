/// Stable error categories exposed by the Journoist Crypto API.
///
/// These errors describe API and protocol failures. Implementations must never
/// include secret key material, plaintext, or full sensitive payloads in error
/// messages.
enum CryptoErrorCode {
  invalidInput,
  unsupportedProtocolVersion,
  invalidEnvelope,
  invalidKeyBundle,
  identityChanged,
  untrustedIdentity,
  sessionNotFound,
  sessionStateCorrupt,
  authenticationFailed,
  replayDetected,
  storageFailure,
  protocolFailure,
  notImplemented,
}

/// A sanitized, typed error returned by Journoist Crypto operations.
final class CryptoException implements Exception {
  const CryptoException(
    this.code, {
    this.message = 'Cryptographic operation failed.',
  });

  final CryptoErrorCode code;
  final String message;

  @override
  String toString() => 'CryptoException(${code.name}): $message';
}
