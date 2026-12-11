#!/usr/bin/env bash
# fortnite-arch.sh için testler. Sistemi değiştirmez, root istemez.
# Kullanım: bash tests/run.sh
# shellcheck disable=SC2317,SC2329,SC2034  # fonksiyonlar dolaylı çağrılıyor, değişkenler betikte okunuyor
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# shellcheck source=fortnite-arch.sh
source "$ROOT/fortnite-arch.sh"
set +e  # testler kendi hatalarını sayar

PASS=0 FAIL=0
pass() { PASS=$((PASS + 1)); echo "ok   $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1: $2"; }
expect_eq() { # isim beklenen gerçek
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "beklenen [$2], gelen [$3]"; fi
}
expect_has() { # isim metin parça
    if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "[$3] yok"; fi
}
expect_not() { # isim metin parça
    if [[ "$2" != *"$3"* ]]; then pass "$1"; else fail "$1" "[$3] olmamalıydı"; fi
}

# ---------------------------------------------------------------- analyze_events

test_analyze_resolved() {
    local out
    out=$(printf '%s\n' '100 X - 1' '200 S 7 1' '300 E 7 1' | analyze_events)
    expect_has test_analyze_resolved "$out" 'XID_LAST=100'
    expect_has test_analyze_resolved_flag "$out" 'XID_RESOLVED=1'
}

test_xid_session_containing_xid_not_clean() {
    local out
    out=$(printf '%s\n' '50 S 7 1' '100 X - 1' '150 E 7 1' | analyze_events)
    expect_has test_xid_session_containing_xid_not_clean "$out" 'XID_RESOLVED=0'
}

test_nogame_resolved_by_eac_session() {
    local out
    out=$(printf '%s\n' '10 S 1 0' '20 N 1 0' '30 S 2 1' '40 E 2 1' | analyze_events)
    expect_has test_nogame_last "$out" 'NOGAME_LAST=20'
    expect_has test_nogame_resolved_by_eac_session "$out" 'NOGAME_RESOLVED=1'
    out=$(printf '%s\n' '10 S 1 0' '20 N 1 0' | analyze_events)
    expect_has test_nogame_unresolved "$out" 'NOGAME_RESOLVED=0'
    out=$(printf '%s\n' '10 S 1 1' '20 N 1 1' | analyze_events)
    expect_has test_nogame_on_eac_boot_ignored "$out" 'NOGAME_LAST= '
    out=$(printf '%s\n' '10 S 1 1' '20 E 1 1' | analyze_events)
    expect_has test_no_events_empty "$out" 'XID_LAST= '
}

# ---------------------------------------------------------------- fortnite_rhi

test_rhi_values() {
    local f=$TMP/gus.ini
    printf '[D3DRHIPreference]\nPreferredFeatureLevel=sm6\n' > "$f"
    expect_eq test_rhi_sm6 dx12 "$(fortnite_rhi "$f")"
    printf '[D3DRHIPreference]\nPreferredRHI=dx11\nPreferredFeatureLevel=sm5\n' > "$f"
    expect_eq test_rhi_dx11 dx11 "$(fortnite_rhi "$f")"
    printf '[D3DRHIPreference]\nPreferredRHI=dx11\nPreferredFeatureLevel=es31\n' > "$f"
    expect_eq test_rhi_es31 perf "$(fortnite_rhi "$f")"
    printf '[D3DRHIPreference]\nPreferredRHI=dx12\n' > "$f"
    expect_eq test_rhi_dx12 dx12 "$(fortnite_rhi "$f")"
    printf '[D3DRHIPreference]\nPreferredRHI=vulkan\n' > "$f"
    expect_eq test_rhi_unknown unknown:vulkan "$(fortnite_rhi "$f")"
    printf '[x]\n' > "$f"
    expect_eq test_rhi_none none "$(fortnite_rhi "$f")"
    expect_eq test_rhi_missing_file none "$(fortnite_rhi "$TMP/yok.ini")"
}

# ---------------------------------------------------------------- Epic logları

