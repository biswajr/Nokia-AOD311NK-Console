#!/bin/sh
set -e
D=/systemrw/aod-panel
PATH=/usr/bin:/usr/sbin:/bin:/sbin
# Wait for the OEM management bridge. Do not reconfigure it.
i=0
until ip -4 addr show dev bridge0 2>/dev/null | grep -q '192\.168\.0\.1/24'; do
  i=$((i+1)); [ "$i" -lt 60 ] || exit 1
  sleep 3
done
mkdir -p /run/aod-panel-auth
chmod 700 /run/aod-panel-auth
# Dedicated firewall chain; no other service's rules are modified.
iptables -w -N AODPANEL_INPUT 2>/dev/null || true
iptables -w -C AODPANEL_INPUT -i bridge0 -s 192.168.0.0/24 -j ACCEPT 2>/dev/null || iptables -w -I AODPANEL_INPUT 1 -i bridge0 -s 192.168.0.0/24 -j ACCEPT
iptables -w -C AODPANEL_INPUT -i lo -s 192.168.0.1 -j ACCEPT 2>/dev/null || iptables -w -I AODPANEL_INPUT 1 -i lo -s 192.168.0.1 -j ACCEPT
iptables -w -C AODPANEL_INPUT -j DROP 2>/dev/null || iptables -w -A AODPANEL_INPUT -j DROP
iptables -w -C INPUT -p tcp -d 192.168.0.1 --dport 8443 -j AODPANEL_INPUT 2>/dev/null || iptables -w -I INPUT 1 -p tcp -d 192.168.0.1 --dport 8443 -j AODPANEL_INPUT
/bin/sh "$D/usage-worker.sh" </dev/null >/dev/null 2>&1 &
/bin/sh "$D/radio-worker.sh" </dev/null >/dev/null 2>&1 &
exec /webs/config/lighttpd -D -f "$D/lighttpd.conf" -m /webs/config/lib
