#!/usr/bin/env bash
# fortnite-arch: Arch Linux'ta Fortnite için Easy Anti-Cheat Linux v2 kurulumu.
#
# Asıl işi CachyOS'un kendi eac-setup betiği yapar (Secure Boot anahtarları,
# imzalı kernel, açılış girdisi). Bu betik onun etrafında yalnızca şunları yapar:
#   1. sistemi kontrol eder (check),
#   2. CachyOS deposunu /etc/pacman.conf dosyasının SONUNA ekler,
#   3. NVIDIA DKMS sürücüsünü EAC kerneliyle uyumlu pakete geçirir,
#   4. eac-setup ve eac-status betiklerini CachyOS'un imzalı cachyos-settings
#      paketinden çıkarıp /usr/local/bin altına kurar (paketin geri kalanını,
#      yani CachyOS'un sistem ayarlarını kurmaz),
#   5. eac-setup'ı çalıştırır.
#
# Ayrıca: doctor (logları okuyup bilinen hataları bulur, hiçbir şey değiştirmez),
# snapshot (kökün Btrfs snapshot'ı ve /boot yedeği), fix (doctor'ın bulduklarını
# onay alarak düzeltir).
#
# Kullanım: ./fortnite-arch.sh check | doctor | snapshot | install | fix | boot | status | nvidia-fix | help

set -euo pipefail

VERSION=0.2.0

CACHY_KEY=882DCFE48E2051D48E2562ABF3B607488DB35A47
# shellcheck disable=SC2016  # $arch ve $repo pacman.conf içinde kalmalı
CACHY_SERVER='https://mirror.cachyos.org/repo/$arch/$repo'
CACHY_MARK='# fortnite-arch: CachyOS deposu (EAC kerneli için)'
PACMAN_CONF=${PACMAN_CONF:-/etc/pacman.conf}
OS_RELEASE=${OS_RELEASE:-/etc/os-release}
PACMAN_BACKUP=/etc/pacman.conf.bak-fortnite-arch
BIN_DIR=/usr/local/bin
EAC_LAUNCHER=/usr/local/share/applications/cachyos-eac-boot.desktop
EFI_GLOBAL=8be4df61-93ca-11d2-aa0d-00e098032b8c
NVIDIA_PM_CONF=/etc/modprobe.d/nvidia-no-runtime-pm.conf
EPIC_DIR=${EPIC_DIR:-$HOME/.local/share/com.epicgames.eglv2}
EPIC_APPIMAGE=$HOME/Applications/EpicGamesLauncher.AppImage
EPIC_DESKTOP=$HOME/.local/share/applications/epic-games-launcher.desktop
FORTNITE_INI_REL=compat/compatdata/Fortnite/pfx/drive_c/users/steamuser/AppData/Local/FortniteGame/Saved/Config/WindowsClient/GameUserSettings.ini
VKD3D_FIX=VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains
CMDLINE_FILE=${CMDLINE_FILE:-/proc/cmdline}
FSTAB=${FSTAB:-/etc/fstab}
SECURITY_DIR=${SECURITY_DIR:-/sys/kernel/security}
PCI_DIR=${PCI_DIR:-/sys/bus/pci/devices}
SNAP_DIR_NAME=@fortnite-arch
PARTIAL_BACKUP_DIR=/var/backups/fortnite-arch
RESTORE_COPY_NAME=fortnite-arch-GERI-YUKLE.txt
SELF=$(readlink -f "${BASH_SOURCE[0]}")

# doctor'ın doldurduğu durum (fix de okur)
FIXES=() MANUAL=() XID_ACTIVE=0 HAS_NVIDIA=0 GPU_COUNT=0

# Testlerde taklit edilebilsin diye dış komutlar bu sarmalayıcılardan çağrılır.
_journal()     { LC_ALL=C journalctl --no-pager "$@"; }
_uname_r()     { uname -r; }
_findmnt()     { findmnt "$@"; }
_lsblk()       { lsblk "$@"; }
_bootctl_esp() { bootctl --print-esp-path 2>/dev/null || echo '?'; }
_swapon()      { swapon --show=NAME,TYPE --noheadings --raw 2>/dev/null || true; }

if [ -t 1 ]; then
    C_OK=$'\e[32m' C_WARN=$'\e[33m' C_BAD=$'\e[31m' C_STEP=$'\e[1;36m' C_END=$'\e[0m'
else
    C_OK='' C_WARN='' C_BAD='' C_STEP='' C_END=''
fi

step() { echo; echo "${C_STEP}==> $*${C_END}"; }
ok()   { echo "    ${C_OK}[ TAMAM ]${C_END} $*"; }
warn() { echo "    ${C_WARN}[ UYARI ]${C_END} $*"; }
bad()  { echo "    ${C_BAD}[ HATA  ]${C_END} $*"; }
info() { echo "              $*"; }
die()  { echo "${C_BAD}Hata:${C_END} $*" >&2; exit 1; }

confirm() {
    local answer
    read -r -p "    $* [e/H] " answer
    [[ "$answer" == [eEyY]* ]]
}

# Varsayılanı "evet" olan soru
confirm_yes() {
    local answer
    read -r -p "    $* [E/h] " answer
    [[ -z "$answer" || "$answer" == [eEyY]* ]]
}

fmt_time() { date -d "@$1" '+%d.%m %H:%M'; }

as_root() {
    if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi
}

# Bir EFI değişkeninin değeri (ilk 4 bayt öznitelik, 5. bayt değer). Okunamazsa "?"
efivar_value() {
    local f=/sys/firmware/efi/efivars/$1-$EFI_GLOBAL
    if [ -r "$f" ]; then od -An -t u1 -j4 -N1 "$f" | tr -d ' '; else echo '?'; fi
}

has_cachyos_repo() {
    grep -qE '^[[:space:]]*\[cachyos\]' "$PACMAN_CONF"
}

installed() {
    pacman -Qq "$1" >/dev/null 2>&1
}

# Yüklü kernel paketleri (EAC kerneli hariç)
other_kernels() {
    local p
    for p in $(pacman -Qq 2>/dev/null); do
        case "$p" in
            linux | linux-zen | linux-lts | linux-hardened | linux-rt | linux-rt-lts) echo "$p" ;;
        esac
    done
}

