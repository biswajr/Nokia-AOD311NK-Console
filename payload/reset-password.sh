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
