#!/usr/bin/env bash
# Pasang custom agent di host: unduh binary, daftar token, pasang service.
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
URL="${CMK_PUSH_URL:-https://cmk-push.begar.my.id}"
REPO="${CMK_REPO:-itlicensehq25/checkmk-cabang}"
read -rp "Kunci pendaftaran: " ENROLL
read -rp "Kode asset: " ASSET
read -rp "Cabang: " BRANCH
TOKEN_FILE="$DIR/.cmk-token"
if [ -f "$TOKEN_FILE" ]; then TOKEN="$(cat "$TOKEN_FILE")"; else TOKEN="$(openssl rand -hex 32)"; echo "$TOKEN" > "$TOKEN_FILE"; chmod 600 "$TOKEN_FILE"; fi
BIN="$DIR/cmkagent-rust"
if [ ! -x "$BIN" ]; then
  curl -fsSL "https://github.com/$REPO/releases/latest/download/cmkagent-rust-linux-x86_64" -o "$BIN" && chmod +x "$BIN" || {
    command -v cargo >/dev/null || { echo "Binary belum tersedia dan rust tidak ada. Pasang rust atau tunggu release."; exit 1; }
    (cd "$DIR" && cargo build --release); BIN="$DIR/target/release/cmkagent-rust"; }
fi
HASH="$(printf %s "$TOKEN" | sha256sum | cut -d' ' -f1)"
curl -fsS -X POST "$URL/api/v1/register" -H "Content-Type: application/json" -H "X-Enroll-Key: $ENROLL" \
  -d "{\"hostname\":\"$(hostname)\",\"token_hash\":\"$HASH\",\"asset\":\"$ASSET\",\"branch\":\"$BRANCH\"}"
echo
sudo tee /etc/systemd/system/cmkagent-rust.service >/dev/null <<EOF
[Unit]
Description=Checkmk push agent
After=network-online.target
[Service]
Environment=CMK_CHECKS_DIR=$DIR/local_checks
Environment=CMK_PUSH_URL=$URL/api/v1/agent
Environment=CMK_PUSH_TOKEN=$TOKEN
ExecStart=$BIN
Restart=always
[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now cmkagent-rust
echo "Terdaftar: $(hostname) asset $ASSET cabang $BRANCH"
systemctl is-active cmkagent-rust