# Not: pipefail açıkken "komut | grep -q" yanlış sonuç verebilir (grep erken
# çıkınca komut SIGPIPE alır; bootctl de /boot'u okuyamayınca hata döner).
# Bu yüzden çıktılar önce değişkene alınır.
boot_manager() {
    local status
    status=$(LC_ALL=C bootctl status 2>/dev/null || true)
    if grep -q 'Product: systemd-boot' <<< "$status"; then
        echo systemd-boot
    elif installed limine; then
        echo limine
    elif installed refind; then
        echo refind
    elif installed grub; then
        echo grub
    else
        echo bilinmiyor
    fi
}

# ---------------------------------------------------------------- check

check_system() {
    local fails=0 id sb sm bm esp kernels

    step "Sistem kontrol ediliyor (hiçbir şey değiştirilmez)"

    # shellcheck disable=SC1090
    id=$(. "$OS_RELEASE" && echo "${ID:-}")
    case "$id" in
        arch) ok "Arch Linux" ;;
        cachyos)
            bad "CachyOS kullanıyorsunuz, bu betiğe gerek yok. Doğrudan: sudo eac-setup"
            fails=$((fails + 1)) ;;
        *)
            bad "Bu betik yalnızca Arch Linux için yazıldı (bulunan: ${id:-bilinmiyor})"
            fails=$((fails + 1)) ;;
    esac

    if [ -d /sys/firmware/efi ]; then
        ok "UEFI ile açılmış"
    else
        bad "Sistem UEFI ile açılmamış (Legacy/CSM). EAC için UEFI şart."
        fails=$((fails + 1))
    fi

    if [ "$(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null)" = 2 ]; then
        ok "TPM 2.0 var"
    else
        bad "TPM 2.0 bulunamadı. BIOS'tan açın (AMD fTPM / Intel PTT)."
        fails=$((fails + 1))
    fi

    if compgen -G '/sys/firmware/acpi/tables/DMAR*' >/dev/null \
       || compgen -G '/sys/firmware/acpi/tables/IVRS*' >/dev/null; then
        ok "IOMMU BIOS'ta açık"
    else
        bad "IOMMU kapalı. BIOS'tan açın (AMD: IOMMU / AMD-Vi, Intel: VT-d)."
        fails=$((fails + 1))
    fi

    sb=$(efivar_value SecureBoot)
    sm=$(efivar_value SetupMode)
    if [ "$sb" = 1 ]; then
        ok "Secure Boot açık"
    elif [ "$sm" = 1 ]; then
        ok "Secure Boot Setup Mode'da (anahtar kaydına hazır)"
    else
        warn "Secure Boot kapalı ve Setup Mode'da değil."
        info "Daha önce sbctl ile anahtar kurmadıysanız BIOS'tan Setup Mode'a alın:"
        info "  systemctl reboot --firmware-setup"
    fi

    bm=$(boot_manager)
    esp=$(_bootctl_esp)
    case "$bm" in
        systemd-boot | refind)
            if [ "$esp" = /boot ]; then
                ok "Önyükleyici: $bm, EFI bölümü: /boot"
            else
                bad "$bm ile EFI bölümü /boot'a bağlı olmalı (şu an: $esp)."
                fails=$((fails + 1))
            fi ;;
        limine) ok "Önyükleyici: Limine" ;;
        grub) warn "Önyükleyici: GRUB. CachyOS'ta GRUB desteği deneysel." ;;
        *)
            bad "Desteklenen önyükleyici bulunamadı (systemd-boot, Limine, rEFInd, GRUB)."
            fails=$((fails + 1)) ;;
    esac

    if grep -q '\.snapshots' "$CMDLINE_FILE"; then
        bad "Sistem bir Btrfs anlık görüntüsünden açılmış. Önce normal sisteminizi açın."
        fails=$((fails + 1))
    fi

    if has_cachyos_repo; then
        ok "[cachyos] deposu pacman.conf'ta var"
    else
        info "[cachyos] deposu yok, install sırasında pacman.conf'un sonuna eklenecek."
    fi

    kernels=$(other_kernels | tr '\n' ' ')
    if installed nvidia-open-dkms; then
        warn "nvidia-open-dkms yüklü. EAC'nin NVIDIA paketiyle çakışıyor."
        info "install, onu nvidia-open ile değiştirecek (sizden onay alarak)."
        info "nvidia-open YALNIZCA 'linux' kerneli için sürücü içerir. Yüklü kerneller: ${kernels:-yok}"
        if ! installed linux; then
            warn "'linux' kerneli yüklü değil; nvidia-open onu da kuracak."
        fi
        if [ -n "$(other_kernels | grep -vx linux || true)" ]; then
            warn "linux-zen/lts gibi diğer kernellerde bundan sonra NVIDIA sürücüsü olmaz."
        fi
    elif installed nvidia-open; then
        ok "NVIDIA: nvidia-open (EAC için linux-cachyos-eac-nvidia-open eklenecek)"
        if [ -n "$(other_kernels | grep -vx linux || true)" ]; then
            warn "nvidia-open yalnızca 'linux' kerneli için. Diğer kernellerinizde NVIDIA sürücüsü yok."
        fi
    elif grep -q 'nvidia-580xx' <<< "$(pacman -Qq 2>/dev/null)"; then
        bad "NVIDIA 580xx sürücüsü (GTX 900/10 serisi) düz Arch'ta desteklenmiyor."
        info "AUR'daki nvidia-580xx-dkms, EAC paketiyle çakışıyor ve sürümleri uyuşmuyor;"
        info "kurulum normal kernellerinizdeki NVIDIA sürücüsünü silebilir."
        fails=$((fails + 1))
    elif installed nvidia || installed nvidia-dkms; then
        warn "Kapalı kaynak NVIDIA sürücüsü yüklü. eac-setup bunu tanımıyor;"
        info "EAC açılışında NVIDIA çalışmayabilir."
    fi

    local dkms_other=''
    if command -v dkms >/dev/null; then
        dkms_other=$(dkms status 2>/dev/null | grep -v -i nvidia || true)
    fi
    if [ -n "$dkms_other" ]; then
        warn "Başka DKMS modülleri var. EAC açılışında bunlar yüklenmez:"
        local line
        while IFS= read -r line; do info "$line"; done <<< "$dkms_other"
    fi

    if has_cachyos_repo; then
        local need have
        need=$(LC_ALL=C pacman -Si cachyos/systemd-boot-cachyos-signed 2>/dev/null \
               | sed -n 's/^Depends On *: .*systemd=\([^ ]*\).*/\1/p')
        have=$(pacman -Q systemd 2>/dev/null | awk '{print $2}')
        if [ -n "$need" ] && [ "$need" != "$have" ]; then
            warn "systemd-boot-cachyos-signed systemd $need istiyor, sizde $have var."
            info "CachyOS paketi güncelleyene kadar kurulum/güncelleme hata verebilir."
        fi
    fi

    if [ "$fails" -gt 0 ]; then
        echo
        bad "$fails sorun var. Önce [ HATA ] satırlarını düzeltin."
        return 1
    fi
}

