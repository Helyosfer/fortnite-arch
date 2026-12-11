# Tasarım: `doctor`, `snapshot` ve `fix` komutları (v0.2.0)

Tarih: 2026-12-11 · Durum: onay bekliyor

## Amaç ve neden

Kullanıcı Arch Linux'ta Fortnite'ı çalıştırırken üç tür sorunla karşılaştı: yanlış kernel
(oyun hiç açılmadı), EAC gereksinimleri (Secure Boot, imzalı kernel) ve NVIDIA donması
(Xid 109). Bunların her biri loglarda iz bırakıyor ama okuması zor. İstenen şey:

- sistemi ve ekran kartını tanıyan,
- loglardaki bilinen hataları bulup ne anlama geldiğini Türkçe söyleyen,
- düzeltilebilecekleri onay alarak düzelten,
- değişiklikten önce geri dönüş noktası (snapshot) alan

bir araç. Kurulum hâlâ yalnızca bir donanımda denendiği için **güvenlik, otomasyondan önce
gelir**: hiçbir değişiklik sorulmadan yapılmaz, sistemi değiştirmeyen komutlar ayrı tutulur.

## Hedefler

1. `doctor`: hiçbir şey değiştirmeden, root gerektirmeden sistemi ve logları inceler, her
   bulgu için kanıt ve çözüm yazar.
2. `snapshot`: kökün salt okunur Btrfs snapshot'ını alır, `/boot` (EFI bölümü) içeriğini
   arşivler, paket listesini ve adım adım geri yükleme talimatını yanına yazar.
3. `fix`: `doctor`'ın düzeltilebilir bulgularını tek tek, onay alarak uygular; root gerektiren
   ilk değişiklikten önce snapshot önerir.
4. `install`, başlamadan önce `snapshot` alır.
5. GitHub Release v0.2.0: `fortnite-arch.sh` ve `SHA256SUMS`.

## Hedef olmayanlar

- AUR paketi (ileride yalnızca betiği kuran bir paket olarak düşünülebilir).
- BIOS'taki Secure Boot anahtarlarını yedeklemek veya geri yüklemek (diskte değiller).
- Fortnite'ın ayar dosyasını (`GameUserSettings.ini`) değiştirmek: oyun açıkken üzerine
  yazılabilir; DX12 seçimi kullanıcıya oyun içinden yaptırılır.
- Fortnite ile ilgisiz donanım sorunları (ör. bu makinedeki rtw89 Wi-Fi hatası).
- Snapshot'ları otomatik silmek veya otomatik geri yüklemek.
- Snapper/Timeshift kurmak veya yapılandırmak.

## Kaçınılacaklar (teknik olarak çalışsa bile başarısızlık sayılır)

- Kullanıcıya sormadan sistem dosyası değiştirmek veya yeniden başlatmak.
- Snapshot alınamadığı hâlde "yedek alındı" demek.
- `doctor`'ın root istemesi ya da bir şey yazması.
- Eski (çözülmüş) bir hatayı güncelmiş gibi göstermek: her bulgu tarihini yazar.

## Kısıtlar

- Bash, `set -euo pipefail`; çıktılar `komut | grep -q` yerine önce değişkene alınır
  (pipefail tuzağı). Çıktısı ayrıştırılan komutlar `LC_ALL=C` ile çalışır.
- Yeni bağımlılık yok: `btrfs-progs`, `bsdtar` (libarchive), `journalctl`, `findmnt`
  Arch'ta zaten var. `lspci` olmayabilir; ekran kartı `/sys/bus/pci` üzerinden okunur.
- shellcheck CI'ı geçmeli. Betik `source` edilebilir kalmalı (testler için).
- Betik root olarak çalıştırılamaz (mevcut kural); root işlemleri `as_root` ile.

## Değerlendirilen yollar

