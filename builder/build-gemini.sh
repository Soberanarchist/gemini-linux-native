#!/usr/bin/env bash
#
# build-gemini.sh - turn Google's own Gemini desktop app into a Linux package.
# SPDX-License-Identifier: MIT
#
# Google ships the Gemini desktop app for Windows and macOS only. The Windows
# app is an Electron app, and its program code (app.asar) is not tied to
# Windows. This script asks Google's update service for the current version,
# downloads it from Google, verifies Google's signature, takes out app.asar
# WITHOUT changing a byte of it, and puts it next to the Electron version it
# was made for (for Linux, from the Electron project). A small file of our own
# (linux/linux.js) does the job of the Windows helper program: tray, keyboard
# shortcuts, start at login.
#
# Google's app is proprietary. This script contains none of it, and the
# package it builds is for the computer it is built on, not for sharing.
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LINUX_DIR="$HERE/linux"
APP_ID='{533DD80C-942A-4464-B6A9-2E59428D784E}'
UPDATE_URL="${GEMINI_UPDATE_URL:-https://update.googleapis.com/service/update2/json}"
ELECTRON_URL="${GEMINI_ELECTRON_URL:-https://github.com/electron/electron/releases/download}"

CHANNEL="prod"
FORMAT=""
FILE=""
REUSE=0
INSTALLED="/usr/lib/gemini-desktop"
OUTDIR="$PWD/build"
RELEASE="1"
KEEP=0
PRINT_LATEST=0
EXPECT_SHA256=""
WORK=""

if [ -t 1 ]; then B=$'\033[36m' G=$'\033[32m' N=$'\033[0m'; else B="" G="" N=""; fi
info() { printf '%s==>%s %s\n' "$B" "$N" "$*"; }
STEP=0 STEPS=8
step() { STEP=$((STEP + 1)); printf '%s==> [%d/%d]%s %s\n' "$B" "$STEP" "$STEPS" "$N" "$*"; }

# Progress, only on a terminal and not in the log of the daily update. The bar looks like curl's.
BARS=0; [ -t 2 ] && BARS=1
[ "$BARS" -eq 1 ] && CURL_BAR=(--progress-bar) || CURL_BAR=(-sS)
draw_bar() {     # percent
    local width fill
    width="$(stty size <&2 2>/dev/null | cut -d' ' -f2)"; [[ "$width" =~ ^[0-9]+$ ]] && [ "$width" -gt 20 ] || width=80
    fill=$(( (width - 8) * $1 / 100 ))
    printf '\r%s%*s %3d.0%%' "$(printf '%*s' "$fill" '' | tr ' ' '#')" $(( width - 8 - fill )) '' "$1" >&2
}
# with_bar LOG BYTES COMMAND...: run the command and show how much of BYTES it has read so far.
# With BYTES 0 nobody can say how much is left, so it shows the seconds instead.
with_bar() {
    local log="$1" total="$2" pid done_ percent=0 start=$SECONDS result=0; shift 2
    ( exec "$@" ) > "$log" 2>&1 < /dev/null & pid=$!
    if [ "$BARS" -eq 1 ]; then
        while kill -0 "$pid" 2>/dev/null; do
            if [ "$total" -eq 0 ]; then printf '\r    %d s' $(( SECONDS - start )) >&2
            else
                done_="$(awk '$1 == "rchar:" { print $2 }' "/proc/$pid/io" 2>/dev/null || true)"
                [ -z "$done_" ] || percent=$(( done_ * 100 / total ))
                [ "$percent" -le 99 ] || percent=99
                draw_bar "$percent"
            fi
            sleep 0.2
        done
    fi
    wait "$pid" || result=$?
    if [ "$BARS" -eq 1 ]; then
        if [ "$total" -eq 0 ]; then printf '\r\033[K' >&2
        elif [ "$result" -eq 0 ]; then draw_bar 100; echo >&2; else echo >&2; fi
    fi
    return "$result"
}
warn() { printf 'warning: %s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<EOF
Usage: build-gemini.sh [options]

  --format rpm|deb|arch Package to build. Default: what this system uses.
  --outdir DIR       Where the finished package goes (default: ./build).
  --release N        Package release number (default: 1).
  --file FILE        Use this file from Google instead of downloading one. Its
                     signature is checked all the same.
  --reuse-installed  Download nothing: take Google's files and Electron from
                     the installed Gemini, and only renew our own part.
  --channel NAME     Google's channel (default: prod, the normal version).
  --print-latest     Print "VERSION SHA256 FILENAME" of Google's current
                     version and exit without downloading it.
  --expect-sha256 S  Build only if Google's current version has this SHA256.
  --keep             Keep the work folder.
  -h, --help         Show this help.
EOF
}

