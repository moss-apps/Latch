# Security setup & unlock performance

This doc tracks two connected improvements to Latch: a consistent interface for
setting up PIN, password, and fingerprint, and making vault unlock with PIN or
password fast. It's a working plan, not a description of shipped behavior.

Work has started: Phase 4 (vault loading) is Done. The code references and
findings below come from a review of the current Flutter app; all timings are
targets, not measurements.

## Status

| Phase | Work | Status |
|---|---|---|
| 0 | Codebase review and plan | Done |
| 0 | This document | Done |
| 1 | Performance profiling and baseline measurements | Deferred |
| 2 | Input responsiveness | Done (2026-12-28) |
| 3 | Authentication | Done (2026-12-28) |
| 4 | Vault loading | Done (2026-12-26) |
| 5 | Perceived speed | Planned |
| 6 | Shared security interface components | Planned |
| 7 | PIN and password setup redesign | Planned |
| 8 | Fingerprint setup and fallback improvements | Planned |
| 9 | Security settings and unlock screen refinement | Planned |
| 10 | Regression, accessibility, and performance testing | Planned |

Status values: **Planned** (agreed, not started), **Ongoing** (in progress),
**Done** (finished and verified), **Deferred** (intentionally postponed),
**Blocked** (waiting on a decision, device, or dependency).

Phase 1 is **Deferred**: the unlock slowdown is already confirmed in normal use,
so baseline profiling is skipped to get to the fixes sooner. Nothing is Ongoing
or Blocked. Update this table as work moves.

## Goals

- Setting a PIN, a password, or fingerprint feels like one coherent flow,
  whether it's first-run setup or a change later from Settings.
- PIN and password unlock respond immediately to input and open the vault in
  about a second on a representative mid-range phone.
- The vault shows usable files as soon as authentication succeeds.

## Constraints

- Cryptographic strength must not be traded away for speed. Keep the existing
  KDF parameters and never cache plaintext credentials on disk.
- Existing vaults, backups, and restore flows must keep working. Any change to
  key wrapping needs a compatibility and migration story.
- Decoy vault behavior, failed-attempt counting, lockout, and wipe-on-failure
  must stay correct.
- Follow Latch's existing look: Google Sans Flex, Material icons, accent colors,
  light and dark themes.

## Findings

The unlock path does a lot of sequential work before the user sees files:

```
Submit credential
  → decoy credential check (when decoy mode is enabled)
  → verify PIN or password (PBKDF2, with backup-credential fallback)
  → unlock master key (Argon2id)
  → reset attempts / activate or deactivate decoy mode
  → session unlock
  → vault initialize
  → file listing load
  → PocketBase start + activation, then another file load (when enabled)
```

Things to check while optimizing, with where they live:

| Area | What we saw | Where |
|---|---|---|
| Unlock screen init | Security state, auth method, backup method, and autofill setting are read one after another | `lib/screens/unlock_screen.dart` `_initializeUnlockState` |
| Credential verification | A wrong PIN/password can run the primary check and then the backup check; decoy check adds up to two more | `lib/services/auth_service.dart` `verifyPIN`/`verifyPassword`, `lib/services/decoy_service.dart` `checkIfDecoyCredential` |
| Key derivation | PBKDF2 via `compute`, Argon2id via isolate for master-key unwrap | `lib/crypto/key_derivation.dart`, `lib/services/encryption_service.dart` `unlockMasterKey` |
| Vault startup | Vault initialization is awaited before the file listing loads; PocketBase activation triggers a second load | `lib/screens/gallery_vault_screen.dart` `_initializeVault`, `_startPocketBase` |
| Input feel | PIN widget and unlock screen rebuild the whole screen on state changes | `lib/widgets/pin_input_widget.dart`, `lib/screens/unlock_screen.dart` |

These are suspected bottlenecks. The overall slowdown is confirmed in use;
baseline profiling (Phase 1) is deferred, so verify each suspect as its fix lands.

