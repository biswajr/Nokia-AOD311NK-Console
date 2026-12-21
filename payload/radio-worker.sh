#!/bin/sh
# Bounded, read-only radio sampler. Service restarts and boot preserve dashboard behavior.
D=/systemrw/aod-panel
R=/run/aod-panel-auth
umask 077
[ -d "$R" ] && [ ! -L "$R" ] || exit 1
exec 8>"$R/radio.lock"
flock -n 8 || exit 0
record(){
  { tail -n 59 "$R/radio.log" 2>/dev/null || true; printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1"; } > "$R/radio.log.new"
  mv -f "$R/radio.log.new" "$R/radio.log"
}
trap 'rm -f "$R/radio.next"; exit 0' INT TERM
record 'Radio collector started'
while :; do
 result=$(timeout 40 /bin/sh "$D/radio-probe.sh" 2>/dev/null)
 if [ -n "$result" ] && printf '%s' "$result" | jq -e '.ok==true and (.data.cells|type=="array") and (.data.sample|type=="number")' >/dev/null 2>&1; then
   printf '%s\n' "$result" > "$R/radio.next" && mv -f "$R/radio.next" "$R/radio.json"
   # Record status changes only, preserving useful diagnostics without log spam.
   current=$(printf '%s' "$result" | jq -r '.data|[.source, (.cells[0].tech // "unknown"), (.state // ""), (if ((.cells[0].RSRP|tonumber?) // 0)< -20 then "signal available" else "no signal reading" end)]|join(" | ")')
   if [ "$current" != "${previous:-}" ]; then record "$current"; previous=$current;fi
 else
   [ "${previous:-}" = 'Read failed' ] || record 'Read failed or timed out; retaining previous sample'
   previous='Read failed'
 fi
 interval=$(cat "$D/radio-interval" 2>/dev/null || true)
 case "$interval" in 1|3|5) ;; *) interval=5;; esac
 sleep "$interval" &
 wait $!
done
