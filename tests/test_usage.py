import tempfile,subprocess,os,time,json,signal
from pathlib import Path
with tempfile.TemporaryDirectory() as td:
 d=Path(td);r=d/'run';r.mkdir()
 (d/'odu-api.sh').write_text('cat "'+td+'/sample"\n')
 (d/'usage.json').write_text('legacy-sentinel')
 def set_sample(rx,tx):
  (d/'sample').write_text(json.dumps({'ok':True,'data':{'id':'wanConnObj1 wanIpConnObj1','rx':rx,'tx':tx}})+'\n')
 set_sample(50000000,10000000)
 s=Path('payload/usage-worker.sh').read_text().replace('/systemrw/aod-panel',td).replace('/run/aod-panel-auth',str(r)).replace('sleep 30 &','sleep 0.2 &')
 (d/'worker').write_text(s)
 p=subprocess.Popen(['sh',str(d/'worker')],start_new_session=True)
 f=r/'cellular-usage.json'
 def wait(test):
  for _ in range(60):
   if f.exists():
    try:
     q=json.loads(f.read_text())
     if test(q):return q
    except ValueError:pass
   time.sleep(.1)
  raise AssertionError('worker sample not updated')
 try:
  q=wait(lambda q:q['rx']==50000000)
  assert q['days'][q['day']]==[0,0]
  set_sample(50001000,10000200)
  q=wait(lambda q:q['rx']==50001000)
  assert q['days'][q['day']]==[1000,200],q
  set_sample(10,20)
  q=wait(lambda q:q['rx']==10)
  assert q['days'][q['day']]==[1000,200] and q['gaps']==1,q
  set_sample(110,220)
  q=wait(lambda q:q['rx']==110)
  assert q['days'][q['day']]==[1100,400],q
  assert (d/'usage.json').read_text()=='legacy-sentinel'
 finally:
  os.killpg(p.pid,signal.SIGTERM);p.wait(timeout=5)
 assert (d/'cellular-usage.json').exists()
 print('PASS native usage worker: baseline, increments, counter resets, history preserved, persistence')