# Which kind of system this is, from its own description: "ID_LIKE" also covers Mint, Pop!_OS, Nobara, EndeavourOS, ...
package_format() {
    local id
    id="$(. /etc/os-release 2>/dev/null; echo " ${ID:-} ${ID_LIKE:-} ")"
    case "$id" in
        *suse*|*" fedora "*) echo rpm; return ;;
        *" debian "*|*" ubuntu "*) echo deb; return ;;
        *" arch "*) echo arch; return ;;
    esac
    if command -v dnf >/dev/null || command -v zypper >/dev/null; then echo rpm
    elif command -v apt-get >/dev/null; then echo deb
    elif command -v pacman >/dev/null; then echo arch
    fi
}

while [ $# -gt 0 ]; do
    case "$1" in
        --format)  FORMAT="${2:?--format needs rpm, deb or arch}"; shift 2 ;;
        --outdir)  OUTDIR="${2:?--outdir needs a path}"; shift 2 ;;
        --release) RELEASE="${2:?--release needs a value}"; shift 2 ;;
        --file)    FILE="${2:?--file needs a path}"; shift 2 ;;
        --reuse-installed) REUSE=1; shift ;;
        --channel) CHANNEL="${2:?--channel needs a name}"; shift 2 ;;
        --print-latest)  PRINT_LATEST=1; shift ;;
        --expect-sha256) EXPECT_SHA256="${2:?--expect-sha256 needs a value}"; shift 2 ;;
        --keep)    KEEP=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *)         die "unknown option: $1 (try --help)" ;;
    esac
done

[ "$(uname -m)" = x86_64 ] || die "Google's app exists for x86_64 only; this computer is $(uname -m)"
[ -n "$FORMAT" ] || FORMAT="$(package_format)"
case "$FORMAT" in rpm|deb|arch) ;; *) die "--format must be rpm, deb or arch" ;; esac
[[ "$RELEASE" =~ ^[0-9]+$ ]] || die "--release must be a number"
[[ "$CHANNEL" =~ ^[a-z0-9_-]+$ ]] || die "unexpected channel name: $CHANNEL"

need="curl python3"
if [ "$PRINT_LATEST" -eq 0 ]; then
    [ "$(id -u)" -ne 0 ] || die "don't run this as root; only installing the finished package needs that"
    need="$need sha256sum file unzip osslsigncode timeout"
    case "$FORMAT" in rpm) need="$need rpmbuild" ;; deb) need="$need dpkg-deb" ;; arch) need="$need makepkg fakeroot zstd" ;; esac
fi
for c in $need; do command -v "$c" >/dev/null || die "missing required command: $c"; done
SEVENZIP="$(command -v 7z || command -v 7zz || true)"
[ "$PRINT_LATEST" -eq 1 ] || [ -n "$SEVENZIP" ] || die "missing required command: 7z (package 7zip)"

cleanup() {
    [ -n "$WORK" ] && [ -d "$WORK" ] || return 0
    if [ "$KEEP" -eq 1 ]; then info "work folder kept at $WORK"; else rm -rf "$WORK"; fi
}
trap cleanup EXIT
WORK="$(mktemp -d -p "${TMPDIR:-/var/tmp}" gemini-desktop.XXXXXXXX)"

sha256_of() { sha256sum -- "$1" | cut -d' ' -f1; }