cmd_check() {
    check_system || return 1
    echo
    ok "Kurulum için engel görünmüyor. Devam: ./fortnite-arch.sh install"
}

# ---------------------------------------------------------------- doctor

# Son 7 günün açılışları: "sıra boot-id" satırları
recent_boots() {
    local cutoff list
    cutoff=$(date -d '7 days ago' +%F)
    list=$(_journal --list-boots 2>/dev/null || true)
    awk -v c="$cutoff" '$1 ~ /^-?[0-9]+$/ && $8 >= c { print $1, $2 }' <<< "$list"
}

# Loglardan olay listesi: "ZAMAN TÜR PID EAC"
#   X: NVIDIA Xid 109 (yalnızca şu anki ve bir önceki açılış)
#   S: EAC servis oturumunun ilk satırı, E: "monitored game(s) exited",
#   N: "no active game". EAC=1: o açılış EAC kerneliyle yapılmış.
collect_events() {
    local idx id kver eac log xid
    while read -r idx id; do
        [ -n "$id" ] || continue
        kver=$(_journal -b "$id" -k -o cat --grep='^Linux version' 2>/dev/null || true)
        if [[ "$kver" == *cachyos-eac* ]]; then eac=1; else eac=0; fi
        log=$(_journal -b "$id" -t easyanticheat_eos -o short-unix 2>/dev/null || true)
        awk -v k="$eac" -v b="$idx" '
            match($0, /easyanticheat_eos\[[0-9]+\]/) {
                pid = b ":" substr($0, RSTART + 18, RLENGTH - 19)
                t = int($1)
                if (!(pid in seen)) { seen[pid] = 1; print t, "S", pid, k }
                if (/monitored game\(s\) exited/) print t, "E", pid, k
                if (/no active game/) print t, "N", pid, k
            }' <<< "$log"
        if [ "$idx" = 0 ] || [ "$idx" = -1 ]; then
            xid=$(_journal -b "$id" -k -o short-unix --grep='NVRM: Xid .*: 109,' 2>/dev/null || true)
            awk -v k="$eac" '/^[0-9]/ { print int($1), "X", "-", k }' <<< "$xid"
        fi
    done <<< "$(recent_boots)"
}

# Olayları yorumlar. Temiz oturum: başı ve sonu olan, arasında Xid olmayan oturum.
# Xid çözülmüş: son Xid'den sonra başlayan temiz bir oturum var.
# "no active game" çözülmüş: sonrasında EAC kernelinde biten bir oturum var.
analyze_events() {
    sort -n | awk '
        $2 == "X" { x[++nx] = $1 + 0; xl = $1 + 0 }
        $2 == "S" { if (!($3 in st)) st[$3] = $1 + 0 }
        $2 == "N" && $4 == 0 { nl = $1 + 0 }
        $2 == "E" {
            if ($3 in st) {
                clean = 1
                for (i = 1; i <= nx; i++) if (x[i] >= st[$3] && x[i] <= $1 + 0) clean = 0
                if (clean) cs[++nc] = st[$3]
            }
            if ($4 == 1) ee[++ne] = $1 + 0
        }
        END {
            xr = 0; if (xl != "") for (i = 1; i <= nc; i++) if (cs[i] > xl) xr = 1
            nr = 0; if (nl != "") for (i = 1; i <= ne; i++) if (ee[i] > nl) nr = 1
            printf "XID_LAST=%s XID_RESOLVED=%d NOGAME_LAST=%s NOGAME_RESOLVED=%d\n", xl, xr, nl, nr
        }'
}

# Fortnite görüntü modu: dx12 | dx11 | perf | unknown:<değer> | none
fortnite_rhi() {
    local f=$1 rhi fl
    if [ ! -r "$f" ]; then echo none; return 0; fi
    rhi=$(sed -n 's/^PreferredRHI=//p' "$f" | tr -d '\r' | tail -n1)
    fl=$(sed -n 's/^PreferredFeatureLevel=//p' "$f" | tr -d '\r' | tail -n1)
    if [ "$fl" = es31 ]; then echo perf
    elif [ "$rhi" = dx11 ]; then echo dx11
    elif [ "$rhi" = dx12 ] || { [ -z "$rhi" ] && [ "$fl" = sm6 ]; }; then echo dx12
    elif [ -n "$rhi" ]; then echo "unknown:$rhi"
    elif [ -n "$fl" ]; then echo "unknown:$fl"
    else echo none
    fi
}

latest_epic_log() {
    local f newest=''
    for f in "$EPIC_DIR"/logs/EpicGamesLauncher_*.log; do
        [ -f "$f" ] || continue
        if [ -z "$newest" ] || [ "$f" -nt "$newest" ]; then newest=$f; fi
    done
    echo "$newest"
}

# journalctl yetkisiz kullanıcıda da 0 döner; çıktı gelip gelmediğine bakılır.
journal_readable() {
    local out
    out=$(_journal -k -n1 -q 2>/dev/null || true)
    [ -n "$out" ]
}

detect_gpus() {
    local d class vendor name line
    HAS_NVIDIA=0 GPU_COUNT=0
    for d in "$PCI_DIR"/*; do
        [ -r "$d/class" ] || continue
        class=$(<"$d/class")
        [[ "$class" == 0x03* ]] || continue
        vendor=$(<"$d/vendor")
        case "$vendor" in
            0x10de) name=NVIDIA; HAS_NVIDIA=1 ;;
            0x1002) name=AMD ;;
            0x8086) name=Intel ;;
            *) name=$vendor ;;
        esac
        if command -v lspci >/dev/null; then
            line=$(lspci -s "${d##*/}" 2>/dev/null || true)
            if [ -n "$line" ]; then name=${line#*: }; fi
        fi
        GPU_COUNT=$((GPU_COUNT + 1))
        ok "Ekran kartı: $name"
    done
    if [ "$GPU_COUNT" -gt 1 ]; then info "Hibrit grafik (iki ekran kartı)."; fi
}

