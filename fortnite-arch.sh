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
# Kullanım: ./fortnite-arch.sh check | install | boot | status | nvidia-fix | help

set -euo pipefail

VERSION=0.1.0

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

cmd_check() {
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
    esp=$(bootctl --print-esp-path 2>/dev/null || echo '?')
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

    if grep -q '\.snapshots' /proc/cmdline; then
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

    echo
    if [ "$fails" -gt 0 ]; then
        bad "$fails sorun var. Önce [ HATA ] satırlarını düzeltin."
        return 1
    fi
    ok "Kurulum için engel görünmüyor. Devam: ./fortnite-arch.sh install"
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

cmd_install() {
    cmd_check || die "Kontroller geçmedi, kurulum yapılmadı."

    step "Başlamadan önce"
    info "Bu işlem kernel, önyükleyici ve Secure Boot anahtarlarını değiştirir."
    info " - Önemli dosyalarınızın yedeğini alın, elinizde bir Arch kurulum USB'si olsun."
    info " - Windows + BitLocker kullanıyorsanız kurtarma anahtarınızı hazır edin."
    info " - Bu betik olduğu gibi sunulur; olası riskleri kabul etmiş olursunuz."
    confirm "Yedeğimi aldım, riskleri kabul ediyorum. Devam edilsin mi?" || die "İptal edildi."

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

cmd_nvidia_fix() {
    local appimage=$HOME/Applications/EpicGamesLauncher.AppImage
    local desktop=$HOME/.local/share/applications/epic-games-launcher.desktop

    step "NVIDIA'lı dizüstüler için donma ayarları"
    info "Oyun içinden görüntü modunu da DirectX 12 yapın (bunu betik yapamaz)."

    echo
    info "1) NVIDIA çalışma zamanı güç yönetimini kapatmak."
    info "   Harici kart hiç uyumaz, pilde daha çok harcar."
    if [ -f "$NVIDIA_PM_CONF" ]; then
        ok "Zaten ayarlı: $NVIDIA_PM_CONF"
    elif confirm "Uygulansın mı?"; then
        echo 'options nvidia NVreg_DynamicPowerManagement=0x00' \
            | as_root tee "$NVIDIA_PM_CONF" >/dev/null
        as_root mkinitcpio -P
        ok "Yazıldı: $NVIDIA_PM_CONF (yeniden başlatınca geçerli)"
    fi

    echo
    info "2) Epic Games Launcher'ı VK_NV_raw_access_chains kapalı açan menü kısayolu."
    if [ ! -f "$appimage" ]; then
        read -r -p "    AppImage dosyasının yolu: " appimage
        [ -f "$appimage" ] || die "Dosya bulunamadı: $appimage"
    fi
    if confirm "$desktop yazılsın mı?"; then
        mkdir -p "$(dirname "$desktop")"
        cat > "$desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Epic Games Launcher
Exec=env APPIMAGE_EXTRACT_AND_RUN=1 VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains "$appimage"
Terminal=false
Categories=Game;
EOF
        ok "Yazıldı: $desktop"
    fi
}

# ---------------------------------------------------------------- main

cmd_help() {
    cat <<EOF
fortnite-arch $VERSION: Arch Linux'ta Fortnite için Easy Anti-Cheat Linux v2

Kullanım: ./fortnite-arch.sh KOMUT

  check       Sistemi kontrol eder, hiçbir şey değiştirmez
  install     CachyOS deposunu ekler, eac-setup ile EAC kernelini kurar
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
        install) cmd_install ;;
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