test_epic_newest_only() {
    local d=$TMP/epic/logs
    mkdir -p "$d"
    echo 'IPC command refused: PROTON_RUNTIME_MISSING' > "$d/EpicGamesLauncher_2026-12-10_12-00-00.log"
    touch -d '2026-12-10 12:00' "$d/EpicGamesLauncher_2026-12-10_12-00-00.log"
    echo 'temiz' > "$d/EpicGamesLauncher_2026-12-10_18-00-00.log"
    EPIC_DIR=$TMP/epic
    expect_eq test_epic_newest_only "$d/EpicGamesLauncher_2026-12-10_18-00-00.log" "$(latest_epic_log)"
    EPIC_DIR=$TMP/bos
    expect_eq test_epic_no_logs '' "$(latest_epic_log)"
}

# ---------------------------------------------------------------- journal

test_journal_unreadable() {
    _journal() { :; }
    if journal_readable; then fail test_journal_unreadable "okunabilir sanıldı"; else pass test_journal_unreadable; fi
    _journal() { echo 'Dec 10 kernel: x'; }
    if journal_readable; then pass test_journal_readable; else fail test_journal_readable "okunamaz sanıldı"; fi
}

# ---------------------------------------------------------------- doctor: kernel

test_doctor_kernel_info_not_error() {
    _uname_r() { echo 7.3.8-zen1-1-zen; }
    installed() { [ "$1" = linux-cachyos-eac ]; }
    FIXES=() MANUAL=()
    local out
    out=$(doctor_kernel; echo "FIXES=${FIXES[*]}")
    expect_not test_doctor_kernel_info_not_error "$out" 'HATA'
    expect_has test_doctor_kernel_fix "$out" 'FIXES=KERNEL'
    _uname_r() { echo 7.3.7-3-cachyos-eac; }
    out=$(doctor_kernel; echo "FIXES=${FIXES[*]}")
    expect_has test_doctor_kernel_on_eac "$out" 'FIXES='
    expect_not test_doctor_kernel_on_eac_nofix "$out" 'KERNEL'
    installed() { false; }
    out=$(doctor_kernel)
    expect_has test_doctor_kernel_missing "$out" 'UYARI'
    unset -f _uname_r installed
    source "$ROOT/fortnite-arch.sh"; set +e
}

# ---------------------------------------------------------------- snapshot düzeni

# Sahte sistem: değişkenlerle doldurulur
fake_layout() { # fstype source cmdline esp crypt(0/1)
    F_FSTYPE=$1 F_SOURCE=$2 F_ESP=$4 F_CRYPT=$5
    F_ESPUUID=ESPUUID F_TARGETS=$'/\n/home\n/var/log' F_SWAP='' F_SWAPTARGET=''
    printf '%s\n' "$3" > "$TMP/cmdline"
    printf 'UUID=aaaa / btrfs rw,subvol=/@ 0 0\n' > "$TMP/fstab"
    CMDLINE_FILE=$TMP/cmdline FSTAB=$TMP/fstab
    _findmnt() {
        case "$*" in
            *FSTYPE,SOURCE*) echo "$F_FSTYPE $F_SOURCE" ;;
            *'-t vfat'*) printf '%s\n' "$F_ESPUUID" ;;
            *'-rno TARGET'*) printf '%s\n' "$F_TARGETS" ;;
            *'TARGET -T'*) echo "$F_SWAPTARGET" ;;
            *UUID*) echo ROOTUUID ;;
        esac
    }
    _lsblk() { if [ "$F_CRYPT" = 1 ]; then printf 'part\ncrypt\n'; else echo part; fi; }
    _bootctl_esp() { echo "$F_ESP"; }
    _swapon() { if [ -n "$F_SWAP" ]; then echo "$F_SWAP"; fi; }
}