doctor_kernel() {
    local k
    k=$(_uname_r)
    if ! installed linux-cachyos-eac; then
        warn "EAC kerneli (linux-cachyos-eac) kurulu değil."
        info "Kurmak için: ./fortnite-arch.sh install"
        return 0
    fi
    if [[ "$k" == *cachyos-eac* ]]; then
        ok "EAC kerneliyle açılmış ($k)"
    else
        info "Şu an EAC kernelinde değilsiniz ($k). Günlük kullanımda bu normal."
        info "Oyun için: ./fortnite-arch.sh boot"
        FIXES+=(KERNEL)
    fi
}

doctor_lockdown() {
    [[ "$(_uname_r)" == *cachyos-eac* ]] || return 0
    local lockdown lsm
    lockdown=$(cat "$SECURITY_DIR/lockdown" 2>/dev/null || true)
    lsm=$(cat "$SECURITY_DIR/lsm" 2>/dev/null || true)
    if [[ "$lockdown" == *'[integrity]'* ]]; then
        ok "Kernel lockdown: integrity"
    else
        warn "Kernel lockdown integrity değil (${lockdown:-okunamadı}). Ayrıntı: ./fortnite-arch.sh status"
    fi
    if [[ ",$lsm," == *,bpf,* ]]; then
        ok "BPF LSM etkin"
    else
        warn "BPF LSM etkin değil (${lsm:-okunamadı}). Ayrıntı: ./fortnite-arch.sh status"
    fi
}

doctor_logs() {
    step "Loglar (son 7 gün; biraz sürebilir)"
    if ! journal_readable; then
        warn "Sistem logları okunamıyor; log kontrolleri atlandı."
        info "Kullanıcınızın wheel veya systemd-journal grubunda olması gerekir."
    else
        local res xl xr nl nr
        res=$(collect_events | analyze_events)
        read -r xl xr nl nr <<< "$res"
        xl=${xl#XID_LAST=} xr=${xr#XID_RESOLVED=} nl=${nl#NOGAME_LAST=} nr=${nr#NOGAME_RESOLVED=}

        if [ -z "$xl" ]; then
            if [ "$HAS_NVIDIA" = 1 ]; then ok "NVIDIA donması (Xid 109) görülmedi (son iki açılış)"; fi
        elif [ "$xr" = 1 ]; then
            ok "NVIDIA donması (Xid 109) en son $(fmt_time "$xl") tarihinde görüldü; sonraki oyun oturumlarında tekrarlamadı."
        else
            XID_ACTIVE=1
            warn "NVIDIA donması (Xid 109 CTX SWITCH TIMEOUT): en son $(fmt_time "$xl")"
            info "Kanıt: journalctl -k -b 0 | grep Xid"
            if [ -f "$NVIDIA_PM_CONF" ] && [ "$(stat -c %Y "$NVIDIA_PM_CONF")" -lt "$xl" ]; then
                info "Güç ayarı yazıldıktan sonra da görülmüş: tek başına yetmiyor."
            fi
            info "Çözüm: güç ayarı + başlatıcı kısayolu + oyunda DirectX 12 (aşağıda)."
        fi

        if [ -n "$nl" ]; then
            if [ "$nr" = 1 ]; then
                ok "Oyun EAC olmayan kernelde açılmaya çalışılmış ($(fmt_time "$nl")); sonra EAC kernelinde oynanmış."
            else
                warn "Oyun EAC kerneli olmadan açılmaya çalışılmış ($(fmt_time "$nl")): anti-cheat oyunu başlatmadı."
                info "Kanıt: journalctl -t easyanticheat_eos (\"no active game\")"
                info "Çözüm: ./fortnite-arch.sh boot ile EAC kerneline geçip oyunu öyle açın."
            fi
        fi
    fi

    local log content codes found=0
    log=$(latest_epic_log)
    if [ -z "$log" ]; then
        info "Epic Games Launcher logu bulunamadı ($EPIC_DIR/logs)."
        return 0
    fi
    content=$(<"$log")
    if grep -q 'PROTON_RUNTIME_MISSING' <<< "$content"; then
        found=1
        warn "Epic: Proton çalışma ortamı eksik (PROTON_RUNTIME_MISSING)"
        info "Kanıt: ${log##*/}"
        MANUAL+=("Epic Games Launcher'ın istediği Proton'u indirin (başlatıcı kendisi sorar).")
    fi
    if grep -q 'FORTNITE_LINUX_UNAVAILABLE' <<< "$content"; then
        found=1
        warn "Epic: Fortnite bu sistemde açılamaz dedi (FORTNITE_LINUX_UNAVAILABLE)"
        info "Kanıt: ${log##*/}"
        info "Genelde EAC kernelinde değilken veya EAC gereksinimleri eksikken çıkar."
        MANUAL+=("EAC kerneliyle açın (./fortnite-arch.sh boot) ve ./fortnite-arch.sh status ile kontrol edin.")
    fi
    codes=$(grep -o 'exit_code_hex=0x[0-9a-fA-F]*' <<< "$content" | sed 's/.*=//' | grep -vE '^0x0+$' || true)
    if [ -n "$codes" ]; then
        found=1
        warn "Oyun sıfırdan farklı bir kodla kapanmış: ${codes##*$'\n'} (${log##*/})"
    fi
    if [ "$found" = 0 ]; then ok "Son Epic logunda bilinen bir hata yok (${log##*/})"; fi
}

doctor_game() {
    step "Oyun ayarları"
    local rhi
    rhi=$(fortnite_rhi "$EPIC_DIR/$FORTNITE_INI_REL")
    case "$rhi" in
        dx12) ok "Görüntü modu: DirectX 12" ;;
        dx11)
            warn "Görüntü modu: DirectX 11"
            MANUAL+=("Oyun içinden görüntü modunu DirectX 12 yapın.") ;;
        perf)
            warn "Görüntü modu Performans (DX11) olabilir. NVIDIA'da donmaya yol açtı."
            MANUAL+=("Oyun içinden görüntü modunu DirectX 12 yapın.") ;;
        unknown:*) info "Görüntü modu tanınmadı: ${rhi#unknown:}" ;;
        *) info "Fortnite ayar dosyası bulunamadı veya görüntü modu henüz yazılmamış." ;;
    esac

    [ "$HAS_NVIDIA" = 1 ] || return 0
    local desktop=''
    if [ -f "$EPIC_DESKTOP" ]; then desktop=$(<"$EPIC_DESKTOP"); fi

    if [ -f "$NVIDIA_PM_CONF" ]; then
        ok "NVIDIA güç yönetimi kapalı ($NVIDIA_PM_CONF)"
    elif [ "$XID_ACTIVE" = 1 ]; then
        warn "NVIDIA güç yönetimi açık; donmaya katkı yapıyor olabilir."
        FIXES+=(NVIDIA_PM)
    else
        info "NVIDIA güç yönetimi açık. Oyun donarsa: ./fortnite-arch.sh nvidia-fix"
    fi

    if [[ "$desktop" == *"$VKD3D_FIX"* ]]; then
        ok "Epic kısayolunda $VKD3D_FIX var"
    elif [ "$XID_ACTIVE" = 1 ]; then
        warn "Epic kısayolunda $VKD3D_FIX yok."
        FIXES+=(LAUNCHER_VKD3D)
    else
        info "Epic kısayolunda VKD3D ayarı yok. Oyun donarsa: ./fortnite-arch.sh nvidia-fix"
    fi
}

