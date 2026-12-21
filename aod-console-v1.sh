#!/bin/bash
# Nokia AOD311NK Console v1 — install on an already-rooted device.
set -euo pipefail
set +x
umask 077
export LC_ALL=C
export PATH=/usr/bin:/usr/sbin:/bin:/sbin

D=/systemrw/aod-panel
R=/run/aod-panel-auth
URL=https://192.168.0.1:8443
SCRIPTS=(admin-kdf.sh manage.sh odu-api.sh radio-probe.sh radio-worker.sh reset-password.sh start.sh usage-worker.sh)
ASSETS=(index.html aod-panel-api.cgi cert.cnf lighttpd.conf)
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# The release builder replaces this function with embedded payloads.
stage_payload() {
    cat > "$T/admin-kdf.sh" <<'NOKIA_CONSOLE_PAYLOAD_END'
#!/bin/sh
# Derive a verifier from the password on stdin, never from command arguments.
# Validate canonical base64 using only POSIX awk (including older firmware builds).
# Work with numeric byte values: no decoded password is stored or passed as argv.
if [ "${1:-}" = --validate-new ]; then
    LC_ALL=C awk '
    function byte(v) { if (v<32 || v>126) bad=1; count++ }
    BEGIN { alphabet="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/" }
    NR==1 {
      n=length($0)
      if (n<8 || n>24 || n%4!=0) {bad=1; next}
      for (i=1;i<=n;i+=4) {
        a=index(alphabet,substr($0,i,1))-1
        b=index(alphabet,substr($0,i+1,1))-1
        p=substr($0,i+2,1); q=substr($0,i+3,1)
        c=index(alphabet,p)-1; e=index(alphabet,q)-1
        if (a<0 || b<0) {bad=1; break}
        byte(a*4+int(b/16))
        if (p=="=") {
          if (i+3!=n || q!="=" || b%16!=0) bad=1
          break
        }
        if (c<0) {bad=1; break}
        byte((b%16)*16+int(c/4))
        if (q=="=") {
          if (i+3!=n || c%4!=0) bad=1
          break
        }
        if (e<0) {bad=1; break}
        byte((c%4)*64+e)
      }
    }
    NR>1 {bad=1}
    END {exit !(NR==1 && !bad && count>=4 && count<=16)}
    '
    exit $?
fi
salt=$1
case "$salt" in ''|*[!a-fA-F0-9]*) exit 1;; esac
[ "${#salt}" -eq 16 ] || exit 1
# Derive a 32-byte PBKDF2-HMAC-SHA256 verifier.
# ECB here is used only for -P (derive and print); no data is encrypted.
# CBC derives an unnecessary second block for the IV.
IFS= read -r credential || exit 1
out=$(printf '%s\n' "$credential" | openssl enc -aes-256-ecb -pbkdf2 -iter 600000 -md sha256 -S "$salt" -P -pass stdin 2>/dev/null) ||
  out=$(printf '%s\n' "$credential" | openssl enc -aes-256-cbc -pbkdf2 -iter 600000 -md sha256 -S "$salt" -P -pass stdin 2>/dev/null) || exit 1
unset credential
key=$(printf '%s\n' "$out" | sed -n 's/^key=//p')
case "$key" in ''|*[!a-fA-F0-9]*) exit 1;; esac
[ "${#key}" -eq 64 ] || exit 1
printf '%s\n' "$key"
NOKIA_CONSOLE_PAYLOAD_END
    cat > "$T/manage.sh" <<'NOKIA_CONSOLE_PAYLOAD_END'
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
NOKIA_CONSOLE_PAYLOAD_END
    cat > "$T/odu-api.sh" <<'NOKIA_CONSOLE_PAYLOAD_END'
#!/bin/sh
# Allowlisted Nokia AOD311NK operations. No arbitrary commands or client-supplied shell.
# Input: JSON object on stdin. Output: JSON object on stdout.
export LC_ALL=C
PATH=/usr/bin:/usr/sbin:/bin:/sbin
umask 077
D=/systemrw/aod-panel
Q='{"originator":"admin","paralist":[]}'
fail() { jq -cn --arg message "$1" '{ok:false,error:$message}'; exit 0; }
get() { timeout 5 ubus -t 4 call Nokia.GenericService "$1" "$Q" 2>/dev/null; }
call() { ubus -t 12 call Nokia.GenericService "$1" "$2" 2>/dev/null; }
good() { printf '%s' "$1" | jq -e '.result == 0' >/dev/null 2>&1; }
methods() { timeout 3 ubus -v list Nokia.GenericService 2>/dev/null | sed -n 's/^[[:space:]]*"\([A-Za-z0-9_]*\)".*/\1/p'; }
btstatus() {
  bt=Unavailable; btKind=none; rfId=''
  if command -v bluetoothctl >/dev/null; then
    b=$(timeout 3 bluetoothctl show 2>/dev/null | awk '/Powered:/{print $2;exit}')
    case "$b" in yes|no) bt=$b;btKind=controller;return;;esac
  fi
  command -v rfkill >/dev/null || return 0
  count=0
  for radio in /sys/class/rfkill/rfkill*; do
    [ -r "$radio/type" ] && [ "$(cat "$radio/type" 2>/dev/null)" = bluetooth ] || continue
    count=$((count+1)); rfId=${radio##*rfkill}; soft=$(cat "$radio/soft" 2>/dev/null); hard=$(cat "$radio/hard" 2>/dev/null)
  done
  [ "$count" = 1 ] || return 0
  case "$rfId" in ''|*[!0-9]*) return 0;;esac
  case "$hard:$soft" in
    1:*) bt=hardblocked;btKind=rfkill;;
    0:0) bt=unblocked;btKind=rfkill;;
    0:1) bt=blocked;btKind=rfkill;;
  esac
}

request=$(cat)
[ "${#request}" -le 4096 ] || fail 'Request too large'
action=$(printf '%s' "$request" | jq -er '.action|strings' 2>/dev/null) || fail 'Invalid request'
case "$action" in
health)
  cpu=$(awk '/^cpu /{print $2,$3,$4,$5,$6,$7,$8,$9;exit}' /proc/stat | jq -Rc 'split(" ")|map(tonumber)')
  cores=$(grep -c '^cpu[0-9]' /proc/stat)
  mem=$(awk '/^(MemTotal|MemFree|MemAvailable|Buffers|Cached|SwapTotal|SwapFree):/{gsub(":","",$1);print $1,$2}' /proc/meminfo | jq -Rsc 'split("\n")|map(select(length>0)|split(" ")|{key:.[0],value:(.[1]|tonumber)})|from_entries')
  percore=$(awk '/^cpu[0-9]/{print $1,$2,$3,$4,$5,$6,$7,$8,$9}' /proc/stat | jq -Rsc 'split("\n")|map(select(length>0)|split(" ")|{core:.[0],ticks:(.[1:]|map(tonumber))})')
  clocks=$(
    for c in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_cur_freq; do
      [ -r "$c" ] || continue
      val=$(cat "$c" 2>/dev/null)
      case "$val" in ''|*[!0-9]*) continue;; esac
      name=${c%/cpufreq/*};name=${name##*/}
      printf '%s %s\n' "$name" "$val"
    done | jq -Rsc 'split("\n")|map(select(length>0)|split(" ")|{core:.[0],mhz:(.[1]|tonumber/1000)})')
  load=$(awk '{print $1,$2,$3}' /proc/loadavg | jq -Rc 'split(" ")|map(tonumber)')
  disk=$(df -Pk /systemrw 2>/dev/null | tail -1 | awk '{print $2,$3,$4}' | jq -Rc 'split(" ")|map(tonumber)' 2>/dev/null) || disk=null
  temps=$(
    for z in /sys/class/thermal/thermal_zone*; do
      [ -r "$z/type" ] && [ -r "$z/temp" ] || continue
      v=$(cat "$z/temp" 2>/dev/null); name=$(cat "$z/type" 2>/dev/null)
      case "$v" in ''|*[!0-9-]*) continue;; esac
      printf '%s (%s)\t%s\n' "$name" "${z##*/}" "$v"
    done | jq -Rsc 'split("\n")|map(split("\t")|select(length==2)|{sensor:.[0],raw:(.[1]|tonumber?)}|select(.raw>= -40000 and .raw<=150000 and (.raw>=1000 or .raw<=-1000))|{sensor,celsius:(.raw/1000)})' 2>/dev/null)
  if [ -z "$temps" ] || [ "$temps" = '[]' ]; then
    temps=$(
      for f in /sys/class/hwmon/hwmon*/temp*_input; do
        [ -r "$f" ] || continue
        v=$(cat "$f" 2>/dev/null); name=$(cat "${f%/*}/name" 2>/dev/null); label=$(cat "${f%_input}_label" 2>/dev/null)
        case "$v" in ''|*[!0-9-]*) continue;; esac
        printf '%s %s\t%s\n' "$name" "${label:-${f##*/}}" "$v"
      done | jq -Rsc 'split("\n")|map(split("\t")|select(length==2)|{sensor:.[0],raw:(.[1]|tonumber?)}|select(.raw>= -40000 and .raw<=150000 and (.raw>=1000 or .raw<=-1000))|{sensor,celsius:(.raw/1000)})' 2>/dev/null)
  fi
  [ -n "$temps" ] || temps='[]'
  jq -cn --argjson cpu "$cpu" --argjson cores "$cores" --argjson percore "$percore" --argjson clocks "$clocks" --argjson mem "$mem" --argjson load "$load" --argjson disk "${disk:-null}" --argjson temps "${temps:-[]}" --arg up "$(cut -d' ' -f1 /proc/uptime)" --arg date "$(date '+%Y-%m-%d %H:%M:%S %z')" '{ok:true,data:{$cpu,$cores,$percore,$clocks,$mem,$load,$disk,temperature:(if ($temps|length)>0 then {average:([$temps[].celsius]|add/length),maximum:([$temps[].celsius]|max),count:($temps|length),cpu:([$temps[]|select(.sensor|startswith("cpuss-"))|.celsius]|if length>0 then add/length else null end),modem:([$temps[]|select(.sensor|startswith("modem-") or startswith("mdmss-") or startswith("mdmq6-"))|.celsius]|if length>0 then add/length else null end)} else null end),uptime:($up|tonumber),$date}}'
  ;;
radio)
  R=/run/aod-panel-auth
  collector=unknown
  if [ -f "$R/radio.lock" ]; then
    (exec 8>"$R/radio.lock"; flock -n 8) && collector=stopped || collector=running
  fi
  # Slurp the cache and select exactly one validated object. An old or malformed
  # cache, empty file and a cache containing only JSON null all get a waiting state.
  cached=''
  if [ -s "$R/radio.json" ]; then
    cached=$(jq -cs 'if length==1 and (.[0]|type)=="object" and .[0].ok==true and (.[0].data|type)=="object" and (.[0].data.cells|type)=="array" then .[0].data else null end' "$R/radio.json" 2>/dev/null)
  fi
  [ -n "$cached" ] || cached=null
  printf '%s\n' "$cached" | jq -c --arg now "$(date +%s)" --arg up "$(cut -d' ' -f1 /proc/uptime)" --arg collector "$collector" '
   (. // {cells:[],fields:[],source:"Waiting for collector",sample:null}) as $d |
   {ok:true,data:($d+{collector:$collector,age:(if ($d.sampleUptime|type)=="number" then ([0,(($up|tonumber)-$d.sampleUptime)]|max) elif ($d.sample|type)=="number" then ([0,(($now|tonumber)-$d.sample)]|max) else null end)})}'
  ;;
refresh_interval)
  if printf '%s' "$request" | jq -e 'has("seconds")|not' >/dev/null 2>&1; then
    interval=$(cat "$D/radio-interval" 2>/dev/null || true)
    case "$interval" in 1|3|5) ;; *) interval=5;; esac
    jq -cn --arg interval "$interval" '{ok:true,data:{seconds:($interval|tonumber)}}'
    exit 0
  fi
  interval=$(printf '%s' "$request" | jq -er '.seconds|select(.==1 or .==3 or .==5)') || fail 'Choose 1, 3 or 5 seconds'
  temp=$(mktemp "$D/.radio-interval.XXXXXX") || fail 'Cannot save refresh interval'
  printf '%s\n' "$interval" > "$temp" && mv -f "$temp" "$D/radio-interval" || { rm -f "$temp";fail 'Cannot save refresh interval'; }
  jq -cn --arg interval "$interval" '{ok:true,data:{seconds:($interval|tonumber)}}'
  ;;
