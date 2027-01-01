# Journoist MLS Review Package

A small, self-contained extraction of the Journoist client-side OpenMLS / E2EE
chat crypto wrapper. It is published so independent researchers and the
community can read, run, and review the client crypto code without access to
the private application repository.

This package lives in the `security-review/` directory of the public
[`Journoist/journoistmls`](https://github.com/Journoist/journoistmls)
repository. The OpenMLS fork sources are at that repository's root, so the
whole review target is in one place.

> **Independent / Community Security Review.** This package is provided for an
> independent, community-driven security review. It is **not** a formal paid
> third-party audit, and no audit firm has reviewed this code. Passing the
> included tests does not establish cryptographic security.

## Review snapshot status

- This folder is a scrubbed snapshot of Journoist's client-side OpenMLS code
  for an open community security review. It is not a formal paid audit.
- Active app and chat development continues in the private Journoist
  repository. Snapshots here are updated only on shipped releases that touch
  chat or MLS code, and never in the middle of a feature.
- Tie findings to the current pinned git tag `review-065` (or earlier tags
  `review-059` and `review-2026-12-27`), or to an exact commit SHA.

See [CHANGELOG.md](CHANGELOG.md) for the snapshot history.

## What is in this package

- `lib/src/mls_protocol_engine.dart` - `MlsIdentity` and `MlsProtocolEngine`,
  the RFC 9420 MLS wrapper around OpenMLS and its encrypted SQLCipher store.
- `lib/src/encrypted_envelope.dart`, `public_key_bundle.dart`,
  `protocol_engine.dart`, `session_store.dart`, `crypto_error.dart` - validated
  transport models, protocol interfaces, and typed errors.
- `lib/src/chat_crypto.dart` - the app-facing `ChatCrypto` interface and the
  `RecipientKeyBundle` / `EncryptedMessageEnvelope` models.
- `lib/src/chat_link_parser.dart` - the on-device URL and drop-link parser used
  by encrypted chat text.
- `lib/src/chat_wire_message.dart`, `lib/src/disappearing_messages.dart` - the
  pure-Dart wire codec for encrypted OpenMLS messages, including
  disappearing-timer and delivery/read receipt control messages, and the
  disappearing-mode enum.
- `client/` - **read-only reference files** from the Flutter-side wrapper
  (`mls_chat_client.dart`, `local_chat_store.dart`, `local_chat_settings.dart`,
  `disappearing_messages.dart`, `chat_settings_screen.dart`,
  `chat_conversation_screen.dart`, `chat_notification_helper.dart`,
  `mls_relay_coordinator.dart`). They show storage-key scoping, key
  lifecycle, the local SQLCipher chat store, local chat settings and
  screenshot protection, the encrypted chat screens (receipt send/apply,
  control-message `suppressPush` handling, and decrypt-error recovery),
  plaintext-free `dm_<conversation_id>` notification grouping/cancellation,
  and MLS relay coordination (without HTTP transport). They depend on
  Flutter plugins, so they are excluded from `dart analyze` and the pure-Dart
  test suite. Review them by reading the code. Some imports in the screen and
  coordinator files point to app-only files (such as `chat_service.dart`) that
  are intentionally not copied.
- `test/` - the directly related pure-Dart unit tests.

Git history, unrelated app code, non-chat UI screens, admin/moderation code,
relay transport, and all backend files are intentionally not copied. There is
no network code in this package.

### Extraction changes

Only these edits were made while extracting the code:

- Production hostnames in the link parser and its tests were replaced with the
  reserved placeholder `example.org`. Parsing logic is unchanged.
- Comments that named the server technology were changed to neutral wording.
- Import paths were adjusted; minor style changes satisfy the analyzer.
- Release 059 updates were copied verbatim except for header notes and
  import-path adjustments. Private app-only import paths in the reference
  screens were kept as-is so the screens still read against the app layout.
- Package metadata now points at this repository, with this package under
  `security-review/`.

### Pinned OpenMLS dependency

The `openmls` dependency in `pubspec.yaml` is pinned to commit
`4211b7709f5faa48aca66fb90ff3e20884f29cf3`. That commit is the `main` branch of
this same repository (`Journoist/journoistmls`). Reviewers can inspect the
exact OpenMLS fork and Rust sources at the repository root, right next to this
package, without leaving the repository.

The relay transport layer (device registration, key-package publishing, mailbox
sync, HTTP calls) is deliberately excluded. See the threat model below.

## Architecture and threat model

```text
chat message text ---> ChatLinkParser (local only, no network)
user plaintext ------> MlsChatClient (client/mls_chat_client.dart, Flutter)
                           |  storageScope = per-UID key prefix
                           v
                     MlsProtocolEngine ---> OpenMLS (Rust, native library)
                           |                    MLS group / epoch / Welcome / commits
                           v
                     SQLCipher MLS store + local SQLCipher chat store
                           |
                           v
                    opaque ciphertext only (relay layer, not in this package)
```

### On-device and in scope

- MLS identity and signer key generation (`MlsIdentity.generate`, OpenMLS).
- Per-UID storage scoping of the MLS database key and signer material
  (`MlsChatClient` storage keys, `client/mls_chat_client.dart`).
- OpenMLS group creation, member add/remove, self-update, Welcome join,
  message encryption/decryption, epoch, and epoch-authenticator handling.
- MLS safety-number / fingerprint derivation from the member list and epoch
  authenticator.
- Local encrypted storage: the MLS SQLCipher database and its key, plus the
  local SQLCipher chat history database and its derived password.
- On-device parsing of URLs in chat text, including link lookalikes, unsafe
  schemes, and credential-bearing URLs.

### Out of scope

- **Relay server and transport.** The server, its API, authentication,
  routing, mailbox delivery, and any hosting configuration are not included.
- **Compromised operating system or device.** Malware, a rooted or jailbroken
  device, a compromised OS key store, hooking, or a debugger are out of scope.
- **Device theft.** Physical access to an unlocked device, or an attacker who
  can read the OS key store, is out of scope.
- **Third-party dependencies.** OpenMLS, SQLCipher, Flutter plugins, and the
  Dart SDK are reviewed upstream, not here.
- **Product UI and server-side policy.** Chat screens are included only as
  unanalyzed read-only reference. Moderation, account policy, and admin flows
  are not included.

The intended security property is that message plaintext and private key
material stay on the client, and only opaque MLS ciphertext is passed to the
relay. Reviewers should test where the extracted code fails to enforce that.

## Run the tests locally

Requires a Dart SDK compatible with `pubspec.yaml` (`^3.10.7`; verified here
with Dart 3.14.5).

From the `security-review/` directory:

```sh
cd security-review
dart pub get
dart analyze
./tool/run_tests.sh
```

`dart test` fetches and verifies the OpenMLS native library once through the
`openmls` package build hook. On Linux, the test runner may not find the
downloaded `libopenmls_frb.so` automatically, so `tool/run_tests.sh` sets
`LD_LIBRARY_PATH` to the hook's cache directory and then runs `dart test`.
After `dart pub get`, the tests themselves run offline and make no network
calls. The SQLCipher engine prints harmless `sqlcipher_mlock` container
warnings in some sandboxes.

The tests cover model validation, fail-closed protocol behaviour, a real
two-device OpenMLS encrypt/decrypt round trip, and link-parser safety. They do
not cover every property in the threat model.

## Reporting

Please read [SECURITY.md](SECURITY.md) before testing. Do not test against
live production servers or real user accounts. Review focus areas are listed
in [REVIEW_CHECKLIST.md](REVIEW_CHECKLIST.md).

## License

MIT. See [LICENSE](LICENSE). The license covers original Journoist project
files only and does not change the terms of third-party dependencies.