print_manual() {
    local m
    if [ "${#MANUAL[@]}" -gt 0 ]; then
        echo
        warn "Elle yapılacaklar:"
        for m in "${MANUAL[@]}"; do info "- $m"; done
    fi
}

cmd_doctor() {
    FIXES=() MANUAL=() XID_ACTIVE=0 HAS_NVIDIA=0
    local rc=0
    check_system || rc=1

    step "Donanım ve kernel"
    detect_gpus
    doctor_kernel
    doctor_lockdown

    doctor_logs
    doctor_game

    step "Özet"
    if [ "${#FIXES[@]}" -gt 0 ]; then
        info "Otomatik düzeltilebilecekler: ${FIXES[*]}"
        info "Uygulamak için (her biri ayrıca sorulur): ./fortnite-arch.sh fix"
    fi
    print_manual
    if [ "${#FIXES[@]}" -eq 0 ] && [ "${#MANUAL[@]}" -eq 0 ] && [ "$rc" = 0 ]; then
        ok "Bilinen bir sorun görünmüyor."
    fi
    return "$rc"
}

# ---------------------------------------------------------------- snapshot

# Kökün düzenini inceler. Yalnızca geri yükleme talimatını güvenle yazabildiğimiz
# basit düzende SNAP_MODE=btrfs olur; aksi hâlde partial ve SNAP_REASON dolar.
snapshot_layout() {
    SNAP_MODE=partial SNAP_REASON='' ROOT_DEV='' ROOT_SUBVOL='' ROOT_UUID='' ESP_UUID='' ESP_PATH=/boot
    local fstype src sub cmdline fsopts types esp targets p name type

    esp=$(_bootctl_esp)
    if [[ "$esp" == /* ]]; then ESP_PATH=$esp; fi
    read -r fstype src <<< "$(_findmnt -no FSTYPE,SOURCE / 2>/dev/null || true)"
    ROOT_UUID=$(_findmnt -no UUID / 2>/dev/null | tail -n1 || true)
    # Otomatik bağlanan /boot'ta findmnt iki satır verir (autofs + vfat): vfat olanı al
    ESP_UUID=$(_findmnt -no UUID -t vfat "$ESP_PATH" 2>/dev/null | tail -n1 || true)

    if [ "$fstype" != btrfs ]; then
        SNAP_REASON="kök dosya sistemi ${fstype:-bilinmiyor} (Btrfs değil)"; return 0
    fi
    ROOT_DEV=${src%%\[*}
    sub=''
    if [[ "$src" == *\[*\] ]]; then sub=${src#*\[}; sub=${sub%\]}; sub=${sub#/}; fi
    if [ -z "$sub" ]; then
        SNAP_REASON="kök Btrfs'in üst düzeyinde, adlı bir alt birimde değil"; return 0
    fi
    if [[ "$sub" == */* ]]; then
        SNAP_REASON="kök alt birimi ($sub) üst düzeyin hemen altında değil"; return 0
    fi

    cmdline=$(<"$CMDLINE_FILE")
    if [[ "$cmdline" == *subvolid=* ]]; then
        SNAP_REASON="kernel komut satırında subvolid= var"; return 0
    fi
    if [[ "$cmdline" != *rootflags=*subvol=* ]]; then
        SNAP_REASON="kernel komut satırında rootflags=subvol= yok"; return 0
    fi
    fsopts=$(awk '$1 !~ /^#/ && $2 == "/" { print $4 }' "$FSTAB" 2>/dev/null || true)
    if [[ "$fsopts" == *subvolid=* ]]; then
        SNAP_REASON="/etc/fstab içinde kök için subvolid= var"; return 0
    fi
    types=$(_lsblk -sno TYPE "$ROOT_DEV" 2>/dev/null || true)
    if [[ "$types" == *crypt* ]]; then
        SNAP_REASON="kök diski şifreli (LUKS)"; return 0
    fi
    if [ "$esp" != /boot ]; then
        SNAP_REASON="EFI bölümü /boot'a bağlı değil ($esp)"; return 0
    fi
    # Bunlar ayrı bağlıysa geri yükleme pacman veritabanını ve paket dosyalarını
    # birbirinden ayırır (paketler kurulu görünür ama dosyaları olmaz).
    targets=$(_findmnt -rno TARGET 2>/dev/null || true)
    targets+=$'\n'$(awk '$1 !~ /^#/ { print $2 }' "$FSTAB" 2>/dev/null || true)
    for p in /usr /etc /var /var/lib /var/lib/pacman; do
        if grep -qxF "$p" <<< "$targets"; then
            SNAP_REASON="$p ayrı bağlanmış; kökle birlikte geri yüklenemez"; return 0
        fi
    done
    # Btrfs, içinde etkin swap dosyası olan bir alt birimin snapshot'ını almaz.
    while read -r name type; do
        [ "$type" = file ] || continue
        if [ "$(_findmnt -no TARGET -T "$name" 2>/dev/null || true)" = / ]; then
            SNAP_REASON="kökte etkin bir swap dosyası var ($name)"; return 0
        fi
    done <<< "$(_swapon)"
    if [ -z "$ROOT_UUID" ] || [ -z "$ESP_UUID" ]; then
        SNAP_REASON="disk UUID'leri okunamadı"; return 0
    fi
    ROOT_SUBVOL=$sub
    SNAP_MODE=btrfs
}