logs)
  source=$(printf '%s' "$request" | jq -er '.source|strings' 2>/dev/null) || fail 'Choose a log source'
  case "$source" in
    radio) title='Radio collector'; raw=$(tail -n 60 /run/aod-panel-auth/radio.log 2>/dev/null);;
    ipa) title='IPA offload'; raw=$(timeout 8 sh /systemrw/offload/offload.sh status 2>&1);;
    kernel) title='Kernel log'; raw=$(timeout 3 dmesg 2>/dev/null | tail -n 80 | tail -c 12000);;
    system) title='Service log'
      raw=$(timeout 4 journalctl -q --no-pager -n 80 -u ipacm.service -u nokia-app.service -u aod-panel.service 2>/dev/null | tail -c 12000)
      if [ -z "$raw" ] || [ "$raw" = '-- No entries --' ]; then
        # Only related services; avoid returning unrelated provisioning/authentication logs.
        raw=$(timeout 3 logread 2>/dev/null | grep -Ei 'ipacm|aod-panel|nokia-app|cellularmgr' | tail -n 60 | tail -c 12000)
      fi;;
    *) fail 'Unsupported log source';;
  esac
  [ -n "$raw" ] || raw='No entries available from this source.'
  # Bounded text. JSON encoding prevents log contents from becoming markup.
  raw=$(printf '%s
' "$raw" | tail -n 100 | tail -c 14000)
  jq -cn --arg source "$title" --arg output "$raw" --arg sampled "$(date '+%Y-%m-%d %H:%M:%S %z')" '{ok:true,data:{$source,$output,$sampled}}'
  ;;

cellular_sample)
  # The native executable accepts two positional arguments.
  raw=$(timeout 7 /bin/Nokia.GenericService.GetRadioStatistics admin '[]' 2>/dev/null | awk '/^[[:space:]]*\{/{p=1} p')
  sample=$(printf '%s' "$raw" | jq -ces '
    select(length==1)|.[0]|select(.result==0 and (.FunctionResult|type=="object"))|.FunctionResult as $o |
    $o|to_entries|map(select(.key|endswith(" Bytes Received"))) |
    map(.key[0:-15] as $k |
      {id:$k,rx:(.value|tonumber?),tx:($o[$k+" Bytes Sent"]|tonumber?)}) |
    map(select(.rx>=0 and .tx>=0 and .rx<=9007199254740991 and .tx<=9007199254740991 and (.rx==(.rx|floor)) and (.tx==(.tx|floor)))) |
    select(length==1)|.[0]' 2>/dev/null) || fail 'No unique cellular WAN counter pair reported'
  [ -n "$sample" ] || fail 'Cellular WAN counters unavailable'
  printf '%s' "$sample" | jq -c '{ok:true,data:.}'
  ;;
cellular_usage)
  # Only the new, modem-derived worker history is exposed. Never fall back to
  # the old Linux interface history or represent it as carrier data.
  file=/run/aod-panel-auth/cellular-usage.json
  [ -s "$file" ] || file="$D/cellular-usage.json"
  if [ ! -s "$file" ]; then
    jq -cn '{ok:true,data:{available:false,note:"Waiting for modem counters"}}'
    exit 0
  fi
  now=$(date +%s)
  jq -ce --arg now "$now" --arg today "$(date +%Y-%m-%d)" '
    select(.source=="Nokia.GetRadioStatistics" and (.rx|type=="number") and (.tx|type=="number") and (.days|type=="object")) |
    {ok:true,data:{available:true,rx,tx,since,stamp,days,today:$today,age:([0,($now|tonumber)-.stamp]|max),gaps:(.gaps // 0)}}' "$file" 2>/dev/null ||
    jq -cn '{ok:true,data:{available:false,note:"Cellular counter history unavailable"}}'
  ;;

details)
  ports=$(timeout 5 /usr/sbin/switch port dump 2>/dev/null | awk '$1=="1"||$1=="2"{print "LAN "$1": "$2" "$3" "$4}')
  sockets=$(netstat -lnt 2>/dev/null | awk '$1~/^tcp/ && $6=="LISTEN" && $4~/:(22|2222|23|2323)$/{print $4}')
  lan=$(ip -o -4 addr show dev bridge0 2>/dev/null | awk '{print $4;exit}')
  addresses=$(ip -o addr show 2>/dev/null | awk '$2~/^rmnet_data/ && /scope global/{print $2,$4}')
  peers=$(ip -4 neigh show dev bridge0 2>/dev/null | awk '/lladdr/ && !/FAILED|INCOMPLETE/{print $1,$3,$NF}')
  leases=''; src=''
  for f in /tmp/dhcp.leases /var/lib/misc/dnsmasq.leases /var/run/dnsmasq.leases /var/lib/dnsmasq/dnsmasq.leases /data/dhcp.leases /etc/data/dhcp.leases /var/run/dhcp.leases; do
    [ -f "$f" ] && [ -r "$f" ] || continue
    src=$f
    leases=$(awk -v n="$(date +%s)" '$1~/^[0-9]+$/ && ($1==0 || $1>n) && $2~/:/ && $3~/^[0-9.]+$/{print $3,$2,$4; if(++cnt==128)exit}' "$f")
    break
  done
  dhcp=$(netstat -lnu 2>/dev/null | awk '$4~/:67$/{print $4}')
  btstatus
  jq -cn --arg ports "$ports" --arg lan "$lan" --arg wan "$addresses" --arg sockets "$sockets" --arg peers "$peers" --arg leases "$leases" --arg src "$src" --arg dhcp "$dhcp" --arg bt "$bt" --arg btKind "$btKind" --arg routes "$(ip -4 route show default 2>/dev/null)" --arg routes6 "$(ip -6 route show default 2>/dev/null)" '{ok:true,data:{$ports,$lan,$wan,$sockets,$peers,$leases,$src,$dhcp,$bt,$btKind,$routes,$routes6}}'
  ;;
imei)
  id=$(timeout 3 cfgcli -g InternetGatewayDevice.WANDevice.2.X_ALU-COM_Cellular.Interface.1.IMEI 2>/dev/null | sed -n 's/^.*IMEI=//p' | grep -E '^[0-9]{14,16}$' | head -1)
  [ -n "$id" ] || fail 'IMEI unavailable on this firmware'
  jq -cn --arg imei "$id" '{ok:true,data:{$imei}}'
  ;;
bluetooth)
  value=$(printf '%s' "$request" | jq -er '.value|select(.=="on" or .=="off")') || fail 'Invalid Bluetooth setting'
  btstatus
  case "$btKind:$bt" in
    controller:yes|controller:no) timeout 6 bluetoothctl power "$value" >/dev/null 2>&1 || fail 'Bluetooth change rejected';;
    rfkill:blocked|rfkill:unblocked)
      case "$value" in on) op=unblock;; off) op=block;; esac
      timeout 6 rfkill "$op" "$rfId" >/dev/null 2>&1 || fail 'Bluetooth radio change rejected';;
    *) fail 'No controllable Bluetooth controller or radio';;
  esac
  btstatus
  case "$value:$btKind:$bt" in
   on:controller:yes|off:controller:no) jq -cn '{ok:true,message:"Bluetooth controller power verified"}';;
   on:rfkill:unblocked|off:rfkill:blocked) jq -cn '{ok:true,message:"Bluetooth RF block state verified"}';;
   *) fail 'Bluetooth change unconfirmed';;
  esac
  ;;
status)
  route4=$(ip -4 route show default 2>/dev/null)
  route6=$(ip -6 route show default 2>/dev/null)
  wanif=$(printf '%s\n%s\n' "$route4" "$route6" | awk '{for(i=1;i<NF;i++)if($i=="dev" && $(i+1)~/^rmnet_data[0-9]+$/){print $(i+1);exit}}')
  wanmtu=''; routemtu=''
  if [ -n "$wanif" ]; then
    wanmtu=$(cat "/sys/class/net/$wanif/mtu" 2>/dev/null)
    routemtu=$(printf '%s\n%s\n' "$route4" "$route6" | awk -v w="$wanif" '{found=0;mtu="";for(i=1;i<NF;i++){if($i=="dev" && $(i+1)==w)found=1;if($i=="mtu")mtu=$(i+1)}if(found && mtu!=""){print mtu;exit}}')
  fi
  apn=$(get GetAPN); mode=$(get GetCellularAccessConfig); sim=$(get GetSIMInfo); net=$(get GetCellularNetworkIdentification)
  apn=$(printf '%s' "$apn" | jq -ce 'select(.result==0 and (.FunctionResult.APNList|type=="array"))|[.FunctionResult.APNList[]? | {APNInstanceID,AccessPointName,ConnectionState,IPv4,IPv6,WorkMode,IPv4Address,IPv6Address,DNSAddressV4,DNSAddressV6,MTUSize,AuthenticationMode}]' 2>/dev/null) || apn=null
  mode=$(printf '%s' "$mode" | jq -ce 'select(.result==0 and (.FunctionResult|type=="object"))|.FunctionResult|{AccessModeNo,AccessModeBrief,NetworkSlicingEnable}' 2>/dev/null) || mode=null
  sim=$(printf '%s' "$sim" | jq -ce 'select(.result==0 and (.FunctionResult|type=="object"))|.FunctionResult|{SIMType,SIMStatus,ActiveSIMSlot,SIMSlot,ESIMStatus}' 2>/dev/null) || sim=null
  net=$(printf '%s' "$net" | jq -ce 'select(.result==0 and (.FunctionResult|type=="object"))|.FunctionResult|{Name,MCC,MNC,PLMN,NetworkName,RegistrationStatus,RoamingStatus}' 2>/dev/null) || net=null
  # Some vendor builds return empty stdout on unsuccessful reads.
  [ -n "$apn" ] || apn=null
  [ -n "$mode" ] || mode=null
  [ -n "$sim" ] || sim=null
  [ -n "$net" ] || net=null
  offload='Not installed'
  if [ -r /systemrw/offload/offload.sh ]; then offload=$(timeout 7 sh /systemrw/offload/offload.sh status 2>&1); fi
  boot=$(cat /systemrw/offload/bootcount 2>/dev/null || true)
  sshd=$(systemctl is-active aod-root-ssh.service 2>/dev/null || true)
  webadmin=$(timeout 3 cfgcli -g InternetGatewayDevice.X_Authentication.WebAccount.Enable 2>/dev/null | grep -oE '(true|false)$' | tail -1)
  operator=$(timeout 3 ri_host dump 2>/dev/null | sed -n 's/^OperatorID:[[:space:]]*//p' | head -1)
  up=$(cut -d. -f1 /proc/uptime)
  mem=$(awk '/^MemAvailable:/{print int($2/1024)}' /proc/meminfo)
  methods=$(methods | jq -Rsc 'split("\n")|map(select(length>0))')
  jq -cn --arg wanif "$wanif" --arg wanmtu "$wanmtu" --arg routemtu "$routemtu" --argjson apn "$apn" --argjson mode "$mode" --argjson sim "$sim" --argjson network "$net" --argjson methods "${methods:-[]}" --arg kernel "$(uname -r)" --arg architecture "$(uname -m)" --arg build "$(sed -n 's/.*Code version : \([^ ]*\).*/\1/p' /webs/web_whw/index.html 2>/dev/null | head -1)" --arg uptime "$up" --arg memory "$mem" --arg offload "$offload" --arg guard "$boot" --arg operator "$operator" --arg sshd "$sshd" --arg webadmin "$webadmin" '{ok:true,data:{wanInfo:{interface:$wanif,mtu:$wanmtu,routeMtu:$routemtu},apns:$apn,mode:$mode,sim:$sim,network:$network,methods:$methods,kernel:$kernel,architecture:$architecture,build:$build,uptime:$uptime,memory:$memory,offload:$offload,bootcount:$guard,operator:$operator,ssh:$sshd,superadmin:$webadmin}}'
  ;;
apn)
  name=$(printf '%s' "$request" | jq -er '.apn|strings' 2>/dev/null) || fail 'Invalid APN'
  instance=$(printf '%s' "$request" | jq -er '.instance|numbers|select(.>0 and .==floor)' 2>/dev/null) || fail 'Invalid APN instance'
  case "$name" in ''|*[!a-zA-Z0-9._-]*) fail 'APN contains invalid characters';; esac
  [ "${#name}" -le 100 ] || fail 'APN too long'
  old=$(get GetAPN); good "$old" || fail 'Could not load existing APN'
  target=$(printf '%s' "$old" | jq -ce --argjson id "$instance" --arg n "$name" '[.FunctionResult.APNList[]|select(.APNInstanceID==$id)|.AccessPointName=$n]|select(length==1)|{originator:"admin",paralist:.}' 2>/dev/null) || fail 'APN instance not found'
  mkdir -p "$D/backups" || fail 'Could not prepare backup'
  chmod 700 "$D/backups"
  # Keep one protected rollback snapshot, not a growing collection.
  backup=$(mktemp "$D/backups/.apn.XXXXXX") || fail 'Could not create backup'
  printf '%s\n' "$old" > "$backup" && mv -f "$backup" "$D/backups/apn-last.json" || fail 'APN backup failed'
  out=$(call ModifyAPN "$target")
  good "$out" || fail 'Nokia ModifyAPN rejected or timed out; refresh to check actual state'
  jq -cn '{ok:true,message:"APN update accepted. Cellular service may reconnect."}'
  ;;
mode)
  mode=$(printf '%s' "$request" | jq -er '.mode|numbers|select(.==1 or .==2 or .==3 or .==4)' 2>/dev/null) || fail 'Invalid mode'
  old=$(get GetCellularAccessConfig); good "$old" || fail 'Could not load current network mode'
  # Preserve current network slicing setting instead of silently disabling it.
  payload=$(printf '%s' "$old" | jq -ce --argjson m "$mode" 'select(.FunctionResult.NetworkSlicingEnable|type=="boolean")|{originator:"admin",paralist:[{AccessModeNo:$m,NetworkSlicingEnable:.FunctionResult.NetworkSlicingEnable}]}' 2>/dev/null) || fail 'Could not build network mode update'
  out=$(call SetCellularAccessConfig "$payload")
  good "$out" || fail 'Network mode request rejected or timed out; refresh to verify'
  jq -cn '{ok:true,message:"Network mode update accepted. Refresh after modem reconnects."}'
  ;;
ping)
  out=$(ping -c 3 -W 2 8.8.8.8 2>&1); rc=$?
  jq -cn --arg output "$out" --argjson rc "$rc" '{ok:true,data:{output:$output,reachable:($rc==0)}}'
  ;;
ipa)
  value=$(printf '%s' "$request" | jq -er '.value|strings' 2>/dev/null) || fail 'Invalid IPA action'
  case "$value" in on|off|relearn) ;; *) fail 'Unsupported IPA action';; esac
  [ -r /systemrw/offload/offload.sh ] || fail 'IPA is not installed'
  out=$(timeout 30 sh /systemrw/offload/offload.sh "$value" 2>&1); rc=$?
  jq -cn --arg output "$out" --argjson rc "$rc" '{ok:($rc==0),message:$output,error:(if $rc==0 then null else "IPA command failed" end)}'
  ;;
reboot)
  [ "$(printf '%s' "$request" | jq -r '.confirm')" = REBOOT ] || fail 'Reboot confirmation required'
  systemd-run --no-block --unit=aod-panel-reboot /bin/sh -c 'sleep 3; sync; reboot' >/dev/null 2>&1 || fail 'Could not schedule reboot'
  jq -cn '{ok:true,message:"Reboot scheduled in 3 seconds."}'
  ;;
*) fail 'Unsupported action';;
esac
NOKIA_CONSOLE_PAYLOAD_END
    cat > "$T/radio-probe.sh" <<'NOKIA_CONSOLE_PAYLOAD_END'