## Interface plan

### PIN setup

```
 ←

               [Lock]

          Create your PIN

     Enter a 6-digit PIN to secure
              your vault.

           ● ● ● ○ ○ ○

             1   2   3
             4   5   6
             7   8   9
                 0   ⌫
```

- Dedicated numeric keypad, reused by the unlock screen.
- Six animated PIN indicators.
- Subtle haptics when enabled.
- Auto-advance to confirmation after six digits.
- Shake plus inline error when confirmation differs; easy restart.
- Changing an existing PIN: verify current → create → confirm.

### Password setup

```
 ←

               [Key]

        Create your password

    Use a password you can remember.

    ┌───────────────────────────┐
    │ Password               ◉  │
    └───────────────────────────┘

    ━━━━━━━━━━━━━━━──────────────
    Strong password

    ✓ At least 8 characters

    ┌───────────────────────────┐
    │ Confirm password       ◉  │
    └───────────────────────────┘

    ┌───────────────────────────┐
    │      Set password         │
    └───────────────────────────┘
```

- Password and confirmation on one screen.
- Live strength feedback and the existing requirements (8+ characters).
- Independent visibility toggles.
- Immediate mismatch feedback.
- Correct keyboard Next/Done behavior.

### Fingerprint setup

```
 ←

            [Fingerprint]

        Unlock with fingerprint

     Use your device's fingerprint
       to quickly open Latch.

     Your PIN or password remains
       available as a backup.

    ┌───────────────────────────┐
    │    Enable fingerprint     │
    └───────────────────────────┘

             Maybe later
```

- Offer fingerprint as an optional quick unlock alongside a required PIN or
  password. Today onboarding lets biometrics be the only method; that changes
  only with a migration for existing biometric-only users (open decision).
- Use the system prompt, label the actual enrolled biometric types, explain when
  nothing is enrolled, and point to device settings where possible.
- Distinguish cancel, failure, and unavailability, and always offer fallback.

### Security settings

```
 ←  Security

    Vault access

    [#]  PIN                       >
         Current unlock method

    [⚿]  Password                  >
         Switch to password

    [◎]  Fingerprint          [ON]
         Quick unlock enabled

    Additional security

    [▣]  Credential autofill  [OFF]
```

The active method, how to change it, and fingerprint state should be readable at
a glance. Setup and change flows share the same widgets.

## Performance plan

### Phase 1: Measure

Status: **Deferred**

Skipped because the unlock slowdown is already confirmed in normal use. If
needed later, add dev-only timing marks and profile physical devices:

- Launch → unlock screen, input latency per digit/keystroke, credential
  verification, master-key unlock, vault init, first file, first interactive
  frame, thumbnail load.
- Profile and release builds, small and large vaults.
- Never log credentials, keys, filenames, or other vault content.

### Phase 2: Input responsiveness

Status: **Done** (2026-12-28)

- Stop rebuilding the whole screen for PIN indicator changes.
- Load independent auth settings concurrently where safe.
- Avoid repeated secure-storage reads.
- Profile keyboard open and focus transitions.
- Keep expensive work off the UI isolate.
- Block duplicate submissions.

Implemented with a `ValueListenableBuilder` around only the PIN indicator row,
a localized password field for visibility toggling, a single concurrent
`AuthService.loadUnlockConfiguration()` load with stale-init protection, a
once-only biometric auto-trigger, local lockout countdown timers that reload
authoritative state only on expiry or app resume, and synchronous submission
guards shared by PIN, password, keyboard Done, button, and biometric paths.
Keyboard/focus profiling was not run; Phase 1 remains deferred.

### Phase 3: Authentication

Status: **Done** (2026-12-28)

- Remove redundant storage and verification work in the unlock path.
- Review isolate startup overhead and the KDF implementation; consider an
  established optimized crypto library if it stays compatible.
