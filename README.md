# MyCloud - Kişisel Bulut Sunucusu

Eski bir bilgisayarı kişisel buluta çeviren, masaüstü (Linux, Windows) ve
Android uygulaması olan bir proje. Sunucu evde çalışır; uygulamalar ev
ağından ya da [Tailscale](https://tailscale.com) ile her yerden bağlanır.

**v2**, ilk sürümün (Node.js + Electron) baştan yazılmış halidir:

| | v1 | v2 |
|---|---|---|
| Sunucu | Node.js + Express, pm2 | Go, tek dosya, systemd |
| Boşta RAM | ~120 MB | ~6 MB |
| Uygulama | Electron / Capacitor (tarayıcı) | Flutter (yerel uygulama) |
| Büyük yükleme | 5 MB parçalar | [tus](https://tus.io): kopan yükleme kaldığı yerden devam eder |

## Özellikler

- **Aktarımlar paneli:** Tüm yükleme ve indirmeler tek yerde: dosya başına ilerleme, hız, kalan süre, duraklat/sürdür/iptal. Aynı anda en fazla 3 dosya aktarılır. Kuyruk uygulama kapanınca da korunur.
- **Fotoğraf ve video:** Thumbnail'li ızgara, yakınlaştırmalı görüntüleyici (telefon fotoğraflarının EXIF yönü uygulanır), ileri sarılabilen video oynatma.
- **Dosya yönetimi:** Çoklu seçim (Ctrl/Shift+tık, telefonda uzun basma), sağ tık menüsü, kopyala/kes/yapıştır, gizleme, yeniden adlandırma, sürükle-bırak ile yükleme, klavye kısayolları.
- **Telefon yedekleme:** Yeni fotoğraf ve videolar telefondaki klasör yapısıyla `/Telefon_Yedekleri` altına yedeklenir. Daha önce yüklenenler tekrar gönderilmez.
- **Ev ağı / Tailscale geçişi:** Uygulama evdeyken ev ağını, dışarıdayken Tailscale'i kendisi seçer. Bir adrese token göndermeden önce karşıdakinin gerçekten senin sunucun olduğunu doğrular.
- **QR ile eşleştirme:** Telefon, masaüstü uygulamasının gösterdiği QR kodu okutarak bağlanır.

## Kurulum

Hazır dosyalar her sürümde [Releases](https://github.com/alperenklc5/mycloud-local-storage/releases) sayfasına otomatik olarak eklenir.

### Linux (masaüstü uygulaması)

```bash
curl -fsSL https://raw.githubusercontent.com/alperenklc5/mycloud-local-storage/main/install.sh | bash
```

Uygulamayı sadece kendi kullanıcın için kurar (`~/.local/share/mycloud-app`), uygulama menüsüne kısayol ekler. Eksik sistem kütüphanesi (GTK 3, libmpv) varsa apt, dnf, pacman veya zypper ile kurmak için izin ister. Güncellemek için aynı komutu tekrar çalıştırman yeterli. Kaldırmak için sonuna `-s -- --uninstall` ekle.

64-bit Intel/AMD işlemci ve glibc 2.39+ gerekir (Ubuntu 24.04, Fedora 40, Arch ve benzeri güncel dağıtımlar).

### Windows (masaüstü uygulaması)

PowerShell'de:

```powershell
irm https://raw.githubusercontent.com/alperenklc5/mycloud-local-storage/main/install.ps1 | iex
```

`%LOCALAPPDATA%\Programs\MyCloud` altına kurar; Başlat menüsüne ve masaüstüne kısayol ekler. Yönetici izni gerekmez. Güncellemek için aynı komutu tekrar çalıştır.

### Android

Releases sayfasından `mycloud-android-arm64.apk` dosyasını telefona indirip kur. Ardından bilgisayardaki uygulamada **⋮ → Telefonu bağla (QR)** ile çıkan kodu okut.

### Sunucu

Sunucu tek bir dosyadır; Node, pm2 ya da başka bir paket gerekmez. Video önizlemeleri için `ffmpeg` önerilir.

```bash
mkdir -p ~/mycloud-v2/data && cd ~/mycloud-v2
curl -fL -o mycloud https://github.com/alperenklc5/mycloud-local-storage/releases/latest/download/mycloud-server-linux-amd64
chmod +x mycloud
umask 077; cat > env <<EOF
MYCLOUD_ADDR=:8080
MYCLOUD_DATA=$HOME/mycloud-v2/data
MYCLOUD_TOKEN=$(head -c 18 /dev/urandom | base64 | tr '+/' '-_')
EOF
```

Ayarlar (`env` dosyası):

| Değişken | Varsayılan | Açıklama |
|---|---|---|
| `MYCLOUD_ADDR` | `:8080` | Dinlenecek adres |
| `MYCLOUD_DATA` | `./data` | Sunucu verisi (thumbnail önbelleği, yarım yüklemeler) |
| `MYCLOUD_FILES` | `<data>/files` | Dosyaların durduğu klasör |
| `MYCLOUD_TOKEN` | — | Erişim anahtarı; uygulamalar bununla bağlanır |
| `MYCLOUD_LEGACY_HIDDEN` | — | v1'in `hidden.json` dosyası; oradaki klasörler gizli kalır |
| `MYCLOUD_PREWARM` | açık | `0` ise açılışta tüm thumbnail'ler hazırlanmaz |

Sürekli çalışması için bir systemd servisi örneği [server/README.md](server/README.md) içinde.

## Geliştirme

```
server/   Go sunucu (sadece standart kütüphane + golang.org/x/image)
app/      Flutter uygulaması (Linux, Windows, Android)
install.sh, install.ps1   tek komutluk kurulum betikleri
.github/workflows/release.yml   v* etiketinde her şeyi derleyip Release'e ekler
backend/, frontend/   v1 (Node.js + Electron), arşiv olarak duruyor
```

```bash
cd server && go test ./...                         # sunucu testleri
cd server && MYCLOUD_TOKEN=dev go run .             # yerel sunucu (localhost:8080)
cd app && flutter test                              # uygulama testleri (gerçek sunucuyu başlatır, go ve ffmpeg gerekir)
cd app && flutter run -d linux                      # masaüstü uygulamasını çalıştır
```

Yeni bir sürüm yayınlamak için bir etiket gönder:

```bash
git tag v2.0.1 && git push origin v2.0.1
```

## v1'de karşılaşılan sorunlar ve v2'deki karşılıkları

- **Büyük dosyalar ve kopan bağlantılar:** v1 dosyaları 5 MB parçalara bölüyordu. v2 tus protokolünü kullanıyor: bağlantı koparsa yükleme kaldığı yerden devam eder, sunucu yeniden başlasa bile.
- **Eski donanımda kilitlenme:** v1'de ffmpeg işleri için bir kuyruk vardı. v2'de thumbnail ve önizleme işleri en fazla iki işçiyle sırayla yapılıyor; sunucu `nice` önceliğiyle çalışıyor.
- **Yavaş klasör açılışı:** Thumbnail'ler diskte önbellekleniyor ve sunucu açılışta hepsini arka planda hazırlıyor. Uygulama da önizlemeleri kendi tarafında saklıyor.
- **Video oynatma:** v2 şu an orijinal videoyu Range istekleriyle oynatıyor (anında başlar, ileri sarılabilir). v1'deki gibi 720p'ye dönüştürme ileride eklenebilir.