#!/bin/sh
# Read-only radio reader for Nokia AOD311NK. Native CLI first, cfgcli fallback.
export LC_ALL=C
PATH=/usr/bin:/usr/sbin:/bin:/sbin
umask 077
C=InternetGatewayDevice.WANDevice.2.X_ALU-COM_Cellular.Interface.1
cfg() { timeout 2 cfgcli -g "$1" 2>/dev/null | awk -v k="$1=" 'index($0,k)==1{print substr($0,length(k)+1);exit}'; }
native() {
  # GetRadioConfig can print "cfg_getObj return -1" before a valid JSON response.
  timeout 5 "$1" admin '[]' 2>/dev/null |
    awk '/^[[:space:]]*\{/{p=1} p' |
    jq -cs 'if length==1 and (.[0]|type)=="object" and .[0].result==0 and (.[0].FunctionResult|type)=="object" then .[0].FunctionResult else {} end' 2>/dev/null
}
status=$(native Nokia.GenericService.GetRadioStatus)
config=$(native Nokia.GenericService.GetRadioConfig)
[ -n "$status" ] || status='{}'
[ -n "$config" ] || config='{}'
state=$(cfg "$C.Status")
net=$(cfg "$C.NetworkInUse")
native_cells=$(printf '%s\n%s\n' "$status" "$config" | jq -cs '
  def n($v;$lo;$hi): [($v|tonumber?)|select(. >= $lo and . <= $hi)][0];
  def b($v): if $v==null or $v=="" or ($v|tostring)=="-32768" or ($v|tostring)=="4294967295" or $v=="failed" or $v=="0" or $v==0 then null else $v end;
  .[0] as $s | .[1] as $c |
  [{tech:"5G NR",RSRP:n($s.NRRSRP;-160;-20),RSRQ:n($s.NRRSRQ;-60;0),
    RSSI:n($s.NRRSSI;-150;-1),SNR:n($s.NRSNR;-50;100),SINR:null,
    Band:b($c.NRBAND),PCI:n($c.NRPCI;0;1007),
    ARFCN:n($c.NREARFCN;0;3279165),CellID:n($c.NRNCI;0;68719476735),
    Level:n($s.NRRSRPStrengthIndex;0;100)},
   {tech:"LTE",RSRP:n($s.LTERSRP;-160;-20),RSRQ:n($s.LTERSRQ;-60;0),
    RSSI:n($s.LTERSSI;-150;-1),SNR:n($s.LTESNR;-50;100),SINR:null,
    Band:b($c.LTEBand),PCI:n($c.LTEPCI;0;503),
    ARFCN:n($c.LTEEARFCN;0;262143),CellID:null,Level:n($s.LTERSRPStrengthIndex;0;100)}]
  | map(select(.RSRP!=null))' 2>/dev/null)
[ -n "$native_cells" ] || native_cells='[]'
fields=$(printf '%s\n%s\n' "$status" "$config" | jq -cs '[.[]|keys[]]|unique' 2>/dev/null)
[ -n "$fields" ] || fields='[]'
source='Nokia native RadioStatus / RadioConfig'
cells=$native_cells
# If the native getter is missing/unavailable, retain the cellular data-model fallback.
if [ "$cells" = '[]' ]; then
  source='Cellular data model'
  fb=$(
    for k in RSRP RSRQ RSSI SNR SINR CurrentBand; do printf '%s=%s\n' "$k" "$(cfg "$C.$k")"; done |
      jq -Rsc 'split("\n")|map(select(length>0)|index("=") as $i|select($i!=null and $i>0)|{key:.[:$i],value:.[$i+1:]})|from_entries' 2>/dev/null
  )
  [ -n "$fb" ] || fb='{}'
  cells=$(printf '%s' "$fb" | jq -c --arg state "$state" '
    def n($v;$lo;$hi): [($v|tonumber?)|select(. >= $lo and . <= $hi)][0];
    def b: if .==null or .=="" or .=="0" or .=="-1" or .=="-32768" then null else . end;
    [{tech:"Cellular data model",RSRP:n(.RSRP;-160;-20),RSRQ:n(.RSRQ;-60;0),RSSI:n(.RSSI;-150;-1),SNR:n(.SNR;-50;100),SINR:n(.SINR;-50;100),Band:(.CurrentBand|b)}]
    |map(select(.RSRP!=null and ($state|ascii_downcase)!="down"))' 2>/dev/null)
fi
[ -n "$cells" ] || cells='[]'
# Do not infer the radio technology from configured network mode or a band alone.
printf '%s\n%s\n' "$cells" "$fields" | jq -cs --arg source "$source" --arg state "$state" --arg net "$net" --arg time "$(date +%s)" --arg up "$(cut -d' ' -f1 /proc/uptime)" '
  {ok:true,data:{cells:.[0],fields:.[1],state:$state,net:$net,band:(.[0][0].Band // null),source:$source,sample:($time|tonumber),sampleUptime:($up|tonumber)}}'
NOKIA_CONSOLE_PAYLOAD_END
    cat > "$T/radio-worker.sh" <<'NOKIA_CONSOLE_PAYLOAD_END'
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
NOKIA_CONSOLE_PAYLOAD_END
    cat > "$T/reset-password.sh" <<'NOKIA_CONSOLE_PAYLOAD_END'
#!/bin/bash
# Local root-only dashboard password recovery. Does not change router/SSH credentials.
set -eu
set +x
umask 077
export LC_ALL=C
D=/systemrw/aod-panel
R=/run/aod-panel-auth
[ "$(id -u)" = 0 ] && [ -t 0 ] || { echo 'Run from an interactive root shell.';exit 1; }
[ -f "$D/admin.salt" ] && [ -f "$D/admin-kdf.sh" ] && [ ! -L "$D/admin.verifier" ] || exit 1
IFS= read -rs -p 'New dashboard password (4-16 printable ASCII characters): ' pw
echo
IFS= read -rs -p 'Confirm dashboard password: ' confirm
echo
[ "$pw" = "$confirm" ] && [ "${#pw}" -ge 4 ] && [ "${#pw}" -le 16 ] || { echo 'Password mismatch or invalid length.';exit 1; }
case "$pw" in *[![:print:]]*) echo 'Use printable ASCII only.';exit 1;; esac
mkdir -p "$R"
chmod 700 "$R"
exec 9>"$R/lock"
flock -n 9 || { echo 'Dashboard busy. Retry after a moment.';exit 1; }
salt=$(cat "$D/admin.salt")
verifier=$(printf '%s' "$pw" | openssl base64 -A | sh "$D/admin-kdf.sh" "$salt")
unset pw confirm
[ "${#verifier}" = 64 ] || exit 1
tmp=$(mktemp "$D/.verifier.XXXXXX")
trap 'rm -f "$tmp"' EXIT
printf '%s\n' "$verifier" > "$tmp"
mv -f "$tmp" "$D/admin.verifier"
rm -f "$D/admin-session" "$R/admin-session" "$R/attempts"
sync
echo 'Dashboard password reset. Sign in as admin.'
NOKIA_CONSOLE_PAYLOAD_END
    cat > "$T/start.sh" <<'NOKIA_CONSOLE_PAYLOAD_END'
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
NOKIA_CONSOLE_PAYLOAD_END
    cat > "$T/usage-worker.sh" <<'NOKIA_CONSOLE_PAYLOAD_END'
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
NOKIA_CONSOLE_PAYLOAD_END
    cat > "$T/index.html" <<'NOKIA_CONSOLE_PAYLOAD_END'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="dark"><meta name="referrer" content="no-referrer">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; form-action 'self'">
<title>Nokia AOD311NK Console</title>
<style>
:root{color-scheme:dark;--bg:#0d1117;--card:#151b23;--line:#29323d;--text:#e6edf3;--dim:#98a7b5;--accent:#73d9b5;--blue:#9cbcf5;--warn:#f1cb8f;--red:#f0a1a1}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:15px/1.5 system-ui,-apple-system,sans-serif}button,input,select{font:inherit}a{color:var(--blue);text-decoration:none}button{border:1px solid var(--line);background:#1d2631;color:var(--text);border-radius:8px;padding:10px 14px;min-height:42px;font-weight:600;cursor:pointer}button:disabled{opacity:.45;cursor:not-allowed}button:not(:disabled):hover{border-color:var(--accent)}button.primary{background:var(--accent);color:#10251e;border-color:var(--accent)}button.danger{color:var(--red)}input:not([type=checkbox]),select{width:100%;padding:11px;border:1px solid var(--line);border-radius:8px;background:#0f151d;color:var(--text);min-width:0}input:focus-visible,select:focus-visible,button:focus-visible,a:focus-visible,summary:focus-visible{outline:2px solid var(--accent);outline-offset:2px}h1,h2,h3,p{margin:0}h1{font-size:20px;font-weight:700;letter-spacing:-.02em}h2{font-size:16px;font-weight:650}h3{font-size:15px;font-weight:650}.shell{max-width:1020px;padding:18px;margin:auto}.head{display:flex;align-items:center;justify-content:space-between;gap:12px;flex-wrap:wrap;padding-bottom:16px}.meta,.sub,small{font-size:12px;color:var(--dim)}.meta{margin-top:3px}.right,.actions,.linehead{display:flex;gap:8px;align-items:center;flex-wrap:wrap}.linehead{justify-content:space-between;margin-bottom:14px}.actions>*{flex:1 1 auto}.tabs{display:grid;grid-template-columns:repeat(5,minmax(0,1fr));gap:3px;border:1px solid var(--line);border-radius:11px;padding:4px;background:#10161d;margin-bottom:16px}.tabs button{padding:10px 4px;min-height:42px;border:0;background:transparent;color:var(--dim);font-weight:600}.tabs button[aria-selected=true]{background:#23352f;color:var(--accent)}.stack{display:grid;gap:12px}.columns{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px;align-items:start}.card{min-width:0;padding:16px;background:var(--card);border:1px solid var(--line);border-radius:12px}.status{display:flex;gap:6px;align-items:center;color:var(--dim);font-size:12px}.status::before{content:"";width:7px;height:7px;background:currentColor;border-radius:50%}.good{color:var(--accent)}.bad{color:var(--red)}.warn{color:var(--warn)}.badge{font-size:12px;font-weight:600;color:var(--dim);padding:3px 7px;background:#202a34;border-radius:6px}.badge.good{color:var(--accent);background:#1a352c}.badge.warn{color:var(--warn);background:#382d20}.carrier{font-size:27px;font-weight:700;line-height:1.2}.summary{display:flex;justify-content:space-between;gap:12px;align-items:start}.signal{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:10px;margin-top:14px}.tile{background:#0f151d;border:1px solid #242c36;border-radius:9px;padding:12px;min-width:0}.tile span{display:block;color:var(--dim);font-size:12px}.tile strong{display:block;font-size:19px;margin-top:5px;font-variant-numeric:tabular-nums;overflow-wrap:anywhere}.tile .unit{font-size:12px;font-weight:400;color:var(--dim);display:inline}.kv{margin:8px 0 0}.kv>div{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1.3fr);gap:12px;align-items:start;padding:9px 0;border-top:1px solid #242c36}.kv dt{color:var(--dim);font-size:13px}.kv dd{margin:0;text-align:right;overflow-wrap:anywhere;white-space:pre-line;font-size:13px;font-variant-numeric:tabular-nums}.field{display:block;font-size:13px;color:var(--dim);margin:12px 0 6px}.note{font-size:13px;color:var(--dim);line-height:1.45;margin-top:9px}.metric{margin-top:12px}.metric-top{display:flex;justify-content:space-between;gap:8px;font-size:13px}.meter{width:100%;height:7px;border-radius:8px;display:block;margin-top:8px;appearance:none;border:none;background:#2b343f}.meter::-webkit-progress-bar{background:#2b343f;border-radius:8px}.meter::-webkit-progress-value{background:var(--accent);border-radius:8px}.meter::-moz-progress-bar{background:var(--accent);border-radius:8px}.modes{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:8px}.modes .selected{border-color:var(--accent);color:var(--accent);background:#1a312a}.divider{border:0;border-top:1px solid var(--line);margin:14px 0}details{margin-top:12px}summary{cursor:pointer;font-size:13px;color:var(--blue)}pre{white-space:pre-wrap;overflow-wrap:anywhere;margin:12px 0 0;padding:12px;background:#0f151d;border:1px solid var(--line);border-radius:8px;font-size:12px;max-height:280px;overflow:auto}table{width:100%;border-collapse:collapse;font-size:13px}th,td{text-align:left;padding:9px 6px;border-bottom:1px solid var(--line);overflow-wrap:anywhere}th{color:var(--dim);font-size:12px;font-weight:500}.scroll{overflow-x:auto}.login{max-width:390px;margin:10vh auto}.login label{display:block}.check{display:flex!important;gap:8px;align-items:center;margin:16px 0;font-size:14px}.check input{width:18px;height:18px}.login button{width:100%}.error{color:var(--red);margin-top:12px;font-size:13px}.toast{position:fixed;bottom:18px;left:50%;transform:translateX(-50%);width:min(92vw,500px);z-index:5;background:#203129;color:#e7fff3;border:1px solid #527b65;padding:14px;border-radius:10px;box-shadow:0 10px 40px #0008;font-size:14px}.toast.error{background:#382528;color:#ffd6d6;border-color:#745054}dialog{max-width:min(94vw,420px);color:var(--text);background:var(--card);border:1px solid var(--line);border-radius:12px;padding:20px}dialog::backdrop{background:#0009}dialog .actions{margin-top:18px}footer{margin:18px 0 0;text-align:center;color:var(--dim);font-size:12px}[hidden]{display:none!important}
@media(max-width:740px){.shell{padding:12px}.columns{grid-template-columns:1fr}.card{padding:14px}.head{gap:8px}.signal{gap:6px}.tile{padding:10px}.tile strong{font-size:17px}.right button{padding:8px 11px;min-height:38px}.tabs button{font-size:13px}.kv dd,.kv dt{font-size:13px}.carrier{font-size:24px}}
@media(max-width:380px){.shell{padding:9px}.card{padding:12px}.signal{grid-template-columns:repeat(2,minmax(0,1fr))}.head{align-items:start}.tabs button{font-size:12px}}
/* Desktop-mode browsers on handheld screens still receive a single-column layout. */
@media(pointer:coarse) and (orientation:portrait){.shell{max-width:740px}.columns{grid-template-columns:1fr}}

/* Compact metric layout. */
:root{--bg:#0b1118;--card:#141c26;--line:#2b3644;--text:#edf4fa;--dim:#a1b0bf;--accent:#78dfb4}
body{font-size:16px}.shell{max-width:1120px}.head{padding-top:4px}.meta{font-size:13px}.card{padding:18px}.linehead{margin-bottom:12px}.kv dt,.kv dd{font-size:14px}.tile strong{font-size:21px}.tabs{position:sticky;top:0;z-index:2;box-shadow:0 6px 18px #0003}.signalbox{background:#101821;border:1px solid var(--line);border-radius:10px;padding:14px;margin:15px 0 2px}.signalbox .metric-top{align-items:center}.signalbox strong{font-size:24px;color:var(--accent)}.signalbox strong.warn{color:var(--warn)}.signalbox .meter{height:9px}.signalbox .sub{margin-top:7px}.sectionlabel{margin-top:18px;font-size:12px;font-weight:650;color:var(--dim);text-transform:uppercase;letter-spacing:.05em}.logview{font-family:ui-monospace,SFMono-Regular,Consolas,monospace;font-size:12px;max-height:380px;min-height:90px;line-height:1.5}.log-controls{display:grid;grid-template-columns:minmax(0,1fr) auto auto;gap:8px;align-items:center}.log-controls input,.log-controls select{width:100%}.temp-summary{display:flex;gap:12px;align-items:center;margin:12px 0 6px}.temp-summary strong{font-size:23px}.temp-summary span{font-size:12px;color:var(--dim)}.readstate{font-size:12px;color:var(--dim)}#radioFull h3{margin-top:16px;color:var(--blue)}#radioFull .kv{margin:7px 0 16px}
@media(max-width:740px){.card{padding:15px}.shell{padding:12px}.tabs button{font-size:12px;min-height:44px}.kv dt,.kv dd{font-size:13px}.tile strong{font-size:17px}.head .right{width:100%;justify-content:flex-end}.head .right .status{margin-right:auto}.log-controls{grid-template-columns:1fr auto auto}.log-controls button{padding:9px 10px}.signalbox strong{font-size:21px}}
@media(max-width:380px){.tabs button{font-size:11px}.card{padding:12px}.signalbox{padding:12px}.tile strong{font-size:16px}}
/* Responsive controls. */
.refresh-control{display:flex;align-items:center;gap:6px;color:var(--dim);font-size:12px}.refresh-control select{width:auto;padding:8px;min-height:38px}
.password-field{display:grid;grid-template-columns:minmax(0,1fr) auto;gap:6px}.password-field button{width:auto}.login{margin:8vh auto;max-width:420px}.login details button{margin-top:8px}.login h2{font-size:22px}.stock-link{display:inline-block;padding:10px 0;color:var(--blue)}.kv>div{gap:8px}.kv dt{overflow-wrap:anywhere}.kv dd{font-weight:500}.tabs{overflow-x:auto}.refresh-control span{white-space:nowrap}
@media(max-width:480px){.head .right{flex-wrap:wrap;justify-content:flex-start}.head .right .status{flex-basis:100%;margin:0}.refresh-control{flex:1}.right button{flex:0 0 auto}.login{margin:35px auto}.tabs button{padding:9px 8px}}
@media print{body{background:white;color:black}.card{background:white;color:black;border:1px solid #ccc}.kv dt,.note,.meta,.sub,small{color:#333}.head .right,.tabs,button,dialog,.toast{display:none!important}.shell{max-width:none;padding:0}.card{break-inside:avoid}.tile{background:white;color:black}.signalbox{background:white;color:black}.kv dd{color:black}}
/* Connection state is separate from the local dashboard connectivity. */
.data-state{display:inline-flex;gap:8px;align-items:center;font-size:13px;font-weight:650;color:var(--dim);margin-top:7px}
.data-state:before{content:"";width:9px;height:9px;border-radius:50%;background:currentColor;flex:none}
.data-state.up{color:#78dfb4}.data-state.up:before{animation:data-pulse 1.8s ease-out infinite}
.data-state.down{color:#ff9999}.data-state.stale{color:var(--warn)}
@keyframes data-pulse{0%{box-shadow:0 0 0 0 #78dfb488}75%,100%{box-shadow:0 0 0 6px #78dfb400}}
@media(prefers-reduced-motion:reduce){.data-state.up:before{animation:none}}
/* Project attribution and version stay out of the management header. */
.console-footer{display:flex;flex-wrap:wrap;justify-content:center;align-items:center;gap:6px;padding:20px 0 8px;font-size:12px;color:var(--dim)}
.console-footer a{color:var(--dim);text-decoration:none}.console-footer a:hover,.console-footer a:focus-visible{color:var(--accent);text-decoration:underline}
</style>
<meta name="application-name" content="Nokia AOD311NK Console v1">
</head>
<body>
<div class="shell">
<header class="head"><div><h1>Nokia AOD311NK</h1></div><div class="right"><span id="connection" class="status">Checking session…</span><label id="refreshControl" class="refresh-control" hidden><span>Poll</span><select id="refreshInterval" aria-label="Refresh interval"><option value="1">1 sec</option><option value="3">3 sec</option><option value="5" selected>5 sec</option></select></label><button id="refresh" hidden>Refresh now</button><button id="logout" hidden>Sign out</button></div></header>
<section class="card login" id="login" hidden>
<h2>Sign in to your router</h2>
<p class="note">Manage your Nokia AOD311NK locally.</p>
<form id="loginForm">
<label class="field" for="username">Username</label><input id="username" name="username" autocomplete="username" autocapitalize="none" spellcheck="false" value="admin" required>
<label class="field" for="password">Password</label><div class="password-field"><input id="password" name="password" type="password" autocomplete="current-password" maxlength="16" required><button id="togglePassword" type="button" aria-label="Show password">Show</button></div>
<label class="check"><input id="remember" type="checkbox">Remember me for 30 days</label>
<button class="primary" id="signin" type="submit" disabled>Checking session…</button><p id="loginError" class="error" role="alert"></p>
</form>
<details><summary>Forgot password?</summary><p class="note">If you have root SSH access, run the following recovery command. It resets only the dashboard password.</p><pre id="resetCommand">/bin/bash /systemrw/aod-panel/reset-password.sh</pre><button id="copyReset" type="button">Copy command</button></details>
</section>
<main id="panel" hidden>
<nav class="tabs" aria-label="Console sections" role="tablist">
<button aria-selected="true" role="tab" aria-controls="overview" data-tab="overview">Overview</button>
<button aria-selected="false" role="tab" aria-controls="cellular" data-tab="cellular">Cellular</button>
<button aria-selected="false" role="tab" aria-controls="network" data-tab="network">Network</button>
<button aria-selected="false" role="tab" aria-controls="system" data-tab="system">System</button>
<button aria-selected="false" role="tab" aria-controls="logs" data-tab="logs">Logs</button>
</nav>
<div id="overview" class="stack" role="tabpanel">
<section class="card">
<div class="summary"><div><h2 class="carrier" id="carrier">—</h2><div id="dataConnection" class="data-state" role="status">Checking data connection</div><p class="note" id="connectionInfo">Reading modem...</p></div><span id="simBadge" class="badge">—</span></div>
<div class="signalbox"><div class="metric-top"><span>Estimated signal quality</span><strong id="strength">—</strong></div><progress id="strengthMeter" class="meter" value="0" max="100" hidden></progress><div class="sub" id="signalSource">Waiting for radio data</div></div><div class="signal" id="signal"></div>
<dl class="kv" id="radioMain"></dl>
<div class="linehead" style="margin-top:12px;margin-bottom:0"><small id="radioTime">Waiting for radio data</small><button data-go="cellular">Cellular settings</button></div>
</section>
<div class="columns">
<section class="card"><div class="linehead"><h2>System health</h2><small id="healthTime">—</small></div>
<div class="metric"><div class="metric-top"><span>CPU utilization</span><strong id="cpu">—</strong></div><progress id="cpuMeter" class="meter" value="0" max="100" hidden></progress></div>
<div class="metric"><div class="metric-top"><span>RAM used</span><strong id="ram">—</strong></div><progress id="ramMeter" class="meter" value="0" max="100" hidden></progress></div>
<dl class="kv" id="healthMain"></dl><button data-go="system" style="margin-top:10px;width:100%">System details</button>
</section>
<section class="card"><div class="linehead"><h2>Connection</h2><span class="badge" id="ipaBadge">—</span></div><dl class="kv" id="netMain"></dl><button data-go="network" style="margin-top:10px;width:100%">Network details</button></section>
</div>
<section class="card"><div class="linehead"><h2>Cellular data usage</h2><small>Modem counters</small></div><dl id="overviewUsage" class="kv"></dl><p class="note" id="overviewUsageNote">Waiting for cellular counters.</p><button data-go="network" style="width:100%">Usage details</button></section>
</div>
<div id="cellular" class="stack" role="tabpanel" hidden>
<section class="card"><div class="linehead"><h2>Radio &amp; signal</h2><small id="radioDetailTime">Waiting for sample</small></div><div class="signalbox"><div class="metric-top"><span>Estimated signal quality</span><strong id="cellStrength">—</strong></div><progress id="cellStrengthMeter" class="meter" value="0" max="100" hidden></progress><div class="sub" id="cellSignalSource">Waiting for radio data</div></div><div id="cellSignal" class="signal"></div><dl id="cellOverview" class="kv"></dl><div id="radioFull"><p class="note">Waiting for modem readings...</p></div><p class="note" id="bandFoot">Band readings refresh automatically.</p><details><summary>Radio diagnostic fields</summary><pre id="radioFields"></pre></details></section>
<div class="columns">
<section class="card"><h2>Network mode</h2><p class="note">Select a cellular technology.</p><div class="modes" style="margin-top:12px"><button data-mode="3" disabled>5G SA</button><button data-mode="1" disabled>SA / NSA</button><button data-mode="2" disabled>5G NSA</button><button data-mode="4" disabled>4G LTE</button></div><hr class="divider"><h2>APN</h2><label class="field" for="instance">Profile</label><select id="instance"></select><label class="field" for="preset">Carrier preset</label><select id="preset"><option value="">Custom</option><option value="jionet">Jio</option><option value="airtelgprs.com">Airtel mobile</option><option value="airtelfwamdu.com">Airtel FWA</option><option value="www">Vi</option><option value="bsnlnet">BSNL</option></select><label class="field" for="apn">Access point name</label><input id="apn" spellcheck="false" autocomplete="off"><p id="apnState" class="note">—</p><button id="applyApn" class="primary" style="width:100%;margin-top:12px" disabled>Apply APN</button></section>
<section class="card"><h2>Cellular session</h2><p id="sessionNotice" class="note">Waiting for modem session data.</p><dl id="simRows" class="kv"></dl><div class="actions" style="margin-top:12px"><button id="imei">Show IMEI</button><button data-go="logs">Radio logs</button></div><p id="imeiValue" class="note"></p><p class="note">Read-only SIM and modem details.</p></section>
</div>
</div>
<div id="network" class="stack" role="tabpanel" hidden>
<div class="columns">
<section class="card"><h2>LAN &amp; WAN</h2><dl class="kv" id="networkRows"></dl></section>
<section class="card"><div class="linehead"><h2>IPA acceleration</h2><span id="ipaState" class="badge">—</span></div><dl class="kv" id="ipaRows"></dl><div class="actions" style="margin-top:12px"><button id="ipaOn" disabled>Enable</button><button id="ipaOff" disabled>Disable</button><button id="relearn" disabled>Relearn clients</button></div><details><summary>Raw offload diagnostics</summary><pre id="offload"></pre></details></section>
</div>
<section class="card"><div class="linehead"><h2>Connected clients</h2><small id="clientCount">—</small></div><div class="scroll"><table><thead><tr><th>IPv4 / device</th><th>MAC</th><th>State</th></tr></thead><tbody id="clients"></tbody></table></div><p id="leaseNote" class="note"></p></section>
<section class="card"><div class="linehead"><h2>Cellular data usage</h2><small id="usageTime">Waiting</small></div><dl class="kv" id="usageRows"></dl><p id="usageNote" class="note">Waiting for cellular counters.</p></section>
</div>
<div id="system" class="stack" role="tabpanel" hidden>
<div class="columns">
<section class="card"><h2>Resources</h2><dl class="kv" id="resources"></dl></section>
<section class="card"><h2>Temperature</h2><div class="temp-summary"><div><strong id="tempAverage">—</strong></div><div><span>Average sensor temperature</span></div></div></section>
<section class="card"><h2>Device &amp; services</h2><dl class="kv" id="services"></dl><div id="btControls" class="actions" hidden style="margin-top:10px"><button id="btOn" disabled>Bluetooth on</button><button id="btOff" disabled>Bluetooth off</button></div><div class="actions" style="margin-top:10px"><button id="ping">Test internet</button><button id="reboot" class="danger">Reboot</button></div><pre id="pingResult" hidden></pre><p class="note"><a href="https://192.168.0.1/web_whw" target="_blank" rel="noopener noreferrer">Open stock Airtel UI</a></p></section>
</div>
<section class="card"><h2>Dashboard password</h2><form id="changePasswordForm"><label class="field" for="currentPw">Current password</label><input type="password" id="currentPw" autocomplete="current-password" required maxlength="16"><label class="field" for="newPw">New password</label><input type="password" id="newPw" autocomplete="new-password" minlength="4" maxlength="16" required><label class="field" for="confirmPw">Confirm new password</label><input type="password" id="confirmPw" autocomplete="new-password" minlength="4" maxlength="16" required><div class="actions" style="margin-top:12px"><button class="primary" type="submit" id="changePw">Change password</button></div><p id="pwFeedback" class="error" role="status" aria-live="polite" hidden></p><p class="note">4–16 printable ASCII characters. All dashboard sessions will be signed out.</p></form></section>
</div>
<div id="logs" class="stack" role="tabpanel" hidden>
<section class="card"><div class="linehead"><h2>Router logs</h2><small id="logTime">Select source</small></div><div class="log-controls"><select id="logSource" aria-label="Log source"><option value="radio">Radio collector</option><option value="ipa">IPA offload</option><option value="system">Service log</option><option value="kernel">Kernel log</option></select><button id="loadLog">Refresh</button><button id="copyLog">Copy</button></div><pre id="routerLog" class="logview">Choose a source and refresh.</pre><p class="note">Recent read-only diagnostic output. Network identifiers may appear in logs.</p></section>
<section class="card"><div class="linehead"><h2>Dashboard activity</h2><button id="clearActivity">Clear</button></div><pre id="activity" class="logview">No activity recorded yet.</pre><button id="copyActivity" style="margin-top:10px">Copy activity</button></section>
</div>
</main>
<footer class="console-footer"><a href="https://github.com/biswajr/Nokia-AOD311NK-Console" target="_blank" rel="noopener noreferrer">Nokia AOD311NK Console</a><span aria-hidden="true">·</span><span>v1.0.0</span></footer>
</div>
<div id="toast" role="status" class="toast" hidden></div>
<dialog id="confirm"><form method="dialog"><h2 id="confirmTitle"></h2><p class="note" id="confirmBody"></p><div class="actions"><button value="cancel" autofocus>Cancel</button><button value="ok" class="primary">Continue</button></div></form></dialog>

<script>
'use strict';
const $=id=>document.getElementById(id), modes={1:'5G SA / NSA',2:'5G NSA',3:'5G SA',4:'4G LTE'};
let refreshMs=5000;
let tab='overview',active=false,working=false,generation=0,statusData=null,netData=null,radioData=null,healthData=null,cpuPrev=null,percorePrev=null,last={},timer,hideTimer,tickBusy=false,apnDirty=false,toastTimer,activity=[],lastErrors={},retryAt={},fresh={},slowBusy=false,authChanging=false,sessionPrevious={},statusEpoch=0;
const show=(id,v)=>$(id).hidden=!v, set=(id,v)=>$(id).textContent=v==null||v===''?'Unavailable':String(v);
const concise=v=>v===undefined||v===null||v===''?'Unavailable':String(v);
const bool=v=>v===true||v==='true'?'Enabled':v===false||v==='false'?'Disabled':'Unavailable';
const num=v=>v!==null&&v!==undefined&&String(v).trim()!==''&&Number.isFinite(Number(v))?Number(v):null;
function rows(id,items){const root=$(id);root.replaceChildren();for(const [key,val] of items){const item=document.createElement('div'),dt=document.createElement('dt'),dd=document.createElement('dd');dt.textContent=key;dd.textContent=concise(val);item.append(dt,dd);root.append(item)}}
function badge(id,v,style=''){set(id,v);$(id).className='badge '+style}
function connection(v,style=''){set('connection',v);$('connection').className='status '+style}
function toast(v,error=false){set('toast',v);$('toast').className='toast'+(error?' error':'');show('toast',true);clearTimeout(toastTimer);toastTimer=setTimeout(()=>show('toast',false),6500)}
function duration(seconds){const n=num(seconds);if(n===null)return 'Unavailable';const s=Math.floor(n);return [Math.floor(s/86400)+'d',Math.floor(s%86400/3600)+'h',Math.floor(s%3600/60)+'m',s%60+'s'].slice(s>=86400?0:s>=3600?1:2).join(' ')}
function bytes(v){if(num(v)===null||v<0)return 'Unavailable';let n=Number(v),i=0;while(n>=1024&&i<4){i++;n/=1024}return n.toFixed(i?1:0)+' '+['B','KiB','MiB','GiB','TiB'][i]}
function range(v,min,max,unit){const n=num(v);return n!==null&&n>=min&&n<=max?n+' '+unit:null}
function pct(id,v){show(id,v!==null);if(v!==null)$(id).value=v}
function stamp(){return new Date().toLocaleTimeString()}
function record(text,kind='info'){activity.unshift(stamp()+'  ['+kind.toUpperCase()+'] '+String(text).slice(0,300));activity=activity.slice(0,80);set('activity',activity.join('\n'))}
function errorLog(action,message){if(lastErrors[action]!==message){record(action+': '+message,'error');lastErrors[action]=message}}
function clearLogError(action){if(lastErrors[action]){record(action+' recovered');delete lastErrors[action]}}
async function copied(id){try{await navigator.clipboard.writeText($(id).textContent);toast('Copied')}catch{toast('Select the output and copy it manually.',true)}}

async function apiOnce(action,fields={}){const g=generation,c=new AbortController(),t=setTimeout(()=>c.abort(),62000);try{const r=await fetch('/aod-panel-api.cgi',{method:'POST',headers:{'Content-Type':'application/json','X-ODU-Request':'1'},credentials:'same-origin',body:JSON.stringify({action,...fields}),cache:'no-store',signal:c.signal});const raw=await r.text();let j;try{j=JSON.parse(raw)}catch{throw Error('Router returned '+(raw.trim()?'invalid JSON':'an empty response')+' (HTTP '+r.status+') for '+action)}if(!j||typeof j!=='object')throw Error('Invalid router response for '+action);if(r.status===401&&action!=='login'){if(g===generation&&(!authChanging||action==='password_change'))signout();throw Error(j.error||'Sign in required')}if(!r.ok||!j.ok){const err=Error(j.error||'Device request failed');err.status=r.status;throw err}return j}finally{clearTimeout(t)}}
const reading=new Set(['session','radio','health','status','details','cellular_usage','logs','refresh_interval']);
async function api(action,fields={}){
 const retry=reading.has(action)&&!(action==='refresh_interval'&&'seconds' in fields);
 for(let i=0;;i++){try{return await apiOnce(action,fields)}catch(e){if(!retry||i>=2||![409,503].includes(e.status))throw e;await new Promise(r=>setTimeout(r,600*(i+1)))}}
}
function conceal(){clearTimeout(hideTimer);$('imeiValue').textContent='';set('imei','Show IMEI')}
function signout(){generation++;active=false;statusData=netData=radioData=healthData=cpuPrev=percorePrev=null;last={};retryAt={};fresh={};sessionPrevious={};statusEpoch++;lastErrors={};activity=[];apnDirty=false;clearTimeout(timer);$('activity').textContent='No activity recorded yet.';$('routerLog').textContent='Choose a source and refresh.';for(const id of ['signal','cellSignal','cellOverview','radioMain','radioFull','healthMain','netMain','networkRows','clients','ipaRows','resources','services','simRows','usageRows','overviewUsage'])$(id).replaceChildren();set('dataConnection','Checking data connection');$('dataConnection').className='data-state';set('usageTime','Waiting');show('btControls',false);for(const id of ['currentPw','newPw','confirmPw'])$(id).value='';conceal();$('password').value='';show('panel',false);show('login',true);show('refresh',false);show('refreshControl',false);show('logout',false);connection('Locked');for(const id of ['pingResult','offload']){set(id,'');if(id!=='offload')show(id,false)}}
function openPanel(){active=true;show('panel',true);show('login',false);show('refresh',true);show('refreshControl',true);show('logout',true);switchTab(location.hash.slice(1)||'overview',false)}
function switchTab(next,refresh=true){if(!['overview','cellular','network','system','logs'].includes(next))next='overview';tab=next;for(const el of document.querySelectorAll('[data-tab]')){const selected=el.dataset.tab===tab;el.setAttribute('aria-selected',String(selected));show(el.dataset.tab,selected)}if(location.hash!=='#'+tab)history.replaceState(null,'','#'+tab);conceal();if(refresh&&active){window.scrollTo(0,0);if(next==='logs')last.logs=0;queue(30)}}
function validBand(v){return v!==null&&v!==undefined&&!['','0','-1','-32768','unknown','n/a','NA'].includes(String(v))?String(v):null}
function signalTiles(id,c){const root=$(id);root.replaceChildren();const readings=[['RSRP',range(c.RSRP,-160,-20,'dBm')],['RSRQ',range(c.RSRQ,-60,0,'dB')],[c.SINR!=null?'SINR':'SNR',range(c.SINR??c.SNR,-50,100,'dB')]];for(const [k,v] of readings){const item=document.createElement('div'),label=document.createElement('span'),value=document.createElement('strong');item.className='tile';label.textContent=k;value.textContent=v||'—';item.append(label,value);root.append(item)}}
function signalQuality(r){const v=num(r);return v!==null&&v>=-160&&v<=-20?Math.max(0,Math.min(100,Math.round((v+120)*2.5))):null}
function radioAge(d){if(d.sample==null)return 'Waiting for first sample';const base=num(d.age),age=base===null?null:base+(d._received?Math.max(0,(Date.now()-d._received)/1000):0);if(age===null||age<0)return 'Sample time unavailable';return age<45?'Live sample · '+Math.floor(age)+'s ago':'Stale sample · '+duration(age)+' ago'}
function renderRadio(d,updateLog=true){radioData=d;const cells=d.cells||[],c=cells.find(x=>signalQuality(x.RSRP)!==null)||cells[0]||{},extra=cells.find(x=>x.tech==='Serving-cell API')||{},band=validBand(c.Band)||validBand(d.band)||validBand(extra.Band);
 const quality=signalQuality(c.RSRP),level=quality===null?null:'≈ '+quality+'%',power=range(c.RSRP,-160,-20,'dBm');
 for(const [id,meter,desc] of [['strength','strengthMeter','signalSource'],['cellStrength','cellStrengthMeter','cellSignalSource']]){
  set(id,level||'—');$(id).className=quality!==null&&quality<30?'warn':'';pct(meter,quality);
  set(desc,quality===null?(String(d.state).toLowerCase()==='down'?'Cellular interface down · No valid signal. ':'No valid RSRP reported. ')+radioAge(d):power+' · Estimate from RSRP (−120 to −80 dBm). '+radioAge(d))
 }
 signalTiles('signal',c);signalTiles('cellSignal',c);
 rows('radioMain',[['Reported band',band],['Radio technology',c.tech],['PCI',c.PCI??extra.PCI],['NR / LTE ARFCN',c.ARFCN??extra.ARFCN],['Cell ID',c.CellID],['Interface state',d.state]]);
 rows('cellOverview',[['Carrier',statusData?.network?.Name||statusData?.network?.NetworkName],['Network ID / PLMN',d.net||statusData?.network?.PLMN],['Configured mode',modes[statusData?.mode?.AccessModeNo]],['Reported radio',c.tech],['Current band (reported)',band],['Interface state',d.state],['Modem signal index',c.Level],['PCI',c.PCI],['ARFCN',c.ARFCN]]);
 const full=$('radioFull');full.replaceChildren();
 const entries=cells.length?cells:[{}];
 for(const cell of entries){const h=document.createElement('h3'),dl=document.createElement('dl');h.textContent=cell.tech||'Radio measurements';dl.className='kv';
  const items=[['Band',validBand(cell.Band)||(cell===c?band:null)],['RSRP',range(cell.RSRP,-160,-20,'dBm')],['RSRQ',range(cell.RSRQ,-60,0,'dB')],['RSSI',range(cell.RSSI,-150,-1,'dBm')],['SNR',range(cell.SNR,-50,100,'dB')],['SINR',range(cell.SINR,-50,100,'dB')],['PCI',num(cell.PCI)!==null&&num(cell.PCI)>=0?cell.PCI:null],[cell.tech==='5G NR'?'NR-ARFCN':cell.tech==='LTE'?'EARFCN':'ARFCN',cell.ARFCN],['Cell ID',cell.CellID],['Tracking area / TAC',cell.TAC],['MIMO rank',num(cell.Rank)>0?cell.Rank:null],['Modem signal index',cell.Level],['Frequency range',String(cell.FR)==='1'?'FR1':String(cell.FR)==='2'?'FR2':null],['Bandwidth (reported)',cell.Bandwidth],['TX power (reported)',cell.TxPower]];
  const missing=[];for(const [key,val] of items){if(val===null||val===undefined||val===''){missing.push(key);continue}const div=document.createElement('div'),dt=document.createElement('dt'),dd=document.createElement('dd');dt.textContent=key;dd.textContent=concise(val);div.append(dt,dd);dl.append(div)}full.append(h);if(dl.children.length)full.append(dl);if(missing.length){const p=document.createElement('p');p.className='note';p.textContent='Not reported: '+missing.join(', ');full.append(p)}
 }
 set('bandFoot','Radio source: '+(d.source||'Unavailable')+' · '+(d.collector==='running'?'Auto-refresh active':d.collector==='stopped'?'Collector stopped':'Collector starting')+'. Polling delay '+(refreshMs/1000)+'s after each sample. SNR and SINR are displayed separately. Unreported readings remain unavailable.');
 set('radioFields',(d.fields||[]).join('\n')||'No serving-stat fields reported');set('radioTime',radioAge(d));set('radioDetailTime',radioAge(d));renderSession();renderDataState();
 if(!updateLog)return;
 if(d.collector==='stopped')errorLog('radio','Collector stopped. Last sample may be stale.');
 else if(num(d.age)>45)errorLog('radio','Radio sample is stale; waiting for collector.');
 else if(d.sample!=null)clearLogError('radio')
}
function temp(v){return num(v)===null?'Unavailable':Number(v).toFixed(1)+' °C'}
function renderSession(){
 const d=statusData||{},r=radioData||{},missing=[],stale=[];
 const source=k=>{if(d[k]!=null){sessionPrevious[k]=d[k];return d[k]}if(sessionPrevious[k]!=null){stale.push(k);return sessionPrevious[k]}missing.push(k);return null};
 const n=source('network')||{},apns=source('apns')||[],a=apns.find(x=>x.ConnectionState===true)||apns[0]||{},m=source('mode')||{},sim=source('sim')||{},w=d.wanInfo||{};
 const items=[['SIM type',sim.SIMType],['SIM state',sim.SIMStatus],['Carrier',n.Name||n.NetworkName],['PLMN',n.PLMN||r.net||((n.MCC!=null&&n.MNC!=null)?String(n.MCC)+String(n.MNC):null)],['Registration (reported)',n.RegistrationStatus],['Cellular interface',r.state],['Roaming (reported)',n.RoamingStatus==null?null:typeof n.RoamingStatus==='boolean'?(n.RoamingStatus?'Yes':'No'):n.RoamingStatus],['Configured mode',modes[m.AccessModeNo]||m.AccessModeBrief],['Network slicing',m.NetworkSlicingEnable==null?null:bool(m.NetworkSlicingEnable)],['APN',a.AccessPointName],['Data call',a.ConnectionState===true?'Connected':a.ConnectionState===false?'Disconnected':null],['Work mode',a.WorkMode],['IPv4 address',a.IPv4Address],['IPv6 address',a.IPv6Address],['DNS IPv4',a.DNSAddressV4],['DNS IPv6',a.DNSAddressV6],['WAN interface',w.interface],['Interface MTU',num(w.mtu)>0?w.mtu+' bytes':null],['Route MTU',num(w.routeMtu)>0?w.routeMtu+' bytes':null],['APN MTU override',num(a.MTUSize)>0?a.MTUSize+' bytes':null],['Average sensor temperature',healthData?.temperature?.average!=null?temp(healthData.temperature.average):null],['Modem sensor average',healthData?.temperature?.modem!=null?temp(healthData.temperature.modem):null]];
 rows('simRows',items.filter(([k,v])=>v!=null&&v!==''&&v!=='Unavailable'&&v!=='failed'));
 const notes=[];if(!statusData)notes.push('Waiting for session data');if(stale.length)notes.push('Last known values: '+stale.join(', '));if(missing.length&&statusData)notes.push('Firmware did not return: '+missing.join(', '));if(d._cacheAge>0)notes.push('Cached '+d._cacheAge+'s ago');if(lastErrors.status)notes.push('Status update delayed');if(n.RoamingStatus==null&&statusData)notes.push('Roaming not reported');set('sessionNotice',notes.join(' · ')||'Session data from modem');
}
function cpuLoad(curr,prev){if(!prev||!curr||prev.length!==curr.length||!curr.every((v,i)=>v>=prev[i]))return null;const d=curr.map((v,i)=>v-prev[i]),total=d.reduce((a,b)=>a+b,0);return total>0?Math.max(0,Math.min(100,100*(total-(d[3]||0)-(d[4]||0))/total)):null}
function renderHealth(d){healthData=d;const curr=d.cpu||[],prev=cpuPrev;const usage=cpuLoad(curr,prev);cpuPrev=curr;const cores=(d.percore||[]).map(x=>[x.core,cpuLoad(x.ticks,percorePrev?.find(v=>v.core===x.core)?.ticks)]);percorePrev=d.percore||[];
 const m=d.mem||{},total=num(m.MemTotal),avail=num(m.MemAvailable),used=total!==null&&avail!==null?Math.max(0,total-avail):null;
 const ramPct=total>0&&used!==null?100*used/total:null;
 set('cpu',usage===null?'Sampling…':usage.toFixed(0)+'%');pct('cpuMeter',usage);
 set('ram',used!==null?bytes(used*1024)+' / '+bytes(total*1024):'Unavailable');pct('ramMeter',ramPct);
 set('healthTime',stamp());rows('healthMain',[['Uptime',duration(d.uptime)],['Load · 1 / 5 / 15 min',(d.load||[]).join(' / ')],['CPU cores',d.cores],['Avg sensor temperature',temp(d.temperature?.average)]]);
 const disk=d.disk||[],swapTotal=num(m.SwapTotal),swapFree=num(m.SwapFree);
 rows('resources',[['CPU utilization',usage===null?'Sampling…':usage.toFixed(1)+'%'],['CPU cores',d.cores],['Per-core load',cores.filter(x=>x[1]!==null).map(x=>x[0]+': '+x[1].toFixed(0)+'%').join(' · ')],['CPU frequency',(d.clocks||[]).map(x=>x.core+': '+x.mhz.toFixed(0)+' MHz').join(' · ')],['Load (1 / 5 / 15 min)',(d.load||[]).join(' / ')],['RAM total',total!==null?bytes(total*1024):null],['RAM used',used!==null?bytes(used*1024):null],['RAM available',avail!==null?bytes(avail*1024):null],['RAM free',num(m.MemFree)!==null?bytes(m.MemFree*1024):null],['Buffers / cache',num(m.Buffers)!==null&&num(m.Cached)!==null?bytes((m.Buffers+m.Cached)*1024):null],['Swap used / total',swapTotal!==null&&swapFree!==null?bytes((swapTotal-swapFree)*1024)+' / '+bytes(swapTotal*1024):null],['Persistent storage free',disk.length===3?bytes(disk[2]*1024)+' / '+bytes(disk[0]*1024):null],['Uptime',duration(d.uptime)],['Router time',d.date]]);
 set('tempAverage',temp(d.temperature?.average));renderSession();
}
function renderStatus(d){statusData=d;const apns=d.apns||[],raw=d.offload||'',on=/offload:\s*enabled/i.test(raw),off=/offload:\s*off/i.test(raw),pump=(raw.match(/\bpump\s+([YN])/i)||[])[1],daemon=(raw.match(/daemon\s+(active|inactive)/i)||[])[1],methods=d.methods||[];
 set('carrier',d.network?.Name||d.network?.NetworkName||'Mobile network');set('connectionInfo',[modes[d.mode?.AccessModeNo]||d.mode?.AccessModeBrief,(apns.find(a=>a.ConnectionState===true)||apns[0])?.AccessPointName].filter(Boolean).join(' · ')||'Connection information unavailable');badge('simBadge',d.sim?.SIMStatus||'Unknown',d.sim?.SIMStatus==='Valid'?'good':'warn');
 const route=(raw.match(/^routing:\s*(.+)$/mi)||[])[1],guard=(raw.match(/guard\s+(ok|missing)/i)||[])[1],eo=(raw.match(/^EoGRE:\s*(.*)$/mi)||[])[1],noWan=/^wan:\s*none\b/mi.test(raw);
 const healthy=on&&daemon==='active'&&String(route).trim().toLowerCase()==='ok'&&guard==='ok'&&!noWan;
 const state=healthy?'Active':on?(noWan?'Waiting for WAN':daemon==='inactive'||guard==='missing'||(route&&String(route).trim().toLowerCase()!=='ok')?'Needs attention':'Enabled · checking'):off?'Disabled':'Unknown';
 badge('ipaBadge','IPA '+state.toLowerCase(),healthy?'good':on?'warn':'');badge('ipaState',state,healthy?'good':on?'warn':'');
 const eoProfile=eo?.match(/carrier profile=(true|false)/i)?.[1],tap=eo?.match(/br_gre tap=(\w+)/i)?.[1];
 rows('ipaRows',[['Offload daemon',daemon==='active'?'Running':daemon==='inactive'?'Stopped':null],['Data pump',pump==='Y'?'On':pump==='N'?'Off':null],['Boot protection',d.bootcount==='0'?'Clear':d.bootcount],['LAN routing',route?.trim().toLowerCase()==='ok'?'Ready':route],['Untagged LAN guard',guard==='ok'?'Protected':guard==='missing'?'Missing':null],['Carrier EoGRE tunnel',eoProfile==='false'?'Disabled':eoProfile==='true'?'Enabled':eo],...(tap?[['GRE tap',tap==='absent'?'Absent':tap==='down'?'Down':tap==='up'?'Up':tap]]:[])]);
 renderDataState();

 set('offload',raw);$('ipaOn').disabled=!on&&!off||on;$('ipaOff').disabled=!on;$('relearn').disabled=!on;
 for(const b of document.querySelectorAll('[data-mode]')){b.disabled=!methods.includes('SetCellularAccessConfig')||!d.mode;b.classList.toggle('selected',Number(b.dataset.mode)===d.mode?.AccessModeNo)}
 if(!apnDirty){const chosen=$('instance').value;$('instance').replaceChildren();for(const a of apns){let o=document.createElement('option');o.value=a.APNInstanceID;o.textContent='Profile '+a.APNInstanceID+' · '+a.AccessPointName;$('instance').append(o)}if(apns.some(x=>String(x.APNInstanceID)===chosen))$('instance').value=chosen;updateAPN()}
 $('applyApn').disabled=!apns.length||!methods.includes('ModifyAPN');renderServices();renderNetMain();renderSession();if(radioData){renderRadio(radioData,false);if(lastErrors.radio){set('radioTime','Last sample · retrying');set('radioDetailTime','Last sample · retrying')}}
}
function updateAPN(){const a=(statusData?.apns||[]).find(x=>String(x.APNInstanceID)===$('instance').value);$('apn').value=a?.AccessPointName||'';$('preset').value=['jionet','airtelgprs.com','airtelfwamdu.com','www','bsnlnet'].includes($('apn').value)?$('apn').value:'';set('apnState',a?[a.ConnectionState===true?'Connected':a.ConnectionState===false?'Disconnected':'State unknown',a.IPv4?'IPv4':null,a.IPv6?'IPv6':null,a.WorkMode].filter(Boolean).join(' · '):'No APN profile available')}
function listen(d,ports){return d?.sockets?.split('\n').filter(x=>ports.includes(Number(x.split(':').pop()))).join('\n')||'No listener detected'}
function renderNetMain(){if(!netData)return;rows('netMain',[['LAN IP',netData.lan],['Ethernet ports',netData.ports],['WAN',netData.wan],['Clients seen',clientMap(netData).size]])}
function bluetoothState(v){return ({yes:'Controller on',no:'Controller off',blocked:'Radio blocked',unblocked:'Radio unblocked',hardblocked:'Radio hard-blocked'})[v]||'Unavailable on this firmware'}
function renderServices(){if(!statusData&&!netData)return;rows('services',[['Device model','Nokia AOD311NK'],['Web build',statusData?.build],['Kernel',statusData?.kernel],['Architecture',statusData?.architecture],['Operator ID',statusData?.operator],['Root SSH service',statusData?.ssh],['SSH listeners',netData?listen(netData,[22,2222]):null],['Telnet listeners',netData?listen(netData,[23,2323]):null],['Superadmin flag',bool(statusData?.superadmin)],['Bluetooth',bluetoothState(netData?.bt)]].filter(x=>x[0]!=='Bluetooth'||['yes','no','blocked','unblocked','hardblocked'].includes(netData?.bt)));const bt=netData?.bt,can=['yes','no','blocked','unblocked'].includes(bt);show('btControls',can);$('btOn').disabled=!can||['yes','unblocked'].includes(bt);$('btOff').disabled=!can||['no','blocked'].includes(bt)}
function clientMap(d){const h=new Map();for(const l of (d.leases||'').split('\n').filter(Boolean)){let [ip,mac,name]=l.split(' ');h.set(ip,[ip,name==='*'?'':name,mac,'Lease'])}for(const l of (d.peers||'').split('\n').filter(Boolean)){const [ip,mac,state]=l.split(' ');h.set(ip,[ip,h.get(ip)?.[2]?.toLowerCase()===mac.toLowerCase()?h.get(ip)[1]:'',mac,state])}return h}
function renderNet(d){netData=d;renderNetMain();renderServices();rows('networkRows',[['LAN',d.lan],['WAN addresses',d.wan],['Ethernet port link',d.ports],['IPv4 default route',d.routes],['IPv6 default route',d.routes6],['DHCP server',d.dhcp||'No listener detected']]);
 const h=clientMap(d);set('clientCount',h.size+' seen');$('clients').replaceChildren();for(const [ip,name,mac,state] of h.values()){let tr=document.createElement('tr');for(const x of [ip+(name?'\n'+name:''),mac,state]){let td=document.createElement('td');td.textContent=x;td.style.whiteSpace='pre-line';tr.append(td)}$('clients').append(tr)}set('leaseNote',h.size?(d.src?'DHCP leases and ARP neighbors.':'IPv4 neighbors only.'):'No clients reported.');
}
function renderUsage(u){
 if(!u.available){rows('overviewUsage',[['Cellular total',null]]);rows('usageRows',[['Download',null],['Upload',null]]);set('overviewUsageNote',u.note||'Waiting for cellular counters');set('usageNote',u.note||'No cellular counters reported');set('usageTime','Unavailable');return}
 const days=u.days||{},today=days[u.today]||[0,0],month=[0,0];
 for(const [k,v] of Object.entries(days))if(k.slice(0,7)===(u.today||'').slice(0,7)){month[0]+=v[0];month[1]+=v[1]}
 rows('overviewUsage',[['Cellular total',bytes(u.rx+u.tx)],['Today (tracked)',bytes(today[0]+today[1])],['This month (tracked)',bytes(month[0]+month[1])]]);
 rows('usageRows',[['Download · modem counter',bytes(u.rx)],['Upload · modem counter',bytes(u.tx)],['Combined modem counters',bytes(u.rx+u.tx)],['Today · tracked download / upload',bytes(today[0])+' / '+bytes(today[1])],['This month · tracked download / upload',bytes(month[0])+' / '+bytes(month[1])],['Tracking since',u.since]]);
 set('overviewUsageNote','Native cellular counters · since counter reset.'+(u.age>90?' Last sample is stale.':''));
 set('usageTime',u.age>90?'Stale sample':'Updated '+Math.floor(u.age)+'s ago');
 set('usageNote','Calendar totals track modem counter increases since '+u.since+'. Not carrier billing totals. Reconnects, resets, downtime and midnight sampling can cause gaps.'+(u.gaps>0?' Detected counter discontinuities: '+u.gaps+'.':''))
}
function renderDataState(){
 const r=radioData||{},d=statusData||{},apns=d.apns||[];
 const age=num(r.age),actualAge=age===null?null:age+(r._received?Math.max(0,(Date.now()-r._received)/1000):0);
 const statusAge=(d._cacheAge??0)+(d._received?Math.max(0,(Date.now()-d._received)/1000):0);
 const state=String(r.state||'').toLowerCase(),up=apns.some(a=>a.ConnectionState===true),down=apns.length>0&&apns.every(a=>a.ConnectionState===false);
 let label='Checking data connection',style='';
 if(actualAge!==null&&actualAge<=45&&state==='down'){label='Data disconnected';style='down'}
 else if(up&&!lastErrors.status&&statusAge<=60&&(state!=='down'||actualAge===null||actualAge>45)){label='Data connected';style='up'}
 else if(down&&!lastErrors.status&&statusAge<=60){label='Data disconnected';style='down'}
 else if(actualAge!==null&&actualAge>45||lastErrors.status||statusAge>60){label='Data status stale';style='stale'}
 else if(state==='up'){label='Cellular interface up · checking data';style=''}
 set('dataConnection',label);$('dataConnection').className='data-state '+style;
}
const renderers={status:renderStatus,health:renderHealth,radio:renderRadio,details:renderNet,cellular_usage:renderUsage};
async function read(kind){
 const g=generation,epoch=statusEpoch,force=!!fresh[kind];delete fresh[kind];
 try{const r=await api(kind,force?{fresh:true}:{});if(g===generation&&active&&epoch===statusEpoch){
   if(kind!=='radio')clearLogError(kind);
   if(!r.data||typeof r.data!=='object')throw Error('No data returned');
   renderers[kind](kind==='status'?{...r.data,_cacheAge:r.cacheAge||0,_received:Date.now()}:kind==='radio'?{...r.data,_received:Date.now()}:r.data);
   last[kind]=Date.now();delete retryAt[kind];connection(Object.keys(lastErrors).length?'Online · retrying':'Local online',Object.keys(lastErrors).length?'warn':'good');
 }}catch(e){if(g===generation&&active&&epoch===statusEpoch){retryAt[kind]=Date.now()+5000;errorLog(kind,e.message);connection('Update delayed','warn');if(kind==='radio'){set('radioTime',radioData?'Last sample · retrying':'Waiting for radio · retrying');set('radioDetailTime',radioData?'Last sample · retrying':'Waiting for radio · retrying')}if(kind==='cellular_usage'){set('usageTime','Last sample · retrying');set('overviewUsageNote','Last sample · retrying')}if(kind==='health')set('healthTime',healthData?'Last sample · retrying':'Waiting · retrying');if(kind==='status')renderSession();if(kind==='status'||kind==='radio')renderDataState()}}
}
async function loadLogs(){const src=$('logSource').value||'radio',g=generation;try{const r=await api('logs',{source:src});if(g!==generation||!active||($('logSource').value||'radio')!==src)return;set('routerLog',r.data.output);set('logTime',r.data.source+' · '+r.data.sampled);last.logs=Date.now();clearLogError('logs')}catch(e){if(g===generation&&active){set('routerLog',e.message);set('logTime','Log read failed');errorLog('logs',e.message);last.logs=Date.now()}}}
function queue(delay=500){clearTimeout(timer);if(active&&!document.hidden)timer=setTimeout(tick,delay)}
async function tick(){if(!active||document.hidden)return;if(working||tickBusy){queue(800);return}tickBusy=true;
 const now=Date.now(),g=generation;
 const intervals={health:refreshMs,radio:refreshMs,status:45000,details:30000,cellular_usage:15000};
 const due=k=>(!retryAt[k]||Date.now()>=retryAt[k])&&(fresh[k]||!last[k]||Date.now()-last[k]>=intervals[k]);
 try{
  if(tab==='logs'&&(!last.logs||now-last.logs>=20000))await loadLogs();
  else {
   const slow=tab==='overview'?['cellular_usage','status','details']:tab==='cellular'?['status']:tab==='network'?['cellular_usage','details','status']:['details','status'];
   if(!slowBusy&&slow.some(due)){slowBusy=true;(async()=>{try{for(const k of slow){if(!active||working||document.hidden||g!==generation)break;if(due(k))await read(k)}}finally{slowBusy=false;queue(30)}})()}
   const fast=tab==='overview'||tab==='cellular'?['radio','health']:tab==='system'?['health']:[];
   for(const k of fast){if(!active||working||document.hidden||g!==generation)break;if(due(k))await read(k)}
  }
 }finally{tickBusy=false;queue(Math.min(refreshMs,1000))}
}
async function confirmAction(title,desc){const d=$('confirm');set('confirmTitle',title);set('confirmBody',desc);d.returnValue='cancel';return new Promise(resolve=>{d.addEventListener('close',()=>resolve(d.returnValue==='ok'),{once:true});d.showModal()})}
async function operate(fn){if(working||!active)return;working=true;$('refreshInterval').disabled=true;clearTimeout(timer);try{while(tickBusy&&active)await new Promise(r=>setTimeout(r,100));if(!active)return;connection('Working…');await fn();if(active)connection('Local online','good')}catch(e){if(active){connection('Check result','warn');record(e.message,'error');toast(e.message,true)}}finally{working=false;$('refreshInterval').disabled=false;queue(50)}}
async function change(action,fields,title,desc){if(!active||working)return;if(!await confirmAction(title,desc))return;await operate(async()=>{const r=await api(action,fields);toast(r.message||'Request accepted');record(action+': '+(r.message||'Accepted'));if(action==='reboot'){connection('Rebooting','warn');last={};return}if(action==='apn')apnDirty=false;statusEpoch++;last={};retryAt={};fresh={status:true,details:true}})}
document.querySelectorAll('[data-tab]').forEach(b=>b.onclick=()=>switchTab(b.dataset.tab));document.querySelectorAll('[data-go]').forEach(b=>b.onclick=()=>switchTab(b.dataset.go));window.addEventListener('hashchange',()=>switchTab(location.hash.slice(1)));
function applyAuthInterval(r){if([1,3,5].includes(r.interval)){refreshMs=r.interval*1000;$('refreshInterval').value=String(r.interval)}}
$('refreshInterval').onchange=()=>{const seconds=Number($('refreshInterval').value);if(![1,3,5].includes(seconds))return;if(working){$('refreshInterval').value=String(refreshMs/1000);return}operate(async()=>{try{await api('refresh_interval',{seconds});refreshMs=seconds*1000;last.radio=last.health=0;retryAt.radio=retryAt.health=0;toast('Refresh interval saved')}catch(e){$('refreshInterval').value=String(refreshMs/1000);throw e}})};
$('togglePassword').onclick=()=>{const showPw=$('password').type==='password';$('password').type=showPw?'text':'password';set('togglePassword',showPw?'Hide':'Show');$('togglePassword').setAttribute('aria-label',showPw?'Hide password':'Show password')};
$('copyReset').onclick=()=>copied('resetCommand');
$('changePasswordForm').onsubmit=async e=>{
 e.preventDefault();if(working||!active)return;
 const current=$('currentPw').value,replacement=$('newPw').value;
 const feedback=(msg,err=true)=>{set('pwFeedback',msg);$('pwFeedback').className=err?'error':'note';show('pwFeedback',true)};
 if(!/^[ -~]{4,16}$/.test(current))return feedback('Enter your existing password.');
 if(!/^[ -~]{4,16}$/.test(replacement))return feedback('New password must contain 4–16 printable ASCII characters.');
 if(replacement!==$('confirmPw').value)return feedback('New passwords do not match.');
 working=true;authChanging=true;clearTimeout(timer);$('changePw').disabled=true;set('changePw','Changing password…');feedback('Verifying and saving password…',false);
 try{
   // Authentication is independent of outstanding read-only telemetry.
   await api('password_change',{current:btoa(current),replacement:btoa(replacement)});
   signout();show('pwFeedback',false);set('loginError','Password changed. Sign in with your new password.');$('loginError').className='note';toast('Password changed');
 }catch(e){if(active)feedback(e.message);else{set('loginError',e.message);$('loginError').className='error'}}
 finally{authChanging=false;working=false;$('changePw').disabled=false;set('changePw','Change password');queue(50)}
};
$('refresh').onclick=()=>{last={};retryAt={};fresh={status:true,details:true,cellular_usage:true};record('Manual refresh');connection('Refreshing…');queue(15)};$('logout').onclick=()=>operate(async()=>{await api('logout');signout()});
$('instance').onchange=()=>{apnDirty=true;updateAPN()};$('preset').onchange=()=>{apnDirty=true;if($('preset').value)$('apn').value=$('preset').value};$('apn').oninput=()=>{apnDirty=true};
$('applyApn').onclick=()=>{const apn=$('apn').value.trim(),instance=Number($('instance').value);if(!/^[A-Za-z0-9._-]{1,100}$/.test(apn)||!Number.isInteger(instance)||instance<=0)return toast('Enter a valid profile and APN.',true);change('apn',{apn,instance},'Apply APN?','Set '+apn+'. The mobile connection may reconnect.')};
for(const b of document.querySelectorAll('[data-mode]'))b.onclick=()=>change('mode',{mode:Number(b.dataset.mode)},'Change network mode?','Select '+modes[b.dataset.mode]+'. The modem may disconnect briefly.');
$('imei').onclick=()=>{if($('imeiValue').textContent)return conceal();operate(async()=>{const r=await api('imei');if(document.hidden||tab!=='cellular')return;set('imeiValue',r.data.imei);set('imei','Hide IMEI');hideTimer=setTimeout(conceal,15000)})};
$('ipaOn').onclick=()=>change('ipa',{value:'on'},'Enable IPA?','Apply the installed FullSpeed offload.');$('ipaOff').onclick=()=>change('ipa',{value:'off'},'Disable IPA?','Untagged LAN access may be interrupted. Keep tagged VLAN 1999 access available.');$('relearn').onclick=()=>change('ipa',{value:'relearn'},'Relearn clients?','Refresh hardware client entries.');
$('btOn').onclick=()=>change('bluetooth',{value:'on'},'Enable Bluetooth?','Enable the detected controller.');$('btOff').onclick=()=>change('bluetooth',{value:'off'},'Disable Bluetooth?','Disable the detected controller.');
$('reboot').onclick=()=>change('reboot',{confirm:'REBOOT'},'Reboot router?','All network connections will drop temporarily.');
$('ping').onclick=()=>operate(async()=>{const r=await api('ping');set('pingResult',r.data.output);show('pingResult',true);record(r.data.reachable?'Internet ping succeeded':'Internet ping failed',r.data.reachable?'info':'warn');toast(r.data.reachable?'Ping succeeded':'Ping failed',!r.data.reachable)});
$('loadLog').onclick=()=>operate(loadLogs);$('logSource').onchange=()=>{last.logs=0;queue(20)};$('copyLog').onclick=()=>copied('routerLog');$('copyActivity').onclick=()=>copied('activity');$('clearActivity').onclick=()=>{activity=[];$('activity').textContent='Activity cleared.'};
document.addEventListener('visibilitychange',()=>{if(document.hidden){clearTimeout(timer)}else queue(20)});
$('loginForm').onsubmit=async e=>{e.preventDefault();if(working)return;working=true;$('loginError').textContent='';$('loginError').className='error';$('signin').disabled=true;set('signin','Signing in…');try{const p=$('password').value;if(!/^[ -~]{4,16}$/.test(p))throw Error('Enter your dashboard password.');const auth=await api('login',{username:$('username').value.trim(),credential:btoa(p),remember:$('remember').checked});$('password').value='';applyAuthInterval(auth);openPanel();connection('Local online','good');record('Dashboard signed in');queue(5)}catch(e){set('loginError',e.message)}finally{working=false;$('signin').disabled=false;set('signin','Sign in')}};
(async()=>{working=true;$('signin').disabled=true;try{const auth=await api('session');applyAuthInterval(auth);openPanel();connection('Local online','good');record('Dashboard connected');queue(50)}catch(e){show('login',true);connection('Locked');if(!/sign in required|session expired/i.test(e.message))set('loginError',e.message)}finally{working=false;$('signin').disabled=false;set('signin','Sign in')}})();

</script>
</body>
</html>
NOKIA_CONSOLE_PAYLOAD_END
    cat > "$T/aod-panel-api.cgi" <<'NOKIA_CONSOLE_PAYLOAD_END'
#!/bin/sh
PATH=/usr/bin:/usr/sbin:/bin:/sbin
export LC_ALL=C
umask 077
D=/systemrw/aod-panel
R=/run/aod-panel-auth
COOKIE=__Secure-nokia-aod
reply() {
  printf 'Status: %s\r\nContent-Type: application/json\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n\r\n{"ok":false,"error":"%s"}\n' "$1" "$2"
  exit 0
}
headers() {
  printf 'Content-Type: application/json\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n'
}
interval_value() {
  interval=$(cat "$D/radio-interval" 2>/dev/null)
  case "$interval" in 1|3|5) ;; *) interval=5;; esac
  printf '%s' "$interval"
}
hash_token() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
case "$REMOTE_ADDR" in 192.168.0.*) ;; *) reply '403 Forbidden' 'Local LAN only';; esac
[ "$HTTP_HOST" = '192.168.0.1:8443' ] || reply '403 Forbidden' 'Invalid host'
case "$HTTP_ORIGIN" in ''|https://192.168.0.1:8443) ;; *) reply '403 Forbidden' 'Invalid origin';; esac
[ "$HTTP_X_ODU_REQUEST" = 1 ] || reply '403 Forbidden' 'Missing request header'
[ "$REQUEST_METHOD" = POST ] || reply '405 Method Not Allowed' 'POST required'
[ "$CONTENT_TYPE" = application/json ] || reply '415 Unsupported Media Type' 'JSON required'
case "$CONTENT_LENGTH" in ''|*[!0-9]*) reply '400 Bad Request' 'Invalid length';; esac
[ "$CONTENT_LENGTH" -le 4096 ] 2>/dev/null || reply '413 Payload Too Large' 'Request too large'
[ -d "$R" ] && [ ! -L "$R" ] || reply '503 Service Unavailable' 'Authentication not ready'
request=$(cat)
[ "${#request}" -le 4096 ] || reply '413 Payload Too Large' 'Request too large'
action=$(printf '%s' "$request" | jq -er '.action|strings' 2>/dev/null) || reply '400 Bad Request' 'Invalid request'
# Lock only short authentication operations, not telemetry.
exec 9>"$R/lock"
attempt=0
while ! flock -n 9; do
  attempt=$((attempt+1)); [ "$attempt" -lt 4 ] || reply '409 Conflict' 'Authentication is busy; retry shortly'
  sleep 1
done
now=$(cut -d. -f1 /proc/uptime)
case "$now" in ''|*[!0-9]*) reply '503 Service Unavailable' 'Uptime unavailable';; esac
if [ "$action" = login ]; then
  tries=0; until=0
  if [ -f "$R/attempts" ]; then read -r tries until < "$R/attempts" || { tries=0; until=0; }; fi
  case "$tries:$until" in *[!0-9:]*) tries=0; until=0;; esac
  if [ "$now" -ge "$until" ]; then tries=0; until=$((now+60)); fi
  [ "$tries" -lt 5 ] || reply '429 Too Many Requests' 'Too many attempts. Wait one minute.'
  printf '%s %s\n' "$((tries+1))" "$until" > "$R/attempts"
  user=$(printf '%s' "$request" | jq -er '.username|strings') || reply '400 Bad Request' 'Username missing'
  encoded=$(printf '%s' "$request" | jq -er '.credential|strings') || reply '400 Bad Request' 'Reload the dashboard and try again'
  case "$encoded" in ''|*[!a-zA-Z0-9+/=]*) reply '400 Bad Request' 'Invalid password encoding';; esac
  [ "${#encoded}" -le 24 ] || reply '400 Bad Request' 'Password too long'
  printf '%s\n' "$encoded" | /bin/sh "$D/admin-kdf.sh" --validate-new ||
    reply '400 Bad Request' 'Password must contain 4-16 printable ASCII characters'

  remember=$(printf '%s' "$request" | jq -r '.remember==true')
  salt=$(cat "$D/admin.salt") || reply '503 Service Unavailable' 'Cannot read dashboard salt'
  saved=$(cat "$D/admin.verifier") || reply '503 Service Unavailable' 'Cannot read dashboard verifier'
  [ "${#saved}" = 64 ] || reply '503 Service Unavailable' 'Dashboard verifier invalid'
  actual=$(printf '%s\n' "$encoded" | /bin/sh "$D/admin-kdf.sh" "$salt") || reply '503 Service Unavailable' 'Password verification unavailable'
  unset encoded request
  [ "$user" = admin ] && [ "$actual" = "$saved" ] || reply '401 Unauthorized' 'Incorrect username or password'
  rm -f "$R/attempts"
  sid=$(openssl rand -hex 32) || reply '503 Service Unavailable' 'Session unavailable'
  digest=$(hash_token "$sid")
  [ "${#sid}" = 64 ] && [ "${#digest}" = 64 ] || reply '503 Service Unavailable' 'Session unavailable'
  file="$R/admin-session"; age=''; expires=$((now+43200))
  if [ "$remember" = true ]; then
    file="$D/admin-session"; age='; Max-Age=2592000'; expires=$(($(date +%s)+2592000))
  fi
  tmp=$(mktemp "$file.XXXXXX") || reply '503 Service Unavailable' 'Session storage unavailable'
  printf '%s %s\n' "$expires" "$digest" > "$tmp" && mv -f "$tmp" "$file" || reply '503 Service Unavailable' 'Session save failed'
  if [ "$remember" = true ]; then rm -f "$R/admin-session"; else rm -f "$D/admin-session"; fi
  headers
  printf 'Set-Cookie: %s=%s; Path=/aod-panel-api.cgi; HttpOnly; Secure; SameSite=Strict%s\r\n\r\n{"ok":true,"interval":%s}\n' "$COOKIE" "$sid" "$age" "$(interval_value)"
  exit 0
fi
sid=$(printf '%s' "$HTTP_COOKIE" | tr ';' '\n' | sed -n 's/^[[:space:]]*__Secure-nokia-aod=//p' | head -1)
case "$sid" in ''|*[!a-f0-9]*) reply '401 Unauthorized' 'Sign in required';; esac
file="$R/admin-session"
if [ -f "$D/admin-session" ]; then file="$D/admin-session"; now=$(date +%s); fi
[ "${#sid}" = 64 ] && [ -f "$file" ] || reply '401 Unauthorized' 'Sign in required'
read -r expires saved < "$file" || reply '401 Unauthorized' 'Sign in required'
case "$expires" in ''|*[!0-9]*) reply '401 Unauthorized' 'Sign in required';; esac
[ "${#saved}" = 64 ] && [ "$now" -lt "$expires" ] && [ "$(hash_token "$sid")" = "$saved" ] || reply '401 Unauthorized' 'Session expired'
# A lightweight authenticated check prevents the login screen waiting on device telemetry.
if [ "$action" = session ]; then
  headers; printf '\r\n{"ok":true,"interval":%s}\n' "$(interval_value)"; exit 0
fi
# Password changes require a valid session AND the existing password.
if [ "$action" = password_change ]; then
  old=$(printf '%s' "$request" | jq -er '.current|strings') || reply '400 Bad Request' 'Current password required'
  new=$(printf '%s' "$request" | jq -er '.replacement|strings') || reply '400 Bad Request' 'New password required'
  for enc in "$old" "$new"; do
    case "$enc" in ''|*[!a-zA-Z0-9+/=]*) reply '400 Bad Request' 'Invalid password encoding';; esac
    [ "${#enc}" -le 24 ] || reply '400 Bad Request' 'Password too long'
  done
  # Use the tested firmware-compatible validator, not optional jq base64 filters.
  printf '%s\n' "$new" | /bin/sh "$D/admin-kdf.sh" --validate-new ||
    reply '400 Bad Request' 'New password must contain 4-16 printable ASCII characters'
  salt=$(cat "$D/admin.salt") || reply '503 Service Unavailable' 'Salt unavailable'
  verifier=$(cat "$D/admin.verifier") || reply '503 Service Unavailable' 'Verifier unavailable'
  actual=$(printf '%s\n' "$old" | sh "$D/admin-kdf.sh" "$salt") || reply '503 Service Unavailable' 'Password verification unavailable'
  [ "$actual" = "$verifier" ] || reply '400 Bad Request' 'Incorrect current password'
  replacement=$(printf '%s\n' "$new" | sh "$D/admin-kdf.sh" "$salt") || reply '503 Service Unavailable' 'Password derivation failed'
  [ "${#replacement}" = 64 ] || reply '503 Service Unavailable' 'Password derivation failed'
  tmp=$(mktemp "$D/.verifier.XXXXXX") || reply '503 Service Unavailable' 'Password storage unavailable'
  printf '%s\n' "$replacement" > "$tmp" && mv -f "$tmp" "$D/admin.verifier" || { rm -f "$tmp"; reply '503 Service Unavailable' 'Password save failed'; }
  [ "$(cat "$D/admin.verifier")" = "$replacement" ] ||
    reply '503 Service Unavailable' 'Password file readback failed'
  rm -f "$R/admin-session" "$D/admin-session" "$R/attempts"
  sync "$D/admin.verifier" "$D" 2>/dev/null || sync
  headers
  printf 'Set-Cookie: %s=; Path=/aod-panel-api.cgi; HttpOnly; Secure; SameSite=Strict; Max-Age=0\r\n\r\n{"ok":true,"message":"Password changed. Sign in again."}\n' "$COOKIE"
  exit 0
fi
if [ "$action" = logout ]; then
  rm -f "$file" || reply '503 Service Unavailable' 'Logout failed'
  headers
  printf 'Set-Cookie: %s=; Path=/aod-panel-api.cgi; HttpOnly; Secure; SameSite=Strict; Max-Age=0\r\n\r\n{"ok":true}\n' "$COOKIE"
  exit 0
fi
# Do not hold the authentication lock while waiting for the modem.
flock -u 9
exec 9>&-
ttl=0
case "$action" in
  status) ttl=12;;
  details) ttl=5;;
  cellular_usage) ttl=3;;
  apn|mode|ipa|reboot|bluetooth)
    exec 8>"$R/manage.lock"
    flock -n 8 || reply '409 Conflict' 'Another change is in progress; check the result first';;
