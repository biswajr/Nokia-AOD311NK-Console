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
