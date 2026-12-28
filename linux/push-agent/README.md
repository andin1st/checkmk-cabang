# cmkagent-rust (Linux)

Push agent Rust untuk laptop Linux (Omarchy/Arch), menjalankan local check
script dari repo checkmk-cabang dan mengirim hasilnya ke receiver
`POST /api/v1/agent` dengan header X-CMK-Hostname dan Bearer token.

## Build di Omarchy
```bash
sudo pacman -S --needed rust curl bash
cargo build --release
```

## Tes tanpa kirim
```bash
CMK_CHECKS_DIR=./local_checks ./target/release/cmkagent-rust --print
```

## Kirim sekali / jalan terus
```bash
export CMK_CHECKS_DIR=$PWD/local_checks
export CMK_PUSH_URL=https://server-pusat.example/api/v1/agent
export CMK_PUSH_TOKEN=token-perangkat-ini
./target/release/cmkagent-rust --once
./target/release/cmkagent-rust   # loop tiap CMK_INTERVAL_SECS (default 60)
```

Push gagal disimpan ke antrean file dan dikirim ulang pada siklus berikut.
Server wajib menandai data basi (push terakhir > ambang = host DOWN).

## Pemasangan

Ada dua script:

1. **Server (sekali saja)** — `server/install-server.sh`
   Memasang receiver push sebagai service systemd, data source program
   `push_datasource.sh`, file `tokens.json`, dan kunci pendaftaran
   `enroll.key`. Expose port receiver lewat HTTPS, misalnya Cloudflare
   Tunnel, sebagai endpoint agent. Web Checkmk tetap internal.

2. **Host (tiap perangkat)** — `install-host.sh`
   Mengunduh binary agent dari GitHub Release (tanpa perlu rust di
   perangkat; build lokal hanya cadangan), meminta kunci pendaftaran,
   kode asset, dan cabang, mendaftarkan hash token perangkat ke receiver,
   memasang service systemd, dan mulai push tiap menit.

Token tiap perangkat dibuat acak di perangkat itu, yang dikirim dan
disimpan di server hanya hash SHA-256-nya. Data push lebih dari 300
detik dianggap basi dan host terbaca DOWN di Checkmk.

Pembuatan host di Checkmk otomatis lewat `server/provision-hosts.py`:
membaca `pending-hosts.json` dari pendaftaran, membuat host dengan alias
kode asset di folder cabang, rule data source program, menjalankan
discovery, dan Activate Changes. Jalankan berkala, misalnya tiap menit
lewat systemd timer di server.

## Oneliner

Server (sekali saja):

```bash
curl -fsSL https://raw.githubusercontent.com/itlicensehq25/checkmk-cabang/main/linux/push-agent/server/install-server.sh | bash
```

Host (tiap perangkat):

```bash
curl -fsSL https://raw.githubusercontent.com/itlicensehq25/checkmk-cabang/main/linux/push-agent/install-host.sh | bash
```

Installer host meminta kunci pendaftaran, kode asset, dan cabang.
