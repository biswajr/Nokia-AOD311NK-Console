import subprocess, tempfile, os, json, base64, pathlib
def enc(s):return base64.b64encode(s.encode()).decode()
with tempfile.TemporaryDirectory() as t:
 d=pathlib.Path(t);r=d/'run';r.mkdir()
 script=pathlib.Path('payload/aod-panel-api.cgi').read_text().replace('/systemrw/aod-panel',t).replace('/run/aod-panel-auth',str(r))
 (d/'admin-kdf.sh').write_text(pathlib.Path('payload/admin-kdf.sh').read_text())
 salt='0123456789abcdef';(d/'admin.salt').write_text(salt+'\n')
 pw='admin';new='abcd'
 (d/'admin.verifier').write_bytes(subprocess.check_output(['sh',str(d/'admin-kdf.sh'),salt],input=(enc(pw)+'\n').encode()))
 def call(action,cookie='',**kwargs):
  body=json.dumps(dict(action=action,**kwargs)).encode()
  env=dict(os.environ,HTTP_COOKIE=cookie,HTTP_ORIGIN='https://192.168.0.1:8443',REMOTE_ADDR='192.168.0.2',HTTP_HOST='192.168.0.1:8443',REQUEST_METHOD='POST',CONTENT_TYPE='application/json',CONTENT_LENGTH=str(len(body)),HTTP_X_ODU_REQUEST='1')
  h,b=subprocess.check_output(['sh','-c',script],env=env,input=body).decode().split('\r\n\r\n')
  return h,json.loads(b)
 def login(p):
  h,b=call('login',username='admin',credential=enc(p),remember=True)
  return h,b
 assert not call('session')[1]['ok']
 assert not call('password_change',current=enc(pw),replacement=enc(new))[1]['ok']
 h,b=login(pw);assert b['ok'];cookie=h.split('Set-Cookie: ')[1].split(';')[0]
 assert call('session',cookie)[1]['ok']
 assert not call('password_change',cookie,current=enc('wrong password'),replacement=enc(new))[1]['ok']
 assert not call('password_change',cookie,current=enc(pw),replacement=enc('bad\npassword123'))[1]['ok']
 assert not call('password_change',cookie,current=enc(pw),replacement=enc('abcdefghijkl\n'))[1]['ok']
 assert call('password_change',cookie,current=enc(pw),replacement=enc(new))[1]['ok']
 assert not call('session',cookie)[1]['ok']
 assert not login(pw)[1]['ok']
 h,b=login(new);assert b['ok']
 cookie=h.split('Set-Cookie: ')[1].split(';')[0]
 assert call('session',cookie)[1]['ok']
 assert call('logout',cookie)[1]['ok']
 assert not call('session',cookie)[1]['ok']
 print('PASS: authenticated password change, wrong password rejected, control characters rejected, old session revoked, and new login/logout')
