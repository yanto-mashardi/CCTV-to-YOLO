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
install -d -o "$ACCOUNT" -g "$ACCOUNT" -m 755 "$ROOT/incoming" "$ROOT/incoming/alarm"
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
install -d -m 755 /opt/CCTV_ALARM
install -m 644 "$BASE/alarm_receiver.py" /opt/CCTV_ALARM/alarm_receiver.py
install -d -m 700 /etc/cctv-alarm
if [[ ! -f /etc/cctv-alarm/environment ]]; then
    (umask 077; printf 'CCTV_ALARM_TOKEN=%s\n' "$(openssl rand -hex 24)" > /etc/cctv-alarm/environment)
fi
cat >/etc/systemd/system/cctv-alarm.service <<'EOF'
[Unit]
Description=VIGI alarm snapshot receiver
After=network.target
[Service]
User=cctv_bengkalis
EnvironmentFile=/etc/cctv-alarm/environment
ExecStart=/usr/bin/python3 /opt/CCTV_ALARM/alarm_receiver.py
Restart=on-failure
NoNewPrivileges=true
[Install]
WantedBy=multi-user.target
EOF
cat >/etc/systemd/system/cctv-drive.service <<EOF
[Unit]
Description=CCTV Snapshot Google Drive Upload
[Service]
Type=oneshot
ExecStart=/usr/bin/rclone copy $ROOT/incoming aisdrive:BENGKALIS --drive-root-folder-id $CCTV_DRIVE_FOLDER_ID --include "*.jpg" --include "*.jpeg" --include "*.png" --min-age 10s
EOF
cat >/etc/systemd/system/cctv-drive.timer <<'EOF'
[Unit]
Description=Upload CCTV snapshots every 30 seconds
[Timer]
OnBootSec=30s
OnUnitActiveSec=30s
AccuracySec=1s
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now cctv-drive.timer
systemctl restart cctv-drive.timer
systemctl enable --now cctv-alarm.service
systemctl restart cctv-alarm.service
systemctl is-active cctv-alarm.service
echo "Receiver ready on loopback 8090; HTTPS proxy still needs configuration."