esac
if [ "$action" = refresh_interval ] && printf '%s' "$request" | jq -e 'has("seconds")' >/dev/null 2>&1; then
  exec 8>"$R/manage.lock"
  flock -n 8 || reply '409 Conflict' 'Another change is in progress'
fi
serve_cache() {
  [ -s "$cache" ] || return 1
  # Uptime is monotonic across clock corrections; cache lives in /run.
  cached=$(jq -ce --arg n "$(cut -d. -f1 /proc/uptime)" --arg ttl "$ttl" --arg stale "$1" '
    (($n|tonumber)-.stamp) as $age |
    select($age>=0 and $age<=120 and ($stale=="yes" or $age<($ttl|tonumber))) |
    .response + {cacheAge:$age,cached:true}' "$cache" 2>/dev/null) || return 1
  headers; printf '\r\n%s\n' "$cached"; exit 0
}
if [ "$ttl" -gt 0 ]; then
  cache="$R/cache-$action.json"
  force=$(printf '%s' "$request" | jq -r '.fresh==true' 2>/dev/null)
  [ "$force" = true ] || serve_cache no
  exec 7>"$R/cache-$action.lock"
  if ! flock -n 7; then
    serve_cache yes
    reply '409 Conflict' 'Refresh already running; retry shortly'
  fi
  [ "$force" = true ] || serve_cache no
fi
result=$(printf '%s' "$request" | timeout 55 /bin/sh "$D/odu-api.sh" 7>&- 8>&-)
if printf '%s' "$result" | jq -es 'length==1 and (.[0]|type=="object" and has("ok"))' >/dev/null 2>&1; then
  if [ "$ttl" -gt 0 ] && printf '%s' "$result" | jq -e '.ok==true' >/dev/null 2>&1; then
    tmp=$(mktemp "$R/cache.XXXXXX")
    if [ -n "$tmp" ]; then
      printf '%s' "$result" | jq -c --arg n "$(cut -d. -f1 /proc/uptime)" '{stamp:($n|tonumber),response:.}' > "$tmp" && mv -f "$tmp" "$cache"
      rm -f "$tmp"
    fi
  fi
  case "$action" in apn|mode|ipa|reboot|bluetooth) rm -f "$R/cache-status.json" "$R/cache-details.json";; esac
  headers; printf '\r\n%s\n' "$result"
