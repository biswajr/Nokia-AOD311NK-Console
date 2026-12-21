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
