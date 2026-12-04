#!/usr/bin/env bash
set -Eeuo pipefail
test "$(id -u)" = 0
BASE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SITE="$(readlink -f /etc/nginx/sites-enabled/bima2)"
SNIPPET=/etc/nginx/snippets/cctv-alarm.conf
DOMAIN=eta-etd.gudang-apps.my.id
systemctl is-active --quiet cctv-alarm.service
test -f "$SITE"
source /etc/cctv-alarm/environment
[[ "$CCTV_ALARM_TOKEN" =~ ^[a-f0-9]{48}$ ]]
nginx -t
backup="$(mktemp -d /var/tmp/cctv-nginx.XXXXXXXX)"
cp -a "$SITE" "$backup/site"
if [[ -f "$SNIPPET" ]]; then cp -a "$SNIPPET" "$backup/snippet"; fi
rollback() {
    cp -a "$backup/site" "$SITE"
    if [[ -f "$backup/snippet" ]]; then
        cp -a "$backup/snippet" "$SNIPPET"
    else
        rm -f "$SNIPPET"
    fi
    nginx -t && systemctl reload nginx
}
install -m 644 "$BASE/cctv-alarm.nginx.conf" "$SNIPPET"
if ! python3 - "$SITE" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text()
include = "    include /etc/nginx/snippets/cctv-alarm.conf;"
anchor = "    location /api/ {"
if s.count(anchor) != 1:
    raise SystemExit("Expected exactly one API location; inspect site.")
prefix = s[:s.index(anchor)]
if "listen 443 ssl;" not in prefix or "server_name eta-etd.gudang-apps.my.id;" not in prefix:
    raise SystemExit("Expected BIMA2 TLS virtual host.")
if include not in s:
    p.write_text(s.replace(anchor, include + "\n\n" + anchor, 1))
PY
then
    rollback
    exit 1
fi
if ! nginx -t || ! systemctl reload nginx; then
    rollback
    exit 1
fi
# Nginx reload is asynchronous; old workers can briefly return 404.
verified=false
for attempt in {1..8}; do
    sleep 2
    if response=$(curl --fail --silent --show-error --max-time 10 --resolve "$DOMAIN:443:127.0.0.1" \
        -H 'Content-Type: application/json' --data '{"event_list":[],"test":"https-probe"}' \
        "https://$DOMAIN/api/cctv/events/bengkalis/$CCTV_ALARM_TOKEN" 2>/dev/null) &&
        [[ "$response" == '{"ok": true, "images": 0}' ]]; then
        printf '%s\n' "$response"
        verified=true
        break
    fi
    echo "Waiting for HTTPS receiver (attempt $attempt/8)"
done
if [[ "$verified" != true ]]; then
    echo "HTTPS probe failed; restoring previous Nginx configuration." >&2
    rollback
    exit 1
fi
echo
echo "HTTPS receiver verified. Original Nginx configuration backed up at $backup"
echo "Read the secret camera URL locally using:"
echo 'source /etc/cctv-alarm/environment; printf "/api/cctv/events/bengkalis/%s\n" "$CCTV_ALARM_TOKEN"'