else
  if [ "$ttl" -gt 0 ]; then serve_cache yes; fi
  reply '503 Service Unavailable' 'Device request timed out; retry shortly'
fi
NOKIA_CONSOLE_PAYLOAD_END
    cat > "$T/cert.cnf" <<'NOKIA_CONSOLE_PAYLOAD_END'
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = 192.168.0.1
[ ext ]
subjectAltName = IP:192.168.0.1
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
NOKIA_CONSOLE_PAYLOAD_END
    cat > "$T/lighttpd.conf" <<'NOKIA_CONSOLE_PAYLOAD_END'
server.document-root = "/systemrw/aod-panel/www"
server.bind = "192.168.0.1"
server.port = 8443
server.modules = ( "mod_access", "mod_setenv", "mod_cgi" )
index-file.names = ( "index.html" )
mimetype.assign = ( ".html" => "text/html; charset=utf-8" )
server.max-request-size = 8
server.max-connections = 8
server.max-read-idle = 10
server.max-write-idle = 65
cgi.assign = ( ".cgi" => "/bin/sh" )
ssl.engine = "enable"
ssl.pemfile = "/systemrw/aod-panel/server.pem"
ssl.openssl.ssl-conf-cmd = ( "MinProtocol" => "TLSv1.2" )
setenv.add-response-header = ( "X-Frame-Options" => "DENY", "X-Content-Type-Options" => "nosniff", "Referrer-Policy" => "no-referrer", "Cache-Control" => "no-store" )
$HTTP["remoteip"] != "192.168.0.0/24" {
    url.access-deny = ( "" )
}
server.modules += ( "mod_openssl" )
NOKIA_CONSOLE_PAYLOAD_END
}

