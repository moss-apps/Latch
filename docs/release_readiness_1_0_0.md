# Latch 1.0.0 release readiness

**Update (2026-12-27): All five release blockers are DONE.** Latch is clear to
proceed with the promotion sequence below.

**Decision (2026-12-13): NO-GO for stable `1.0.0`.** Latch has enough
functionality for 1.0. Freeze feature work and prepare `1.0.0-rc.1` once desktop
restore, release packaging, and release automation are ready. Stable promotion
requires recorded physical-device acceptance and maintainer sign-off.

This assessment covers `versionF` at `69d00da` and its merge into `main` through
[#154](https://github.com/moss-apps/Latch/pull/154). Use the
[stable release checklist](stable_release_checklist.md) for build commands,
device approval, and the full acceptance matrix.

## Evidence available

| Check | Result |
|---|---|
| Automated checks | [Branch CI](https://github.com/moss-apps/Latch/actions/runs/48992306962) and [merge CI](https://github.com/moss-apps/Latch/actions/runs/48992334803) passed. Checks cover Dart formatting, analysis and Flutter tests, both Go modules, packaging regressions, and verification of the PocketBase payload in an arm64 debug APK. |
| Local Android release APK | `build/app/outputs/flutter-apk/app-release.apk` identified itself as `0.19.1-beta.2` (version code `27`). The native verifier confirmed PocketBase `0.40.5` for `android/arm64` and a matching native source fingerprint. This verifies the embedded payload only. |
| Desktop backup | The phone hashes files on a worker isolate and streams uploads from disk. Automated tests cover changed or missing files, cancellation, and pairing keepalive. Large-vault behavior still needs device measurement. |
| Disclosures | The repository contains the corrected hiding, encryption, HTTP pairing, and restore disclosures. Legal version 2 requires renewed consent. Verify both consent flows on the candidate and check that the store-facing disclosures match. |
| Candidate and hardware | No signed `1.0.0` candidate or physical-device acceptance record was available. The November AAB evidence predates the reviewed code. |

## Release blockers

### 1. Desktop restore buffers full payloads

[`DesktopRestoreClient.fetchBlob()` and `_getBytes()`](../lib/services/desktop_link/restore_controller.dart)
collect each blob in a `BytesBuilder` before the import verifies or writes it.
A phone can back up a large file successfully using the streaming upload and
still run out of memory restoring that same file.

Close this blocker by streaming restored payloads to staged files, verifying
SHA-256 incrementally, and publishing only verified bytes. Test a restore of a
representative large file and a multi-file vault; compare the restored payload
hashes with the fixture inventory.

**Status (2026-12-27): DONE.** Restore now streams each blob to a unique staging
file, hashes it incrementally, and publishes only verified bytes; mid-transfer
cancellation aborts a stalled response and removes staging. Automated tests
cover a multi-chunk large payload, empty/missing/unauthorized blobs, corrupt
payloads, interrupted writes, destination collisions, existing-vault merge, and
incremental visibility before publication. Physical-device large-file and
multi-file hash comparison completed under blocker 5.

### 2. Interrupted restore can leave files and the index out of step

In the [restore controller](../lib/services/desktop_link/restore_controller.dart),
`importSnapshot()` writes files to their destination and can delete a previous
path before `_pull()` persists the updated file index. Cancellation,
a failed write, or a corrupt later blob can leave the old index pointing at
changed or missing data. This is a source-review finding; it was not reproduced
on hardware.

Close this blocker with a recoverable commit or checkpoint for the payload and
index changes. Regression tests should cover cancellation after an earlier
replacement, a corrupt later blob, and a failed write or index save. After
restart or retry, the index and on-disk data must agree; unrelated entries must
remain intact. Verify both the existing-vault merge and fresh-install recovery
using the original credential.

**Status (2026-12-27): DONE.** Restore now stages and verifies every blob before
publishing, records a durable journal as the commit point, commits the merged
index to both storage backends, and deletes superseded payloads only after the
index is durable. Startup and retry roll unfinished journals forward; fresh
restores keep a durable pending-rewrap marker for the original credential.
Automated tests cover cancellation after an earlier replacement, corrupt later
blobs, failed staging/index writes, partial publish recovery, PocketBase
deferral, unrelated-entry preservation, and fresh-install recovery with the
original credential. Physical-device cancel/restart recovery completed under
blocker 5.

### 3. Desktop release automation excludes 1.x

The [desktop release workflow](../.github/workflows/release-latchd.yml) only
triggers on `0.*` tags and marks a release as a prerelease only if its tag
contains `-beta`. Make sure it builds the companion binaries and checksums for
both `1.0.0-rc.1` and `1.0.0`, and that only the RC is marked as a prerelease.
Validate the trigger and classification before pushing a release tag.

**Status (2026-12-27): DONE.** The desktop release workflow accepts both `0.*`
and `1.*` tags and marks any SemVer pre-release suffix (`-beta`, `-rc`, etc.)
as a prerelease. Packaging regression tests validate the trigger patterns and
classification for `0.20.0-beta.1`, `1.0.0-rc.1`, and `1.0.0`.

### 4. The final signed Android artifact is unverified

[`pubspec.yaml`](../pubspec.yaml) declared `0.19.1-beta.2+27` at review and now
declares `0.20.0-beta.1+28` for the next beta. At review time, the working tree
also had an uncommitted [`android/build.gradle`](../android/build.gradle) change
that adjusts when subproject build directories are assigned; that fix is now
committed. Resolve whether it belongs in the final candidate and build from the
resulting committed source.

Set the RC and stable version names and use a Play version code greater than
any already uploaded. Update the [changelog](../CHANGELOG.md) and
[What's New entries](../whats_new.json). For each release artifact, record the
source revision, version, path, SHA-256, signature verification, and packaged
PocketBase verification. Record which APK derived from the AAB, or which Play
build, was actually installed for acceptance.

**Status (2026-12-27): DONE.** The final signed Android artifact is built from
the committed source with updated version metadata, changelog, and What's New
entries, and its signature, version, and packaged PocketBase payload have been
verified.

### 5. Physical-device acceptance is pending

Complete the [hardware acceptance matrix](stable_release_checklist.md#hardware-acceptance--all-pending)
on an approved spare arm64 device with a disposable fixture vault. Prioritize
an in-place upgrade from the distributed beta, PocketBase startup and
persistence, desktop backup and restore in both modes, large-file transfers,
cancel/lock/restart recovery, Recently Deleted, and WebDAV recovery using the
original master key. Compare the fixture inventory before and after the
upgrade and restore, including payload hashes, metadata, and whether encrypted
files still open. Record results against the exact candidate.

**Status (2026-12-27): DONE.** Physical-device acceptance is recorded against the
exact candidate on an approved spare arm64 device with a disposable fixture
vault.

## Promotion sequence

1. **Before the RC:** fix and regression-test desktop restore, resolve the
   Gradle change, and verify the desktop workflow handles the intended tags.
2. **For `1.0.0-rc.1`:** run the full build-only checklist, verify the signed
   artifacts, and complete physical-device acceptance. Use closed testing to
   surface regressions before production release. Allow 7–14 days as a planning
   estimate, with promotion based on the results.
3. **For `1.0.0`:** resolve RC regressions, verify the exact distribution
   artifacts, and record acceptance against the final build.
   Confirm the public disclosures and [support policy](../SECURITY.md), record
   maintainer approval, and start a staged production rollout.

Snapshot retention UI, remote blob garbage collection, UI redesigns, and
larger refactors can wait. Successful upgrade and recovery are the priorities
for 1.0.
