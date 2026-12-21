#!/bin/sh
set -eu
umask 077
PATH=/usr/bin:/usr/sbin:/bin:/sbin
D=/systemrw/aod-panel
A=/systemrw/common_function.sh
E=/configs/nonpersistant/common_function.sh
M=/systemrw/offload/aic-startup.sh
UNIT=aod-panel.service
[ "$(id -u)" = 0 ] || { echo 'Root required'; exit 1; }
safe_file(){
  [ -f "$1" ] && [ ! -L "$1" ] &&
  case "$(stat -c '%u:%g:%a' "$1")" in 0:0:600|0:0:640|0:0:644|0:0:700|0:0:750|0:0:755) true;; *) false;; esac
}
case "${1:-status}" in
start)
  if ! systemctl is-active -q "$UNIT"; then
    systemctl reset-failed "$UNIT" 2>/dev/null || true
    systemd-run --no-block --unit=aod-panel -p Restart=on-failure -p RestartSec=15 /bin/sh "$D/start.sh"
  fi
  ;;
stop)
  systemctl stop "$UNIT" 2>/dev/null || true
  rm -f /run/aod-panel-auth/admin-session /run/aod-panel-auth/attempts "$D/admin-session"
  while iptables -w -C INPUT -p tcp -d 192.168.0.1 --dport 8443 -j AODPANEL_INPUT 2>/dev/null; do
    iptables -w -D INPUT -p tcp -d 192.168.0.1 --dport 8443 -j AODPANEL_INPUT || break
  done
  iptables -w -F AODPANEL_INPUT 2>/dev/null || true
  iptables -w -X AODPANEL_INPUT 2>/dev/null || true
  ;;
enable)
  [ -d /configs/nonpersistant ] && [ ! -L /configs/nonpersistant ] || { echo 'AIC directory missing or unexpected. No boot changes.'; exit 1; }
  target=$(readlink "$E" 2>/dev/null || true)
  if [ "$target" = "$A" ] && safe_file "$A"; then
    if grep -q '^# AOD_PANEL_BEGIN$' "$A"; then
      grep -q '^# AOD_PANEL_END$' "$A" && grep -Fq '/systemrw/aod-panel/manage.sh start' "$A" || { echo 'Invalid existing dashboard boot block.'; exit 1; }
      touch "$D/boot-enabled"; sync; echo 'Auto-start marker enabled.'; exit 0
    fi
    base="$A"
  elif [ "$target" = "$M" ] && safe_file "$M" && [ ! -e "$A" ] && [ ! -L "$A" ]; then
    base="$M"
  elif [ ! -e "$E" ] && [ ! -L "$E" ] && [ ! -e "$A" ] && [ ! -L "$A" ] && safe_file /bin/common_function.sh &&
       grep -q '/configs/nonpersistant/common_function.sh' /bin/alarm_action.sh /bin/dump_info.sh 2>/dev/null; then
    base=/bin/common_function.sh
  else
    echo 'Unrecognized AIC startup layout. No boot changes; launch manually after reboot.'
    exit 1
  fi
  T=$(mktemp /systemrw/.panel-hook.XXXXXX)
  L=
  trap 'rm -f "$T"; [ -z "$L" ] || rm -f "$L"' EXIT
  if [ "$base" = "$A" ]; then
    cp -p "$A" "$A.aod-panel-backup-$(date +%Y%m%d-%H%M%S)"
    cp -p "$A" "$T"
  else
    # Chain the existing script without editing it.
    printf '#!/bin/sh\n. %s\n' "$base" > "$T"
    chmod 750 "$T"
  fi
  cat >> "$T" <<'HOOK'

# AOD_PANEL_BEGIN
if [ -f /systemrw/aod-panel/boot-enabled ]; then
    /bin/sh /systemrw/aod-panel/manage.sh start </dev/null >/dev/null 2>&1 &
fi
# AOD_PANEL_END
HOOK
  sh -n "$T"
  if [ "$target" != "$A" ]; then
    L=$(mktemp /configs/nonpersistant/.aod-panel.XXXXXX)
    rm -f "$L"
    ln -s "$A" "$L"
  fi
  mv -f "$T" "$A"
  if [ "$target" != "$A" ]; then
    if ! mv -f "$L" "$E"; then rm -f "$A"; exit 1; fi
  fi
  touch "$D/boot-enabled"
  sync
  echo 'Auto-start enabled. Verify after a normal reboot.'
  ;;
disable)
  rm -f "$D/boot-enabled"; sync
  echo 'Dashboard auto-start disabled. Use stop to stop it now.'
  ;;
status)
  systemctl status "$UNIT" --no-pager || true
  if [ -f "$D/boot-enabled" ]; then echo 'Auto-start marker enabled'; else echo 'Auto-start disabled'; fi
  ls -l "$E" 2>/dev/null || true
  ;;
fingerprint) openssl x509 -in "$D/cert.pem" -noout -fingerprint -sha256 ;;
*) echo 'Usage: manage.sh start|stop|enable|disable|status|fingerprint'; exit 2 ;;
esac