render_restore() {
    local ts=$1 s=$ROOT_SUBVOL
    cat <<EOF
fortnite-arch geri yükleme talimatı (snapshot: $ts)
BU TALİMAT TEST EDİLMEDİ. Emin değilseniz önce birine danışın.

Sistem açılmazsa Arch Linux kurulum USB'siyle açın ve sırayla çalıştırın:

mount -o subvolid=5 UUID=$ROOT_UUID /mnt
mv /mnt/$s /mnt/$s.bozuk-$ts
btrfs subvolume snapshot /mnt/$SNAP_DIR_NAME/$ts/root /mnt/$s
# Secure Boot imza anahtarları BIOS'takilerle eşleşsin diye yeni sisteme taşınır:
if [ -d /mnt/$s.bozuk-$ts/var/lib/sbctl ]; then rm -rf /mnt/$s/var/lib/sbctl; cp -a /mnt/$s.bozuk-$ts/var/lib/sbctl /mnt/$s/var/lib/sbctl; fi
mount UUID=$ESP_UUID /mnt/$s/boot
bsdtar -xf /mnt/$SNAP_DIR_NAME/$ts/boot.tar -C /mnt/$s/boot
umount -R /mnt
reboot

Notlar:
- EFI bölümü silinmez; yedekteki dosyalar üzerine yazılır. Sonradan eklenen dosyalar
  (ör. vmlinuz-linux-cachyos-eac, loader/entries/cachyos-eac.conf) kalır; zararsızdır.
- Windows dosyalarına (EFI/Microsoft) dokunulmaz, yedekte de yoktur.
- BIOS'taki Secure Boot anahtarları bu yedekte değildir. Açılışta Secure Boot hatası
  alırsanız BIOS'tan Secure Boot'u kapatın.
- Ev klasörü ($s dışındaki alt birimler, ör. @home) bu snapshot'a girmez, değişmez.
- $s içindeki iç içe alt birimler (varsa) $s.bozuk-$ts içinde kalır.
- Her şey yolundaysa eski sistemi silebilirsiniz:
  btrfs subvolume delete /mnt/$s.bozuk-$ts
EOF
}

render_restore_partial() {
    local ts=$1 dir=$2 uuid=${ESP_UUID:-BOLUM-UUID}
    cat <<EOF
fortnite-arch geri yükleme talimatı (yedek: $ts)
BU TALİMAT TEST EDİLMEDİ.

Kök dosya sisteminin snapshot'ı ALINAMADI: $SNAP_REASON
Bu yedekte yalnızca şunlar var:
  $dir/boot.tar      ($ESP_PATH içeriği, EFI/Microsoft hariç)
  $dir/paketler.txt  (pacman -Q çıktısı)

$ESP_PATH'yi geri yüklemek için (kurulum USB'sinden, kök diskinizi /mnt'ye bağladıktan sonra):
mount UUID=$uuid /mnt$ESP_PATH   # BOLUM-UUID yazıyorsa: lsblk -f ile bulun
bsdtar -xf /mnt$dir/boot.tar -C /mnt$ESP_PATH

Paketleri eski sürümlerine döndürmek için paketler.txt'yi ve /var/cache/pacman/pkg
içindeki eski paketleri kullanabilirsiniz (pacman -U).
BIOS'taki Secure Boot anahtarları bu yedekte değildir.
EOF
}

cmd_snapshot() {
    local ts dir mnt='' boot_size free text rc=0
    ts=$(date +%Y-%m-%d_%H-%M-%S)

    step "Geri dönüş noktası (snapshot)"
    snapshot_layout

    boot_size=$(as_root du -sb "$ESP_PATH" | awk '{ print $1 }')
    free=$(df --output=avail -B1 / | tail -n1 | tr -d ' ')
    if [ "$free" -lt $((boot_size * 2)) ]; then
        die "Yeterli boş yer yok (gereken: $((boot_size * 2 / 1048576)) MB)."
    fi

    if [ "$SNAP_MODE" = btrfs ]; then
        mnt=$(mktemp -d)
        # shellcheck disable=SC2064  # mnt şimdi genişlesin
        trap "as_root umount '$mnt' 2>/dev/null || true; rmdir '$mnt' 2>/dev/null || true" EXIT
        as_root mount -o subvolid=5 "$ROOT_DEV" "$mnt"
        [ -d "$mnt/$ROOT_SUBVOL" ] || die "Alt birim bulunamadı: $ROOT_SUBVOL"
        dir=$mnt/$SNAP_DIR_NAME/$ts
        as_root mkdir -p "$dir"
        as_root btrfs subvolume snapshot -r "$mnt/$ROOT_SUBVOL" "$dir/root" >/dev/null
        ok "Kökün salt okunur snapshot'ı alındı: $SNAP_DIR_NAME/$ts/root"
        text=$(render_restore "$ts")
    else
        warn "Kökün snapshot'ı alınamıyor: $SNAP_REASON"
        info "Yalnızca $ESP_PATH yedeği ve paket listesi alınacak."
        dir=$PARTIAL_BACKUP_DIR/$ts
        as_root mkdir -p "$dir"
        text=$(render_restore_partial "$ts" "$dir")
        rc=3
    fi

    as_root bsdtar -cf "$dir/boot.tar" --exclude './EFI/Microsoft' -C "$ESP_PATH" .
    ok "$ESP_PATH yedeklendi (EFI/Microsoft hariç)"
    pacman -Q | as_root tee "$dir/paketler.txt" >/dev/null
    printf '%s\n' "$text" | as_root tee "$dir/GERI-YUKLE.txt" >/dev/null
    local copy=''
    if [ -n "$ESP_UUID" ]; then
        copy=$ESP_PATH/$RESTORE_COPY_NAME
        printf '%s\n' "$text" | as_root tee "$copy" >/dev/null
    fi
    ok "Paket listesi ve geri yükleme talimatı yazıldı"

    echo
    echo "------------------------------------------------------------------------"
    printf '%s\n' "$text"
    echo "------------------------------------------------------------------------"
    echo
    warn "Bu talimatın fotoğrafını çekin veya bir USB'ye kaydedin."
    info "Sistem açılmazsa diskteki kopyasına ulaşmak zor olur."
    if [ -n "$copy" ]; then info "Bir kopyası EFI bölümünde de var: $copy"; fi

    if [ -n "$mnt" ]; then
        echo
        info "Mevcut snapshot'lar:"
        local s list
        list=$(as_root ls "$mnt/$SNAP_DIR_NAME")
        while IFS= read -r s; do info "  $s"; done <<< "$list"
        info "Bir snapshot'ı silmek için (dikkat, geri alınamaz):"
        info "  sudo mount -o subvolid=5 UUID=$ROOT_UUID /mnt"
        info "  sudo btrfs subvolume delete /mnt/$SNAP_DIR_NAME/<zaman>/root"
        info "  sudo rm -r /mnt/$SNAP_DIR_NAME/<zaman> && sudo umount /mnt"
    fi
    return "$rc"
}