test_layout() {
    fake_layout btrfs '/dev/nvme0n1p2[/@]' 'root=x rootflags=subvol=@ rw' /boot 0
    snapshot_layout
    expect_eq test_layout_supported btrfs "$SNAP_MODE"
    expect_eq test_layout_subvol @ "$ROOT_SUBVOL"
    expect_eq test_layout_dev /dev/nvme0n1p2 "$ROOT_DEV"
    expect_eq test_layout_uuid ROOTUUID "$ROOT_UUID"
    expect_eq test_layout_espuuid ESPUUID "$ESP_UUID"

    fake_layout btrfs '/dev/x[/@]' 'rootflags=subvol=@,subvolid=256' /boot 0
    snapshot_layout; expect_eq test_layout_subvolid partial "$SNAP_MODE"
    expect_has test_layout_subvolid_reason "$SNAP_REASON" subvolid

    fake_layout btrfs '/dev/x[/@]' 'rootflags=subvol=@' /boot 0
    printf 'UUID=a / btrfs subvolid=256,subvol=/@ 0 0\n' > "$TMP/fstab"
    snapshot_layout; expect_eq test_layout_subvolid_fstab partial "$SNAP_MODE"

    fake_layout btrfs '/dev/mapper/root[/@]' 'rootflags=subvol=@' /boot 1
    snapshot_layout; expect_eq test_layout_crypt partial "$SNAP_MODE"

    fake_layout btrfs '/dev/x[/@]' 'rootflags=subvol=@' /efi 0
    snapshot_layout; expect_eq test_layout_esp_efi partial "$SNAP_MODE"

    fake_layout btrfs '/dev/x[/@/.snapshots/1/snapshot]' 'rootflags=subvol=@/.snapshots/1/snapshot' /boot 0
    snapshot_layout; expect_eq test_layout_nested partial "$SNAP_MODE"

    fake_layout btrfs '/dev/x' 'root=x' /boot 0
    snapshot_layout; expect_eq test_layout_toplevel partial "$SNAP_MODE"

    fake_layout btrfs '/dev/x[/@]' 'root=x rw' /boot 0
    snapshot_layout; expect_eq test_layout_no_rootflags partial "$SNAP_MODE"

    fake_layout btrfs '/dev/x[/@]' 'rootflags=subvol=@' /boot 0
    F_ESPUUID=$'\nESPUUID'   # otomatik bağlanan /boot: autofs + vfat
    snapshot_layout; expect_eq test_layout_automount_uuid ESPUUID "$ESP_UUID"
    expect_eq test_layout_automount_mode btrfs "$SNAP_MODE"

    fake_layout btrfs '/dev/x[/@]' 'rootflags=subvol=@' /boot 0
    F_TARGETS=$'/\n/home\n/var'
    snapshot_layout; expect_eq test_layout_separate_var partial "$SNAP_MODE"
    expect_has test_layout_separate_var_reason "$SNAP_REASON" /var

    fake_layout btrfs '/dev/x[/@]' 'rootflags=subvol=@' /boot 0
    F_SWAP='/swapfile file' F_SWAPTARGET=/
    snapshot_layout; expect_eq test_layout_swapfile partial "$SNAP_MODE"
    fake_layout btrfs '/dev/x[/@]' 'rootflags=subvol=@' /boot 0
    F_SWAP='/swap/swapfile file' F_SWAPTARGET=/swap
    snapshot_layout; expect_eq test_layout_swapfile_own_subvol btrfs "$SNAP_MODE"

    fake_layout btrfs '/dev/x[/@]' 'rootflags=subvol=@' /efi 0
    snapshot_layout; expect_eq test_layout_esp_path /efi "$ESP_PATH"
    expect_has test_restore_partial_efi "$(render_restore_partial TS /var/backups/fortnite-arch/TS)" '-C /mnt/efi'

    fake_layout ext4 '/dev/x' 'root=x' /boot 0
    snapshot_layout; expect_eq test_layout_ext4 partial "$SNAP_MODE"
    expect_has test_layout_ext4_reason "$SNAP_REASON" ext4
}

test_restore_text() {
    ROOT_SUBVOL=@ ROOT_UUID=ROOTUUID ESP_UUID=ESPUUID
    local t
    t=$(render_restore TS)
    expect_has test_restore_mv "$t" 'mv /mnt/@ /mnt/@.bozuk-TS'
    expect_has test_restore_snap "$t" 'btrfs subvolume snapshot /mnt/@fortnite-arch/TS/root /mnt/@'
    expect_has test_restore_sbctl "$t" 'var/lib/sbctl'
    expect_has test_restore_rootuuid "$t" 'UUID=ROOTUUID'
    expect_has test_restore_espuuid "$t" 'UUID=ESPUUID'
    expect_not test_restore_no_wipe "$t" '-delete'
    expect_has test_restore_untested "$t" 'TEST EDİLMEDİ'
}

# ---------------------------------------------------------------- fix

test_fix_nothing_to_do() {
    cmd_doctor() { FIXES=() MANUAL=(); }
    local out
    out=$(cmd_fix 2>&1)
    expect_has test_fix_nothing_to_do "$out" 'Yapılacak bir şey yok'
    unset -f cmd_doctor
    source "$ROOT/fortnite-arch.sh"; set +e
}

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do "$t"; done

echo
echo "$PASS geçti, $FAIL başarısız"
[ "$FAIL" -eq 0 ]