| Yol | Ne | Neden seçilmedi / seçildi |
|---|---|---|
| A | Betiğe `doctor`, `snapshot`, `fix` eklemek; GitHub Release | **Seçildi.** Her adım görünür ve onaylı; sistemi değiştirmeyen kısım ayrı. |
| B | Her şeyi otomatik düzelten kurulum | BIOS Setup Mode adımı otomatikleşemez; tek donanımda denendi. |
| C | AUR paketi | Paket kurulumu soru soramaz, BIOS'a giremez; Secure Boot anahtarı değiştirmemeli. |

## Tasarım

### Ortak: bulgu modeli

Her bulgu bir satır üretir:

```
    [ UYARI ] NVIDIA donması (Xid 109) görüldü: 10 Ara 16:13, GameThread
              Kanıt: journalctl -k -b 0
              Çözüm: ./fortnite-arch.sh fix  (NVIDIA_PM, LAUNCHER_VKD3D) + oyunda DirectX 12
```

`doctor` bulguları bir diziye (`FINDINGS`) kimlikleriyle ekler; `fix` aynı fonksiyonu
çağırıp bu diziyi okur. Çıkış kodu: `[ HATA ]` varsa 1, yoksa 0.

### `doctor` (root yok, yazma yok)

Bölüm 1, **Sistem**: `cmd_check`'in mevcut kontrolleri (yeniden kullanılır, kod
kopyalanmaz) ve ek olarak:

| Kimlik | Kontrol | Kaynak | Düzeltilebilir mi |
|---|---|---|---|
| GPU | Ekran kartları ve hibrit mi | `/sys/bus/pci/devices/*/{class,vendor}` (0x03xxxx; 10de NVIDIA, 1002 AMD, 8086 Intel) | Bilgi |
| KERNEL | Çalışan kernel EAC mi (`uname -r` içinde `cachyos-eac`), EAC kerneli kurulu mu | `uname -r`, `pacman -Q linux-cachyos-eac` | `fix`: `boot` önerir (yeniden başlatır, ayrıca sorar) |
| LOCKDOWN | `integrity` seçili mi, BPF LSM var mı (yalnızca EAC kernelindeyken) | `/sys/kernel/security/{lockdown,lsm}` | Bilgi (`status` önerilir) |
| JOURNAL | Kullanıcı sistem journal'ını okuyabiliyor mu: `journalctl -k -n1 -q` **çıktı veriyor mu** (çıkış kodu yetmez; yetkisiz kullanıcıda da 0 döner) | `journalctl` | Bilgi; okunamazsa log kontrolleri "atlandı (journal okunamıyor; wheel veya systemd-journal grubu gerekir)" der, temiz sonuç göstermez |

**Önem dereceleri:** `[ HATA ]` (çıkış kodu 1) yalnızca `cmd_check`'in mevcut engelleri içindir.
KERNEL "EAC kerneli kurulu değil" ise UYARI; "şu an EAC kernelinde değilsiniz" ise bilgi
(günlük kullanımda normal durum, her açılışta hata vermemeli). Log bulguları UYARI'dır.

Bölüm 2, **Loglar**. Zaman aralıkları: kernel logu için şu anki ve bir önceki açılış
(`-b 0`, `-b -1`); EAC servis logu için son 7 gün; Epic için en yeni log dosyası. Her
bulgu en son tarihini yazar.

**Çözülmüş sayma kuralı:** Bir Xid 109 bulgusundan **sonra**, aynı veya daha yeni bir
açılışta Xid'siz biten bir oyun oturumu varsa (EAC logunda `monitored game(s) exited` ve
o oturum süresince yeni Xid yok), bulgu `[ TAMAM ]` olarak "en son <tarih>'te görüldü,
sonraki oturumlarda tekrarlamadı" diye yazılır; düzeltme önerilmez. Bu makinede beklenen
sonuç budur (16:13'teki Xid'den sonra 16:36, 18:15 ve 11 Ara oturumları temiz).
EAC_NO_GAME için de aynı kural: sonrasında EAC kernelinde başarılı bir oturum varsa
çözülmüş sayılır.