check_requirements() {
    [ "$(id -u)" = 0 ] || die 'Run as root on the Nokia AOD311NK.'
    case "$(uname -r)" in
        5.4.268*) ;;
        *) die 'Untested kernel. This release has been validated against kernel 5.4.268.' ;;
    esac
    [ "$(uname -m)" = armv7l ] || die 'Unsupported architecture.'
    [ -d /systemrw ] && [ ! -L /systemrw ] || die 'Persistent storage unavailable.'
    for f in openssl jq ubus cfgcli ip iptables flock timeout curl systemd-run systemctl sha256sum netstat mktemp stat awk sed grep env; do
        command -v "$f" >/dev/null || die "Missing utility: $f"
    done
    [ -x /webs/config/lighttpd ] &&
    [ -f /webs/config/lib/mod_cgi.so ] &&
    [ -f /webs/config/lib/mod_openssl.so ] || die 'OEM HTTPS/CGI modules required.'
    ip -4 addr show dev bridge0 | grep -q '192\.168\.0\.1/24' || die 'Expected bridge0 with 192.168.0.1/24.'
    [ ! -e "$D" ] && [ ! -L "$D" ] || die "$D already exists. This installer is for clean installations; see README."
    [ ! -e "$R" ] && [ ! -L "$R" ] || die 'Dashboard runtime directory already exists. Stop the console and reboot before a clean installation.'
    if systemctl is-active -q aod-panel.service; then die 'Dashboard service is already running.'; fi
    if netstat -lnt 2>/dev/null | grep -q ':8443[[:space:]]'; then die 'Port 8443 is occupied.'; fi
}

