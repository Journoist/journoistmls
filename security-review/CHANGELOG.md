# Review Snapshot Changelog

History of the scrubbed snapshots in `security-review/`. Tie findings to a
tag or an exact commit SHA.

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