# ------------------------------------------------------- Google's answer ------
# The question Google's own updater asks. Over https, so the answer (version,
# address and SHA256) comes from Google. Every field is checked before use.
ask_google() {
    python3 -I - "$APP_ID" "$CHANNEL" > "$WORK/question" <<'P'
import json, sys
print(json.dumps({'request': {'protocol': '3.1', 'updater': 'updater', 'updaterversion': '159.0.8140.0', 'ismachine': False, 'arch': 'x64',
  'os': {'platform': 'win', 'version': '10.0.26100.0', 'arch': 'x64'},
  'app': [{'appid': sys.argv[1], 'version': '0.0.0.0', 'ap': sys.argv[2], 'lang': 'en-US', 'updatecheck': {}}]}}))
P
    curl -fsS --max-time 60 --retry 2 -H 'Content-Type: application/json' --data-binary "@$WORK/question" \
        -o "$WORK/answer" "$UPDATE_URL" || die "could not reach Google's update service"
    python3 -I - "$WORK/answer" "${GEMINI_UPDATE_URL:-}" > "$WORK/latest" <<'P' || die "Google's update service gave an answer this script does not understand: $(tail -1 "$WORK/latest")"
import json, re, sys
def stop(why): print(why); sys.exit(1)
try:
    text = open(sys.argv[1], encoding='utf-8').read()
    check = json.loads(text[text.index('{'):])['response']['app'][0]['updatecheck']
    if check.get('status') != 'ok': stop('status ' + repr(check.get('status')))
    package = check['manifest']['packages']['package'][0]
    version, sha, name = check['manifest']['version'], package['hash_sha256'], package['name']
    size = int(package.get('size') or 0)
    bases = [u['codebase'] for u in check['urls']['url'] if u.get('codebase')]
except (KeyError, IndexError, ValueError, TypeError) as e: stop(repr(e))
hosts = r'https://(dl\.google\.com|[a-z0-9.-]+\.(gvt1|google|googleapis)\.com)/[A-Za-z0-9._~%/+-]*/'
if sys.argv[2]: hosts += r'|http://127\.0\.0\.1:[0-9]+/d/'   # only for tests, when the service itself was replaced
good = sorted((b for b in bases if re.fullmatch(hosts, b)), key=lambda b: '//dl.google.com/' not in b)
if not re.fullmatch(r'[0-9]+(\.[0-9]+){1,3}', version): stop('version ' + repr(version))
if not re.fullmatch(r'[0-9a-f]{64}', sha): stop('sha256 ' + repr(sha))
if not re.fullmatch(r'[A-Za-z0-9._{}-]+', name): stop('name ' + repr(name))
if not good: stop('address ' + repr(bases))
print(version, sha, name, size, good[0] + name, sep='\n')
P
    { read -r VERSION; read -r SHA256; read -r NAME; read -r SIZE; read -r URL; } < "$WORK/latest"
}

if [ "$PRINT_LATEST" -eq 1 ]; then
    ask_google
    printf '%s %s %s\n' "$VERSION" "$SHA256" "$NAME"
    exit 0
fi

