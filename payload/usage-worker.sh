#!/bin/sh
# Cellular modem counters, not Linux interface counters.
umask 077
D=/systemrw/aod-panel
R=/run/aod-panel-auth
F=cellular-usage.json
exec 7>"$R/usage.lock"
flock -n 7 || exit 0
save_usage(){
 [ -s "$R/$F" ] || return 0
 cp "$R/$F" "$D/.cellular-usage-next" && mv -f "$D/.cellular-usage-next" "$D/$F"
}
trap 'save_usage;exit' TERM INT
boot=$(cat /proc/sys/kernel/random/boot_id)
while :; do
 state="$R/$F"
 [ -s "$state" ] || state="$D/$F"
 [ -s "$state" ] || state=/dev/null
 day=$(date +%Y-%m-%d); now=$(date +%s)
 if [ "$now" -gt 1704067200 ]; then
  sample=$(printf '%s' '{"action":"cellular_sample"}' | timeout 12 /bin/sh "$D/odu-api.sh" 7>&- | jq -ce 'select(.ok==true)|.data' 2>/dev/null)
  if [ -n "$sample" ]; then
   jq -cs --arg day "$day" --arg boot "$boot" --argjson n "$now" --argjson s "$sample" '
    (.[0] // {}) as $o |
    ($o.source=="Nokia.GetRadioStatistics" and $o.boot==$boot and $o.id==$s.id and ($o.rx|type=="number") and ($o.tx|type=="number") and $o.rx<=$s.rx and $o.tx<=$s.tx and $o.stamp<=$n and ($n-$o.stamp)<=120) as $valid |
    (if $valid then [$s.rx-$o.rx,$s.tx-$o.tx] else [0,0] end) as $delta |
    ($o.days // {}) as $days | ($days[$day] // [0,0]) as $a |
    {source:"Nokia.GetRadioStatistics",boot:$boot,id:$s.id,rx:$s.rx,tx:$s.tx,day:$day,stamp:$n,since:($o.since // $day),
     gaps:(($o.gaps // 0)+(if ($o|length)>0 and ($valid|not) then 1 else 0 end)),
     days:($days + {($day):[($a[0]+$delta[0]),($a[1]+$delta[1])]}|to_entries|sort_by(.key)|.[-62:]|from_entries)}' "$state" > "$R/.cellular-usage" &&
    mv "$R/.cellular-usage" "$R/$F"
   if [ "$((now-${last:-0}))" -ge 900 ]; then save_usage && last=$now; fi
  fi
 fi
 sleep 30 &
 wait $!
done
