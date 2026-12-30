#!/usr/bin/env bash
# make-builder.sh [rpm|srpm|deb|arch] [OUTDIR] - make the gemini-desktop-builder package, by default the kind this system uses. SPDX-License-Identifier: MIT
# This package has only our own files. Nothing of Google's is in it, so it may be shared (COPR, releases, ...).
set -euo pipefail
FROM="$PWD"
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
missing() { echo "Install the tools for this first:  sudo $1" >&2; exit 1; }
system="$(. /etc/os-release 2>/dev/null; echo " ${ID:-} ${ID_LIKE:-} ")"
KIND="${1:-}"
case "$system" in      # the same order as in build-gemini.sh
    *suse*)                    KIND="${KIND:-rpm}"  install="zypper install --allow-unsigned-rpm" ;;
    *" fedora "*)              KIND="${KIND:-rpm}"  install="dnf install" ;;
    *" debian "*|*" ubuntu "*) KIND="${KIND:-deb}"  install="apt install" ;;
    *" arch "*)                KIND="${KIND:-arch}" install="pacman -U" ;;
    *) [ -n "$KIND" ] || { echo "I don't know this system. Say which package you want: rpm, deb or arch" >&2; exit 1; }; install="" ;;
esac
OUT="${2:-$SRC/build}"
NAME=gemini-desktop-builder VERSION="$(cat "$SRC/VERSION")"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkdir -p "$OUT"
# The files of the package, for the kinds that don't have their own list
stage() {
    install -Dm755 build-gemini.sh "$R/usr/libexec/$NAME/build-gemini.sh"
    install -Dm644 -t "$R/usr/libexec/$NAME/linux" linux/linux.js linux/gemini-desktop.desktop linux/gemini-desktop-mini.desktop
    install -Dm755 -t "$R/usr/bin" packaging/gemini-desktop-update
    install -Dm644 -t "$R/usr/lib/systemd/system" packaging/gemini-desktop-update.service packaging/gemini-desktop-update.timer
    install -Dm644 packaging/$NAME.sysusers "$R/usr/lib/sysusers.d/$NAME.conf"
    install -Dm644 packaging/$NAME.tmpfiles "$R/usr/lib/tmpfiles.d/$NAME.conf"
    install -Dm644 packaging/gemini-desktop-update.1 "$R/usr/share/man/man1/gemini-desktop-update.1"; gzip -9n "$R/usr/share/man/man1/gemini-desktop-update.1"
}
case "$KIND" in
rpm|srpm)
    command -v rpmbuild >/dev/null && [ -n "$(rpm --eval '%{?_unitdir}')" ] || missing "${install%% *} install rpm-build systemd-rpm-macros"
    [ "$(awk '/^Version:/ { print $2 }' "$SRC/packaging/$NAME.spec")" = "$VERSION" ] || { echo "VERSION and the spec don't agree" >&2; exit 1; }
    mkdir -p "$W"/{SOURCES,SPECS,BUILD,RPMS,SRPMS}
    tar -czf "$W/SOURCES/$NAME-$VERSION.tar.gz" --owner=0 --group=0 --mode=u+rw,go+r-w,a+X --transform "s#^#$NAME-$VERSION/#" -C "$SRC" build-gemini.sh linux packaging LICENSE README.md VERSION
    [ "$KIND" = rpm ] && what=-bb || what=-bs
    rpmbuild --define "_topdir $W" $what "$SRC/packaging/$NAME.spec" > "$W/log" 2>&1 || { tail -20 "$W/log" >&2; exit 1; }
    find "$W/RPMS" "$W/SRPMS" -name '*.rpm' -exec cp -v -t "$OUT" {} + ;;
deb)
    chmod 755 "$W"; umask 022; R="$W/root"; mkdir -p "$R/DEBIAN"; cd "$SRC"
    stage
    install -Dm644 LICENSE "$R/usr/share/doc/$NAME/copyright"
    cat > "$R/DEBIAN/control" <<EOF
Package: $NAME
Version: $VERSION
Architecture: amd64
Maintainer: PunishedSnake90 <PunishedSnake90@users.noreply.github.com>
Section: contrib/net
Priority: optional
Depends: curl, file, osslsigncode (>= 2.8), python3, unzip, util-linux, 7zip, systemd, libasound2t64 | libasound2, libatspi2.0-0t64 | libatspi2.0-0, libgtk-3-0t64 | libgtk-3-0, libxtst6, libdrm2, libnotify4, libsecret-1-0, libgbm1, libnss3
Description: Builds Google's Gemini desktop app for Linux on your computer
 Google makes the Gemini desktop app for Windows and macOS, and it may not be
 passed on by others. This package contains nothing of it. It has a script that
 downloads the app from Google, verifies Google's signature and builds a
 package from it on your computer, and a daily check for new versions.
 .
 After installing this, run: sudo gemini-desktop-update