# ---------------------------------------------------------------- download ----
free=$(( $(df -Pk "$WORK" | awk 'NR == 2 { print $4 }') / 1024 ))
[ "$free" -ge 2500 ] || die "not enough space in ${WORK%/*}: 2.5 GB needed, $free MB free"
get_from_google() {
if [ -n "$FILE" ]; then
    [ -f "$FILE" ] || die "no such file: $FILE"
    warn "using $FILE; whether it is Google's current version is not checked"
    STEPS=6 GOOGLE="$(realpath -- "$FILE")" VERSION="" SHA256="$(sha256_of "$FILE")"
else
    step "asking Google's update service for the current version..."
    ask_google
    [ -z "$EXPECT_SHA256" ] || [ "$EXPECT_SHA256" = "$SHA256" ] \
        || die "Google's version changed since it was checked; run again"
    info "found: Gemini $VERSION"
    step "downloading Gemini from Google (~$(( SIZE / 1048576 )) MB)..."
    GOOGLE="$WORK/google.bin"
    curl -fL --globoff "${CURL_BAR[@]}" --max-time 3000 --retry 3 -o "$GOOGLE" "$URL" || die "download failed"
    [ "$(sha256_of "$GOOGLE")" = "$SHA256" ] || die "the download does not match the SHA256 Google gave"
    info "download matches Google's SHA256"
fi

# --------------------------------------------------------------- signature ----
# Google signs its Windows installer. The certificate must lead to this one
# root (DigiCert Trusted Root G4), belong to Google LLC, and cover the file as
# it is. Some channels wrap the installer in a .crx3 (a zip), so unwrap that.
SETUP="$GOOGLE"
if [[ "$(file -b "$SETUP")" != PE32* ]]; then
    inner="$(unzip -Z1 "$GOOGLE" 2>/dev/null | grep -E '^[A-Za-z0-9._-]+\.exe$' || true)"
    [ -n "$inner" ] && [ "$(wc -l <<<"$inner")" -eq 1 ] || die "this is not Google's installer: $(file -b "$GOOGLE")"
    unzip -p "$GOOGLE" "$inner" 2>/dev/null > "$WORK/setup.exe" || [ -s "$WORK/setup.exe" ] || die "could not unwrap Google's installer"
    SETUP="$WORK/setup.exe"
fi
cat > "$WORK/root.pem" <<'PEM'
-----BEGIN CERTIFICATE-----
MIIFkDCCA3igAwIBAgIQBZsbV56OITLiOQe9p3d1XDANBgkqhkiG9w0BAQwFADBi
MQswCQYDVQQGEwJVUzEVMBMGA1UEChMMRGlnaUNlcnQgSW5jMRkwFwYDVQQLExB3
d3cuZGlnaWNlcnQuY29tMSEwHwYDVQQDExhEaWdpQ2VydCBUcnVzdGVkIFJvb3Qg
RzQwHhcNMTMwODAxMTIwMDAwWhcNMzgwMTE1MTIwMDAwWjBiMQswCQYDVQQGEwJV
UzEVMBMGA1UEChMMRGlnaUNlcnQgSW5jMRkwFwYDVQQLExB3d3cuZGlnaWNlcnQu
Y29tMSEwHwYDVQQDExhEaWdpQ2VydCBUcnVzdGVkIFJvb3QgRzQwggIiMA0GCSqG
SIb3DQEBAQUAA4ICDwAwggIKAoICAQC/5pBzaN675F1KPDAiMGkz7MKnJS7JIT3y
ithZwuEppz1Yq3aaza57G4QNxDAf8xukOBbrVsaXbR2rsnnyyhHS5F/WBTxSD1If
xp4VpX6+n6lXFllVcq9ok3DCsrp1mWpzMpTREEQQLt+C8weE5nQ7bXHiLQwb7iDV
ySAdYyktzuxeTsiT+CFhmzTrBcZe7FsavOvJz82sNEBfsXpm7nfISKhmV1efVFiO
DCu3T6cw2Vbuyntd463JT17lNecxy9qTXtyOj4DatpGYQJB5w3jHtrHEtWoYOAMQ
jdjUN6QuBX2I9YI+EJFwq1WCQTLX2wRzKm6RAXwhTNS8rhsDdV14Ztk6MUSaM0C/
CNdaSaTC5qmgZ92kJ7yhTzm1EVgX9yRcRo9k98FpiHaYdj1ZXUJ2h4mXaXpI8OCi
EhtmmnTK3kse5w5jrubU75KSOp493ADkRSWJtppEGSt+wJS00mFt6zPZxd9LBADM
fRyVw4/3IbKyEbe7f/LVjHAsQWCqsWMYRJUadmJ+9oCw++hkpjPRiQfhvbfmQ6QY
uKZ3AeEPlAwhHbJUKSWJbOUOUlFHdL4mrLZBdd56rF+NP8m800ERElvlEFDrMcXK
chYiCd98THU/Y+whX8QgUWtvsauGi0/C1kVfnSD8oR7FwI+isX4KJpn15GkvmB0t
9dmpsh3lGwIDAQABo0IwQDAPBgNVHRMBAf8EBTADAQH/MA4GA1UdDwEB/wQEAwIB
hjAdBgNVHQ4EFgQU7NfjgtJxXWRM3y5nP+e6mK4cD08wDQYJKoZIhvcNAQEMBQAD
ggIBALth2X2pbL4XxJEbw6GiAI3jZGgPVs93rnD5/ZpKmbnJeFwMDF/k5hQpVgs2
SV1EY+CtnJYYZhsjDT156W1r1lT40jzBQ0CuHVD1UvyQO7uYmWlrx8GnqGikJ9yd
+SeuMIW59mdNOj6PWTkiU0TryF0Dyu1Qen1iIQqAyHNm0aAFYF/opbSnr6j3bTWc
fFqK1qI4mfN4i/RN0iAL3gTujJtHgXINwBQy7zBZLq7gcfJW5GqXb5JQbZaNaHqa
sjYUegbyJLkJEVDXCLG4iXqEI2FCKeWjzaIgQdfRnGTZ6iahixTXTBmyUEFxPT9N
cCOGDErcgdLMMpSEDQgJlxxPwO5rIHQw0uA5NBCFIRUBCOhVMt5xSdkoF1BN5r5N
0XWs0Mr7QbhDparTwwVETyw2m+L64kW4I1NsBm9nVX9GtUw/bihaeSbSpKhil9Ie
4u1Ki7wb/UdKDd9nZn6yW0HQO+T0O/QEY+nvwlQAUaCKKsnOeMzV6ocEGLPOr0mI
r/OSmbaz5mEP0oUA51Aa5BuVnRmhuZyxm7EAHu/QD09CbMkKvO5D+jpxpchNJqU1
/YldvIViHTLSoCtU7ZpXwdv6EM8Zt4tKG48BtieVU+i2iW1bvGjUI+iLUaJW+fCm
gKDWHrO8Dw9TdSmq6hN35N6MgSGtBxBHEa2HPQfRdbzP82Z+
-----END CERTIFICATE-----
PEM
size_of() { stat -c %s -- "$1"; }
step "checking Google's signature..."
signature() { with_bar "$WORK/signature" 0 osslsigncode verify "$@" -CAfile "$WORK/root.pem" -TSA-CAfile "$WORK/root.pem" -in "$SETUP"; }
if signature; then
    info "signature verified: Google LLC, not revoked"
elif grep -qE 'CRL verification: failed' "$WORK/signature"; then
    die "Google's certificate for this file was revoked"
elif [[ "$(osslsigncode verify --help 2>&1 || true)" != *-ignore-crl* ]] && grep -qE 'CURL failure|unable to get certificate CRL' "$WORK/signature"; then
    die "the list of revoked certificates could not be fetched, and this older osslsigncode can't check without it. Try again later"
elif signature -ignore-crl; then
    info "signature verified: Google LLC"
    warn "the list of revoked certificates could not be fetched, so that part was skipped"
else
    die "the signature check failed: $(grep -iE 'error|mismatch|reject|failed' "$WORK/signature" | head -3 | tr '\n' ' ')"
fi
# The signer itself, taken from the verified chain and not from any other certificate in the file
signer="$(awk '/Signing certificate chain verified using/ { on = 1 } on && /Signer #0/ { s = 1 } on && s && /Subject:/ { print; exit }' "$WORK/signature")"
grep -qE '(^|[,/ ])CN=Google LLC([,/]|$)' <<<"$signer" && grep -qE '[,/ ]O=Google LLC([,/]|$)' <<<"$signer" \
    || die "signed, but not by Google LLC: $signer"

# ------------------------------------------------------------------ unpack ----
step "unpacking..."
with_bar "$WORK/7z.log" $(( $(size_of "$SETUP") * 7 / 8 )) "$SEVENZIP" x -y -o"$WORK/google" "$SETUP" 'app-*/version' 'app-*/resources/app.asar' 'app-*/resources/app.asar.unpacked' \
    || die "could not unpack Google's installer: $(tail -3 "$WORK/7z.log" | tr '\n' ' ')"
dirs=("$WORK"/google/app-*)
[ "${#dirs[@]}" -eq 1 ] && [ -f "${dirs[0]}/resources/app.asar" ] || die "Google's installer looks different than expected"
RES="${dirs[0]}/resources"
found="${dirs[0]##*/app-}"
[[ "$found" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || die "unexpected version: $found"
[ -z "$VERSION" ] || [ "$VERSION" = "$found" ] || die "Google announced $VERSION but the installer has $found"
VERSION="$found"
ELECTRON="$(tr -d '[:space:]' < "${dirs[0]}/version")"
[[ "$ELECTRON" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-z]+\.[0-9]+)?$ ]] || die "unexpected Electron version: $ELECTRON"
[ -z "$(find "$WORK/google" -type l -print -quit)" ] || die "unexpected links in Google's installer"
info "version: $VERSION (made for Electron $ELECTRON)"

# ---------------------------------------------------------------- Electron ----
zip="electron-v$ELECTRON-linux-x64.zip"
step "downloading Electron $ELECTRON for Linux from the Electron project..."
curl -fsSL --max-time 60 --retry 3 -o "$WORK/SHASUMS256.txt" "$ELECTRON_URL/v$ELECTRON/SHASUMS256.txt" \
    || die "Electron $ELECTRON has no public release"
want="$(awk -v f="$zip" '$2 == f || $2 == "*" f { print $1 }' "$WORK/SHASUMS256.txt")"
[[ "$want" =~ ^[0-9a-f]{64}$ ]] || die "Electron's list of checksums does not name $zip"
curl -fL "${CURL_BAR[@]}" --max-time 1800 --retry 3 -o "$WORK/$zip" "$ELECTRON_URL/v$ELECTRON/$zip" || die "download failed"
[ "$(sha256_of "$WORK/$zip")" = "$want" ] || die "the Electron download does not match its checksum"
info "download matches Electron's SHA256"
}

