# MyCloud masaüstü uygulaması - Windows kurulumu / güncellemesi
#
# PowerShell'de:
#   irm https://raw.githubusercontent.com/alperenklc5/mycloud-local-storage/main/install.ps1 | iex
#
# Kaldırmak için:
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/alperenklc5/mycloud-local-storage/main/install.ps1))) -Uninstall
#
# Sadece kendi kullanıcın için kurar (yönetici izni gerekmez):
#   %LOCALAPPDATA%\Programs\MyCloud   uygulama dosyaları
#   Başlat menüsü ve masaüstü kısayolu
param([switch]$Uninstall)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest is much faster without the progress bar
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Repo    = 'alperenklc5/mycloud-local-storage'
$Asset   = 'mycloud-windows-x64.zip'
$BaseUrl = "https://github.com/$Repo/releases/latest/download"
$Dest    = Join-Path $env:LOCALAPPDATA 'Programs\MyCloud'
$StartLnk   = Join-Path ([Environment]::GetFolderPath('Programs')) 'MyCloud.lnk'
$DesktopLnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'MyCloud.lnk'

function Say($m)  { Write-Host "==> $m" -ForegroundColor Cyan }
function Fail($m) { Write-Host "Hata: $m" -ForegroundColor Red; throw $m }

function Stop-MyCloud {
    Get-Process mycloud -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Milliseconds 500
}

if ($Uninstall) {
    Stop-MyCloud
    Remove-Item $Dest, $StartLnk, $DesktopLnk -Recurse -Force -ErrorAction SilentlyContinue
    Say 'MyCloud kaldırıldı.'
    return
}

if (-not [Environment]::Is64BitOperatingSystem) { Fail 'Yalnızca 64-bit Windows destekleniyor.' }

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("mycloud-" + [guid]::NewGuid())
New-Item -ItemType Directory $tmp | Out-Null
try {
    Say 'En son sürüm indiriliyor…'
    $zip = Join-Path $tmp $Asset
    try {
        Invoke-WebRequest "$BaseUrl/$Asset" -OutFile $zip -UseBasicParsing
        Invoke-WebRequest "$BaseUrl/SHA256SUMS.txt" -OutFile (Join-Path $tmp 'SHA256SUMS.txt') -UseBasicParsing
    } catch {
        Fail "İndirilemedi. Henüz bir sürüm yayınlanmamış olabilir: https://github.com/$Repo/releases"
    }

    Say 'Dosya doğrulanıyor…'
    $line = Get-Content (Join-Path $tmp 'SHA256SUMS.txt') | Where-Object { $_ -match "\s\*?$([regex]::Escape($Asset))$" }
    if (-not $line) { Fail 'Sağlama toplamı bulunamadı.' }
    $expected = ($line -split '\s+')[0].ToLower()
    $actual = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()
    if ($expected -ne $actual) { Fail 'Sağlama toplamı tutmadı; dosya bozuk ya da değiştirilmiş. Kurulum yapılmadı.' }

    $staging = Join-Path $tmp 'app'
    Expand-Archive $zip $staging
    if (-not (Test-Path (Join-Path $staging 'mycloud.exe'))) { Fail 'Arşivin içeriği beklenenden farklı.' }

    Stop-MyCloud
    if (Test-Path $Dest) { Remove-Item $Dest -Recurse -Force }
    New-Item -ItemType Directory -Force (Split-Path $Dest) | Out-Null
    Move-Item $staging $Dest
    # Downloaded files carry an "from the internet" mark; clear it so
    # Windows does not ask about every DLL.
    Get-ChildItem $Dest -Recurse -File | Unblock-File

    $shell = New-Object -ComObject WScript.Shell
    foreach ($path in $StartLnk, $DesktopLnk) {
        $lnk = $shell.CreateShortcut($path)
        $lnk.TargetPath = Join-Path $Dest 'mycloud.exe'
        $lnk.WorkingDirectory = $Dest
        $lnk.Description = 'MyCloud - kişisel bulut'
        $lnk.Save()
    }

    Say "MyCloud kuruldu: $Dest"
    Write-Host '    Başlat menüsünden ya da masaüstündeki kısayoldan açabilirsin.'
    Write-Host '    Güncellemek için aynı komutu tekrar çalıştırman yeterli.'
}
finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