# ---------------------------------------------------------------- install

add_cachyos_repo() {
    step "CachyOS deposu"

    if pacman-key --list-keys "$CACHY_KEY" >/dev/null 2>&1; then
        ok "CachyOS imza anahtarı zaten tanıtılmış"
    else
        info "CachyOS imza anahtarı içe aktarılıyor ($CACHY_KEY)"
        as_root pacman-key --recv-keys "$CACHY_KEY" --keyserver hkps://keyserver.ubuntu.com
        as_root pacman-key --lsign-key "$CACHY_KEY"
    fi

    if has_cachyos_repo; then
        ok "[cachyos] zaten pacman.conf'ta"
    else
        as_root cp "$PACMAN_CONF" "$PACMAN_BACKUP"
        printf '\n%s\n[cachyos]\nServer = %s\n' "$CACHY_MARK" "$CACHY_SERVER" \
            | as_root tee -a "$PACMAN_CONF" >/dev/null
        ok "[cachyos] pacman.conf'un sonuna eklendi (yedek: $PACMAN_BACKUP)"
        info "En sonda olduğu için Arch paketleri öncelikli kalır."
    fi

    info "Sistem güncelleniyor (yarım güncelleme olmasın diye -Syu):"
    as_root pacman -Syu
}

prepare_nvidia() {
    installed nvidia-open-dkms || return 0

    step "NVIDIA sürücüsü"
    info "nvidia-open-dkms, EAC kernelinin NVIDIA paketiyle çakışıyor. Yerine nvidia-open"
    info "kurulacak. nvidia-open YALNIZCA 'linux' kerneli için sürücü içerir; linux-zen,"
    info "linux-lts gibi kernellerle açarsanız NVIDIA kartı çalışmaz."
    if ! installed linux; then
        info "'linux' kerneli yüklü değil, nvidia-open onu da kuracak."
    fi
    confirm "nvidia-open-dkms kaldırılıp nvidia-open kurulsun mu?" \
        || die "İptal edildi. NVIDIA değişmeden EAC kurulumu tamamlanamaz."
    as_root pacman -S --needed --ask 4 extra/nvidia-open
}

# eac-setup ve eac-status'u imzalı cachyos-settings paketinden çıkarır.
# Kök yetkisi gerektirmez; dosyaları $1 klasörüne bırakır.
fetch_eac_tools() {
    local dir=$1 url file out

    url=$(pacman -Sp cachyos/cachyos-settings 2>/dev/null | tail -n1)
    [[ "$url" == https://* ]] || die "cachyos-settings paketinin adresi bulunamadı. [cachyos] deposu ekli mi?"
    file=$dir/$(basename "$url")

    curl -fsSL -o "$file" "$url" || die "İndirilemedi: $url"
    curl -fsSL -o "$file.sig" "$url.sig" || die "İmza indirilemedi: $url.sig"

    # LC_ALL=C: Türkçe sistemde gpg "Good signature" yerine "İyi imza" yazar
    out=$(LC_ALL=C pacman-key --verify "$file.sig" "$file" 2>&1) || die "İmza doğrulanamadı:
$out"
    if ! grep -q 'Good signature' <<< "$out" || ! grep -q "$CACHY_KEY" <<< "$out"; then
        die "Paket CachyOS anahtarıyla imzalanmamış:
$out"
    fi

    bsdtar -xf "$file" -C "$dir" usr/bin/eac-setup usr/bin/eac-status
    basename "$url" | sed 's/\.pkg\.tar\.zst$//'
}

install_eac_tools() {
    local tmp pkg

    step "eac-setup ve eac-status (CachyOS'un imzalı paketinden)"
    tmp=$(mktemp -d)
    # shellcheck disable=SC2064  # tmp şimdi genişlesin
    trap "rm -rf '$tmp'" EXIT

    pkg=$(fetch_eac_tools "$tmp")
    ok "İmza doğrulandı: $pkg"
    as_root install -Dm755 "$tmp/usr/bin/eac-setup" "$BIN_DIR/eac-setup"
    as_root install -Dm755 "$tmp/usr/bin/eac-status" "$BIN_DIR/eac-status"
    ok "Kuruldu: $BIN_DIR/eac-setup, $BIN_DIR/eac-status"
}

# eac-setup menü kısayolunu /usr/bin/eac-setup'a yazıyor; bizde /usr/local/bin'de.
fix_launcher() {
    if [ -f "$EAC_LAUNCHER" ] && grep -q '/usr/bin/eac-setup' "$EAC_LAUNCHER"; then
        as_root sed -i "s|/usr/bin/eac-setup|$BIN_DIR/eac-setup|g" "$EAC_LAUNCHER"
    fi
}

# snapshot ayrı bir süreçte çalışır: "||" içinde çağrılan fonksiyonlarda bash
# set -e'yi yok sayar, bu da yarım kalan bir adımın fark edilmemesi demek.
take_snapshot_or_ask() {
    local rc=0
    bash "$SELF" snapshot || rc=$?
    case "$rc" in
        0) ;;
        3) confirm "Kökün snapshot'ı alınamadı (yalnızca /boot yedeklendi). Yine de devam edilsin mi?" \
               || die "İptal edildi." ;;
        *) confirm "Snapshot alınamadı. Snapshot OLMADAN devam edilsin mi?" || die "İptal edildi." ;;
    esac
}