# Only our own part changed: Google's files and Electron are already here, checked when they were installed
take_installed() {
    STEPS=4
    step "taking Google's files and Electron from the installed Gemini..."
    RES="$INSTALLED/resources/app/google"
    [ -f "$RES/app.asar" ] && [ -x "$INSTALLED/gemini-desktop" ] || die "Gemini is not installed, so there is nothing to reuse"
    VERSION="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$INSTALLED/resources/app/package.json")"
    ELECTRON="$(tr -d '[:space:]' < "$INSTALLED/version")"
    [[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,3}$ && "$ELECTRON" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || die "the installed Gemini looks different than expected"
    info "version: $VERSION (made for Electron $ELECTRON)"
}

if [ "$REUSE" -eq 1 ]; then take_installed; else get_from_google; fi

# ---------------------------------------------------------- put it together ----
step "putting it together..."
ROOT="$WORK/root" APP="$WORK/root/usr/lib/gemini-desktop"
mkdir -p "$APP" "$ROOT"/usr/{bin,share/applications,share/icons/hicolor/256x256/apps}
if [ "$REUSE" -eq 1 ]; then
    tar -cf - -C "$INSTALLED" --exclude=./resources . | tar -xf - -C "$APP" --no-same-permissions
    mv "$APP/gemini-desktop" "$APP/electron"
