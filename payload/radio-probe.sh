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