| Kimlik | Belirti | Kaynak | Anlamı / çözüm |
|---|---|---|---|
| EAC_NO_GAME | `Service shutting down: no active game` EAC olmayan bir açılışta | `journalctl -t easyanticheat_eos` + o açılışın kerneli | Oyun yanlış kernelde açılmış → `boot` |
| XID109 | `NVRM: Xid ... 109 ... CTX SWITCH TIMEOUT` | `journalctl -k -b 0` ve `-b -1` | Donma → NVIDIA_PM + LAUNCHER_VKD3D + DX12. `NVIDIA_PM_CONF` varken de görüldüyse "güç ayarı tek başına yetmedi" der |
| EPIC_PROTON | `PROTON_RUNTIME_MISSING` | En yeni Epic log dosyası (`~/.local/share/com.epicgames.eglv2/logs/`) | Başlatıcının istediği Proton'u indirmek (Epic kendisi sorar) |
| EPIC_LINUX | `FORTNITE_LINUX_UNAVAILABLE` | Aynı | EAC gereksinimleri karşılanmamış / yanlış kernel |
| GAME_EXIT | `Game session ended exit_code_hex` sıfır değil | Aynı | Bilgi, kodu yazar |

Yalnızca **en yeni** Epic log dosyasına bakılır; eski dosyalardaki çözülmüş hatalar
gösterilmez.

Bölüm 3, **Oyun ayarları**:

| Kimlik | Kontrol | Kaynak | Çözüm |
|---|---|---|---|
| RHI | `[D3DRHIPreference]` altında `PreferredRHI` / `PreferredFeatureLevel` | `.../compatdata/Fortnite/pfx/.../GameUserSettings.ini` | `sm6` veya `dx12` → DX12 (bu makinede çalışan); `dx11` veya `es31` → "Performans/DX11 olabilir, oyun içinden DirectX 12 seçin". Tanınmayan değer ham hâliyle yazılır |
| NVIDIA_PM | NVIDIA varsa `NVIDIA_PM_CONF` mevcut mu | dosya | `fix` |
| LAUNCHER_VKD3D | NVIDIA varsa Epic kısayolunda `VKD3D_DISABLE_EXTENSIONS=VK_NV_raw_access_chains` var mı | `~/.local/share/applications/epic-games-launcher.desktop` | `fix` |

### `snapshot`

Akış:

1. Kökün dosya sistemini `findmnt -no FSTYPE,SOURCE /` ile bulur. Kaynak
   `/dev/X[/@]` biçiminde; aygıt ve alt birim adı (`@`) buradan ayrılır.

   **Desteklenen düzen (yalnızca bu):** kök Btrfs, üst düzeyin hemen altındaki adlı bir alt
   birim (`/@` gibi; iç içe değil, `subvolid=5` değil), `/proc/cmdline` içinde
   `rootflags=subvol=` var, `subvolid=` ne cmdline'da ne fstab'da geçiyor, kök aygıtı
   LUKS/dm-crypt değil (`lsblk -no TYPE` içinde `crypt` yok), EFI bölümü `/boot`'a
   bağlı (`bootctl --print-esp-path` = `/boot`), `/usr`, `/etc`, `/var`, `/var/lib`,
   `/var/lib/pacman` ayrı bağlı değil, kökte etkin swap dosyası yok (kod incelemesinde
   eklendi). Bunlardan biri tutmazsa kök snapshot'ı
   **alınmaz**, 3. adımdaki Btrfs olmayan yol izlenir ve nedeni yazılır. Diğer düzenler
   için ayrı geri yükleme talimatı yazılmaz (yanlış talimat, talimatsızlıktan tehlikeli).