else unzip -q "$WORK/$zip" -d "$APP"; fi
[ "$(cat "$APP/version")" = "$ELECTRON" ] || die "the Electron download is a different version"
mv "$APP/electron" "$APP/gemini-desktop"            # with its own name, Electron runs as a finished app
rm -rf "$APP/resources"; mkdir -p "$APP/resources/app/google"
cp -R "$RES/app.asar" "$RES/app.asar.unpacked" "$APP/resources/app/google/"
install -m644 "$LINUX_DIR/linux.js" "$APP/resources/app/"
printf '{"name":"gemini","productName":"Gemini","version":"%s","main":"linux.js","desktopName":"gemini-desktop.desktop"}\n' "$VERSION" > "$APP/resources/app/package.json"
ln -s ../lib/gemini-desktop/gemini-desktop "$ROOT/usr/bin/gemini-desktop"
install -m644 "$LINUX_DIR/gemini-desktop.desktop" "$LINUX_DIR/gemini-desktop-mini.desktop" "$ROOT/usr/share/applications/"
icon="$RES/app.asar.unpacked/assets/icon.png"
[[ "$(file -b "$icon" 2>/dev/null)" == "PNG image data, 256 x 256"* ]] || die "Google's icon is not where it used to be"
install -m644 "$icon" "$ROOT/usr/share/icons/hicolor/256x256/apps/gemini-desktop.png"
chmod -R u+rwX,go+rX,go-w "$ROOT"
[ "$(sha256_of "$RES/app.asar")" = "$(sha256_of "$APP/resources/app/google/app.asar")" ] || die "copying failed"

# ------------------------------------------------------------- start it once ----
# Google can change its app at any time. So start the new version once, without
# a screen, without internet and with an empty home folder. If the window, its
# top bar or the messages to our part don't come up, there is no package, and
# the version that is installed stays.
step "starting it once to see if it works..."
mkdir -p "$WORK/home/run"; chmod 700 "$WORK/home" "$WORK/home/run"
if ! with_bar "$WORK/test.log" 0 env -i PATH=/usr/bin:/bin LANG=C.UTF-8 HOME="$WORK/home" XDG_RUNTIME_DIR="$WORK/home/run" TMPDIR="$WORK/home" \
    GEMINI_DESKTOP_TEST=1 ELECTRON_DISABLE_SANDBOX=1 DBUS_SESSION_BUS_ADDRESS=disabled: DBUS_SYSTEM_BUS_ADDRESS=disabled: \
    timeout -k 5 90 "$APP/gemini-desktop" --ozone-platform=headless --disable-gpu \
    || ! grep -qx 'TEST PASSED' "$WORK/test.log"; then
    grep -vE 'dbus|ERROR:gpu|SET_CRASH' "$WORK/test.log" | tail -15 >&2
    printf 'error: Gemini %s does not work on Linux with this version of build-gemini.sh\n' "$VERSION" >&2
    exit 3          # gemini-desktop-update remembers this and doesn't download the same version every day
fi
info "it starts: window, top bar and messages work"

# ------------------------------------------------------------------ package ----
SUMMARY="Google's Gemini desktop app, repackaged for Linux on this computer"
mkdir -p "$OUTDIR"

