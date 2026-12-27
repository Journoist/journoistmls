# Review Checklist

Focus areas for reviewers. You do not need to limit yourself to this list.
Work from a local copy and synthetic data only; see [SECURITY.md](SECURITY.md).

## 1. Key generation and per-UID storage isolation on account switch

Files: `lib/src/mls_protocol_engine.dart`,
`client/mls_chat_client.dart`.

- `MlsIdentity.generate` checks for an empty identity, then generates the
  signature key pair and serializes the signer. Check the ciphersuite, key
  encoding, and whether the identity label is bound to both the account and
  the device.
- `MlsChatClient` builds its secure-storage keys with `_k(base)` and
  `storageScope`. Check whether every key (database key, signer, public key,
  credential ID) is scoped to the right UID. Check what happens if
  `storageScope` is null or empty.
- The MLS database path (`dbPath`) is supplied by the caller. Check whether
  account isolation can fail if the path is not per-UID, or if two accounts
  share a device file.
- Recovery paths: wrong-length keys, unreadable keys, partial identity
  records, corrupt databases, and a changed identity label. Which keys and
  files are deleted, which are kept, and can data from one account survive
  into another?
- The database key is 32 random bytes from `Random.secure()`. Check its
  storage, reuse across databases, and whether the key can be lost while
  ciphertext remains.

## 2. OpenMLS group, epoch, Welcome, and commit handling

Files: `lib/src/mls_protocol_engine.dart`,
`client/mls_chat_client.dart`.

- Group creation (`createGroup`), member add (`addMembers`), Welcome join
  (`joinFromWelcome`), member removal (`removeMembers`), and self-update
  (`selfUpdate`). Check returned group IDs, commit output, and error wrapping.
- Capabilities are limited to MLS version 1, ciphersuite `0x0001`, credential
  type 1, and no extensions or proposals. Check whether this is consistent
  with what is negotiated.
- `joinFromWelcome` accepts optional `ratchetTreeBytes`. Check its trust
  assumptions.
- `hasGroup` detects a missing group by matching the string
  `No group found in storage`. Check error paths and false results.
- `MlsChatClient.addMembersBase64` returns commit and Welcome bytes, but
  group creation and commits are not tracked here. Check whether commit
  messages reach other members and whether epoch changes are enforced.
- `processMessageBase64` returns `null` when OpenMLS returns no application
  message. Check how commits, proposals, and other non-application messages
  are handled and whether the caller can lose them.
- `groupSecurity` derives the member fingerprint from sorted
  `[credential, signingKey]` pairs and the safety number from the fingerprint
  plus the epoch authenticator. Check parsing of `account:deviceId`, the
  "no peer" check, and whether the displayed verification value matches the
  real group state.

## 3. Message replay and ordering checks

Files: `lib/src/mls_protocol_engine.dart`,
`client/mls_chat_client.dart`, `lib/src/encrypted_envelope.dart`.

- Look for replay caches, message-ID checks, and delivery deduplication in
  the crypto layer. OpenMLS has its own replay protections; check whether the
  wrapper relies on them and where that trust breaks.
- `EncryptedEnvelope.messageId` is validated for shape but not tracked.
  Check whether duplicate envelopes can be accepted or replayed.
- `decryptEnvelope` decrypts and returns text without ordering or freshness
  information. Check epoch checks, AAD use, and handling of messages from old
  epochs.
- `encryptMessage` accepts optional `aad`, but the app wrapper does not pass
  it. Check whether sender, recipient, or conversation context is bound to
  the ciphertext.

## 4. Local encrypted database handling

Files: `client/mls_chat_client.dart`, `client/local_chat_store.dart`.

- OpenMLS storage uses the 32-byte database key. The chat history database
  uses an HMAC-SHA256 derived password from the same key and a fixed label.
  Check the derivation, key reuse, and the lifetime of both keys in memory.
- File handling deletes `-wal`, `-shm`, and `-journal` files with the main
  database. Check for leftover plaintext or key material in backups, temp
  files, or crash paths.
- The application store sets `PRAGMA secure_delete = ON` and runs expiry
  purges. Check deletion behavior, timers, and whether deleted bodies truly
  leave the file.
- On corruption, the MLS store and/or the chat store may be deleted and
  recreated. Check whether this fallback can be triggered maliciously and
  whether it causes message loss or identity reset.
- `client/local_chat_store.dart` is a read-only reference file. It is
  excluded from `dart analyze` and the pure-Dart tests because it needs
  Flutter's SQLCipher plugin. Review it by reading the code.

## 5. On-device URL and link parsing safety

Files: `lib/src/chat_link_parser.dart`, `test/chat_link_parser_test.dart`.

- The parser makes no network calls. Check that it still cannot turn unsafe
  scheme, lookalike host, or credential-bearing URLs into tappable links.
- Review the candidate regex, host validation, default-port checks, userinfo
  rejection, and the trailing-punctuation trimming (including balanced
  parentheses).
- Drop links parse a positive integer ID and optional `subdrop` / `comment`
  values from query or fragment. Check integer overflow, zero or negative
  IDs, and extra path segments.
- In this package, production hostnames are replaced by `example.org`.
  Reviewers should treat that as a placeholder and check the host-matching
  logic itself.

## Reporting findings

Send findings privately as described in [SECURITY.md](SECURITY.md). A useful
report includes the file and line, a concrete scenario, why it matters, and a
small reproduction when possible.
