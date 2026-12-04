#!/usr/bin/env bash
set -euo pipefail
test "$(id -u)" = 0
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP=/opt/CCTV_YOLO
STATE=/var/lib/cctv-yolo
SOURCE=/srv/cctv/bengkalis/incoming
ACCOUNT=cctv_bengkalis
MODEL=${YOLO_MODEL:-yolo11n.pt}
CONF=${YOLO_CONFIDENCE:-0.35}
SIZE=${YOLO_SIZE:-640}
THREADS=${YOLO_THREADS:-1}
id "$ACCOUNT" >/dev/null
test -d "$SOURCE"
[[ "$MODEL" =~ ^(yolo11|yolov8)[nsm]\.pt$ ]]
python3 - "$CONF" "$SIZE" "$THREADS" <<'PY'
import sys
assert 0 < float(sys.argv[1]) <= 1
assert int(sys.argv[2]) in (320, 480, 640, 960)
assert 1 <= int(sys.argv[3]) <= 4
PY
free -h
df -h /opt /var/lib
install -d -m 755 "$APP"
install -d -o "$ACCOUNT" -g "$ACCOUNT" -m 750 "$STATE" "$STATE/results"
if [[ ! -x "$APP/.venv/bin/python" ]]; then
    python3 -m venv "$APP/.venv"
fi
PY="$APP/.venv/bin/python"
"$PY" -m pip install --no-cache-dir torch==2.7.1 torchvision==0.22.1 --index-url https://download.pytorch.org/whl/cpu
"$PY" -m pip install --no-cache-dir ultralytics==8.3.203 opencv-python==4.11.0.86 numpy==2.2.6 Pillow==11.3.0 tzdata
"$PY" -m pip check
"$PY" -c 'import cv2,torch,ultralytics; print("Torch",torch.__version__,"OpenCV",cv2.__version__,"Ultralytics",ultralytics.__version__)'
install -m 644 "$BASE/snapshot_inference.py" "$BASE/drive_uploader.py" "$APP/"
cat >/etc/systemd/system/cctv-yolo.service <<EOF
[Unit]
Description=CCTV snapshot CPU inference (validation CSV)
Wants=network-online.target
After=network-online.target
[Service]
Type=simple
User=$ACCOUNT
WorkingDirectory=$STATE
Environment=HOME=$STATE
Environment=OMP_NUM_THREADS=$THREADS
Environment=MKL_NUM_THREADS=$THREADS
Environment=OPENBLAS_NUM_THREADS=$THREADS
ExecStart=$PY $APP/snapshot_inference.py --source $SOURCE --output $STATE/results --model $MODEL --confidence $CONF --size $SIZE --threads $THREADS
Nice=10
CPUWeight=20
Restart=on-failure
RestartSec=10
NoNewPrivileges=true
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
echo "Installed CPU test service. Start explicitly: systemctl start cctv-yolo.service"
echo "CSV: $STATE/results"