# Use a disposable account to verify the actual device's jq, awk, OpenSSL,
# password-change handler and persistent verifier write before deployment.
auth_selftest() {
    local q="$T/auth-test" expected actual cookie
    expected=113C61D5F2D075C80E6A55B2C63C024F8768DB38E96EF28428A4F4533680E7D9
    actual=$(printf 'YWRtaW4=\n' | /bin/sh "$T/admin-kdf.sh" 0123456789abcdef)
    [ "$actual" = "$expected" ] || die 'Password derivation self-test failed.'
    mkdir -m 700 "$q" "$q/run"
    cp "$T/admin-kdf.sh" "$q/admin-kdf.sh"
    printf '%s\n' 0123456789abcdef > "$q/admin.salt"
    printf '%s\n' "$expected" > "$q/admin.verifier"
    sed -e "s|/systemrw/aod-panel|$q|g" -e "s|/run/aod-panel-auth|$q/run|g" "$T/aod-panel-api.cgi" > "$q/api"

    test_cgi() {
        local body="$1"
        printf '%s' "$body" |
            env REMOTE_ADDR=192.168.0.2 HTTP_HOST=192.168.0.1:8443 HTTP_ORIGIN="$URL" \
                HTTP_X_ODU_REQUEST=1 REQUEST_METHOD=POST CONTENT_TYPE=application/json \
                CONTENT_LENGTH="${#body}" HTTP_COOKIE="${2:-}" /bin/sh "$q/api"
    }

    test_cgi '{"action":"login","username":"admin","credential":"YWRtaW4=","remember":false}' > "$q/response"
    grep -Fq '"ok":true' "$q/response" || die 'Firmware login self-test failed.'
    cookie=$(sed -n 's/^Set-Cookie: \([^;]*\);.*/\1/p' "$q/response")
    [ -n "$cookie" ] || die 'Session self-test failed.'
    test_cgi '{"action":"password_change","current":"YWRtaW4=","replacement":"VGVzdDE="}' "$cookie" > "$q/response"
    grep -Fq '"ok":true' "$q/response" || { cat "$q/response"; die 'Password change self-test failed.'; }
    [ "$(cat "$q/admin.verifier")" != "$expected" ] || die 'Password save self-test failed.'
    test_cgi '{"action":"login","username":"admin","credential":"VGVzdDE=","remember":false}' > "$q/response"
    grep -Fq '"ok":true' "$q/response" || die 'Saved-password login self-test failed.'
    rm -rf "$q"
    echo 'Authentication and password persistence checks passed.'
}