cmd_install() {
    cmd_check || die "Kontroller geçmedi, kurulum yapılmadı."

    step "Başlamadan önce"
    info "Bu işlem kernel, önyükleyici ve Secure Boot anahtarlarını değiştirir."
    info " - Önemli dosyalarınızın yedeğini alın, elinizde bir Arch kurulum USB'si olsun."
    info " - Windows + BitLocker kullanıyorsanız kurtarma anahtarınızı hazır edin."
    info " - Bu betik olduğu gibi sunulur; olası riskleri kabul etmiş olursunuz."
    confirm "Yedeğimi aldım, riskleri kabul ediyorum. Devam edilsin mi?" || die "İptal edildi."

    take_snapshot_or_ask

    add_cachyos_repo
    prepare_nvidia
    install_eac_tools

    step "CachyOS eac-setup çalıştırılıyor"
    info "Bundan sonraki soruları CachyOS'un betiği soruyor."
    as_root env "PATH=$BIN_DIR:/usr/bin" "$BIN_DIR/eac-setup"
    fix_launcher

    step "Bitti"
    info "Secure Boot kapalıysa BIOS'tan açın:   systemctl reboot --firmware-setup"
    info "Oyun için EAC ile yeniden başlatın:    ./fortnite-arch.sh boot"
    info "EAC açılışında kontrol:                ./fortnite-arch.sh status"
    info "NVIDIA'lı dizüstünde oyun donarsa:     ./fortnite-arch.sh nvidia-fix"
}

# ---------------------------------------------------------------- boot / status

require_tools() {
    [ -x "$BIN_DIR/eac-setup" ] || die "eac-setup kurulu değil. Önce: ./fortnite-arch.sh install"
}

cmd_boot() {
    require_tools
    as_root env "PATH=$BIN_DIR:/usr/bin" "$BIN_DIR/eac-setup" boot
}

cmd_status() {
    require_tools
    as_root "$BIN_DIR/eac-status"
}

# ---------------------------------------------------------------- nvidia-fix

fix_nvidia_pm() {
    echo
    info "NVIDIA çalışma zamanı güç yönetimini kapatmak."
    info "Harici kart hiç uyumaz, pilde daha çok harcar."
    if [ -f "$NVIDIA_PM_CONF" ]; then
        ok "Zaten ayarlı: $NVIDIA_PM_CONF"
    elif confirm "Uygulansın mı?"; then
        echo 'options nvidia NVreg_DynamicPowerManagement=0x00' \
            | as_root tee "$NVIDIA_PM_CONF" >/dev/null
        as_root mkinitcpio -P
        ok "Yazıldı: $NVIDIA_PM_CONF (yeniden başlatınca geçerli)"
    fi
}

fix_launcher_vkd3d() {
    local appimage=$EPIC_APPIMAGE
    echo
    info "Epic Games Launcher'ı VK_NV_raw_access_chains kapalı açan menü kısayolu."
    if [ ! -f "$appimage" ]; then
        read -r -p "    AppImage dosyasının yolu: " appimage
        [ -f "$appimage" ] || die "Dosya bulunamadı: $appimage"
    fi
    if confirm "$EPIC_DESKTOP yazılsın mı?"; then
        mkdir -p "$(dirname "$EPIC_DESKTOP")"
        cat > "$EPIC_DESKTOP" <<EOF
[Desktop Entry]
Type=Application
Name=Epic Games Launcher
Exec=env APPIMAGE_EXTRACT_AND_RUN=1 $VKD3D_FIX "$appimage"
Terminal=false
Categories=Game;
EOF
        ok "Yazıldı: $EPIC_DESKTOP"
    fi
}

cmd_nvidia_fix() {
    step "NVIDIA'lı dizüstüler için donma ayarları"
    info "Oyun içinden görüntü modunu da DirectX 12 yapın (bunu betik yapamaz)."
    fix_nvidia_pm
    fix_launcher_vkd3d
}

# ---------------------------------------------------------------- fix

has_fix() {
    local f
    for f in "${FIXES[@]}"; do [ "$f" = "$1" ] && return 0; done
    return 1
}

cmd_fix() {
    cmd_doctor || true

    step "Düzeltmeler"
    if [ "${#FIXES[@]}" -eq 0 ]; then
        ok "Yapılacak bir şey yok (otomatik düzeltilebilecek bir sorun bulunmadı)."
        return 0
    fi

    if has_fix NVIDIA_PM && confirm_yes "Sistem dosyası değişecek. Önce snapshot alınsın mı?"; then
        take_snapshot_or_ask
    fi
    if has_fix NVIDIA_PM; then fix_nvidia_pm; fi
    if has_fix LAUNCHER_VKD3D; then fix_launcher_vkd3d; fi
    print_manual
    if has_fix KERNEL; then
        echo
        if confirm "EAC kerneliyle şimdi yeniden başlatılsın mı?"; then cmd_boot; fi
    fi
}

# ---------------------------------------------------------------- main

cmd_help() {
    cat <<EOF
fortnite-arch $VERSION: Arch Linux'ta Fortnite için Easy Anti-Cheat Linux v2

Kullanım: ./fortnite-arch.sh KOMUT

  check       Sistemi kontrol eder, hiçbir şey değiştirmez
  doctor      Sistemi, logları ve oyun ayarlarını inceleyip bilinen hataları
              açıklar; hiçbir şey değiştirmez
  snapshot    Kökün Btrfs snapshot'ını alır, /boot'u yedekler, geri yükleme
              talimatı yazar
  install     Önce snapshot alır, CachyOS deposunu ekler, eac-setup ile EAC
              kernelini kurar
  fix         doctor'ın bulduklarını tek tek, onay alarak düzeltir
  boot        Bir sonraki açılışı EAC ile yapar ve hemen yeniden başlatır
  status      EAC açılışında gereksinimleri kontrol eder (eac-status)
  nvidia-fix  NVIDIA'lı dizüstülerde oyun donmasına karşı isteğe bağlı ayarlar
  help        Bu yardım

sudo olmadan çalıştırın; gerektiğinde parola sorulur.
EOF
}

main() {
    if [ "$(id -u)" -eq 0 ]; then
        die "Betiği sudo olmadan çalıştırın; gerektiğinde parola sorulur."
    fi
    case "${1:-help}" in
        check) cmd_check ;;
        doctor) cmd_doctor ;;
        snapshot) cmd_snapshot ;;
        install) cmd_install ;;
        fix) cmd_fix ;;
        boot) cmd_boot ;;
        status) cmd_status ;;
        nvidia-fix) cmd_nvidia_fix ;;
        help | -h | --help) cmd_help ;;
        *) cmd_help; exit 1 ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
