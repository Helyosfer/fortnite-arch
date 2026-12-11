# doctor / snapshot / fix Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add `doctor`, `snapshot`, `fix` to `fortnite-arch.sh`, snapshot before `install`, ship v0.2.0 as a pre-release.

**Architecture:** Everything stays in the single `fortnite-arch.sh` (existing pattern). External commands that tests must fake go through thin wrappers (`_journal`, `_findmnt`, `_lsblk`, `_bootctl_esp`, `_uname_r`) and overridable path variables. Commands that must keep `set -e` while called from `||` (`snapshot` from `install`/`fix`) run as a child process: `bash "$SELF" snapshot`.

**Tech Stack:** Bash 5, journalctl, btrfs-progs, bsdtar, findmnt/lsblk, shellcheck. Tests: plain Bash in `tests/run.sh` (no framework).

**Spec:** `docs/superpowers/specs/2026-12-11-doctor-snapshot-fix-design.md`

## Global Constraints

- `set -euo pipefail`; never `cmd | grep -q`: capture to a variable first. `LC_ALL=C` for parsed output.
- No new dependencies. Script refuses to run as root. Must stay `source`-able.
- `doctor` never writes and never calls `as_root`.
- Every system change asks first (`confirm`, default No), except `fix`'s snapshot question (default Yes).
- Exit codes: `doctor` 1 only when `check_system` reports `[ HATA ]`; `snapshot` 0 full, 3 partial (no root snapshot), 1 failure.

## Review Focus

1. Journal unreadable → log checks print "atlandı", never "temiz". Test: `test_journal_unreadable`.
2. Game session that ends right after an Xid must NOT count as clean. Test: `test_xid_session_containing_xid_not_clean`.
3. Unsupported disk layouts (subvolid pin, LUKS, ESP not /boot, nested/top-level subvol, ext4) → partial mode with a reason. Tests: `test_layout_*`.
4. Old Epic log with errors, newest clean → no finding. Test: `test_epic_newest_only`.
5. `boot.tar` must not contain `EFI/Microsoft`; restore text must never wipe the ESP. Test: `test_restore_text`.

---

### Task 1: Test harness + `doctor`

**Files:** Modify `fortnite-arch.sh`; Create `tests/run.sh`; Modify `.github/workflows/shellcheck.yml` (run `bash tests/run.sh`, shellcheck it too).

**Interfaces (produces):**
- `check_system` → returns number of HATA via exit status 0/1 (old `cmd_check` body minus final line); `cmd_check` wraps it.
- `FIXES=()` (IDs: `NVIDIA_PM`, `LAUNCHER_VKD3D`, `KERNEL`), `MANUAL=()` (strings) filled by `cmd_doctor`.
- `collect_events` → stdout lines `EPOCH TYPE PID EAC` (TYPE ∈ `X` Xid109, `S` session start, `E` "monitored game(s) exited", `N` "no active game"; EAC 1 if that boot ran `*cachyos-eac*`). Xid only from boots 0 and -1; EAC lines from boots whose last entry ≥ 7 days ago.
- `analyze_events` (stdin = events) → prints `XID_LAST= XID_RESOLVED= NOGAME_LAST= NOGAME_RESOLVED=`; clean session = has S and E, no X in [S,E]; Xid resolved ⇔ a clean session starts after last X; nogame resolved ⇔ an E with EAC=1 after last N.
- `fortnite_rhi FILE` → `dx12 | dx11 | perf | unknown:<raw> | none`.
- `latest_epic_log` → newest `EpicGamesLauncher_*.log` path or empty.
- `journal_readable` → 0 iff `_journal -k -n1 -q` prints something.

- [ ] Tests: `test_analyze_resolved` (X at 100, session S200/E300 → resolved), `test_xid_session_containing_xid_not_clean` (S50, X100, E150 → not resolved), `test_nogame_resolved_by_eac_session`, `test_rhi_values` (sm6→dx12, PreferredRHI=dx11→dx11, es31→perf, missing→none), `test_epic_newest_only`, `test_journal_unreadable`, `test_doctor_kernel_info_not_error` (eac installed, running zen → rc 0, FIXES contains KERNEL).
- [ ] Run, see failures; implement; run `bash tests/run.sh` → all PASS; run real `./fortnite-arch.sh doctor` on this machine → Xid shown as resolved, rc 0.
- [ ] shellcheck clean; commit.

### Task 2: `snapshot`

**Interfaces (produces):** `snapshot_layout` sets `SNAP_MODE` (`btrfs|partial`), `SNAP_REASON`, `ROOT_DEV`, `ROOT_SUBVOL` (e.g. `@`), `ROOT_UUID`, `ESP_UUID`; `render_restore TS` prints restore text; `cmd_snapshot`.

- [ ] Tests: `test_layout_supported` (`/dev/x[/@]`, cmdline `rootflags=subvol=@`, ESP `/boot`, no crypt), `test_layout_subvolid`, `test_layout_crypt`, `test_layout_esp_efi`, `test_layout_nested` (`[/@/.snapshots/1/snapshot]`), `test_layout_ext4`, `test_restore_text` (contains `mv /mnt/@ /mnt/@.bozuk-TS`, `var/lib/sbctl`, both UUIDs; does not contain `-delete`).
- [ ] Implement: temp mount `subvolid=5`, `trap` unmount; `@fortnite-arch/TS/{root,boot.tar,paketler.txt,GERI-YUKLE.txt}`; `bsdtar --exclude './EFI/Microsoft'`; free space ≥ 2× `du -sb /boot`; copy text to `/boot/fortnite-arch-GERI-YUKLE.txt`; print text; list snapshots + delete hint. Partial: `/var/backups/fortnite-arch/TS/`, exit 3.
- [ ] Tests PASS, shellcheck, commit. (Real run needs sudo: left to the user.)

### Task 3: `fix`, `install` hook, `nvidia-fix` refactor, README, release

- [ ] Split `cmd_nvidia_fix` into `fix_nvidia_pm` and `fix_launcher_vkd3d`; `cmd_nvidia_fix` calls both.
- [ ] `cmd_fix`: doctor → if FIXES empty "Yapılacak bir şey yok" → snapshot question if NVIDIA_PM present → NVIDIA_PM, LAUNCHER_VKD3D, KERNEL (`cmd_boot`) each confirmed → print MANUAL.
- [ ] `cmd_install`: after risk confirm, `bash "$SELF" snapshot`; rc 3 or 1 → confirm continue without full snapshot.
- [ ] Test `test_fix_nothing_to_do`. README: new commands, "Snapshot ve geri yükleme", SHA256 verify; VERSION=0.2.0.
- [ ] Push, CI green, `gh release create v0.2.0 --prerelease` with `fortnite-arch.sh` + `SHA256SUMS`.
