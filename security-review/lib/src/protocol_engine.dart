import 'crypto_error.dart';
import 'encrypted_envelope.dart';
import 'public_key_bundle.dart';

/// Interface implemented only by an approved and tested E2EE protocol adapter.
///
/// This project deliberately provides no production implementation yet. Do not
/// add a fallback that sends plaintext or uses ad-hoc encryption. A concrete
/// implementation must be selected after protocol, provenance, dependency
/// license, and security review.
abstract interface class ProtocolEngine {
  /// Stable protocol identifier, e.g. a versioned identifier approved by the
  /// Journoist protocol decision record. "unselected" is not production-ready.
  String get protocolId;

  /// Establishes or advances a session with a recipient's public key bundle.
  ///
  /// The implementation must verify protocol-required signatures and reject
  /// identity changes or untrusted identities according to the trust policy.
  Future<void> establishSession(PublicKeyBundle recipient);

  /// Encrypts [plaintext] locally and returns an opaque envelope.
  ///
  /// Plaintext must never be passed to a server or written to logs.
  Future<EncryptedEnvelope> encrypt({
    required String sessionId,
    required String messageId,
    required String senderDeviceId,
    required String recipientDeviceId,
    required String plaintext,
  });

  /// Authenticates and decrypts an envelope for an existing session.
  ///
  /// Invalid, replayed, unauthenticated, or out-of-state messages must fail
  /// closed with a typed [CryptoException].
  Future<String> decrypt({
    required String sessionId,
    required EncryptedEnvelope envelope,
  });
}

/// Explicit failure implementation for app wiring before a vetted protocol is
/// selected. This makes it impossible to mistake a placeholder for encryption.
final class UnavailableProtocolEngine implements ProtocolEngine {
  const UnavailableProtocolEngine();

  @override
  String get protocolId => 'unselected';

  Never _unavailable() => throw const CryptoException(
    CryptoErrorCode.notImplemented,
    message:
        'Journoist E2EE protocol is not selected; encrypted messaging is disabled.',
  );

  @override
  Future<void> establishSession(PublicKeyBundle recipient) async {
    _unavailable();
  }

  @override
  Future<EncryptedEnvelope> encrypt({
    required String sessionId,
    required String messageId,
    required String senderDeviceId,
    required String recipientDeviceId,
    required String plaintext,
  }) async {
    _unavailable();
  }

  @override
  Future<String> decrypt({
    required String sessionId,
    required EncryptedEnvelope envelope,
  }) async {
    _unavailable();
  }
}