- Consolidate auth coordination across `unlock_screen`, `auth_service`,
  `encryption_service`, and `decoy_service`.
- Re-check lockout, failed-attempt, wipe, and decoy paths after changes.

Implemented with a typed `UnlockCoordinator` / `UnlockResult` flow that
acquires one submission guard, awaits session cleanup, loads one authoritative
security/settings snapshot per attempt, checks decoy credentials once, verifies
primary then backup with that snapshot, unlocks the matching key, applies the
vault mode, resets attempts, and unlocks the session. Storage reads run
concurrently where independent (unlock configuration, security counters,
wrapped-key fields, credential salt/iterations), and credential hashes are read
before salts/iterations so absent slots are skipped. Failed-attempt mutations
are serialized. Only confirmed invalid credentials or counting biometric
failures increment attempts; internal storage/key/cleanup errors stay locked
without counting and show a generic error. Decoy success remains externally
indistinguishable, while existing decoy key-failure fallback behavior is
preserved. KDF implementations and parameters are unchanged: existing PBKDF2
and Argon2id `compute()` isolates were retained because there is no Phase 1
measurement evidence to justify replacing them.

### Phase 4: Vault loading

Status: **Done** (2026-12-26)

- Show the first file listing as soon as it's available.
- Load thumbnails on demand for visible items.
- Defer nonessential maintenance and update checks.
- Remove the duplicate file load when PocketBase activates.
- Don't block the first interactive frame on optional services.
- Clear session data properly on lock.

Implemented with a two-stage vault initialization (file index and settings first,
secondary indexes after the first listing frame), viewport-gated encrypted
thumbnails, deferred PocketBase/secondary-index/update/What's New/recovery
maintenance work, reuse of the refreshed PocketBase file index instead of a
second load, post-frame startup of optional platform services, and lock cleanup
that stops PocketBase and drops all in-memory vault metadata caches.

### Phase 5: Perceived speed

Status: **Planned**

- Immediate progress feedback after submission ("Unlocking…").
- Smooth transition into the vault; no blank screen or frozen controls.
- Lightweight placeholders where loading is unavoidable.
- No artificial animation delays; errors appear as soon as verification ends.

## Targets

Initial engineering goals. With Phase 1 deferred, check them during Phase 10
testing and adjust only from measured results.

| Interaction | Target |
|---|---:|
| PIN digit / password keystroke feedback | < 50 ms |
| Feedback after submitting unlock | < 100 ms |
| Unlock screen ready on warm resume | < 300 ms |
| PIN/password authentication | < 1 s where hardware permits |
| First usable file listing after auth | < 500 ms |
| Submission → usable vault | < 1.5 s on a representative mid-range device |
| UI rendering | 60 FPS on 60 Hz devices |

Track median and 95th percentile, not just best case.

## Testing checklist

- [ ] New vault with PIN, and with password.
- [ ] Change PIN/password; switch between PIN and password.
- [ ] Enable and disable fingerprint.
- [ ] Biometric cancel, failure, and fallback.
- [ ] Existing biometric-only vault still opens (migration path).
- [ ] Wrong credential, failed-attempt counting, lockout, wipe.
- [ ] Decoy vault unlock.
- [ ] Existing encrypted vaults and backups restore.
- [ ] Cold launch and warm resume.
- [ ] Large vault performance.
- [ ] Light/dark themes, small and large screens, keyboard navigation.
- [ ] No sensitive data in logs or transitions.

## Open decisions

1. Should new vaults require a PIN or password before fingerprint can be
   enabled, and how do existing biometric-only users migrate?
2. With Phase 1 deferred, do the targets above count as the acceptance bar for
   Phase 10?
3. Is the PIN keypad shared with the unlock screen from the start, or after the
   unlock refactor?

## Related docs

- [Unlock Autofill](unlock_autofill.md)
- [Device checks](phase5_testing.md)
- [Stable release checklist](stable_release_checklist.md)