build_rpm() {
    local rb="$WORK/rpmbuild"
    mkdir -p "$rb"/{SOURCES,SPECS,BUILD,BUILDROOT,RPMS,SRPMS}
    cat > "$rb/SPECS/gemini-desktop.spec" <<SPEC
# Finished programs: don't strip them or guess requirements from them
%global __os_install_post %{nil}
%global debug_package %{nil}
%global __brp_check_rpaths %{nil}
# No links in /usr/lib/.build-id: another app with the same Electron would have the same ones
%global _build_id_links none

Name:           gemini-desktop
Version:        $VERSION
Release:        $RELEASE%{?dist}
Summary:        $SUMMARY
License:        LicenseRef-Google-Proprietary AND MIT
URL:            https://gemini.google.com
ExclusiveArch:  x86_64
AutoReqProv:    no

# Libraries by their own names, because Fedora and openSUSE call the packages differently
Requires:       libgtk-3.so.0()(64bit)
Requires:       libnotify.so.4()(64bit)
Requires:       libnss3.so()(64bit)
Requires:       libatk-bridge-2.0.so.0()(64bit)
Requires:       libatspi.so.0()(64bit)
Requires:       libcups.so.2()(64bit)
Requires:       libdrm.so.2()(64bit)
Requires:       libgbm.so.1()(64bit)
Requires:       libsecret-1.so.0()(64bit)
Requires:       libasound.so.2()(64bit)
Requires:       libXtst.so.6()(64bit)
Requires:       libuuid.so.1()(64bit)
Requires:       xdg-utils
Requires:       xdg-desktop-portal
Requires:       hicolor-icon-theme
Recommends:     ca-certificates
Recommends:     libpipewire-0.3.so.0()(64bit)

%description
Google makes the Gemini desktop app for Windows and macOS. This package has
the program code of the Windows app, exactly as Google made it, together with
Electron $ELECTRON for Linux and a small file that does the job of the Windows
helper program (tray icon, keyboard shortcuts, start at login).

It was built on this computer from Google's signed installer. The package
gemini-desktop-builder keeps it up to date.

%prep

%build

%install
mkdir -p %{buildroot}
mv "$ROOT/usr" %{buildroot}/

%files
%dir %{_prefix}/lib/gemini-desktop
%{_prefix}/lib/gemini-desktop/*
%attr(4755,root,root) %{_prefix}/lib/gemini-desktop/chrome-sandbox
%{_bindir}/gemini-desktop
%{_datadir}/applications/gemini-desktop.desktop
%{_datadir}/applications/gemini-desktop-mini.desktop
%{_datadir}/icons/hicolor/256x256/apps/gemini-desktop.png
SPEC
    # Level 3: this package is installed right away on the same computer, so a smaller file isn't worth minutes of work
    with_bar "$WORK/package.log" $(( PAYLOAD * 7 / 2 )) rpmbuild --define "_topdir $rb" --define "_binary_payload w3.zstdio" -bb "$rb/SPECS/gemini-desktop.spec" \
        || { tail -20 "$WORK/package.log" >&2; die "rpmbuild failed"; }
    PACKAGE="$(find "$rb/RPMS" -name '*.rpm' -print -quit)"
    [ -n "$PACKAGE" ] || die "rpmbuild made no package"
    [[ "$(rpm -qlvp "$PACKAGE" 2>/dev/null | awk '$NF == "/usr/lib/gemini-desktop/chrome-sandbox" { print $1 }')" == -rws* ]] || die "chrome-sandbox lost its rights"
}

build_deb() {
    # Ubuntu lets only programs with an AppArmor profile use the sandbox Chromium prefers. Same text as in Google Chrome's package
    mkdir -p "$ROOT/DEBIAN" "$ROOT/etc/apparmor.d" "$ROOT/usr/share/doc/gemini-desktop"
    cat > "$ROOT/etc/apparmor.d/gemini-desktop" <<'EOF'
abi <abi/4.0>,
include <tunables/global>

profile gemini-desktop /usr/lib/gemini-desktop/gemini-desktop flags=(unconfined) {
  userns,

  include if exists <local/gemini-desktop>
}
EOF
    echo "/etc/apparmor.d/gemini-desktop" > "$ROOT/DEBIAN/conffiles"
    printf 'The program code in resources/app/google is (c) Google LLC and proprietary.\nElectron and Chromium: see /usr/lib/gemini-desktop/LICENSE and LICENSES.chromium.html.\nresources/app/linux.js: MIT license.\n' > "$ROOT/usr/share/doc/gemini-desktop/copyright"
    chmod 4755 "$APP/chrome-sandbox"
    cat > "$ROOT/DEBIAN/control" <<EOF
Package: gemini-desktop
Version: $VERSION-$RELEASE
Architecture: amd64
Maintainer: gemini-desktop-builder <root@localhost>
Installed-Size: $(du -sk "$ROOT/usr" | cut -f1)
Section: net
Priority: optional
Homepage: https://gemini.google.com
Depends: libgtk-3-0t64 | libgtk-3-0, libnotify4, libnss3, libatspi2.0-0t64 | libatspi2.0-0, libdrm2, libgbm1, libsecret-1-0, libasound2t64 | libasound2, libxtst6, libuuid1, xdg-utils, xdg-desktop-portal, hicolor-icon-theme
Recommends: ca-certificates
Description: $SUMMARY
 Google makes the Gemini desktop app for Windows and macOS. This package has
 the program code of the Windows app, exactly as Google made it, together with
 Electron $ELECTRON for Linux and a small file that does the job of the Windows
 helper program (tray icon, keyboard shortcuts, start at login).
 .
 It was built on this computer from Google's signed installer. The package
 gemini-desktop-builder keeps it up to date.
EOF
    cat > "$ROOT/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = configure ] && [ -d /sys/kernel/security/apparmor ] && command -v apparmor_parser >/dev/null; then
    # An older AppArmor doesn't know "userns", and doesn't need this either
    apparmor_parser --replace --write-cache --skip-cache /etc/apparmor.d/gemini-desktop 2>/dev/null || true
fi
EOF
    chmod 755 "$ROOT/DEBIAN/postinst"
    PACKAGE="$WORK/gemini-desktop_${VERSION}-${RELEASE}_amd64.deb"
    with_bar "$WORK/package.log" $(( PAYLOAD * 7 / 3 )) dpkg-deb --root-owner-group -Zzstd -z3 --build "$ROOT" "$PACKAGE" \
        || { tail -20 "$WORK/package.log" >&2; die "dpkg-deb failed"; }
    [[ "$(dpkg-deb -c "$PACKAGE" | awk '/\/chrome-sandbox$/ { print $1, $2 }')" == "-rwsr-xr-x root/root" ]] || die "chrome-sandbox lost its rights"
}

build_arch() {
    local mp="$WORK/makepkg"
    mkdir -p "$mp" "$WORK/pkgdest"
    # The computer's own settings, but no signing, and a quick compression: the file is installed right away
    cat > "$mp/makepkg.conf" <<'EOF'
source /etc/makepkg.conf
BUILDENV=(!distcc color !ccache !check !sign)
COMPRESSZST=(zstd -c -T0 -3 -)
EOF
    cat > "$mp/PKGBUILD" <<EOF
pkgname=gemini-desktop
pkgver=$VERSION
pkgrel=$RELEASE
pkgdesc="$SUMMARY"
arch=(x86_64)
url=https://gemini.google.com
license=(LicenseRef-Google-Proprietary MIT)
depends=(gtk3 libnotify nss at-spi2-core libcups libdrm mesa libsecret alsa-lib libxtst util-linux-libs xdg-utils xdg-desktop-portal hicolor-icon-theme)
options=(!strip !debug emptydirs)
package() {
    mv "$ROOT/usr" "\$pkgdir/"
    chmod 4755 "\$pkgdir/usr/lib/gemini-desktop/chrome-sandbox"
    install -d "\$pkgdir/usr/share/licenses/gemini-desktop"
    ln -s ../../../lib/gemini-desktop/LICENSE "\$pkgdir/usr/share/licenses/gemini-desktop/LICENSE.electron"
}
EOF
    ( cd "$mp" && PKGDEST="$WORK/pkgdest" BUILDDIR="$mp" SRCDEST="$mp" LOGDEST="$mp" PKGEXT=.pkg.tar.zst \
        PACKAGER="gemini-desktop-builder <root@localhost>" \
        with_bar "$WORK/package.log" 0 makepkg --config "$mp/makepkg.conf" --nodeps --nocheck --noconfirm ) \
        || { tail -20 "$WORK/package.log" >&2; die "makepkg failed"; }
    PACKAGE="$(find "$WORK/pkgdest" -name 'gemini-desktop-*.pkg.tar.zst' -print -quit)"
    [ -n "$PACKAGE" ] || die "makepkg made no package"
    [[ "$(bsdtar -tvf "$PACKAGE" 2>/dev/null | awk '/\/chrome-sandbox$/ { print $1, $3, $4 }')" == "-rwsr-xr-x root root" ]] || die "chrome-sandbox lost its rights"
}

PAYLOAD="$(du -sb "$ROOT/usr" | cut -f1)"
step "building the $FORMAT package ($(( PAYLOAD / 1048576 )) MB, usually under a minute)..."
"build_$FORMAT"
FINAL="$OUTDIR/$(basename "$PACKAGE")"
cp -- "$PACKAGE" "$FINAL"

if [ -n "$EXPECT_SHA256" ]; then info "built: $(basename "$FINAL")"; exit 0; fi       # gemini-desktop-update installs it
printf '\n%sBuilt:%s %s\n\n' "$G" "$N" "$FINAL"
case "$FORMAT" in
rpm)  if command -v zypper >/dev/null && ! command -v dnf >/dev/null; then how="zypper install --allow-unsigned-rpm"; else how="dnf install"; fi ;;
deb)  how="apt install" ;;
arch) how="pacman -U" ;;
esac
echo "Install with:  sudo $how $FINAL"