2. **Btrfs ise ve düzen destekleniyorsa:** üst düzeyi (`subvolid=5`) geçici bir klasöre bağlar
   (`mktemp -d`, `trap` ile mutlaka ayırır), şu düzeni kurar:

   ```
   <btrfs üst düzey>/
     @fortnite-arch/            (sıradan klasör, sistemde bağlı değil)
       2026-12-11_19-30-00/
         root/                  (@'nin salt okunur snapshot'ı)
         boot.tar               (/boot içeriği, bsdtar)
         paketler.txt           (pacman -Q)
         GERI-YUKLE.txt         (bu makineye özel komutlar: UUID, alt birim adı)
   ```

   Not: `@home`, `@log`, `@pkg` gibi ayrı alt birimler ve `@` içindeki iç içe alt birimler
   (`/var/lib/machines`, Docker vb.) snapshot'a girmez; ev klasörü etkilenmez ve bu
   bilinçli bir tercih. `GERI-YUKLE.txt` bunu yazar.

   `boot.tar`, `EFI/Microsoft` klasörünü **içermez** (Windows önyükleyicisine dokunulmaz).

   `GERI-YUKLE.txt`, sistem bozulduğunda bağlanmamış bir alt birimin içinde kalıp
   okunamaz. Bu yüzden: snapshot bitince ekrana tamamı basılır ("telefonunuzla fotoğrafını
   çekin veya bir USB'ye kaydedin" uyarısıyla) ve bir kopyası EFI bölümüne
   (`/boot/fortnite-arch-GERI-YUKLE.txt`) yazılır; FAT32 her kurtarma ortamından okunur.
3. **Btrfs değilse:** kök snapshot'ı alınamaz. Yine de `boot.tar`, `paketler.txt` ve
   `GERI-YUKLE.txt` `/var/backups/fortnite-arch/<zaman>/` altına yazılır, büyük bir
   `[ UYARI ]` verilir. `install` bu durumda devam için ayrıca onay ister.
4. Yer kontrolü: `/boot` boyutunun iki katı boş yer yoksa durur.
5. Sonunda mevcut snapshot'ları listeler ve silme komutunu gösterir (silmez).

`GERI-YUKLE.txt` (Arch kurulum USB'sinden):

```
mount -o subvolid=5 UUID=<kök-uuid> /mnt
mv /mnt/@ /mnt/@.bozuk-<zaman>
btrfs subvolume snapshot /mnt/@fortnite-arch/<zaman>/root /mnt/@
# Secure Boot imza anahtarları: BIOS'a kayıtlı olanlarla eşleşen anahtarlar yeni
# sistemde kalsın (yoksa kernel imzalanamaz, install yeniden Setup Mode ister)
rm -rf /mnt/@/var/lib/sbctl
cp -a /mnt/@.bozuk-<zaman>/var/lib/sbctl /mnt/@/var/lib/sbctl   # varsa
mount UUID=<esp-uuid> /mnt/@/boot
bsdtar -xf /mnt/@fortnite-arch/<zaman>/boot.tar -C /mnt/@/boot   # üzerine yazar, silmez
umount -R /mnt ; reboot
```

Talimatın altında açıklamalar:
- EFI bölümü silinmez, yalnızca yedekteki dosyalar üzerine yazılır. Sonradan eklenen
  dosyalar (ör. `vmlinuz-linux-cachyos-eac`, `loader/entries/cachyos-eac.conf`) kalır;
  zararsızdır, istenirse elle silinir.
- BIOS'taki Secure Boot anahtarları bu yedeğin içinde değildir. Açılışta Secure Boot
  hatası alırsanız BIOS'ta Secure Boot'u kapatın.
- `@.bozuk-<zaman>` her şey yolundaysa sonra silinebilir: `btrfs subvolume delete`.
- İç içe alt birimler (varsa) `@.bozuk-<zaman>` içinde kalır.

Bu talimat **test edilmedi** olarak işaretlenir.

### `fix`

1. `doctor`'ı çalıştırır (çıktısını gösterir).
2. Düzeltilebilir bulgu yoksa "yapılacak bir şey yok" der ve çıkar.
3. Root gerektiren bir düzeltme varsa, ilkinden önce "Önce snapshot alınsın mı? [E/h]"
   sorar (varsayılan evet).
4. Sıra: NVIDIA_PM → LAUNCHER_VKD3D → KERNEL. Her biri ayrı onay. KERNEL en sonda,
   çünkü yeniden başlatır.
5. Sonunda düzeltilemeyenleri (RHI, EPIC_*, 580xx, DKMS…) "elle yapılacaklar" olarak
   listeler.

`nvidia-fix` geriye dönük uyumluluk için kalır ve aynı fonksiyonları çağırır.

### `install` değişikliği

Risk onayından hemen sonra `snapshot` çalışır. Snapshot başarısız olursa kurulum durur
(kullanıcı "snapshot olmadan devam" derse sürer).

### Sürüm ve yayın

- `VERSION=0.2.0`, README'ye yeni komutlar ve "Snapshot ve geri yükleme" bölümü.
- Etiket `v0.2.0`; `gh release create --prerelease` ile `fortnite-arch.sh` ve
  `SHA256SUMS` yüklenir. README'ye indirip `sha256sum -c` ile doğrulama komutu eklenir.
- **Ön sürüm (pre-release)** olarak yayınlanır: `snapshot` ve geri yükleme gerçek
  makinede denenene kadar "kararlı" etiketi verilmez. Kullanıcı `snapshot`'ı kendi
  makinesinde çalıştırıp sonucu doğruladıktan sonra pre-release işareti kaldırılır.

## Test

- `doctor`: bu makinede gerçek çalıştırma (root gerekmez). Ek olarak sahte girdilerle:
  Xid'li/Xid'siz kernel logu, `es31`/`sm6` ini, PROTON_RUNTIME_MISSING içeren log,
  journal okunamaz durumu. Komutlar (`journalctl`, `uname`) fonksiyon üzerinden çağrılır
  ki testte `source` edilip taklit edilebilsin.
- `snapshot`: root gerektirdiği için asıl çalıştırmayı kullanıcı yapar; betik tarafında
  yol ayrıştırma ve `GERI-YUKLE.txt` üretimi saf fonksiyon olarak test edilir. Mümkünse
  bir loopback Btrfs imajında (`truncate` + `mkfs.btrfs`) uçtan uca denenir; bu da root
  ister, kullanıcıya sorulur.
- `fix`: onaylara "hayır" verilerek akış denenir; "evet" yolu kullanıcının makinesinde
  zaten uygulanmış ayarlar için "zaten ayarlı" demeli.
- shellcheck + `bash -n`, CI'da.

## Tasarımı yazanın kendi verdiği kararlar (kullanıcı kontrol etsin)

İnceleme sonrası eklendi; kullanıcı onaylamadan önce bunları görmeli:

1. Snapshot yalnızca basit düzende (Btrfs `@` + EFI `/boot`, LUKS yok) alınır; başka
   düzenlerde yalnızca `/boot` yedeği ve paket listesi.
2. Xid 109 ve "no active game" bulguları, sonrasında temiz bir oyun oturumu varsa
   "çözülmüş" sayılır.
3. Geri yüklemede Secure Boot imza anahtarları (`/var/lib/sbctl`) yeni sisteme taşınır.
4. Geri yükleme EFI bölümünü silmez, Windows dosyalarına dokunmaz.
5. Geri yükleme talimatı ekrana basılır ve EFI bölümüne de kopyalanır.
6. Sürüm, ön sürüm (pre-release) olarak yayınlanır.
7. "EAC kernelinde değilsiniz" hata değil, bilgi satırıdır.

## Uygulayana kalanlar

- Bulgu dizisinin tam veri yapısı, yardımcı fonksiyon adları.
- Zaman damgası biçimi, renkler.
- `es31` değerinin Fortnite'ta gerçekten Performans moduna karşılık geldiği bu makinede
  doğrulanamadı; mesaj "olabilir" diye yazılmalı.
