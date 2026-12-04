#!/usr/bin/env bash
set -euo pipefail
test "$(id -u)" = 0
: "${CCTV_DRIVE_FOLDER_ID:?Set CCTV_DRIVE_FOLDER_ID to the destination folder ID}"
[[ "$CCTV_DRIVE_FOLDER_ID" =~ ^[A-Za-z0-9_-]+$ ]]
ROOT=/srv/cctv/bengkalis
ACCOUNT=cctv_bengkalis
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
command -v rclone >/dev/null
command -v python3 >/dev/null
rclone lsf aisdrive: --drive-root-folder-id "$CCTV_DRIVE_FOLDER_ID" >/dev/null
if ! id "$ACCOUNT" >/dev/null 2>&1; then
    useradd -M -d /incoming -s /usr/sbin/nologin "$ACCOUNT"
    passwd "$ACCOUNT"
fi
install -d -o root -g root -m 755 "$ROOT"
install -d -o "$ACCOUNT" -g "$ACCOUNT" -m 755 "$ROOT/incoming"
conf=/etc/ssh/sshd_config.d/90-cctv.conf
tmp=$(mktemp)
cat >"$tmp" <<'EOF'
Match User cctv_bengkalis
    ChrootDirectory /srv/cctv/bengkalis
    ForceCommand internal-sftp -d /incoming
    PasswordAuthentication yes
    DisableForwarding yes
    PermitTTY no
Match all
EOF
if [[ -f "$conf" ]] && ! cmp -s "$tmp" "$conf"; then
    rm "$tmp"
    echo "Existing SFTP configuration differs; review $conf before applying." >&2
    exit 1
fi
if [[ ! -f "$conf" ]]; then
    install -m 644 "$tmp" "$conf"
    if ! sshd -t; then
        rm "$conf" "$tmp"
        exit 1
    fi
    systemctl reload ssh
fi
rm "$tmp"
# Remove the retired alarm proxy before removing its receiver.
SITE="$(readlink -f /etc/nginx/sites-enabled/bima2)"
SNIPPET=/etc/nginx/snippets/cctv-alarm.conf
if [[ -f "$SITE" ]] && grep -Fq 'include /etc/nginx/snippets/cctv-alarm.conf;' "$SITE"; then
    backup="$(mktemp /var/tmp/cctv-sftp-nginx.XXXXXXXX)"
    cp -a "$SITE" "$backup"
    python3 - "$SITE" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text()
p.write_text(s.replace("    include /etc/nginx/snippets/cctv-alarm.conf;\n\n", "", 1).replace("    include /etc/nginx/snippets/cctv-alarm.conf;\n", "", 1))
PY
    if ! nginx -t || ! systemctl reload nginx; then
        cp -a "$backup" "$SITE"
        nginx -t && systemctl reload nginx
        exit 1
    fi
fi
if systemctl cat cctv-alarm.service >/dev/null 2>&1; then
    systemctl disable --now cctv-alarm.service
fi
rm -f /etc/systemd/system/cctv-alarm.service "$SNIPPET" /opt/CCTV_ALARM/alarm_receiver.py /etc/cctv-alarm/environment
# Only CCTV units are changed. Existing images and AIS files are preserved.
if systemctl cat cctv-drive.timer >/dev/null 2>&1; then
    systemctl disable --now cctv-drive.timer
fi
systemctl stop cctv-drive.service || true
rm -f /etc/systemd/system/cctv-drive.timer
install -d -m 755 /opt/CCTV_SFTP
install -m 644 "$BASE/drive_uploader.py" /opt/CCTV_SFTP/drive_uploader.py
install -d -m 700 /var/lib/cctv-drive
cat >/etc/systemd/system/cctv-drive.service <<EOF
[Unit]
Description=Upload new SFTP CCTV snapshots to Google Drive
Wants=network-online.target
After=network-online.target
[Service]
Type=simple
ExecStart=/usr/bin/python3 /opt/CCTV_SFTP/drive_uploader.py $ROOT/incoming $CCTV_DRIVE_FOLDER_ID
Restart=on-failure
RestartSec=3
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now cctv-drive.service
systemctl is-active cctv-drive.service
echo "SFTP uploader active; scans local files every second and uploads stable images immediately."
