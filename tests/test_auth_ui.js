const assert=require('assert'),fs=require('fs'),vm=require('vm');
const html=fs.readFileSync('payload/index.html','utf8'),ids=[...html.matchAll(/\bid="([^"]+)"/g)].map(x=>x[1]);
const els={};
function el(){return {dataset:{},style:{},children:[],attributes:{},classList:{toggle(){}},value:'',textContent:'',hidden:false,disabled:false,addEventListener(){},append(...x){this.children.push(...x);if(this.children.length===1&&x[0].value)this.value=x[0].value},replaceChildren(){this.children=[];this.textContent=''},setAttribute(k,v){this.attributes[k]=v}}}
for(const id of ids)els[id]=el();
function make(key,values){return values.map(v=>{const b=el();b.dataset[key]=v;return b})}
const tabs=make('tab',['overview','cellular','network','system','logs']),go=make('go',['cellular','network','system']),mode=make('mode',['1','2','3','4']),sim=make('sim',['physical','esim']);
const selectors={'[data-tab]':tabs,'[data-go]':go,'[data-mode]':mode,'[data-sim]':sim};
const document={getElementById:id=>{assert(els[id],id);return els[id]},querySelectorAll:q=>selectors[q]||[],createElement:el,addEventListener(){},hidden:false};
const health={cpu:[10,0,10,80,0,0,0,0],cores:2,percore:[{core:'cpu0',ticks:[10,0,10,80,0,0,0,0]}],clocks:[{core:'cpu0',mhz:800}],mem:{MemTotal:200000,MemAvailable:50000,MemFree:25000,Buffers:1000,Cached:24000,SwapTotal:100000,SwapFree:75000},load:[0.3,0.4,0.5],disk:[25000,10000,15000],temps:[{sensor:'cpu',celsius:45}],temperature:{average:45,maximum:45,count:1},uptime:3800,date:'2030-01-01 00:00:00'};
const payload={cellular_usage:{available:true,rx:3072,tx:1024,since:'2030-01-01',today:'2030-01-01',days:{'2030-01-01':[1024,1024]},age:1,gaps:0},refresh_interval:{seconds:5},health,status:{apns:[{APNInstanceID:1,AccessPointName:'jionet',ConnectionState:true,IPv4:true,IPv6:true}],mode:{AccessModeNo:3},network:{Name:'Jio'},sim:{SIMStatus:'Valid'},methods:['ModifyAPN','SetCellularAccessConfig'],offload:'offload: enabled, daemon active\npath: guard ok pump Y\nrouting: ok\nEoGRE: carrier profile=false br_gre tap=absent',bootcount:'0',ssh:'active',superadmin:'true'},radio:{cells:[{tech:'5G NR',RSRP:-116,RSRQ:-16,Rank:2,Band:'n78',RSSI:0,SINR:4}],net:'00101',state:'Up',band:'n78',fields:['Band','RSRP'],sample:123,age:1,collector:'running',source:'HTTPS'},details:{lan:'192.168.0.1/24',wan:'rmnet_data0 10.1.1.1',ports:'LAN 2: Up 1000M Full',sockets:'192.168.0.1:2222',leases:'192.168.0.2 aa:bb phone',peers:'192.168.0.2 aa:bb REACHABLE',bt:'no',usage:{today:'2030-01-01',since:'2030-01-01',days:{'2030-01-01':[1024,1024]}}},sim:{can:true,usim:'1',esim:'false',info:{SIMType:'USIM'},card:{ProfileCount:1},policy:{}}};

const calls=[];let failChange=false;
const context={window:{addEventListener(){},scrollTo(){}},document,location:{hash:'#system'},history:{replaceState(){}},navigator:{},AbortController,btoa:s=>Buffer.from(s).toString('base64'),setTimeout:()=>1,clearTimeout(){},console,fetch:async(u,o)=>{
 const data=JSON.parse(o.body);calls.push(data.action);
 if(data.action==='session')return {ok:false,status:401,text:async()=>JSON.stringify({ok:false,error:'Sign in required'})};
 if(data.action==='password_change'&&failChange)return {ok:false,status:400,text:async()=>JSON.stringify({ok:false,error:'Incorrect current password'})};
 return {ok:true,status:200,text:async()=>JSON.stringify({ok:true,interval:3,data:payload[data.action]})};
}};
vm.createContext(context);vm.runInContext(html.match(/<script>([\s\S]*?)<\/script>/)[1],context);
(async()=>{
 await new Promise(r=>setImmediate(r));
 els.username.value='admin';els.password.value='admin';
 await els.loginForm.onsubmit({preventDefault(){}});
 assert.deepEqual(calls,['session','login']);assert.equal(els.panel.hidden,false);assert.equal(els.refreshInterval.value,'3');
 // A read still in flight should not block password changes.
 vm.runInContext('tickBusy=true',context);
 els.currentPw.value='wrong';els.newPw.value='abcd';els.confirmPw.value='abcd';failChange=true;
 await els.changePasswordForm.onsubmit({preventDefault(){}});
 assert.equal(calls.at(-1),'password_change');assert.equal(els.pwFeedback.textContent,'Incorrect current password');assert.equal(els.changePw.disabled,false);
 els.currentPw.value='admin';failChange=false;
 await els.changePasswordForm.onsubmit({preventDefault(){}});
 assert.equal(calls.at(-1),'password_change');assert.equal(els.login.hidden,false);assert.equal(els.panel.hidden,true);assert.match(els.loginError.textContent,/Password changed/);
 console.log('PASS: no extra login request; password changes during pending telemetry; visible error and success feedback');
})().catch(e=>{console.error(e);process.exitCode=1});
