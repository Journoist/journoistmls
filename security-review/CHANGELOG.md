# Review Snapshot Changelog

History of the scrubbed snapshots in `security-review/`. Tie findings to a
tag or an exact commit SHA.

## 2026-12-27 - `review-059`

Release 059 chat/MLS update: encrypted OpenMLS control-message receipts.

- Pulled the scrubbed Release 059 chat/MLS updates from private commit
  `413094b` (strictly scrubbed: no endpoints, no PHP or backend code, no
  secrets, no production domains):
  - `lib/src/chat_wire_message.dart` and `lib/src/disappearing_messages.dart` -
    pure-Dart wire codec for encrypted text, disappearing-timer, and
    delivery/read receipt control messages, plus the disappearing-mode enum.
  - `client/local_chat_store.dart` - schema v3 with receipt and read columns,
    monotonic `applyReceipt`, `markDeliveredReceiptsSent`,
    `markReadReceiptsSent`, `markIncomingRead`, `unreadCount`, and
    `lastMessagePreview`.
  - `client/local_chat_settings.dart` - per-UID chat settings and Android
    screenshot protection reference.
  - `client/chat_settings_screen.dart` - chat settings reference screen.
  - `client/chat_conversation_screen.dart` - encrypted conversation reference
    screen with receipt send/apply and control-message handling.
- `client/*.dart` files remain read-only reference only. They are excluded
  from `dart analyze` and the pure-Dart tests.
- Corrected the security contact email in `SECURITY.md` to
  `contact@journoist.com`.
- Checks: `dart analyze` clean (`No issues found!`), `./tool/run_tests.sh`
  32/32 tests passing.

## 2026-12-27 - `review-2026-12-27`

First public snapshot of the client-side OpenMLS / E2EE chat crypto wrapper.

- 27 scrubbed files under `security-review/`:
  - `lib/` - `ChatCrypto` interface and models, `MlsProtocolEngine` OpenMLS
    wrapper, encrypted SQLCipher store, validated transport envelopes, typed
    errors, and the on-device chat link parser.
  - `client/` - read-only Flutter reference files for the MLS chat client,
    local chat store, and disappearing messages. These depend on Flutter
    plugins and are excluded from `dart analyze` and the pure-Dart tests.
  - `test/` - 7 pure-Dart test files with 32 tests.
  - `tool/run_tests.sh`, `analysis_options.yaml`, `pubspec.yaml`,
    `pubspec.lock`, `README.md`, `SECURITY.md`, `REVIEW_CHECKLIST.md`,
    `LICENSE`, and `.gitignore`.
- Scrubbed: no production hostnames, no backend or relay code, no app UI,
  no git history, and no credentials. Production hostnames in the link parser
  and its tests use the reserved placeholder `example.org`.
- OpenMLS dependency pinned to commit
  `4211b7709f5faa48aca66fb90ff3e20884f29cf3` (`main` of
  `Journoist/journoistmls`).
- Checks: `dart analyze` clean (`No issues found!`), `./tool/run_tests.sh`
  32/32 tests passing.
