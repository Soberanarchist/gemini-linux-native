Name:           gemini-desktop-builder
Version:        1.1.0
Release:        1%{?dist}
Summary:        Builds Google's Gemini desktop app for Linux on your computer and keeps it current
License:        MIT
URL:            https://gemini.google.com
Source0:        %{name}-%{version}.tar.gz
BuildArch:      noarch
ExclusiveArch:  x86_64 noarch
BuildRequires:  systemd-rpm-macros

# For building
Requires:       curl
Requires:       (dnf or zypper)
Requires:       file
Requires:       osslsigncode
Requires:       /usr/bin/python3
Requires:       /usr/bin/rpmbuild
Requires:       unzip
Requires:       util-linux
Requires:       /usr/bin/7z
# What the finished app needs. The builder starts every new version once before it is installed
# (by library name, because Fedora and openSUSE call the packages differently)
Requires:       libasound.so.2()(64bit)
Requires:       libatk-bridge-2.0.so.0()(64bit)
Requires:       libatspi.so.0()(64bit)
Requires:       libcups.so.2()(64bit)
Requires:       libgtk-3.so.0()(64bit)
Requires:       libXtst.so.6()(64bit)
Requires:       libdrm.so.2()(64bit)
Requires:       libnotify.so.4()(64bit)
Requires:       libsecret-1.so.0()(64bit)
Requires:       libgbm.so.1()(64bit)
Requires:       libnss3.so()(64bit)
%{?systemd_requires}
%{?sysusers_requires_compat}

%description
Google makes the Gemini desktop app for Windows and macOS, and it may not be
passed on by others. This package contains nothing of it. It has a script that
downloads the app from Google, verifies Google's signature and builds a package
from it on your computer, and a daily check for new versions.

After installing this, run:  sudo gemini-desktop-update

%prep
%autosetup

%build

%install
install -Dpm755 build-gemini.sh %{buildroot}/usr/libexec/%{name}/build-gemini.sh
install -Dpm644 linux/linux.js %{buildroot}/usr/libexec/%{name}/linux/linux.js
install -Dpm644 linux/gemini-desktop.desktop %{buildroot}/usr/libexec/%{name}/linux/gemini-desktop.desktop
install -Dpm644 linux/gemini-desktop-mini.desktop %{buildroot}/usr/libexec/%{name}/linux/gemini-desktop-mini.desktop
install -Dpm755 packaging/gemini-desktop-update %{buildroot}%{_bindir}/gemini-desktop-update
install -Dpm644 packaging/gemini-desktop-update.1 %{buildroot}%{_mandir}/man1/gemini-desktop-update.1
install -Dpm644 packaging/gemini-desktop-update.service %{buildroot}%{_unitdir}/gemini-desktop-update.service
install -Dpm644 packaging/gemini-desktop-update.timer %{buildroot}%{_unitdir}/gemini-desktop-update.timer
install -Dpm644 packaging/gemini-desktop-builder.sysusers %{buildroot}%{_sysusersdir}/%{name}.conf
install -Dpm644 packaging/gemini-desktop-builder.tmpfiles %{buildroot}%{_tmpfilesdir}/%{name}.conf
install -d %{buildroot}/var/lib/%{name} %{buildroot}/var/cache/%{name}

%check
bash -n build-gemini.sh
bash -n packaging/gemini-desktop-update

%post
# Fedora's rpm makes the user by itself; elsewhere this does it. The second line makes the build user's work folder.
# That one isn't in the file list: on openSUSE, rpm would then look for another package that provides the user
systemd-sysusers %{name}.conf >/dev/null 2>&1 || :
systemd-tmpfiles --create %{name}.conf >/dev/null 2>&1 || :
%systemd_post gemini-desktop-update.timer
if [ $1 -eq 1 ]; then
    systemctl daemon-reload >/dev/null 2>&1 || :
    systemctl enable --now gemini-desktop-update.timer >/dev/null 2>&1 || :
fi

%preun
%systemd_preun gemini-desktop-update.timer

%postun
%systemd_postun_with_restart gemini-desktop-update.timer
if [ $1 -eq 0 ]; then      # older versions of rpm leave the %%ghost files behind
    rm -rf /var/lib/%{name} /var/cache/%{name}
fi

%files
%license LICENSE
%doc README.md
%{_bindir}/gemini-desktop-update
/usr/libexec/%{name}/
%{_unitdir}/gemini-desktop-update.service
%{_unitdir}/gemini-desktop-update.timer
%{_sysusersdir}/%{name}.conf
%{_tmpfilesdir}/%{name}.conf
%{_mandir}/man1/gemini-desktop-update.1*
%dir /var/lib/%{name}
%dir /var/cache/%{name}
%ghost /var/lib/%{name}/last-build
%ghost /var/lib/%{name}/last-failed
%ghost /var/lib/%{name}/lock

%changelog
* Wed Dec 30 2026 PunishedSnake90 <PunishedSnake90@users.noreply.github.com> - 1.1.0-1
- Also for openSUSE Tumbleweed, Arch Linux, Debian 13 and Ubuntu 24.04

* Wed Dec 30 2026 PunishedSnake90 <PunishedSnake90@users.noreply.github.com> - 1.0.2-1
- Mini Chat has its own window name, gemini-desktop-mini
- Download nothing when only our own part changed

* Wed Dec 30 2026 PunishedSnake90 <PunishedSnake90@users.noreply.github.com> - 1.0.1-1
- Keep the big temporary files in /var/cache, outside system snapshots

* Wed Dec 30 2026 PunishedSnake90 <PunishedSnake90@users.noreply.github.com> - 1.0.0-1
- First version
