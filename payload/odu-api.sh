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
