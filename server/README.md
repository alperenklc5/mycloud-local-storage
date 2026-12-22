# MyCloud v2 — Go sunucu

Tek bir binary. Node, npm ve pm2 gerekmez. Sadece Go standart kütüphanesini kullanır.

## Çalıştırma (geliştirme)

```bash
cd server
MYCLOUD_TOKEN=dev go run .
```

| Değişken | Varsayılan | Açıklama |
|---|---|---|
| `MYCLOUD_ADDR` | `:8080` | Dinlenecek adres |
| `MYCLOUD_DATA` | `./data` | Dosyalar `data/files`, yarım yüklemeler `data/.uploads` altında durur |
| `MYCLOUD_TOKEN` | boş | API anahtarı. Boşsa kimlik doğrulama yapılmaz (sadece yerel test için) |
| `MYCLOUD_MAX_UPLOAD` | 50 GiB | Tek dosya üst sınırı (byte) |
| `MYCLOUD_FILES` | `data/files` | Dosyaların durduğu klasör |
| `MYCLOUD_LEGACY_HIDDEN` | — | v1'in `hidden.json` dosyası; oradaki öğeler gizli sayılır |
| `MYCLOUD_PREWARM` | açık | `0` ise açılışta tüm thumbnail'ler hazırlanmaz |

## Test

```bash
go test -race ./...
```

## API

Her istekte `Authorization: Bearer <token>` başlığı gerekir (`/api/health` hariç).

| Metot | Yol | Açıklama |
|---|---|---|
| GET | `/api/health` | Sunucu ayakta mı; sunucu kimliğini de döner (token gerekmez) |
| GET | `/api/files?path=/x` | Klasör içeriği (önce klasörler) |
| DELETE | `/api/files?path=/x` | Dosya veya klasör sil |
| POST | `/api/files/move` | `{"from":"/a","to":"/b"}` taşı veya yeniden adlandır |
| POST | `/api/folders` | `{"path":"/a/b"}` klasör oluştur |
| GET | `/api/thumb?path=/x[&size=preview]` | JPEG önizleme (ızgara: 320 px, `preview`: 1920 px), diskte önbelleklenir |
| GET | `/api/files/tree?path=/x` | Klasör altındaki tüm dosyalar (telefon yedeklemesi için) |
| POST | `/api/files/copy` | `{"from":"/a","toDir":"/b"}` kopyala (aynı isim varsa `ad (1)`) |
| POST | `/api/files/hide` | `{"path":"/a","hidden":true}` gizle/göster (isim başına `.` ekler) |
| GET | `/api/info` | Sunucunun ulaşılabildiği adresler (ev ağı, Tailscale) |
| GET | `/api/download?path=/x` | İndirme. `Range` destekler, yani kesilen indirme devam eder |
| POST/HEAD/PATCH/DELETE | `/api/uploads[/{id}]` | [tus 1.0](https://tus.io) ile kaldığı yerden devam eden yükleme |

Yükleme metadata'sı: `filename` (zorunlu) ve `dir` (hedef klasör, varsayılan `/`).
Aynı isimde dosya varsa `foto (1).jpg` gibi yeni bir isim verilir.

## Sunucuya kurulum (systemd)

```bash
GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o mycloud .
scp mycloud kullanici@sunucu:mycloud-v2/
```

Ya da hazır dosyayı Releases sayfasından indir (`mycloud-server-linux-amd64`).

`/etc/systemd/system/mycloud.service` (`KULLANICI` yerine kendi kullanıcı adını yaz):

```ini
[Unit]
Description=MyCloud v2 file server
After=network-online.target tailscaled.service
Wants=network-online.target

[Service]
User=KULLANICI
EnvironmentFile=/home/KULLANICI/mycloud-v2/env
ExecStart=/home/KULLANICI/mycloud-v2/mycloud
Nice=5
Restart=on-failure
RestartSec=3
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
# Sunucunun yazabileceği klasörler: kendi verisi ve dosyaların durduğu yer.
ReadWritePaths=/home/KULLANICI/mycloud-v2/data

[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl daemon-reload && sudo systemctl enable --now mycloud
journalctl -u mycloud -f    # kayıtlar
```

`MYCLOUD_FILES` ile veri klasörü dışında bir yer kullanıyorsan onu da `ReadWritePaths` satırına ekle.
