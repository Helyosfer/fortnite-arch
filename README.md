# fortnite-arch

[![shellcheck](https://github.com/Helyosfer/fortnite-arch/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/Helyosfer/fortnite-arch/actions/workflows/shellcheck.yml)

**Arch Linux'ta, CachyOS'a geçmeden Fortnite oynamak için Easy Anti-Cheat Linux v2 kurulumu.**

Fortnite artık Linux'ta resmî olarak çalışıyor. Ama anti-cheat (Easy Anti-Cheat Linux v2), oyunu ancak bilgisayarın açılış zincirine güvenebiliyorsa başlatıyor. Arch Linux'ta oyunu açmaya çalışınca şu hatayı alıyorsunuz:

```
Fortnite unavailable on Linux: this machine does not meet Easy Anti-Cheat's requirements
```

Bu repo, CachyOS'un bu iş için yayınladığı imzalı kerneli ve kurulum aracını **düz Arch Linux'ta** kullanmanızı sağlıyor. Günlük sisteminize dokunmuyor: EAC kerneli ayrı bir açılış seçeneği olarak ekleniyor. Oyun oynayacağınız zaman onunla açıyorsunuz, işiniz bitince normal sisteminize dönüyorsunuz.

> [!WARNING]
> Bu işlem kernel, önyükleyici ve Secure Boot anahtarlarını değiştirir. Yanlış giden bir adım sistemin açılmamasına yol açabilir. **Başlamadan önce yedek alın** ve elinizde bir Arch kurulum USB'si bulunsun. Betik olduğu gibi sunulur; kullanarak olası riskleri kabul etmiş olursunuz.

## İçindekiler

- [Anti-cheat ne istiyor?](#anti-cheat-ne-istiyor)
- [Bu betik ne yapıyor?](#bu-betik-ne-yapıyor)
- [Gereksinimler](#gereksinimler)
- [Kurulum](#kurulum)
- [Günlük kullanım](#günlük-kullanım)
- [Sorunları bulmak: doctor ve fix](#sorunları-bulmak-doctor-ve-fix)
- [Snapshot ve geri yükleme](#snapshot-ve-geri-yükleme)
- [Epic Games Launcher](#epic-games-launcher)
- [NVIDIA'lı dizüstülerde oyun donuyorsa](#nvidialı-dizüstülerde-oyun-donuyorsa)
- [Bilinen kısıtlar](#bilinen-kısıtlar)
- [Sorun giderme](#sorun-giderme)
- [Kaldırmak](#kaldırmak)
- [Projenin durumu](#projenin-durumu)
- [Kaynaklar](#kaynaklar)

## Anti-cheat ne istiyor?

Easy Anti-Cheat, Linux'ta kendi sürücüsünü yüklemek yerine bilgisayarın açılışından beri kimsenin kernele müdahale etmediğini görmek istiyor. Kontrol ettikleri:

| Gereksinim | Neden |
|---|---|
| **Secure Boot** açık, kernel Epic'in tanıdığı bir anahtarla imzalı | Açılışta yalnızca güvenilir yazılım çalışsın |
| **TPM 2.0** | Açılışta neyin, hangi anahtarla doğrulandığının kaydı |
| **Lockdown** kipi, yalnızca imzalı modüller | Root kullanıcısı bile çalışan kerneli değiştiremesin |
| **IOMMU** açık | Belleğe doğrudan erişen hile kartlarına (DMA) karşı |
| **kexec** kapalı, BPF LSM etkin | Secure Boot'un atlatılmasına karşı |

Arch'ın kendi kernelleri (`linux`, `linux-zen`, `linux-lts`) Epic'in tanıdığı bir anahtarla imzalı olmadığı için bu kontrolü geçemiyor. CachyOS'un `linux-cachyos-eac` kerneli geçiyor.

## Bu betik ne yapıyor?

Secure Boot anahtar kaydı, kernel imzaları ve açılış girdisi gibi hassas kısımları **yeniden yazmadık**. Asıl işi CachyOS'un kendi, test edilmiş [`eac-setup`](https://github.com/CachyOS/CachyOS-Settings/blob/master/usr/bin/eac-setup) betiği yapıyor. `fortnite-arch.sh` onun etrafında şunları yapıyor:

1. **Kontrol:** UEFI, TPM 2.0, IOMMU, Secure Boot durumu, önyükleyici, NVIDIA sürücüsü, DKMS modülleri ve systemd sürüm uyumu. Engel varsa kurulumu başlatmaz.
2. **Snapshot:** Bir şeyi değiştirmeden önce kökün Btrfs snapshot'ını alır, `/boot`'u yedekler ve geri yükleme talimatını yazar. Ayrıntılar: [Snapshot ve geri yükleme](#snapshot-ve-geri-yükleme).
3. **CachyOS deposu:** CachyOS imza anahtarını tanıtır, `[cachyos]` deposunu `/etc/pacman.conf` dosyasının **sonuna** ekler ve önce dosyanın yedeğini alır. Depo en sonda olduğu için Arch'ın paketleri öncelikli kalır; sisteminiz CachyOS'a dönüşmez. CachyOS'tan yalnızca Arch'ta olmayan EAC paketleri gelir.
4. **NVIDIA:** `nvidia-open-dkms` yüklüyse, EAC'nin NVIDIA paketiyle çakıştığı için sizden onay alarak `nvidia-open` ile değiştirir.
5. **eac-setup:** `eac-setup` ve `eac-status` betiklerini CachyOS'un `cachyos-settings` paketinden çıkarıp `/usr/local/bin` altına kurar. Paketin imzası CachyOS anahtarıyla (`882DCFE4…8DB35A47`) doğrulanır; imza tutmazsa hiçbir şey kurulmaz. Paketin geri kalanı (CachyOS'un sistem ayarları, zram, ananicy vb.) kurulmaz.
6. **Kurulum:** `eac-setup`'ı çalıştırır. Bundan sonraki soruları CachyOS'un betiği sorar. Betik Secure Boot anahtarlarınızı oluşturur ve Microsoft anahtarlarıyla birlikte kaydeder. Ardından CachyOS sertifikasını ekler, EAC kernelini ve imzalı systemd-boot'u kurar, normal kernellerinizi kendi anahtarınızla imzalar ve EAC açılış girdisini oluşturur.

Kurulumdan sonra `doctor` komutu logları okuyup bilinen hataları (yanlış kernel, NVIDIA donması, Epic'in Proton hatası, DX11/Performans modu) bulur, `fix` komutu da bulduklarını onay alarak düzeltir.

## Gereksinimler

- Arch Linux, UEFI kipinde kurulu
- Önyükleyici: **systemd-boot** (EFI bölümü `/boot`'a bağlı), **Limine** veya **rEFInd**. GRUB, CachyOS tarafında deneysel.
- BIOS'ta **TPM 2.0** (AMD fTPM / Intel PTT yeterli) ve **IOMMU** (AMD-Vi / VT-d) açık
- Ekran kartı: AMD, Intel veya NVIDIA Turing ve sonrası (GTX 16, RTX 20 ve üstü). Eski NVIDIA kartlar için [Bilinen kısıtlar](#bilinen-kısıtlar) bölümüne bakın.
- `git`, `curl`, `sudo`

## Kurulum

### 1. Repoyu indirin

```bash
git clone https://github.com/Helyosfer/fortnite-arch.git
```

```bash
cd fortnite-arch
```

Ya da yalnızca betiği [Releases](https://github.com/Helyosfer/fortnite-arch/releases) sayfasından indirip doğrulayın:

```bash
curl -fLO https://github.com/Helyosfer/fortnite-arch/releases/download/v0.2.0/fortnite-arch.sh
```

```bash
curl -fLO https://github.com/Helyosfer/fortnite-arch/releases/download/v0.2.0/SHA256SUMS
```

```bash
sha256sum -c SHA256SUMS && chmod +x fortnite-arch.sh
```

`fortnite-arch.sh: OK` yazmıyorsa dosyayı kullanmayın.

### 2. Sistemi kontrol edin

Bu komut hiçbir şeyi değiştirmez:

```bash
./fortnite-arch.sh check
```

Örnek çıktı (ASUS TUF, Ryzen 7 260 + RTX 5060, kurulum yapılmış bir sistem):

```
==> Sistem kontrol ediliyor (hiçbir şey değiştirilmez)
    [ TAMAM ] Arch Linux
    [ TAMAM ] UEFI ile açılmış
    [ TAMAM ] TPM 2.0 var
    [ TAMAM ] IOMMU BIOS'ta açık
    [ TAMAM ] Secure Boot açık
    [ TAMAM ] Önyükleyici: systemd-boot, EFI bölümü: /boot
    [ TAMAM ] [cachyos] deposu pacman.conf'ta var
    [ TAMAM ] NVIDIA: nvidia-open (EAC için linux-cachyos-eac-nvidia-open eklenecek)
    [ UYARI ] nvidia-open yalnızca 'linux' kerneli için. Diğer kernellerinizde NVIDIA sürücüsü yok.

    [ TAMAM ] Kurulum için engel görünmüyor. Devam: ./fortnite-arch.sh install
```

`[ HATA ]` satırı varsa önce onu düzeltin. `[ UYARI ]` satırlarını okuyun ama kurulumu engellemezler.

### 3. BIOS'u Setup Mode'a alın

Secure Boot'u daha önce `sbctl` ile kurmadıysanız BIOS'a girin:

```bash
systemctl reboot --firmware-setup
```

Secure Boot'u **Setup Mode**'a alın. Seçeneğin adı üreticiye göre değişir: "Reset to Setup Mode", "Clear Secure Boot Keys", "Delete All Secure Boot Variables" gibi. Secure Boot'un kendisi şimdilik **kapalı** kalsın.

> [!CAUTION]
> ASUS ve Gigabyte anakartlarda internetteki bazı rehberlerin önerdiği `sbctl enroll-keys --firmware-builtin` komutunu kullanmayın; "Secure Boot Violation" hatasına yol açabiliyor. `eac-setup` bunu sizin yerinize doğru şekilde yapıyor.

### 4. Kurun

```bash
./fortnite-arch.sh install
```

Betiği `sudo` olmadan çalıştırın; gerektiğinde parola sorulur. Her adımda ne yapılacağı yazılır ve onay istenir.

Kurulum, bir şeyi değiştirmeden önce [snapshot](#snapshot-ve-geri-yükleme) alır ve geri yükleme talimatını ekrana basar. **O talimatın fotoğrafını çekin** veya bir USB'ye kaydedin.

### 5. Secure Boot'u açın

Kurulum bitince Secure Boot hâlâ kapalıysa:

```bash
systemctl reboot --firmware-setup
```

BIOS'ta Secure Boot'u **Enabled** yapın. Sistem normal kernelinizle açılmalı.

### 6. EAC ile açın ve kontrol edin

```bash
./fortnite-arch.sh boot
```

EAC kerneliyle açıldıktan sonra:

```bash
./fortnite-arch.sh status
```

Her satır `[ OK ]` olmalı, son satırda `All checks passed` yazmalı. Ardından Epic Games Launcher'dan Fortnite'ı açın.

## Günlük kullanım

| Ne yapmak istiyorsunuz? | Komut |
|---|---|
| Fortnite oynamak | `./fortnite-arch.sh boot` (veya menüdeki "Reboot into Easy Anti-Cheat") |
| Normal sisteme dönmek | Normal şekilde yeniden başlatın |
| EAC açılışını kontrol etmek | `./fortnite-arch.sh status` |
| Bir sorun var mı bakmak | `./fortnite-arch.sh doctor` (hiçbir şeyi değiştirmez) |
| Bir değişiklikten önce geri dönüş noktası almak | `./fortnite-arch.sh snapshot` |
| Güncellemek | `sudo pacman -Syu`. EAC kerneli de güncellenir, normal kernellerinizi sbctl kendiliğinden yeniden imzalar. |
| eac-setup'ı yenilemek | `./fortnite-arch.sh install` (tekrar çalıştırmak güvenli; yapılmış adımlar atlanır) |

`boot` komutu yalnızca **bir sonraki açılışı** EAC ile yapar; varsayılan açılışınız değişmez. systemd-boot menüsünden "CachyOS (EAC)" seçeneğini elle de seçebilirsiniz.

Kernel parametrelerinizi değiştirirseniz `install` komutunu yeniden çalıştırın; EAC girdisi parametrelerin o anki kopyasını tutar.

## Sorunları bulmak: doctor ve fix

```bash
./fortnite-arch.sh doctor
```

`doctor` hiçbir şeyi değiştirmez ve `sudo` istemez. Şunlara bakar:

| Nereye bakıyor | Ne arıyor | Ne anlama geliyor |
|---|---|---|
| Sistem | `check`'in tüm kontrolleri, ekran kartları, çalışan kernel, lockdown ve BPF LSM | Anti-cheat gereksinimleri |
| Anti-cheat servisinin logu (son 7 gün) | `no active game`, EAC olmayan bir açılışta | Oyun yanlış kernelde açılmış; anti-cheat başlatmamış |
| Kernel logu (son iki açılış) | `NVRM: Xid 109 CTX SWITCH TIMEOUT` | NVIDIA'da oyun donması |
| En yeni Epic Games Launcher logu | `PROTON_RUNTIME_MISSING`, `FORTNITE_LINUX_UNAVAILABLE`, sıfırdan farklı çıkış kodu | Proton eksik; EAC gereksinimleri karşılanmamış; oyun çökmüş |
| Fortnite'ın ayar dosyası | Görüntü modu | DX11 veya Performans modu NVIDIA'da donmaya yol açtı |
| NVIDIA ayarları | Güç yönetimi dosyası, Epic kısayolundaki VKD3D ayarı | Donma çözümleri uygulanmış mı |

Eski, çözülmüş hatalar sorun olarak gösterilmez: bir donmadan sonra donmasız bir oyun oturumu varsa `doctor` bunu "tekrarlamadı" diye yazar.

Örnek çıktı (sorunları çözülmüş sistem, EAC açılışında):

```
==> Loglar (son 7 gün; biraz sürebilir)
    [ TAMAM ] NVIDIA donması (Xid 109) en son 10.12 16:13 tarihinde görüldü; sonraki oyun oturumlarında tekrarlamadı.
    [ TAMAM ] Oyun EAC olmayan kernelde açılmaya çalışılmış (10.12 15:46); sonra EAC kernelinde oynanmış.
    [ TAMAM ] Son Epic logunda bilinen bir hata yok (EpicGamesLauncher_2026-12-10_18-26-31.log)

==> Oyun ayarları
    [ TAMAM ] Görüntü modu: DirectX 12
    [ TAMAM ] NVIDIA güç yönetimi kapalı (/etc/modprobe.d/nvidia-no-runtime-pm.conf)
    [ TAMAM ] Epic kısayolunda VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains var

==> Özet
    [ TAMAM ] Bilinen bir sorun görünmüyor.
```

Bir sorun bulunduysa:

```bash
./fortnite-arch.sh fix
```

`fix` önce `doctor`'ı çalıştırır, sonra otomatik düzeltilebilenleri **tek tek, onay alarak** uygular. Bir sistem dosyası değişecekse önce snapshot almayı önerir. Yeniden başlatma gerektiren adım (EAC kerneline geçmek) en sona kalır ve ayrıca sorulur. Oyun içi görüntü modu gibi betiğin yapamadıklarını "Elle yapılacaklar" olarak listeler.

## Snapshot ve geri yükleme

```bash
./fortnite-arch.sh snapshot
```

`install` bunu kendisi de çalıştırır. Ne alınır:

| Ne | Nereye |
|---|---|
| Kökün salt okunur Btrfs snapshot'ı | Btrfs'in üst düzeyinde `@fortnite-arch/<zaman>/root` (normalde bağlı değildir, görmezsiniz) |
| `/boot` içeriği (Windows'un `EFI/Microsoft` klasörü hariç) | `@fortnite-arch/<zaman>/boot.tar` |
| Paket listesi | `@fortnite-arch/<zaman>/paketler.txt` |
| Bu makineye özel geri yükleme komutları | `@fortnite-arch/<zaman>/GERI-YUKLE.txt`, ayrıca `/boot/fortnite-arch-GERI-YUKLE.txt` |

**Neden yalnızca snapshot yetmiyor:** Kernel ve önyükleyici dosyaları `/boot`'ta, yani Btrfs'te değil FAT32 bir bölümde duruyor; bu yüzden ayrıca yedekleniyor. Secure Boot anahtarlarının BIOS'taki kopyası ise diskte değil, anakartın hafızasında. Onları hiçbir yedek geri getiremez. Açılışta Secure Boot hatası alırsanız BIOS'tan Secure Boot'u kapatın.

**Kök snapshot'ı yalnızca basit düzende alınır:** kök Btrfs'in `@` gibi bir alt biriminde, EFI bölümü `/boot`'ta, disk şifresiz, `subvolid=` sabitlenmemiş. Başka bir düzende (ext4, LUKS, `/efi`, snapper'ın iç içe düzeni…) betik kök snapshot'ını **almaz**. Yalnızca `/boot`'u ve paket listesini `/var/backups/fortnite-arch/` altına yedekler ve bunu açıkça söyler. Bunun nedeni, yanlış bir geri yükleme talimatının hiç talimat olmamasından daha tehlikeli olması. `install` bu durumda devam etmek için ayrıca onay ister.

**Snapshot bir yedek değildir.** Aynı diskte durur; disk bozulursa o da gider. Önemli dosyalarınızı ayrıca başka bir diske yedekleyin.

Ev klasörünüz (`@home`) ve `@log` gibi diğer alt birimler snapshot'a girmez, geri yüklemede de değişmez.

> [!CAUTION]
> Geri yükleme adımları **henüz denenmedi**. Talimat Arch kurulum USB'sinden çalıştırılmak üzere yazılır: eski kökü `@.bozuk-<zaman>` olarak kenara alır, snapshot'tan yeni bir `@` oluşturur, Secure Boot imza anahtarlarını (`/var/lib/sbctl`) yeni sisteme taşır ve `/boot`'u yedekten geri yazar (EFI bölümünü silmez).

## Epic Games Launcher

Başlatıcıyı Epic'in kendi sitesinden AppImage olarak indirin:

```bash
mkdir -p ~/Applications
```

```bash
mv ~/Downloads/EpicGamesLauncher-x86_64-*.AppImage ~/Applications/EpicGamesLauncher.AppImage
```

```bash
chmod +x ~/Applications/EpicGamesLauncher.AppImage
```

```bash
APPIMAGE_EXTRACT_AND_RUN=1 ~/Applications/EpicGamesLauncher.AppImage
```

`APPIMAGE_EXTRACT_AND_RUN=1`, FUSE kurulu olmayan sistemlerde AppImage'ın açılmasını sağlar. Fortnite'ı kurarken başlatıcı **Proton**'u ve **Easy Anti-Cheat servisini** indirmeyi teklif eder; ikisini de onaylayın.

## NVIDIA'lı dizüstülerde oyun donuyorsa

Hibrit ekran kartlı bir dizüstünde (AMD + RTX 5060 Mobile), oyun "Performans" görüntü modunda donuyordu. Kernel logunda her seferinde `NVRM: Xid 109 ... CTX SWITCH TIMEOUT` hatası vardı (`doctor` bunu bulur). Yalnızca güç ayarını değiştirmek yetmedi; donma, aşağıdakilerin hepsi yapılınca durdu:

1. Oyun içinden görüntü modunu **DirectX 12** yapmak.
2. Aşağıdaki komut. İsteğe bağlıdır ve her adımı ayrı ayrı sorar:

```bash
./fortnite-arch.sh nvidia-fix
```

Komut iki şey yapar:

- **NVIDIA'nın çalışma zamanı güç yönetimini kapatır** (`/etc/modprobe.d/nvidia-no-runtime-pm.conf`). Harici kart hiç uyumaz, yani pilde daha çok harcar. Geri almak için dosyayı silip `sudo mkinitcpio -P` çalıştırın.
- **Bir menü kısayolu oluşturur.** Kısayol, başlatıcıyı `VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains` ile açar ve uygulama menüsünde "Epic Games Launcher" adıyla görünür.

Oyununuz donmuyorsa bu adıma gerek yok.

## Bilinen kısıtlar

- **NVIDIA + linux-zen/linux-lts:** `nvidia-open-dkms`, EAC'nin NVIDIA paketiyle çakışıyor. Yerine kurulan `nvidia-open` yalnızca standart `linux` kernelini kapsıyor. Yani bu kurulumdan sonra linux-zen veya linux-lts ile açarsanız NVIDIA kartı çalışmaz. Günlük kullanım için `linux` kernelini seçin. `linux` yüklü değilse `nvidia-open` onu da kurar.
- **NVIDIA 580xx (GTX 900/10 serisi):** Düz Arch'ta desteklenmiyor. AUR'daki `nvidia-580xx-dkms`, EAC paketiyle çakışıyor ve sürümleri uyuşmuyor. `check` bu durumda kurulumu durdurur.
- **DKMS modülleri EAC açılışında yüklenmez.** EAC kerneli yalnızca kendisiyle birlikte imzalanmış modülleri kabul ediyor. NVIDIA, ZFS ve r8125 için hazır paketler var (`eac-setup` kendisi seçer). VirtualBox gibi diğerleri yalnızca normal açılışta çalışır.
- **Sürüm bağımlılıkları:** `systemd-boot-cachyos-signed` belirli bir systemd sürümüne, `linux-cachyos-eac-nvidia-open` ise belirli bir NVIDIA sürümüne bağlı. Arch bunları CachyOS'tan önce güncellerse `pacman -Syu` bağımlılık hatası verebilir; CachyOS'un paketi güncellemesini bekleyin. `check` komutu systemd uyuşmazlığını gösterir.
- **Windows + BitLocker:** Secure Boot anahtarları değiştiği için BitLocker bir kez kurtarma anahtarını sorabilir. Anahtarı önceden Microsoft hesabınızdan bulun. TPM ile açılan LUKS diskler de parola sorar.
- **EAC açılışında** hazırda bekletme (hibernate) ve kernele dokunan bazı araçlar çalışmaz (lockdown kipi). EAC açılışını yalnızca oyun için kullanın.
- **Steam Deck** desteklenmiyor.

## Sorun giderme

Önce `./fortnite-arch.sh doctor` çalıştırın; aşağıdakilerin çoğunu kendisi bulur.

| Belirti | Çözüm |
|---|---|
| "does not meet Easy Anti-Cheat's requirements" | Büyük ihtimalle normal kernelle açtınız. `uname -r` çıktısı `-cachyos-eac` ile bitmeli. `./fortnite-arch.sh boot` ile açın, sonra `status` ile kontrol edin. |
| Oyun yükleme ekranında takılıp kalıyor | EAC kernelini kurup henüz onunla açmamışsınızdır. `pkill Fortnite`, ardından `./fortnite-arch.sh boot`. |
| "Secure Boot Violation", sistem açılmıyor | BIOS'tan Secure Boot'u kapatın, sistemi açın. Anahtarları BIOS'tan temizleyip (Setup Mode) `./fortnite-arch.sh install` ile yeniden kurun. |
| Normal sistem Secure Boot açıkken açılmıyor | Normal kernel imzasız kalmış. Secure Boot'u geçici kapatıp açın, `install`'u yeniden çalıştırın. |
| `status`: "Boot was also verified by Database Key" | sbctl, EAC kernelini kendi anahtarınızla da imzalamış. `sudo pacman -Syu`, ardından `./fortnite-arch.sh install`. |
| EAC açılışında ekran kartı çalışmıyor | NVIDIA modül paketi eksik. `./fortnite-arch.sh check` çıktısındaki NVIDIA satırına bakın. |
| `pacman -Syu` "systemd=…" veya "nvidia-utils=…" bağımlılık hatası | CachyOS paketi henüz güncellenmemiş. Birkaç gün bekleyin. |

Sorun devam ederse bir [issue](https://github.com/Helyosfer/fortnite-arch/issues) açın ve şunları ekleyin: `./fortnite-arch.sh doctor` çıktısı, EAC açılışındaysanız `./fortnite-arch.sh status` çıktısı, `uname -r` çıktısı ve ekran kartınız.

## Kaldırmak

Normal açılış seçeneğiyle açtığınız sürece EAC kerneli hiçbir şeyi etkilemez. Tamamen kaldırmak için aşağıdaki adımlar var; **henüz denenmedi**, dikkatli olun:

```bash
sudo pacman -Rns linux-cachyos-eac linux-cachyos-eac-nvidia-open systemd-boot-cachyos-signed cachyos-eac-signing-key
```

```bash
sudo rm -f /boot/loader/entries/cachyos-eac.conf /usr/local/bin/eac-setup /usr/local/bin/eac-status /usr/local/share/applications/cachyos-eac-boot.desktop
```

```bash
sudo cp /etc/pacman.conf.bak-fortnite-arch /etc/pacman.conf
```

Alınan snapshot'ları silmek için `snapshot` komutunun sonunda yazdığı komutları kullanın; `/boot/fortnite-arch-GERI-YUKLE.txt` dosyasını da silebilirsiniz.

NVIDIA DKMS sürücüsüne dönmek için `sudo pacman -S nvidia-open-dkms`. Secure Boot'u kullanmak istemiyorsanız BIOS'tan kapatabilirsiniz; Secure Boot anahtarlarınız kayıtlı kalır.

## Projenin durumu

Bu proje yeni. Dürüst olmak gerekirse:

- Elle yapılan kurulum, ASUS TUF dizüstünde test edildi: Arch Linux, KDE Plasma, systemd-boot, Ryzen 7 260 ve RTX 5060 Mobile. Fortnite bu kurulumla çalıştı.
- `check` komutu ve imzalı paketin doğrulanması bu sistemde test edildi.
- `doctor` bu sistemde gerçek loglarla test edildi; dünkü donmayı ve yanlış kernel denemesini doğru buldu. `fix` onaylara "hayır" verilerek denendi. Log ayrıştırma, disk düzeni tanıma ve geri yükleme talimatı için otomatik testler var (`bash tests/run.sh`).
- `snapshot`, `sudo` gerektirdiği için henüz yalnızca bir kez, geliştiricinin makinesinde çalıştırılacak; **geri yükleme hiç denenmedi**. Bu yüzden sürüm "ön sürüm" (pre-release) olarak işaretli.
- `install` komutu henüz **temiz bir Arch kurulumunda baştan sona denenmedi**. Asıl işi yapan `eac-setup` CachyOS'ta yaygın olarak kullanılıyor, ama düz Arch'ta deneyiminizi issue olarak paylaşırsanız çok yardımcı olur.
- Limine, rEFInd ve GRUB `eac-setup` tarafından destekleniyor, ancak bu repoyla denenmedi.

## Sisteminiz farklıysa

Bu repoyu ve aldığınız hatayı bir yapay zekâ asistanına verip kendi sisteminize uyarlatabilirsiniz. **Ancak yapay zekâ hata yapabilir:** var olmayan paket adları uydurabilir veya sisteminize uymayan komutlar önerebilir. Önerilen komutları ne yaptığını anlamadan çalıştırmayın ve CachyOS wiki'sinden teyit edin.

## Kaynaklar

- [CachyOS wiki: Easy Anti-Cheat (Linux v2)](https://wiki.cachyos.org/configuration/easy_anti_cheat/)
- [CachyOS wiki: Secure Boot Setup](https://wiki.cachyos.org/configuration/secure_boot_setup/)
- [CachyOS Kasım 2026 sürüm notları](https://cachyos.org/blog/2611-november-release/)
- [`eac-setup` kaynak kodu (CachyOS-Settings, GPL-3.0)](https://github.com/CachyOS/CachyOS-Settings/blob/master/usr/bin/eac-setup)

## Lisans

[MIT](LICENSE). Bu repo `eac-setup`'ı içermez; kurulum sırasında CachyOS'un imzalı paketinden indirir. `eac-setup`, CachyOS tarafından GPL-3.0 lisansıyla yayınlanmaktadır.

Bu proje CachyOS veya Epic Games ile bağlantılı değildir. Fortnite ve Easy Anti-Cheat, Epic Games, Inc.'in ticari markalarıdır.
