#!/bin/bash
# Scan tests for wifi-qr. nmcli, zbarimg, zenity and kdialog are replaced by
# fakes, so no camera, display or network is used.
# Usage: tests/scan-test.sh [path to wifi-qr]

script=$(realpath "${1:-$(dirname "$0")/../wifi-qr}")
work=$(realpath "$(mktemp -d)") || exit 1
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin" "$work/home" "$work/tmp"

cat > "$work/bin/nmcli" <<'EOF'
#!/bin/sh
[ "$*" = "device wifi list" ] && echo "MYWIFI  80"
exit 0
EOF
cat > "$work/bin/zbarimg" <<'EOF'
#!/bin/sh
cat "$WORK/payload"
EOF
cat > "$work/bin/zbarcam" <<'EOF'
#!/bin/sh
[ -s "$WORK/payload" ] || exit 1
cat "$WORK/payload"
# wifi-qr looks for a process named zbarcam, so do not exec here
sleep 2 >/dev/null 2>&1
EOF
cat > "$work/bin/zenity" <<'EOF'
#!/bin/sh
echo "$*" >> "$WORK/dialogs"
case "$*" in *--file-selection*) echo "$WORK/qr.png";; esac
exit 0
EOF
cat > "$work/bin/kdialog" <<'EOF'
#!/bin/sh
echo "$*" >> "$WORK/dialogs"
case "$*" in *--getopenfilename*) echo "$WORK/qr.png";; esac
exit 0
EOF
chmod +x "$work"/bin/*

fail=0
result() { # name, status
    if [ "$2" -eq 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi
}

run() { # payload, wifi-qr options...
    printf '%s\n' "$1" > "$work/payload"
    : > "$work/dialogs"
    shift
    (cd "$work" && env -u WIFIQR_GUI WORK="$work" HOME="$work/home" \
        XDG_CONFIG_HOME="$work/home" TMPDIR="$work/tmp" TERM=dumb PATH="$work/bin:$PATH" \
        timeout 20 bash "$script" "$@" 2>&1)
}

accepts() { # name, payload, expected password
    local out status
    out=$(run "$2" -f "$work/qr.png")
    status=$?
    [ "$status" -eq 0 ] && grep -q "SSID: *MYWIFI *$" <<<"$out" &&
        [ "$(sed -n 's/^ PASS:   \(.*\) $/\1/p' <<<"$out")" = "$3" ] &&
        ! grep -qE 'not a WiFi QR|bad array' <<<"$out"
    result "$1" $?
}

# wifi-qr checks the file type first, so give it a PNG header
printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\0\1\0\0\0\1\10\0\0\0\0' > "$work/qr.png"
accepts "standard ending ;;"        'WIFI:T:WPA;S:MYWIFI;P:PASSWORD;H:false;;' PASSWORD
accepts "single ;"                  'WIFI:T:WPA;S:MYWIFI;P:PASSWORD;'          PASSWORD
accepts "text after last ; (#37)"   'WIFI:T:WPA;S:MYWIFI;P:PASSWORD;H:false;w' PASSWORD
accepts "no ending"                 'WIFI:T:WPA;S:MYWIFI;P:PASSWORD'           PASSWORD
accepts "encoded ; in password"     'WIFI:S:MYWIFI;T:WPA;P:a%3Bb;;'            'a;b'
accepts "colon in password"         'WIFI:S:MYWIFI;T:WPA;P:a:b;;'              'a:b'

accepts "field with empty key"      'WIFI:S:MYWIFI;T:WPA;:a:b;P:PASSWORD;;'    PASSWORD

rejects() { # name, payload
    run "$2" -f "$work/qr.png" | grep -q 'not a WiFi QR'
    result "$1" $?
}

rejects "other QR code"             'https://example.com'
rejects "no fields"                 'WIFI:garbage'
rejects "no network name"           'WIFI:T:WPA;P:PASSWORD;;'
rejects "empty network name"        'WIFI:S:;T:WPA;P:PASSWORD;;'
rejects "last network name empty"   'WIFI:S:MYWIFI;S:'
rejects "network name on line 2"    $'WIFI:garbage;\n;S:MYWIFI;;'

run 'WIFI:P:a\;S:MYWIFI' -L -f "$work/qr.png" | grep -q 'not a WiFi QR'
result "legacy: escaped ; does not start a field" $?

# Must never be executed (GHSA-2797-wrj9-h9w5)
parsed=0
# shellcheck disable=SC2016
for bad in 'x]=1 [$(touch PWNED)]=1 [y:1' '$(touch PWNED):1' 'P:$(touch PWNED)' '`touch PWNED`:1'; do
    for end in ';;' ';w' ''; do
        for legacy in '' -L; do
            # Reaching the SSID line proves that the payload was parsed
            run "WIFI:S:MYWIFI;T:WPA;$bad$end" ${legacy:+"$legacy"} -f "$work/qr.png" |
                grep -q 'SSID: *MYWIFI *$' || parsed=1
        done
    done
done
result "hostile payloads are parsed" "$parsed"
pwned=0
[ -e "$work/PWNED" ] && pwned=1
result "payload is never executed" "$pwned"

for gui in zenity kdialog; do
    run 'https://example.com' -d "$gui" -p >/dev/null
    grep -q 'not a WiFi QR' "$work/dialogs"
    result "$gui tells the user about a wrong QR code" $?
done

mkdir -p "$work/home/wifi-qr"
for gui in zenity kdialog; do
    printf 'qrwebcam=\n' > "$work/home/wifi-qr/config"
    run 'https://example.com' -d "$gui" -q | grep -q 'warning: Invalid configuration format'
    result "$gui warning for a broken webcam config" $?
done
rm -rf "$work/home/wifi-qr"

run 'WIFI:T:WPA;S:MYWIFI;P:PASSWORD;H:false;w' -s | grep -q 'SSID: *MYWIFI *$'
result "webcam scan" $?

leftover=$(find "$work/tmp" -type f | wc -l)
result "no scan data left in the temporary folder" "$leftover"

exit "$fail"
