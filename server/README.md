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

## Test

```bash
go test -race ./...
```

## API

Her istekte `Authorization: Bearer <token>` başlığı gerekir (`/api/health` hariç).

| Metot | Yol | Açıklama |
|---|---|---|
| GET | `/api/health` | Sunucu ayakta mı |
| GET | `/api/files?path=/x` | Klasör içeriği (önce klasörler) |
| DELETE | `/api/files?path=/x` | Dosya veya klasör sil |
| POST | `/api/files/move` | `{"from":"/a","to":"/b"}` taşı veya yeniden adlandır |
| POST | `/api/folders` | `{"path":"/a/b"}` klasör oluştur |
| GET | `/api/download?path=/x` | İndirme. `Range` destekler, yani kesilen indirme devam eder |
| POST/HEAD/PATCH/DELETE | `/api/uploads[/{id}]` | [tus 1.0](https://tus.io) ile kaldığı yerden devam eden yükleme |

Yükleme metadata'sı: `filename` (zorunlu) ve `dir` (hedef klasör, varsayılan `/`).
Aynı isimde dosya varsa `foto (1).jpg` gibi yeni bir isim verilir.

## Eski sunucuya kurulum

```bash
GOOS=linux GOARCH=amd64 go build -o mycloud .
scp mycloud kullanici@sunucu:/opt/mycloud/
```

Ardından pm2 yerine bir systemd servisi kullanılacak (ileriki adım).
