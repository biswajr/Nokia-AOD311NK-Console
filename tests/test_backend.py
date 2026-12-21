import json,subprocess,tempfile
from pathlib import Path
s=Path('payload/odu-api.sh').read_text()
h=Path('payload/index.html').read_text()
import re
ids=re.findall(r'\bid="([^"]+)"',h)
assert len(ids)==len(set(ids)),[x for x in ids if ids.count(x)>1]
assert not set(re.findall(r"\$\('([^']+)'\)",h))-set(ids)
with tempfile.TemporaryDirectory() as tmp:
 t=Path(tmp)
 def stub(name,body):
  f=t/name;f.write_text('#!/bin/sh\n'+body+'\n');f.chmod(0o700)
 # Mimic the router's jq build by rejecting every regex-dependent jq function.
 import shutil
 jqbin=shutil.which('jq')
 stub('jq',f"""for arg do
 case "$arg" in
 *'test('*|*'capture('*|*'match('*|*'sub('*|*'gsub('*|*'scan('*|*'splits('*) echo 'regex disabled in jq test harness' >&2; exit 5;;
 esac
 done
 exec {jqbin} "$@" """)
 (t/'usim').write_text('1')
 (t/'esim').write_text('false')
 (t/'case').write_text('normal')
 (t/'bt').write_text('no')
 stub('ubus',f'''if [ "$1" = -v ]; then
 printf ' "GetUSIMAdminState":{{}}\n "SetUSIMAdminState":{{}}\n "GetSIMInfo":{{}}\n "GetSIMCardInfo":{{}}\n "GetSIMSelectionPolicy":{{}}\n "GetServingCellInfo":{{}}\n "GetAPN":{{}}\n "ModifyAPN":{{}}\n "GetCellularAccessConfig":{{}}\n "SetCellularAccessConfig":{{}}\n'
 exit
 fi
 case "$5" in
 GetUSIMAdminState|SetUSIMAdminState|GetSIMInfo|GetSIMCardInfo|GetSIMSelectionPolicy|GetServingCellInfo|GetAPN|GetCellularAccessConfig|ModifyAPN|SetCellularAccessConfig|GetCAState) ;;
 *) exit 1;;esac
 case "$5" in
 GetUSIMAdminState) printf '{{"result":0,"FunctionResult":{{"USIMAdminState":"%s"}}}}\n' "$(cat {t}/usim)";;
 SetUSIMAdminState) echo "$6" | jq -r '.paralist[0].USIMAdminState' > {t}/usim; echo '{{"result":0}}';;
 GetSIMInfo) echo '{{"result":0,"FunctionResult":{{"SIMType":"USIM","SIMStatus":"Valid","IMSI":"secret"}}}}';;
 GetSIMCardInfo) echo '{{"result":0,"FunctionResult":{{"ProfileCount":1,"ICCID":"secret"}}}}';;
 GetSIMSelectionPolicy) echo '{{"result":0,"FunctionResult":{{"SIMSelectionPolicy":"manual"}}}}';;
 GetServingCellInfo) echo '{{"result":0,"FunctionResult":{{"ServingCell":{{"PCI":317,"NRARFCN":630000,"Band":"n78","SINR":9}},"Neighbors":[{{"PCI":222}}]}}}}';;
 GetAPN) echo '{{"result":0,"FunctionResult":{{"APNList":[{{"APNInstanceID":1,"AccessPointName":"jionet","ConnectionState":true,"IPv4":true,"IPv6":true,"WorkMode":"RouteMode"}}]}}}}';;
 GetCAState) echo '{{"result":0,"FunctionResult":{{"CAState":"Active","Band":"n78","secret":"hidden","LTEDLCA":[],"LTEULCA":[],"NRDLCA":[],"NRULCA":[]}}}}';;
 GetCellularAccessConfig) echo '{{"result":0,"FunctionResult":{{"AccessModeNo":3,"NetworkSlicingEnable":false}}}}';;
 ModifyAPN|SetCellularAccessConfig) echo '{{"result":0}}';;
 esac''')
 stub('cfgcli',f'''case "$1" in
 dump) [ "$(cat {t}/case)" != missing ] || exit; echo "InternetGatewayDevice.SIM.X_ALU-COM_ESIM.1.X_ALU-COM_Enable=$(cat {t}/esim)";[ "$(cat {t}/case)" != multiple ] || echo "InternetGatewayDevice.SIM.X_ALU-COM_ESIM.2.X_ALU-COM_Enable=true";;
 -g) case "$2" in
 *.X_ALU-COM_Enable) echo "$2=$(cat {t}/esim)";;
 *.CurrentBand) echo "$2=n78";;
 *.SupportedBands) echo "$2=n28,n78";;
 *.Status) echo "$2=Up";;
 *.NetworkInUse) echo "$2=00101";;
 esac;;
 --save-flash-now) [ "$(cat {t}/case)" != refuse ] || exit 1; printf '%s' "$4" > {t}/esim;;
 esac''')
 stub('curl', '''echo '{"cell_5G_stats_cfg":[{"stat":{"RSRPCurrent":-108,"RSRQCurrent":-13,"SNRCurrent":7,"CurrentBand":"n78","RSSICurrent":0,"RankIndicator":2,"FrequencyRange":1}}],"cell_LTE_stats_cfg":[{"stat":{"RSRPCurrent":-32768,"PCI":777}}],"neighbors":[{"PCI":123}]}' ''')
 stub('switch', "printf '1 Up 100M Full\\n2 Up 1000M Full\\n'")
 stub('ip','''case "$*" in
 *route*) echo default via 1.2.3.4 dev rmnet_data0 mtu 1372;;
 *neigh*) echo 192.168.0.2 lladdr aa:bb:cc:dd:ee:ff REACHABLE;;
 *bridge0*) echo '1: bridge0 inet 192.168.0.1/24';;
 *) echo '1: rmnet_data0 inet 10.1.2.3/30 scope global';;esac''')
 stub('netstat',"echo 'tcp 0 0 192.168.0.1:2222 0.0.0.0:* LISTEN'")
 stub('bluetoothctl',f'''if [ "$1" = power ];then echo "$2" | sed 's/on/yes/;s/off/no/' > {t}/bt;else echo Powered: $(cat {t}/bt);fi''')
 stub('df',"printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\\n/dev/data 20000 3000 17000 15%% /systemrw\\n'")
 (t/'dev').write_text('rmnet_data0: 100 0 0 0 0 0 0 0 234 0 0 0 0 0 0 0\n   eth0: 121 0 0 0 0 0 0 0 456 0 0 0 0 0 0 0\n')
 src=s.replace('/run/aod-panel-auth',str(t)).replace('PATH=/usr/bin:',f'PATH={t}:/usr/bin:').replace('/usr/sbin/switch',str(t/'switch')).replace('/proc/net/dev',str(t/'dev')).replace('/systemrw/aod-panel',str(t))
 def run(a,**kw):
  result=json.loads(subprocess.check_output(['sh','-c',src],input=json.dumps(dict(action=a,**kw)),text=True,timeout=15))
  return result
 assert run('health')['data']['disk']==[20000,3000,17000]
 assert run('status')['data']['wanInfo']['routeMtu']=='1372'
 assert not run('traffic')['ok']
 assert run('cellular_usage')['data']['available']==False
 # Synthetic modem counter fixture.
 stub('Nokia.GenericService.GetRadioStatistics', '''[ "$1" = admin ] && [ "$2" = '[]' ] || exit 1
 echo '{"result":0,"reason":"","FunctionResult":{"WanConnDeviceObject1 WanIpConnObject1 WanIpConnection name":"5gwan_TR069_INTERNET_1","wanConnObj1 wanIpConnObj1 Bytes Sent":10000000,"wanConnObj1 wanIpConnObj1 Bytes Received":50000000}}' ''')
 src=src.replace('/bin/Nokia.GenericService.GetRadioStatistics',str(t/'Nokia.GenericService.GetRadioStatistics'))
 assert run('cellular_sample')['data']=={'id':'wanConnObj1 wanIpConnObj1','rx':50000000,'tx':10000000}
 stub('Nokia.GenericService.GetRadioStatistics', '''echo '{"result":0,"FunctionResult":{"x Bytes Received":123}}' ''')
 assert not run('cellular_sample')['ok']
 stub('Nokia.GenericService.GetRadioStatistics', '''echo '{"result":0,"FunctionResult":{"a Bytes Received":123,"a Bytes Sent":4,"b Bytes Received":1,"b Bytes Sent":2}}' ''')
 assert not run('cellular_sample')['ok']
 (t/'usage.json').write_text('{"days":{"2030-01-01":[800000,900000]}}')
 assert run('cellular_usage')['data']['available']==False
 import time
 (t/'cellular-usage.json').write_text(json.dumps({'source':'Nokia.GetRadioStatistics','rx':50000000,'tx':10000000,'days':{'2030-01-01':[100,200]},'since':'2030-01-01','stamp':int(time.time()),'gaps':0}))
 assert run('cellular_usage')['data']['rx']==50000000
 probe=Path('payload/radio-probe.sh').read_text().replace('PATH=/usr/bin:',f'PATH={t}:/usr/bin:')
 assert run('radio')['data']['cells']==[]
 stub('Nokia.GenericService.GetRadioStatus', """[ "$1" = admin ] && [ "$2" = '[]' ] || exit 1
 echo '{"result":0,"reason":"","FunctionResult":{"ConnectionStatus":1,"LTERSRP":-32768,"LTESNR":-32768,"LTERSSI":-32768,"LTERSRQ":-32768,"LTERSRPStrengthIndex":0,"NRRSRP":-115,"NRSNR":0,"NRRSSI":-104,"NRRSRQ":-14,"NRRSRPStrengthIndex":2}}'""")
 stub('Nokia.GenericService.GetRadioConfig', """[ "$1" = admin ] && [ "$2" = '[]' ] || exit 1
 echo 'cfg_getObj return -1'
 echo '{"result":0,"reason":"","FunctionResult":{"LTEPCI":"","LTEBand":"","LTEEARFCN":4294967295,"NRPCI":"42","NRBAND":"n78","NREARFCN":640000,"NRNCI":"9876543210","DefaultAPNName":"failed","DefaultAPNConnectionState":"failed","DefaultAPNIPv4":"failed","DefaultAPNIPv6":"failed"}}'""")
 sample=json.loads(subprocess.check_output(['sh','-c',probe],text=True,timeout=15))
 radio=sample['data'];print('Radio:',radio)
 assert radio['cells']==[{'tech':'5G NR','RSRP':-115,'RSRQ':-14,'RSSI':-104,'SNR':0,'SINR':None,'Band':'n78','PCI':42,'ARFCN':640000,'CellID':9876543210,'Level':2}],radio
 assert '777' not in json.dumps({k:v for k,v in radio.items() if k not in ('sample','sampleUptime')}) and '123' not in json.dumps({k:v for k,v in radio.items() if k not in ('sample','sampleUptime')})
 (t/'radio.json').write_text(json.dumps(sample))
 assert run('radio')['data']['cells'][0]['RSRP']==-115
 assert run('radio')['data']['age']>=-1
 (t/'radio.json').write_text('bad json')
 assert run('radio')['ok']
 for corrupt in ('', 'null', '{"ok":false}', '{} {}','{"ok":true,"data":{"cells":null}}'):
  (t/'radio.json').write_text(corrupt)
  assert run('radio')['data']['cells']==[]
 # Simulate two reported radios; filter invalid values without contaminating NR.
 stub('Nokia.GenericService.GetRadioStatus', """echo '{"result":0,"FunctionResult":{"LTERSRP":-103,"LTESNR":7,"LTERSSI":-85,"LTERSRQ":-12,"NRRSRP":-115,"NRSNR":0}}'""")
 both=json.loads(subprocess.check_output(['sh','-c',probe],text=True,timeout=15))
 assert len(both['data']['cells'])==2 and both['data']['cells'][1]['tech']=='LTE' and both['data']['cells'][1]['ARFCN']==None
 # Native getter missing or returning malformed data must use cfgcli.
 stub('Nokia.GenericService.GetRadioStatus','echo not-json')
 stub('Nokia.GenericService.GetRadioConfig','exit 1')
 # Down/sentinel case. Empty responses and missing
 # optional getters must return JSON, not jq's --argjson error.
 stub('curl','exit 0')
 stub('cfgcli','case "$2" in *.Status) echo "$2=Up";; *.RSRP) echo "$2=-109";; *.NetworkInUse) echo "$2=00101";; *.CurrentBand) echo "$2=n78";; esac')
 fallback=json.loads(subprocess.check_output(['sh','-c',probe],text=True,timeout=15))
 assert fallback['data']['cells'][0]['RSRP']==-109 and fallback['data']['band']=='n78',fallback
 stub('cfgcli', 'case "$2" in *.Status) echo "$2=Down";; *.RSRP|*.RSRQ|*.RSSI) echo "$2=-32768";; *.NetworkInUse) echo "$2=";; esac')
 down=json.loads(subprocess.check_output(['sh','-c',probe],text=True,timeout=15))
 assert down['data']['state']=='Down' and down['data']['cells']==[] and down['data']['band']==None,down
 stub('curl', 'echo "not JSON"')
 invalid=json.loads(subprocess.check_output(['sh','-c',probe],text=True,timeout=15))
 assert invalid['data']['cells']==[]
 stub('systemctl','printf "aod-panel.service loaded active running Console\nqmi_ip_multiclientd.service loaded failed failed QMI\n"')
 for action in ('services','processes','advanced','discover'):
  assert not run(action)['ok']
 assert run('refresh_interval')['data']['seconds']==5
 assert run('refresh_interval',seconds=3)['data']['seconds']==3
 assert run('refresh_interval')['data']['seconds']==3
 assert not run('refresh_interval',seconds=2)['ok']
 assert not run('lan_config')['ok']
 assert not run('simselect',value='esim',confirm='SWITCH')['ok']
 (t/'radio.log').write_text('Radio collector started\n')
 assert 'collector started' in run('logs',source='radio')['data']['output']
 assert not run('logs',source='/etc/shadow')['ok']
 # Explicit thermal-zone fixtures with one invalid sensor value.
 for i,val in enumerate(['42000','54000','0','-32768000']):
  z=t/f'thermal_zone{i}';z.mkdir();(z/'type').write_text(['cpuss-0-step','mdmss-0-usr','sensor0','sensor1'][i]);(z/'temp').write_text(val)
 thermal=src.replace('/sys/class/thermal/thermal_zone',str(t/'thermal_zone'))
 health=json.loads(subprocess.check_output(['sh','-c',thermal],input='{"action":"health"}',text=True))
 assert 'temps' not in health['data']
 assert health['data']['temperature']=={'average':48,'maximum':54,'count':2,'cpu':42,'modem':54},health
 assert run('bluetooth',value='on')['ok']
 assert run('bluetooth',value='off')['ok']
 assert run('apn',apn='jionet',instance=1)['ok']
 assert run('mode',mode=3)['ok']
 assert not run('apn',apn='evil;$',instance=1)['ok']
 assert not run('exec')['ok']
 assert 'LAN 1: Up' in run('details')['data']['ports']
 print('PASS backend: radio, health, traffic, radio cache and malformed output, thermal average, logs and rejected SIM switching, Bluetooth, APN/mode, input validation, network details')
