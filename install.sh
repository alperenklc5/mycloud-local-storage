#!/usr/bin/env bash
# MyCloud masaüstü uygulaması - Linux kurulumu / güncellemesi
#
#   curl -fsSL https://raw.githubusercontent.com/alperenklc5/mycloud-local-storage/main/install.sh | bash
#
# Kaldırmak için:
#   curl -fsSL https://raw.githubusercontent.com/alperenklc5/mycloud-local-storage/main/install.sh | bash -s -- --uninstall
#
# Uygulamayı sadece kendi kullanıcın için kurar (sudo gerekmez):
#   ~/.local/share/mycloud-app   uygulama dosyaları
#   ~/.local/bin/mycloud         komut satırından açmak için
#   uygulama menüsünde "MyCloud" kısayolu
# Eksik sistem kütüphanesi (GTK 3, libmpv) varsa kurmak için izin ister.
set -euo pipefail

REPO="alperenklc5/mycloud-local-storage"
ASSET="mycloud-linux-x64.tar.gz"
BASE_URL="${MYCLOUD_BASE_URL:-https://github.com/$REPO/releases/latest/download}"
DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
DEST="$DATA/mycloud-app"
BIN="$HOME/.local/bin"
DESKTOP="$DATA/applications/mycloud.desktop"

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mHata:\033[0m %s\n' "$*" >&2; exit 1; }

# The script usually arrives through a pipe, so questions go to the
# terminal. Without a terminal the answer is always "no".
ask() {
  local reply=""
  { exec 3</dev/tty; } 2>/dev/null || return 1
  read -r -p "$1 [E/h] " reply <&3 || { exec 3<&-; return 1; }
  exec 3<&-
  [[ -z "$reply" || "$reply" =~ ^[EeYy] ]]
}

uninstall() {
  pkill -x mycloud 2>/dev/null || true
  rm -rf "$DEST" "$BIN/mycloud" "$DESKTOP"
  command -v update-desktop-database >/dev/null && update-desktop-database "$DATA/applications" 2>/dev/null || true
  say "MyCloud kaldırıldı. Ayarlar ~/.local/share/io.github.alperenklc5.mycloud içinde duruyor; istersen silebilirsin."
}

[ "${1:-}" = "--uninstall" ] && { uninstall; exit 0; }

[ "$(uname -s)" = "Linux" ] || die "Bu betik Linux içindir. Windows için install.ps1 kullan."
[ "$(uname -m)" = "x86_64" ] || die "Şimdilik yalnızca x86_64 (64-bit Intel/AMD) destekleniyor."
for tool in curl tar sha256sum; do
  command -v "$tool" >/dev/null || die "'$tool' bulunamadı; önce onu kur."
done

# --- System libraries -------------------------------------------------------
# Read the library cache once: "ldconfig -p | grep -q" fails under pipefail
# when grep exits early and ldconfig gets SIGPIPE.
LIBS="$( (ldconfig -p || /sbin/ldconfig -p || /usr/sbin/ldconfig -p) 2>/dev/null || true)"
has_lib() {
  [[ "$LIBS" == *"$1"* ]] && return 0
  local f
  for f in /usr/lib/"$1"* /usr/lib64/"$1"* /usr/lib/*/"$1"* /lib/*/"$1"*; do
    [ -e "$f" ] && return 0
  done
  return 1
}

missing=()
has_lib "libgtk-3.so.0" || missing+=("gtk3")
has_lib "libmpv.so.2"   || missing+=("libmpv")

if [ ${#missing[@]} -gt 0 ]; then
  if   command -v apt-get >/dev/null; then pm="apt-get"; pkgs="libgtk-3-0 libmpv2"; cmd="sudo apt-get install -y $pkgs"
  elif command -v dnf     >/dev/null; then pm="dnf";     pkgs="gtk3 mpv-libs";      cmd="sudo dnf install -y $pkgs"
  elif command -v pacman  >/dev/null; then pm="pacman";  pkgs="gtk3 mpv";           cmd="sudo pacman -S --needed --noconfirm $pkgs"
  elif command -v zypper  >/dev/null; then pm="zypper";  pkgs="gtk3 libmpv2";       cmd="sudo zypper install -y $pkgs"
  else pm=""; cmd=""
  fi
  warn "Eksik sistem kütüphaneleri: ${missing[*]} (arayüz için GTK 3, video için libmpv)."
  if [ -n "$pm" ]; then
    [ "$pm" = "dnf" ] && warn "Fedora'da mpv-libs RPM Fusion deposundadır; yoksa önce RPM Fusion'ı etkinleştir."
    if ask "Şu komut çalıştırılsın mı?  $cmd"; then
      $cmd
    else
      die "Kurulum durdu. Kütüphaneleri kendin kurup betiği tekrar çalıştırabilirsin: $cmd"
    fi
  else
    die "Paket yöneticin tanınmadı. GTK 3 ve libmpv (libmpv.so.2) paketlerini kurup tekrar dene."
  fi
fi

# --- Download and verify ----------------------------------------------------
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

say "En son sürüm indiriliyor…"
curl -fL --progress-bar -o "$tmp/$ASSET" "$BASE_URL/$ASSET" \
  || die "İndirilemedi. Henüz bir sürüm yayınlanmamış olabilir: https://github.com/$REPO/releases"
curl -fsSL -o "$tmp/SHA256SUMS.txt" "$BASE_URL/SHA256SUMS.txt" || die "Sağlama toplamları indirilemedi."

say "Dosya doğrulanıyor…"
( cd "$tmp" && grep " $ASSET\$" SHA256SUMS.txt | sha256sum -c --quiet - ) \
  || die "Sağlama toplamı tutmadı; dosya bozuk ya da değiştirilmiş. Kurulum yapılmadı."

mkdir -p "$tmp/x"
tar -xzf "$tmp/$ASSET" -C "$tmp/x"
[ -x "$tmp/x/mycloud/mycloud" ] || die "Arşivin içeriği beklenenden farklı."

# --- Install ----------------------------------------------------------------
pkill -x mycloud 2>/dev/null && { say "Açık olan MyCloud kapatıldı."; sleep 1; } || true
mkdir -p "$DATA" "$BIN" "$(dirname "$DESKTOP")"
rm -rf "$DEST.old"
[ -d "$DEST" ] && mv "$DEST" "$DEST.old"
mv "$tmp/x/mycloud" "$DEST"
rm -rf "$DEST.old"
ln -sf "$DEST/mycloud" "$BIN/mycloud"

cat > "$DESKTOP" <<EOF
[Desktop Entry]
Type=Application
Name=MyCloud
Comment=Kişisel bulut
Exec=$DEST/mycloud
Icon=folder-cloud
Terminal=false
Categories=Utility;FileTools;Network;
StartupWMClass=io.github.alperenklc5.mycloud
EOF
command -v update-desktop-database >/dev/null && update-desktop-database "$DATA/applications" 2>/dev/null || true

say "MyCloud kuruldu: $DEST"
echo "    Uygulama menüsünden \"MyCloud\" ile ya da terminalde 'mycloud' komutuyla açabilirsin."
case ":$PATH:" in
  *":$BIN:"*) ;;
  *) warn "$BIN PATH içinde değil; 'mycloud' komutu için oturumu yeniden aç ya da onu PATH'e ekle." ;;
esac
echo "    Güncellemek için aynı komutu tekrar çalıştırman yeterli."