verify_service() {
    local api="$URL/aod-panel-api.cgi" code f
    for i in $(seq 1 15); do
        if curl --cacert "$D/cert.pem" --connect-timeout 2 --max-time 4 -fsS "$URL/" > "$T/page" 2>/dev/null &&
           grep -Fq 'content="Nokia AOD311NK Console v1"' "$T/page"; then break; fi
        sleep 2
    done
    grep -Fq 'content="Nokia AOD311NK Console v1"' "$T/page" || die 'Dashboard HTTPS check failed.'
    code=$(curl --cacert "$D/cert.pem" --max-time 12 -sS -o /dev/null -w '%{http_code}' \
        -H 'Content-Type: application/json' -H 'X-ODU-Request: 1' -d '{"action":"session"}' "$api")
    [ "$code" = 401 ] || die "Anonymous API check expected 401, received $code."
    printf '%s' "$credential" | jq -Rs '{action:"login",username:"admin",credential:.,remember:false}' |
        curl --cacert "$D/cert.pem" --max-time 35 -fsS -c "$T/cookie" \
            -H 'Content-Type: application/json' -H 'X-ODU-Request: 1' --data-binary @- "$api" |
        jq -e '.ok==true' >/dev/null
    unset credential
    for f in session logout; do
        curl --cacert "$D/cert.pem" --max-time 15 -fsS -b "$T/cookie" \
            -H 'Content-Type: application/json' -H 'X-ODU-Request: 1' \
            -d "{\"action\":\"$f\"}" "$api" | jq -e '.ok==true' >/dev/null
    done
    for f in usage.lock radio.lock; do
        [ -f "$R/$f" ] || die "Worker lock missing: $f"
        if flock -n "$R/$f" true; then die "Worker not running: $f"; fi
    done
}

main() {
    [ "$#" -eq 0 ] || die 'Usage: bash install.sh (or bash aod-console-v1.sh)'
    [ "$(id -u)" = 0 ] || die 'Root required.'
    exec 9>/run/aod-console-install.lock
    flock -n 9 || die 'Another installation is running.'
    check_requirements
    [ -t 0 ] || die 'Interactive terminal required. Connect using ssh -t.'
    T=$(mktemp -d /systemrw/.aod-console-stage.XXXXXX)
    created=0
    started=0

    cleanup() {
        local rc=$?
        trap - EXIT
        set +e
        if [ "$created" = 1 ]; then
            echo 'Installation failed; removing only newly created dashboard files.'
            if [ "$started" = 1 ]; then /bin/sh "$D/manage.sh" stop; fi
            rm -rf "$D"
            [ ! -L "$R" ] && rm -rf "$R"
        fi
        rm -rf "$T"
        exit "$rc"
    }
    trap cleanup EXIT
    trap 'exit 1' INT HUP TERM

    stage_payload
    for f in "${SCRIPTS[@]}" aod-panel-api.cgi; do
        if [ "$f" = reset-password.sh ]; then /bin/bash -n "$T/$f"; else /bin/sh -n "$T/$f"; fi
    done

    echo 'Nokia AOD311NK Console v1'
    printf 'Dashboard username: admin\nChoose a password (4–16 printable ASCII characters; 12–16 recommended): '
    IFS= read -rs pw; echo
    printf 'Confirm dashboard password: '
    IFS= read -rs confirm; echo
    [ "$pw" = "$confirm" ] || die 'Passwords do not match.'
    credential=$(printf '%s' "$pw" | openssl base64 -A)
    unset pw confirm
    printf '%s\n' "$credential" | /bin/sh "$T/admin-kdf.sh" --validate-new || die 'Use 4–16 printable ASCII characters.'
    auth_selftest

    salt=$(openssl rand -hex 8)
    verifier=$(printf '%s\n' "$credential" | /bin/sh "$T/admin-kdf.sh" "$salt")
    [ "${#verifier}" = 64 ] || die 'Password derivation failed.'

    mkdir -m 700 "$D"
    created=1
    mkdir -m 700 "$D/www" "$D/backups"
    for f in "${SCRIPTS[@]}"; do
        cp "$T/$f" "$D/$f"
        chmod 700 "$D/$f"
    done
    cp "$T/index.html" "$T/aod-panel-api.cgi" "$D/www/"
    chmod 600 "$D/www/index.html"
    chmod 700 "$D/www/aod-panel-api.cgi"
    cp "$T/cert.cnf" "$T/lighttpd.conf" "$D/"
    printf '%s\n' "$salt" > "$D/admin.salt"
    printf '%s\n' "$verifier" > "$D/admin.verifier"
    unset verifier
    openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 365 -config "$D/cert.cnf" \
        -keyout "$D/key.pem" -out "$D/cert.pem" > "$T/cert.log" 2>&1 || die 'Certificate generation failed.'
    cat "$D/cert.pem" "$D/key.pem" > "$D/server.pem"

    /webs/config/lighttpd -tt -f "$D/lighttpd.conf" -m /webs/config/lib > "$T/config-check" 2>&1 ||
        { cat "$T/config-check"; die 'OEM lighttpd configuration failed.'; }
    if grep -Ei 'unknown config-key|unknown config key|not supported|ignored' "$T/config-check"; then
        die 'Unsupported lighttpd option.'
    fi

    echo 'Starting and checking the dashboard…'
    started=1
    /bin/sh "$D/manage.sh" start
    verify_service
    sync
    created=0
    printf '\nNokia AOD311NK Console v1 ready: %s/\n' "$URL"
    echo 'Username: admin. Use the password you selected.'
    echo 'To enable auto-start: sh /systemrw/aod-panel/manage.sh enable'
    openssl x509 -in "$D/cert.pem" -noout -fingerprint -sha256
}

main "$@"