EOF
    cat > "$R/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = configure ]; then
    systemd-sysusers gemini-desktop-builder.conf
    systemd-tmpfiles --create gemini-desktop-builder.conf
    if [ -d /run/systemd/system ]; then systemctl daemon-reload || true; fi
    # Only at the first installation, so that a timer you turned off stays off
    [ -n "$2" ] || systemctl enable gemini-desktop-update.timer >/dev/null 2>&1 || true
    if [ -d /run/systemd/system ] && systemctl -q is-enabled gemini-desktop-update.timer; then systemctl restart gemini-desktop-update.timer || true; fi
fi
EOF
    cat > "$R/DEBIAN/prerm" <<'EOF'
#!/bin/sh
set -e
if [ "$1" = remove ]; then systemctl disable --now gemini-desktop-update.timer >/dev/null 2>&1 || true; fi
EOF
    cat > "$R/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
[ "$1" != purge ] || rm -rf /var/lib/gemini-desktop-builder /var/cache/gemini-desktop-builder
if [ -d /run/systemd/system ]; then systemctl daemon-reload || true; fi
EOF
    chmod 755 "$R"/DEBIAN/{postinst,prerm,postrm}
    dpkg-deb --root-owner-group --build "$R" "$OUT/${NAME}_${VERSION}_amd64.deb" ;;
arch)
    [ "$(id -u)" -ne 0 ] || { echo "makepkg doesn't run as root. Run this as yourself, without sudo" >&2; exit 1; }
    command -v makepkg >/dev/null && command -v fakeroot >/dev/null || missing "pacman -S --needed base-devel"
    umask 022; R="$W/root"; mkdir -p "$R"; cd "$SRC"; stage
    install -Dm644 LICENSE "$R/usr/share/licenses/$NAME/LICENSE"
    cat > "$W/$NAME.install" <<'EOF'
post_install() {
    systemd-sysusers gemini-desktop-builder.conf
    systemd-tmpfiles --create gemini-desktop-builder.conf
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl enable --now gemini-desktop-update.timer >/dev/null 2>&1 || true
    echo "Now run: sudo gemini-desktop-update"
}
post_upgrade() {
    systemd-tmpfiles --create gemini-desktop-builder.conf
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl try-restart gemini-desktop-update.timer >/dev/null 2>&1 || true
}
pre_remove() { systemctl disable --now gemini-desktop-update.timer >/dev/null 2>&1 || true; }
post_remove() {
    rm -rf /var/lib/gemini-desktop-builder /var/cache/gemini-desktop-builder
    systemctl daemon-reload >/dev/null 2>&1 || true
}
EOF
    cat > "$W/PKGBUILD" <<EOF
pkgname=$NAME
pkgver=$VERSION
pkgrel=1
pkgdesc="Builds Google's Gemini desktop app for Linux on your computer and keeps it current"
arch=(x86_64)
url=https://gemini.google.com
license=(MIT)
depends=(curl file osslsigncode python unzip util-linux 7zip libarchive zstd fakeroot systemd pacman
    gtk3 libnotify nss at-spi2-core libcups libdrm mesa libsecret alsa-lib libxtst)
options=(!strip !debug)
install=$NAME.install
package() { cp -a "$R/usr" "\$pkgdir/"; }
EOF
    # Dependencies are checked by pacman when it installs the package
    ( cd "$W" && PKGDEST="$W/out" BUILDDIR="$W" SRCDEST="$W" LOGDEST="$W" PKGEXT=.pkg.tar.zst makepkg --nodeps --noconfirm ) > "$W/log" 2>&1 || { tail -20 "$W/log" >&2; exit 1; }
    cp -v -t "$OUT" "$W"/out/*.pkg.tar.zst ;;
*) echo "rpm, srpm, deb or arch" >&2; exit 1 ;;
esac
[ "$KIND" != srpm ] && [ -n "$install" ] || exit 0
case "$KIND" in rpm) f=.noarch.rpm ;; deb) f=_amd64.deb ;; arch) f=-x86_64.pkg.tar.zst ;; esac
f="$(ls -t "$OUT/$NAME"[-_]"$VERSION"*"$f" | head -1)"; case "$f" in "$FROM"/*) f="./${f#"$FROM"/}" ;; esac
printf '\nNow install it, and then Gemini:\n\n    sudo %s %s\n    sudo gemini-desktop-update\n\n' "$install" "$(printf %q "$f")"
