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
# BEGIN PAYLOAD LOADER
stage_payload() {
    local source f
    source="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/payload"
    for f in "${SCRIPTS[@]}" "${ASSETS[@]}"; do
        [ -f "$source/$f" ] && [ ! -L "$source/$f" ] || die "Missing payload: $f"
        cp "$source/$f" "$T/$f"
    done
}
# END PAYLOAD LOADER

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
