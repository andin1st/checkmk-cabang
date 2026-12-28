#!/usr/bin/env bash
# Pasang receiver push Checkmk di server (sekali saja).
set -e
BASE="${CMK_PUSH_BASE:-/mnt/Main-disk/checkmk-data}"
PORT="${CMK_PUSH_PORT:-18080}"
REPO_RAW="${CMK_REPO_RAW:-https://raw.githubusercontent.com/itlicensehq25/checkmk-cabang/main}"
mkdir -p "$BASE/push-cache" "$BASE/cmk/local/bin"
curl -fsSL "$REPO_RAW/server-test/receiver.py" -o "$BASE/receiver.py" || cp "$(dirname "$0")/../receiver.py" "$BASE/receiver.py"
cat > "$BASE/cmk/local/bin/push_datasource.sh" <<'EOF'
#!/bin/sh
HOST="$1"; FILE="/opt/omd/sites/push-cache/$HOST.agent"
[ -f "$FILE" ] || exit 1
AGE=$(( $(date +%s) - $(stat -c %Y "$FILE") ))
[ "$AGE" -gt 300 ] && exit 1
cat "$FILE"
EOF
chmod +x "$BASE/cmk/local/bin/push_datasource.sh"
[ -f "$BASE/tokens.json" ] || echo '{}' > "$BASE/tokens.json"
[ -f "$BASE/enroll.key" ] || { openssl rand -hex 24 > "$BASE/enroll.key"; chmod 600 "$BASE/enroll.key"; }
sudo tee /etc/systemd/system/cmk-push-receiver.service >/dev/null <<EOF
[Unit]
Description=Checkmk push receiver
After=network.target
[Service]
ExecStart=/usr/bin/python3 $BASE/receiver.py --listen 0.0.0.0 --port $PORT --data-dir $BASE/push-cache --tokens-file $BASE/tokens.json --enroll-key-file $BASE/enroll.key
Restart=always
[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now cmk-push-receiver
echo "Receiver jalan di port $PORT"
echo "Kunci pendaftaran: $(cat "$BASE/enroll.key")"
echo "Expose port $PORT lewat HTTPS (mis. Cloudflare Tunnel) sebagai endpoint agent."
