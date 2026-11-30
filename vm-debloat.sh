#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# vm-debloat
# Copyright (c) 2026 - 2027 Max Vilimpoc
#
# MIT License
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
#
# vm-debloat.sh - strip real-hardware support, snaps, swap and unused desktop
# extras from an Ubuntu Desktop VM while keeping GNOME, networking, SSH and the
# VirtualBox Guest Additions working. See README.md next to this file.
#
# Design rules:
#   * Only leaf packages (daemons, apps, drivers) are named. Libraries go via
#     apt's autoremove, so nothing still needed gets pulled out.
#   * The metapackages ubuntu-desktop-minimal / ubuntu-standard / ubuntu-minimal
#     are kept, so the desktop stays coherent and release upgrades keep working.
#   * The plan is simulated first. If it would remove anything on the protected
#     list, or anything you installed by hand, the script stops before touching
#     the system.
#   * Every run writes its log next to this script.

set -euo pipefail
export LC_ALL=C

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

# Fingerprint of the key that signs https://packages.mozilla.org/apt
MOZILLA_KEY_FPR=35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3

# --------------------------------------------------------------------------
# Groups
# --------------------------------------------------------------------------
GROUP_ORDER=()
declare -A GROUP_DESC GROUP_DEFAULT GROUP_PKGS

group() { # name on|off "description" pkg...
    local name=$1 default=$2 desc=$3
    shift 3
    GROUP_ORDER+=("$name")
    GROUP_DEFAULT[$name]=$default
    GROUP_DESC[$name]=$desc
    GROUP_PKGS[$name]="$*"
}

# ---- removed by default: no function is lost on a VM ----------------------

# Handled specially: every snap is removed first, snapd is purged and pinned
# so it cannot come back, and Firefox is reinstalled from Mozilla's APT repo.
group snaps on "snapd and every snap (Firefox comes back as Mozilla's .deb)" \
    snapd

# Handled specially in build_plan(): the kernel metapackage is swapped for the
# "virtual" one, which tracks the same kernel image without firmware/microcode.
group firmware on "linux-firmware + CPU microcode (swaps kernel meta to linux-image-virtual)" \
    linux-firmware firmware-sof-signed intel-microcode amd64-microcode \
    iucode-tool thermald

# Handled specially afterwards: the crashkernel= boot parameter that kdump
# added is taken out of the GRUB configuration.
group crash on "kdump (and its reserved RAM), crash reporting, telemetry" \
    kdump-tools makedumpfile kexec-tools crash apport apport-gtk \
    apport-symptoms apport-core-dump-handler whoopsie ubuntu-report \
    ubuntu-insights

group kerneltools on "Kernel tracing / profiling / debugging tools" \
    ubuntu-kernel-accessories bpfcc-tools bpftool bpftrace trace-cmd \
    linux-perf linux-tools-common sysprof sysstat gdb numactl

group printing on "CUPS, printer drivers, scanner backends" \
    cups cups-browsed cups-bsd cups-client cups-common cups-core-drivers \
    cups-daemon cups-filters cups-filters-core-drivers cups-ipp-utils \
    cups-pk-helper cups-ppdc cups-server-common \
    hplip hplip-data libsane-hpaio \
    printer-driver-brlaser printer-driver-c2esp printer-driver-foo2zjs \
    printer-driver-foo2zjs-common printer-driver-hpcups printer-driver-m2300w \
    printer-driver-min12xxw printer-driver-postscript-hp printer-driver-ptouch \
    printer-driver-pxljr printer-driver-sag-gdi printer-driver-splix \
    system-config-printer-common system-config-printer-udev \
    ipp-usb sane-airscan sane-utils

group bluetooth on "Bluetooth stack (no adapter in the VM)" \
    bluez bluez-cups bluez-obexd gnome-bluetooth-sendto

group hardware on "Daemons for hardware a VM does not have" \
    modemmanager mobile-broadband-provider-info usb-modeswitch \
    usb-modeswitch-data fwupd fwupd-signed bolt thermald fprintd \
    libpam-fprintd iio-sensor-proxy switcheroo-control power-profiles-daemon \
    pcmciautils laptop-detect usbmuxd gamemode gamemode-daemon memtest86+ hwctl

group auth on "Enterprise login (SSSD / Active Directory / LDAP)" \
    sssd sssd-ad sssd-ad-common sssd-common sssd-ipa sssd-krb5 \
    sssd-krb5-common sssd-ldap sssd-proxy libpam-sss libnss-sss ldap-utils

group vpn on "NetworkManager OpenVPN / PPTP plugins and PPP" \
    network-manager-openvpn network-manager-openvpn-gnome openvpn \
    network-manager-pptp network-manager-pptp-gnome pptp-linux ppp

group sharing on "Media/desktop sharing servers (DLNA, RDP server, Windows discovery)" \
    rygel gnome-remote-desktop wsdd

group cloud on "cloud-init (already disabled by the installer)" \
    cloud-init cloud-init-base cloud-guest-utils

group a11y on "Screen reader, speech synthesis, braille" \
    orca speech-dispatcher speech-dispatcher-audio-plugins \
    speech-dispatcher-espeak-ng espeak-ng-data sound-icons brltty xbrlapi

group cjk-ime on "Leftover CJK input-method data from the installer" \
    ibus-table ibus-table-cangjie3 ibus-table-cangjie5 ibus-table-cangjie-big \
    libchewing3 libchewing3-data libm17n-0 libmarisa1 libopencc-data \
    libopencc1.1 libotf1 libpinyin-data libpinyin15 m17n-db

group docs on "Offline help pages and the first-login wizard" \
    gnome-user-docs ubuntu-docs gnome-initial-setup

# Handled specially, no packages: every active swap area is turned off, swap
# files are deleted and the swap lines are taken out of /etc/fstab. A VM that
# runs short of memory should be given more RAM by the host instead.
group swap on "Swap files and the swap lines in /etc/fstab (give the VM more RAM instead)"

# ---- opt-in with --with NAME: there is a real trade-off -------------------

group ibus off "IBus input-method framework (only needed to TYPE with an input method)" \
    ibus ibus-data ibus-gtk ibus-gtk3 ibus-gtk4 im-config

group apps off "Small GNOME utilities (calculator, clocks, PDF/image viewer, text editor...)" \
    gnome-calculator gnome-characters gnome-clocks gnome-font-viewer \
    gnome-logs baobab gnome-disk-utility seahorse papers loupe \
    gnome-text-editor resources

group mdns off "Avahi mDNS (this VM stops announcing itself as <hostname>.local)" \
    avahi-daemon libnss-mdns

# Handled specially in build_plan(): also drops the kernel headers.
# cpp is deliberately absent: xrdb (x11-xserver-utils -> gdm3) depends on it.
group toolchain off "gcc/make/dkms/kernel headers (see README: Guest Additions)" \
    build-essential gcc g++ make dpkg-dev dkms fakeroot manpages-dev \
    python3-dev lto-disabled-list

# --------------------------------------------------------------------------
# Never removed. The plan is rejected if any of these would go.
# --------------------------------------------------------------------------
PROTECTED=(
    ubuntu-desktop-minimal ubuntu-desktop ubuntu-standard ubuntu-minimal
    ubuntu-session gnome-shell gnome-session-bin gnome-settings-daemon
    gnome-control-center gdm3 xwayland nautilus ptyxis
    xdg-desktop-portal xdg-desktop-portal-gnome
    pipewire wireplumber mesa-libgallium mesa-vulkan-drivers
    network-manager netplan.io systemd-resolved dhcpcd-base
    openssh-server openssh-client rsync git curl wget
    apt sudo systemd udev dbus polkitd
    dracut dracut-core shim-signed grub-efi-amd64 grub-efi-amd64-signed grub-pc
    "linux-image-$(uname -r)" "linux-modules-$(uname -r)"
)

# Only installed today as dependencies of things being removed (fwupd, hplip,
# cloud-init, orca, sssd), but useful in their own right on a scripting host.
# They are marked "manually installed" so autoremove leaves them alone.
# libpam-pwquality is here so the password-quality policy does not silently
# change when SSSD goes.
KEEP=(
    jq python3-requests python3-pexpect python3-psutil python3-pil
    libpam-pwquality
)

# --------------------------------------------------------------------------
# Arguments
# --------------------------------------------------------------------------
DRY_RUN=0 ASSUME_YES=0 LIST_ONLY=0 NO_FIREFOX=0
declare -A WITH=() SKIP=() ONLY=()
ORIG_ARGS=$*

usage() {
    cat <<EOF
Usage:
  ./vm-debloat.sh --list              show groups and what is installed in each
  ./vm-debloat.sh --dry-run           show the full plan (no root needed)
  sudo ./vm-debloat.sh                remove the default groups (asks first)
  sudo ./vm-debloat.sh --with ibus --with apps
  sudo ./vm-debloat.sh --skip snaps --skip a11y
  sudo ./vm-debloat.sh --only printing --only bluetooth

Options:
  -n, --dry-run     simulate only
  -l, --list        list groups and exit
  -y, --yes         do not ask for confirmation
      --with GROUP  add an opt-in group        (repeatable)
      --skip GROUP  leave a group alone        (repeatable)
      --only GROUP  run just these groups      (repeatable)
      --all         every group, opt-in ones included
      --no-firefox  with 'snaps': do not install Mozilla's Firefox .deb

Groups (* = on by default):
EOF
    local g
    for g in "${GROUP_ORDER[@]}"; do
        printf '  %s %-12s %s\n' "$([[ ${GROUP_DEFAULT[$g]} == on ]] && echo '*' || echo ' ')" "$g" "${GROUP_DESC[$g]}"
    done
}

need_group() {
    [[ -n $1 && -n ${GROUP_DESC[$1]:-} ]] || { echo "Unknown group: '$1' (try --list)" >&2; exit 2; }
}

while (($#)); do
    case $1 in
        -n|--dry-run) DRY_RUN=1 ;;
        -y|--yes)     ASSUME_YES=1 ;;
        -l|--list)    LIST_ONLY=1 ;;
        --no-firefox) NO_FIREFOX=1 ;;
        --with)       need_group "${2:-}"; WITH[$2]=1; shift ;;
        --skip)       need_group "${2:-}"; SKIP[$2]=1; shift ;;
        --only)       need_group "${2:-}"; ONLY[$2]=1; shift ;;
        --all)        for g in "${GROUP_ORDER[@]}"; do WITH[$g]=1; done ;;
        -h|--help)    usage; exit 0 ;;
        *)            echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

group_enabled() {
    local g=$1
    [[ -n ${SKIP[$g]:-} ]] && return 1
    if ((${#ONLY[@]})); then [[ -n ${ONLY[$g]:-} ]]; return; fi
    [[ ${GROUP_DEFAULT[$g]} == on || -n ${WITH[$g]:-} ]]
}

# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------
INSTALLED_FILE=$(mktemp)
MANUAL_FILE=$(mktemp)
LOG='' REMOVED_LOG=''

finish() {
    rm -f "$INSTALLED_FILE" "$MANUAL_FILE"
    local f
    for f in "$LOG" "$REMOVED_LOG"; do
        [[ -n $f && -e $f ]] || continue
        # Under sudo the logs are created by root; hand them to the folder's owner.
        chown --reference="$SCRIPT_DIR" "$f" 2>/dev/null || true
    done
    if [[ -n $LOG && -e $LOG ]]; then echo "Log: $LOG"; fi
    if [[ -n $REMOVED_LOG && -e $REMOVED_LOG ]]; then echo "Removed packages: $REMOVED_LOG"; fi
}
trap finish EXIT

dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' |
    awk '$1 == "ii" {print $2}' | sort -u >"$INSTALLED_FILE"
apt-mark showmanual | sed 's/:.*//' | sort -u >"$MANUAL_FILE"

is_installed() { grep -qxF -- "$1" "$INSTALLED_FILE"; }
installed_matching() { grep -E -- "$1" "$INSTALLED_FILE" || true; }

installed_of() { # print the installed subset of the given names
    local p
    for p in "$@"; do is_installed "$p" && echo "$p"; done
    return 0
}

size_mb() { # sum Installed-Size of the package names on stdin
    local kb
    # shellcheck disable=SC2016  # ${Installed-Size} is dpkg-query's syntax, not the shell's
    kb=$(xargs -r dpkg-query -W -f='${Installed-Size}\n' 2>/dev/null |
        awk '{s += $1} END {print s + 0}')
    echo $((kb / 1024))
}

wrap() { tr '\n' ' ' | fold -s -w 76 | sed 's/^/    /'; echo; }

snap_names() {
    command -v snap >/dev/null 2>&1 || return 0
    snap list 2>/dev/null | awk 'NR > 1 {print $1}'
}

# Asks dpkg now, unlike is_installed, which answers from the list taken when
# the script started.
pkg_present() {
    # shellcheck disable=SC2016  # ${db:Status-Abbrev} is dpkg-query's syntax
    [[ $(dpkg-query -W -f='${db:Status-Abbrev}' "$1" 2>/dev/null) == i* ]]
}

SNAPD_PIN=/etc/apt/preferences.d/no-snapd.pref

# What a completed snaps run would not have left behind.
snap_leftovers() {
    local d
    [[ -e $SNAPD_PIN ]] || echo "pin"
    for d in /home/*/snap /root/snap /var/cache/snapd; do
        if [[ -d $d && ! -L $d ]]; then echo "$d"; fi
    done
    return 0
}

# Active swap areas, one per line: path type size_kb used_kb
swap_active() { awk 'NR > 1 {print $1, $2, $3, $4}' /proc/swaps 2>/dev/null || true; }

# Swap sources named in /etc/fstab, comment lines excluded.
swap_in_fstab() { awk '$1 !~ /^#/ && $3 == "swap" {print $1}' /etc/fstab 2>/dev/null || true; }

# --------------------------------------------------------------------------
# --list
# --------------------------------------------------------------------------
if ((LIST_ONLY)); then
    for g in "${GROUP_ORDER[@]}"; do
        # shellcheck disable=SC2086
        present=$(installed_of ${GROUP_PKGS[$g]})
        [[ $g == snaps ]] && present+=$'\n'$(snap_names | sed 's/^/snap:/')
        [[ $g == swap ]] && present+=$'\n'$({ swap_active | cut -d' ' -f1; swap_in_fstab; } | sort -u)
        printf '\n[%s] %s  (%s by default)\n' "$g" "${GROUP_DESC[$g]}" "${GROUP_DEFAULT[$g]}"
        if [[ -n ${present//[[:space:]]/} ]]; then
            echo "$present" | sed '/^$/d' | wrap
        else
            echo "    (nothing installed)"
        fi
    done
    echo
    echo "For the exact effect of one group: $0 --dry-run --only GROUP"
    exit 0
fi

# --------------------------------------------------------------------------
# Plan
# --------------------------------------------------------------------------
REMOVE=()         # packages to purge
INSTALL=()        # packages to install / mark manual in the same transaction
ACTIVE=()         # enabled groups
WARNINGS=()       # shown before the confirmation prompt
SNAPS=()          # installed snaps (when the snaps group is enabled)
SNAP_LEFT=()      # snapd is already gone, but these snap_leftovers() remain
SWAP_ACTIVE=()    # swap_active() rows (when the swap group is enabled)
SWAP_FSTAB=()     # swap_in_fstab() entries
KERNEL_SWAPPED=0  # 1 = generic->virtual meta swap planned, -1 = not possible
FIREFOX_SWAP=0    # 1 = replace the Firefox snap with Mozilla's .deb

add_removals() { local p; while read -r p; do [[ -n $p ]] && REMOVE+=("$p"); done; return 0; }
add_installs() { local p; while read -r p; do [[ -n $p ]] && INSTALL+=("$p"); done; return 0; }

build_plan() {
    local g p
    for g in "${GROUP_ORDER[@]}"; do
        group_enabled "$g" || continue
        ACTIVE+=("$g")
        # shellcheck disable=SC2086
        add_removals < <(installed_of ${GROUP_PKGS[$g]})
    done

    if group_enabled snaps; then
        mapfile -t SNAPS < <(snap_names)
        if ((!NO_FIREFOX)) && printf '%s\n' "${SNAPS[@]}" | grep -qx firefox; then
            FIREFOX_SWAP=1
        fi
        if ((${#SNAPS[@]})) && pgrep -x firefox >/dev/null 2>&1; then
            WARNINGS+=("Firefox is running. Close it first so its profile is copied in a consistent state.")
        fi
        # An earlier run that removed snapd but did not get to pin it.
        if ! pkg_present snapd; then mapfile -t SNAP_LEFT < <(snap_leftovers); fi
    fi

    if group_enabled swap; then
        mapfile -t SWAP_ACTIVE < <(swap_active)
        mapfile -t SWAP_FSTAB < <(swap_in_fstab)
    fi

    if group_enabled kerneltools; then
        add_removals < <(installed_matching '^linux-tools-')
    fi

    if group_enabled firmware; then
        # linux-image-generic* depends on linux-firmware and the microcode
        # packages; linux-image-virtual* depends on the very same kernel image
        # and nothing else. Swap one for the other in a single transaction so
        # the kernel keeps receiving updates.
        local meta virt
        while read -r meta; do
            [[ -n $meta ]] || continue
            virt=${meta/-generic/-virtual}
            if apt-cache show "$virt" >/dev/null 2>&1; then
                INSTALL+=("$virt")
                REMOVE+=("$meta")
                KERNEL_SWAPPED=1
            else
                WARNINGS+=("$virt is not available; firmware is left in place.")
                KERNEL_SWAPPED=-1
            fi
        done < <(installed_matching '^linux-image-generic(-hwe-[0-9.]+)?$')

        if ((KERNEL_SWAPPED == 1)); then
            # The top-level linux-generic* metas depend on the image meta.
            add_removals < <(installed_matching '^linux-generic(-hwe-[0-9.]+)?$')
            add_removals < <(installed_matching '^linux-firmware-')
            # Keep kernel headers following kernel updates (needed to rebuild
            # the VirtualBox Guest Additions) unless the toolchain goes too.
            if ! group_enabled toolchain; then
                add_installs < <(installed_matching '^linux-headers-generic(-hwe-[0-9.]+)?$')
            fi
        else
            # Nothing to swap: do not try to rip firmware out from under the
            # kernel metapackage.
            local keep=" linux-firmware firmware-sof-signed intel-microcode amd64-microcode iucode-tool "
            local kept=()
            for p in "${REMOVE[@]}"; do [[ $keep == *" $p "* ]] || kept+=("$p"); done
            REMOVE=("${kept[@]}")
        fi
    fi

    if group_enabled toolchain; then
        add_removals < <(installed_matching '^(linux-headers-|gcc-[0-9]+$|g\+\+-[0-9]+$|python3\.[0-9]+-dev$)')
        # The top-level linux-generic* metas depend on the headers meta, so
        # they go too; pin the image meta so kernel updates keep arriving.
        add_removals < <(installed_matching '^linux-generic(-hwe-[0-9.]+)?$')
        if ((KERNEL_SWAPPED != 1)); then
            add_installs < <(installed_matching '^linux-image-generic(-hwe-[0-9.]+)?$')
        fi
        if compgen -G '/opt/VBoxGuestAdditions-*' >/dev/null; then
            WARNINGS+=("Guest Additions installed from the ISO need gcc and kernel headers to rebuild their modules on every kernel update. Without them the next kernel will probably lose clipboard/resize/time sync. Switch to Ubuntu's virtualbox-guest-utils first (see README).")
        fi
    fi

    # de-duplicate
    mapfile -t REMOVE < <(printf '%s\n' "${REMOVE[@]}" | sort -u | sed '/^$/d')

    # Pin the keepers, unless one was explicitly selected for removal.
    local named=" ${REMOVE[*]} "
    while read -r p; do
        [[ -n $p && $named != *" $p "* ]] && INSTALL+=("$p")
    done < <(installed_of "${KEEP[@]}")
    if ((${#INSTALL[@]})); then
        mapfile -t INSTALL < <(printf '%s\n' "${INSTALL[@]}" | sort -u | sed '/^$/d')
    fi
    return 0
}

# --------------------------------------------------------------------------
# Snap and Firefox steps
# --------------------------------------------------------------------------

# snap remove deletes ~/snap/firefox, so save the profile first. ~/.mozilla is
# where a .deb Firefox looks for it.
copy_firefox_profiles() {
    local src home dest
    for src in /home/*/snap/firefox/common/.mozilla /root/snap/firefox/common/.mozilla; do
        [[ -d $src ]] || continue
        home=${src%/snap/firefox/common/.mozilla}
        dest=$home/.mozilla
        [[ -e $dest ]] && dest=$home/.mozilla.from-snap
        if [[ -e $dest ]]; then
            echo "  $dest already exists; not overwriting it."
            continue
        fi
        cp -a -- "$src" "$dest"
        echo "  Firefox profile copied to $dest"
    done
}

# Adds Mozilla's own APT repository and installs Firefox from it. Returns
# non-zero, having removed nothing, if anything along the way fails.
install_mozilla_firefox() {
    local key=/etc/apt/keyrings/packages.mozilla.org.asc tmp gnupg fpr
    tmp=$(mktemp) gnupg=$(mktemp -d)
    curl -fsSL --max-time 60 -o "$tmp" https://packages.mozilla.org/apt/repo-signing-key.gpg || {
        echo "!! Could not download Mozilla's signing key." >&2; return 1; }
    fpr=$(GNUPGHOME=$gnupg gpg --show-keys --with-colons "$tmp" 2>/dev/null |
        awk -F: '$1 == "fpr" {print $10; exit}') || true
    rm -rf "$gnupg"
    if [[ $fpr != "$MOZILLA_KEY_FPR" ]]; then
        rm -f "$tmp"
        echo "!! Mozilla signing key has fingerprint '${fpr:-none}', expected $MOZILLA_KEY_FPR." >&2
        return 1
    fi
    install -d -m 0755 /etc/apt/keyrings || return 1
    install -m 0644 "$tmp" "$key" || return 1
    rm -f "$tmp"

    cat >/etc/apt/sources.list.d/mozilla.sources <<EOF || return 1
Types: deb
URIs: https://packages.mozilla.org/apt
Suites: mozilla
Components: main
Signed-By: $key
EOF
    # Ubuntu's own "firefox" package is a stub that installs the snap and has a
    # higher version number, so Mozilla's must be preferred explicitly.
    cat >/etc/apt/preferences.d/mozilla <<EOF || return 1
Package: *
Pin: origin packages.mozilla.org
Pin-Priority: 1000
EOF
    # Let unattended-upgrades keep the browser patched.
    cat >/etc/apt/apt.conf.d/52unattended-upgrades-mozilla <<EOF || return 1
Unattended-Upgrade::Origins-Pattern { "site=packages.mozilla.org"; };
EOF
    apt-get update || return 1
    DEBIAN_FRONTEND=noninteractive apt-get install -y --allow-downgrades firefox || return 1
    if dpkg-query -W -f='${Version}' firefox 2>/dev/null | grep -q snap; then
        echo "!! apt still selected Ubuntu's snap stub for firefox." >&2
        return 1
    fi
}

remove_all_snaps() {
    local name left
    for _ in 1 2 3 4; do
        mapfile -t left < <(snap_names)
        ((${#left[@]})) || return 0
        for name in "${left[@]}"; do
            # Bases refuse to go while something still needs them; later
            # passes pick them up. snapd itself goes last.
            [[ $name == snapd ]] && ((${#left[@]} > 1)) && continue
            if snap remove --purge "$name" >/dev/null 2>&1; then
                echo "  removed snap: $name"
            fi
        done
    done
    mapfile -t left < <(snap_names)
    if ((${#left[@]})); then
        echo "  left for the snapd package purge to clean up: ${left[*]}"
    fi
    return 0
}

finish_snap_removal() {
    # Not "command -v snap": bash remembers where it last ran a command from,
    # so that still answers /usr/bin/snap after the purge has deleted it.
    if pkg_present snapd; then
        echo "!! snapd is still installed; leaving ~/snap and the apt pin alone." >&2
        return 0
    fi
    # Without this, anything that depends on snapd (Ubuntu's firefox,
    # chromium-browser and thunderbird stubs) would quietly reinstall it.
    cat >"$SNAPD_PIN" <<EOF
# Written by vm-debloat.sh. Delete this file to allow snapd again.
Package: snapd
Pin: release a=*
Pin-Priority: -10
EOF
    local d
    for d in /home/*/snap /root/snap; do
        [[ -d $d && ! -L $d ]] && rm -rf --one-file-system -- "$d"
    done
    rm -rf /var/cache/snapd
    echo "snapd purged and pinned ($SNAPD_PIN); ~/snap removed."
}

# --------------------------------------------------------------------------
# Swap and storage
# --------------------------------------------------------------------------

show_swap_plan() {
    local row path type size used
    echo "Swap:"
    for row in "${SWAP_ACTIVE[@]}"; do
        read -r path type size used <<<"$row"
        if [[ $type == file ]]; then
            echo "    $path: $((size / 1024)) MB file, $((used / 1024)) MB in use. Turned off and deleted."
        else
            echo "    $path: $((size / 1024)) MB $type, $((used / 1024)) MB in use. Turned off; the device is left alone."
        fi
    done
    if ((${#SWAP_FSTAB[@]})); then
        echo "    /etc/fstab: swap line removed for ${SWAP_FSTAB[*]} (the old file is kept)."
    fi
}

remove_swap() {
    local rows=() srcs=() row path type size used src total_used=0 avail failed=0
    mapfile -t rows < <(swap_active)   # again: usage has moved since the plan
    for row in "${rows[@]}"; do
        read -r path type size used <<<"$row"
        total_used=$((total_used + used))
    done
    # swapoff first reads everything that is swapped out back into RAM.
    avail=$(awk '$1 == "MemAvailable:" {print $2}' /proc/meminfo)
    if ((total_used >= 1024 && total_used + 131072 > avail)); then
        echo "!! $((total_used / 1024)) MB is swapped out and only $((avail / 1024)) MB of RAM is available to take it back." >&2
        echo "!! Swap is left as it is. Close something or give the VM more RAM, then re-run." >&2
        return 0
    fi

    for row in "${rows[@]}"; do
        read -r path type size used <<<"$row"
        path=$(printf '%b' "$path")   # /proc/swaps writes a space as \040
        if ! swapoff -- "$path"; then
            echo "!! swapoff $path failed." >&2
            failed=1
        elif [[ $type == file && -f $path ]]; then
            rm -f -- "$path"
            echo "  $path: turned off and deleted ($((size / 1024)) MB)"
        else
            echo "  $path: turned off. The $type itself is untouched."
        fi
    done
    if ((failed)); then
        echo "!! /etc/fstab is left as it is; fix the problem and re-run." >&2
        return 0
    fi

    mapfile -t srcs < <(swap_in_fstab)
    if ((${#srcs[@]})); then
        local backup=/etc/fstab.vm-debloat-$STAMP tmp
        cp -a /etc/fstab "$backup"
        tmp=$(mktemp /etc/fstab.XXXXXX)
        awk '$1 ~ /^#/ || $3 != "swap"' /etc/fstab >"$tmp"
        chmod --reference=/etc/fstab "$tmp"
        mv -f "$tmp" /etc/fstab
        echo "  /etc/fstab: swap line removed for ${srcs[*]}; the old file is $backup"
        # Swap files that were listed but not switched on.
        for src in "${srcs[@]}"; do
            [[ $src == /* && $src != /dev/* && -f $src ]] || continue
            [[ $(blkid -o value -s TYPE -- "$src" 2>/dev/null) == swap ]] || continue
            rm -f -- "$src"
            echo "  $src: deleted"
        done
        # Drops the swap unit systemd generated from the old fstab.
        systemctl daemon-reload || true
    fi

    if [[ -n $(swap_active) ]]; then
        echo "!! Swap is still active:" >&2
        swap_active | sed 's/^/     /' >&2
    else
        echo "  No swap is active."
    fi
}

# One field of a KEY="value" line as printed by lsblk -P.
lsblk_col() {
    [[ $2 =~ (^|[[:space:]])$1=\"([^\"]*)\" ]] && printf '%s' "${BASH_REMATCH[2]}"
    return 0
}

# Read-only. Both findings decide whether freed blocks can go back to the
# host: dm-crypt in the guest makes every block look like random data, so the
# host cannot recognise zeroed ones, and a virtual disk that does not accept
# discard never hears about freed blocks at all. A disk on VirtualBox's NVMe
# controller never accepts it: the emulation (DevNVMe.cpp) tells the guest it
# supports no optional NVM commands, and Dataset Management, NVMe's TRIM, is
# one of those. The disk's discard setting on the host does not change that.
storage_report() {
    local src dev line name type disc fstype tran enc=() nodisc=() nvme=() disks=0
    src=$(findmnt -no SOURCE / 2>/dev/null) || true
    dev=${src%%\[*}   # btrfs reports /dev/sda2[/@]
    echo "Storage under /:"
    if [[ ! -b $dev ]]; then
        echo "    '${src:-unknown}' is not a plain block device; encryption and discard were not checked."
        return 0
    fi
    # The filesystem's device and everything it is stacked on, down to the
    # disk. KEY="value" output: in the plain form an empty column disappears
    # and the ones after it shift left.
    while IFS= read -r line; do
        name=$(lsblk_col NAME "$line") type=$(lsblk_col TYPE "$line")
        disc=$(lsblk_col DISC-MAX "$line") fstype=$(lsblk_col FSTYPE "$line")
        tran=$(lsblk_col TRAN "$line")
        if [[ $type == crypt || $fstype == crypto_LUKS ]]; then enc+=("$name"); fi
        if [[ $type == disk ]]; then
            disks=$((disks + 1))
            if [[ $disc == 0 ]]; then
                if [[ $tran == nvme ]]; then nvme+=("$name"); else nodisc+=("$name"); fi
            fi
        fi
    done < <(lsblk -s -P -n -b -o NAME,TYPE,DISC-MAX,FSTYPE,TRAN "$dev" 2>/dev/null)

    if ((${#enc[@]})); then
        echo "    encryption: YES, on ${enc[*]}"
        WARNINGS+=("/ is on an encrypted volume (${enc[*]}). The host sees only random data, so zeroed blocks cannot be reclaimed. This script does not decrypt a root filesystem; see README, 'VM host: disk encryption and TRIM'.")
    else
        echo "    encryption: none ($dev)"
    fi
    if ((disks == 0)); then
        echo "    discard:    could not be checked"
        return 0
    fi
    if ((${#nvme[@]})); then
        echo "    discard:    NOT accepted by ${nvme[*]}: VirtualBox's NVMe controller has no TRIM"
        WARNINGS+=("The virtual disk ${nvme[*]} hangs off VirtualBox's NVMe controller, which does not implement TRIM, so freed space stays allocated in the disk image. Turning discard on for the disk on the host changes nothing; the disk has to move to a SATA controller. See README, 'VM host: disk encryption and TRIM'.")
    fi
    if ((${#nodisc[@]})); then
        echo "    discard:    NOT accepted by ${nodisc[*]}"
        WARNINGS+=("The virtual disk ${nodisc[*]} does not accept discard, so TRIM never reaches the host and freed space stays allocated in the disk image. This is a setting of the VM, changed on the host; see README, 'VM host: disk encryption and TRIM'.")
    fi
    if ((${#nvme[@]} + ${#nodisc[@]} == 0)); then
        echo "    discard:    accepted by the virtual disk"
    fi
}

# Put the .deb Firefox where the snap one was in the dock. Best effort.
fix_dock() {
    local user=${SUDO_USER:-} uid favs new
    [[ -n $user && $user != root ]] || return 0
    uid=$(id -u "$user") || return 0
    [[ -S /run/user/$uid/bus ]] || return 0
    local as_user=(sudo -u "$user" env "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus")
    favs=$("${as_user[@]}" gsettings get org.gnome.shell favorite-apps 2>/dev/null) || return 0
    new=$(sed -e "s/'firefox_firefox\.desktop'/'firefox.desktop'/" \
        -e "s/'snap-store_snap-store\.desktop', //" \
        -e "s/, 'snap-store_snap-store\.desktop'//" <<<"$favs")
    [[ $new == "$favs" ]] || "${as_user[@]}" gsettings set org.gnome.shell favorite-apps "$new" || true
}

# --------------------------------------------------------------------------
# Post-removal checks
# --------------------------------------------------------------------------

# kdump-tools adds crashkernel=... to the kernel command line through
# /etc/default/grub.d/kdump-tools.cfg. Its package scripts run update-grub
# before that file is deleted, so grub.cfg would keep reserving the memory.
drop_crashkernel() {
    rm -f /etc/default/grub.d/kdump-tools.cfg
    if grep -qs 'crashkernel=' /etc/default/grub /etc/default/grub.d/*.cfg; then
        echo "!! crashkernel= is still set by hand in /etc/default/grub or grub.d; edit it out and run update-grub." >&2
        return 0
    fi
    command -v update-grub >/dev/null 2>&1 || return 0
    update-grub
    if grep -qs 'crashkernel=' /boot/grub/grub.cfg; then
        echo "!! /boot/grub/grub.cfg still contains crashkernel=; check /etc/default/grub." >&2
    else
        echo "crashkernel= removed from the boot configuration; the reserved RAM is back after a reboot."
    fi
}

# Removing libpam-sss / libpam-fprintd rewrites /etc/pam.d/common-* through
# pam-auth-update. If those files had local edits it declines to touch them,
# which would leave a reference to a module that no longer exists and break
# sudo and login. Check while we still hold root, and repair if needed.
stale_pam_modules() {
    local mod
    while read -r mod; do
        compgen -G "/usr/lib/*/security/$mod" >/dev/null ||
            compgen -G "/usr/lib/security/$mod" >/dev/null || echo "$mod"
    done < <(grep -hoE '\bpam_[a-z0-9_]+\.so' /etc/pam.d/common-* 2>/dev/null | sort -u)
}

check_pam() {
    [[ -z $(stale_pam_modules) ]] && return 0
    echo "!! /etc/pam.d/common-* still references removed modules; regenerating." >&2
    pam-auth-update --package --force || true
    local stale
    stale=$(stale_pam_modules)
    [[ -z $stale ]] && return 0
    echo "!! STILL BROKEN: $(echo "$stale" | tr '\n' ' ')" >&2
    echo "!! Do NOT close this terminal or log out. Edit /etc/pam.d/common-* and" >&2
    echo "!! delete the lines naming those modules, then test with 'sudo -k true'." >&2
    return 1
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------
main() {
    echo "vm-debloat $(date -Is)  args: ${ORIG_ARGS:-<none>}"

    if ((!DRY_RUN)) && ((EUID == 0)); then
        echo "Refreshing package lists..."
        apt-get update -qq || echo "!! apt-get update failed; continuing with the lists on disk." >&2
    fi

    build_plan
    echo "Groups: ${ACTIVE[*]:-<none>}"

    # Packages are one part of the plan; snaps, snap leftovers and swap are
    # the others, and any of them can be the only thing left to do.
    local have_pkgs=0 have_swap=0
    if ((${#REMOVE[@]})); then have_pkgs=1; fi
    if ((${#SWAP_ACTIVE[@]} + ${#SWAP_FSTAB[@]})); then have_swap=1; fi

    # One apt transaction: "pkg-" means remove, bare names mean install.
    local apt_args=(install --purge --auto-remove --no-install-recommends) p r
    local will_remove=() will_install=() collateral=() problems=()

    if ((have_pkgs)); then
        apt_args+=("${INSTALL[@]}")
        for p in "${REMOVE[@]}"; do apt_args+=("$p-"); done

        # ---- simulate and vet ---------------------------------------------
        echo "Simulating..."
        local sim
        if ! sim=$(apt-get -s "${apt_args[@]}" 2>&1); then
            echo "$sim" | tail -n 20 >&2
            echo "!! apt could not resolve the plan; nothing was changed." >&2
            exit 1
        fi

        mapfile -t will_remove < <(echo "$sim" | awk '$1 == "Remv" || $1 == "Purg" {print $2}' | sed 's/:.*//' | sort -u)
        mapfile -t will_install < <(echo "$sim" | awk '$1 == "Inst" {print $2}' | sort -u)

        for p in "${PROTECTED[@]}"; do
            for r in "${will_remove[@]}"; do
                [[ $p == "$r" ]] && problems+=("$p (protected)")
            done
        done
        # Anything you installed by hand that this script did not name explicitly.
        local named=" ${REMOVE[*]} "
        for r in "${will_remove[@]}"; do
            if grep -qxF -- "$r" "$MANUAL_FILE" && [[ $named != *" $r "* ]]; then
                problems+=("$r (manually installed)")
            fi
        done
        if ((${#problems[@]})); then
            echo "!! Refusing to continue. The plan would also remove:" >&2
            printf '     %s\n' "${problems[@]}" >&2
            echo "   Nothing was changed. Try --skip on the group responsible." >&2
            exit 1
        fi

        mapfile -t collateral < <(comm -23 <(printf '%s\n' "${will_remove[@]}") <(printf '%s\n' "${REMOVE[@]}"))

        # ---- show the plan ------------------------------------------------
        echo
        echo "Packages requested (${#REMOVE[@]}):"
        printf '%s\n' "${REMOVE[@]}" | wrap
        echo
        echo "No longer needed once those are gone (${#collateral[@]}):"
        printf '%s\n' "${collateral[@]}" | wrap
        if ((${#will_install[@]})); then
            echo
            echo "Installed in exchange (${#will_install[@]}): ${will_install[*]}"
        fi
        echo
        echo "Packages: ${#will_remove[@]}, about $(printf '%s\n' "${will_remove[@]}" | size_mb) MB of installed size."
    fi

    if ((${#SNAPS[@]})); then
        local snap_mb
        snap_mb=$(du -sm /var/lib/snapd/snaps 2>/dev/null | cut -f1) || true
        echo
        echo "Snaps (${#SNAPS[@]}, about ${snap_mb:-?} MB of images, plus ~/snap):"
        printf '%s\n' "${SNAPS[@]}" | wrap
        if ((FIREFOX_SWAP)); then
            echo "    Firefox: profile copied to ~/.mozilla, then reinstalled as a .deb from"
            echo "    packages.mozilla.org (adds that APT source; --no-firefox to skip)."
        elif printf '%s\n' "${SNAPS[@]}" | grep -qx firefox; then
            echo "    Firefox: removed and NOT replaced; profile copied to ~/.mozilla."
        fi
    elif ((${#SNAP_LEFT[@]})); then
        echo
        echo "Snaps: snapd is already gone. Left to do:"
        for p in "${SNAP_LEFT[@]}"; do
            if [[ $p == pin ]]; then
                echo "    pin snapd in $SNAPD_PIN so nothing can reinstall it"
            else
                echo "    delete $p"
            fi
        done
    fi

    if ((have_swap)); then
        echo
        show_swap_plan
    fi

    if group_enabled crash && ((have_pkgs)); then
        local reserved
        reserved=$(cat /sys/kernel/kexec_crash_size 2>/dev/null || echo 0)
        if ((reserved > 0)); then
            echo
            echo "kdump: $((reserved / 1048576)) MB of RAM is reserved by crashkernel=; released at the next reboot."
        fi
    fi

    echo
    storage_report

    if ((${#WARNINGS[@]})); then
        echo
        printf '%s\n' "${WARNINGS[@]}" | sed 's/^/WARNING: /' | fold -s -w 78
    fi

    if ((!have_pkgs && !have_swap && ${#SNAPS[@]} == 0 && ${#SNAP_LEFT[@]} == 0)); then
        echo
        echo "Nothing to do: none of the selected packages, snaps or swap areas are present."
        exit 0
    fi

    if ((DRY_RUN)); then
        echo
        echo "Dry run: nothing was changed."
        exit 0
    fi

    # ---- apply ------------------------------------------------------------
    if ((EUID != 0)); then
        echo
        echo "Run with sudo to apply (or use --dry-run)." >&2
        exit 1
    fi

    if ((!ASSUME_YES)); then
        echo
        local answer=''
        read -r -p "Proceed? [y/N] " answer || true
        echo "$answer"   # so the answer shows up in the log too
        [[ ${answer:-} == [yY]* ]] || { echo "Aborted; nothing was changed."; exit 0; }
    fi

    if ((have_pkgs)); then
        {
            echo "# vm-debloat $(date -Is)  groups: ${ACTIVE[*]}"
            echo "# To restore the packages: sudo apt install \$(grep -v '^#' '$REMOVED_LOG')"
            ((${#SNAPS[@]})) && echo "# Snaps removed: ${SNAPS[*]}"
            printf '%s\n' "${will_remove[@]}"
        } >"$REMOVED_LOG"

        # Fetch everything first, so a network problem cannot interrupt the
        # run half-way through.
        echo
        echo "== Downloading"
        apt-get -y -d "${apt_args[@]}"
    fi

    if ((${#SNAPS[@]})); then
        echo
        echo "== Firefox profile"
        copy_firefox_profiles
        if ((FIREFOX_SWAP)); then
            echo
            echo "== Installing Firefox from packages.mozilla.org"
            if ! install_mozilla_firefox; then
                echo "!! Firefox could not be installed from Mozilla's repository." >&2
                echo "!! No snap or package has been removed. Fix the problem and re-run," >&2
                echo "!! or re-run with --no-firefox to go without a browser." >&2
                exit 1
            fi
        fi
        echo
        echo "== Removing snaps"
        remove_all_snaps
    fi

    if ((have_pkgs)); then
        echo
        echo "== Removing packages"
        DEBIAN_FRONTEND=noninteractive apt-get -y "${apt_args[@]}"
    fi

    if ((have_swap)); then
        echo
        echo "== Removing swap"
        remove_swap
    fi

    echo
    echo "== Finishing"
    if group_enabled snaps && { ((${#SNAPS[@]} + ${#SNAP_LEFT[@]})) || is_installed snapd; }; then
        finish_snap_removal
        if ((FIREFOX_SWAP)); then fix_dock; fi
    fi
    if group_enabled crash && ((have_pkgs)); then drop_crashkernel; fi
    check_pam || exit 1

    echo
    if ((have_pkgs)); then
        echo "Done. Reboot when convenient: the initramfs and boot configuration changed."
        echo "To restore the packages: sudo apt install \$(grep -v '^#' '$REMOVED_LOG')"
    else
        echo "Done."
    fi
}

STAMP=$(date +%Y%m%d-%H%M%S)
if ((DRY_RUN)); then
    LOG=$SCRIPT_DIR/vm-debloat-$STAMP-dryrun.log
else
    LOG=$SCRIPT_DIR/vm-debloat-$STAMP.log
    REMOVED_LOG=$SCRIPT_DIR/vm-debloat-$STAMP-removed.log
fi

if ! : >"$LOG" 2>/dev/null; then
    echo "Cannot write a log in $SCRIPT_DIR; move the script to a writable folder." >&2
    LOG=''
    exit 1
fi

main 2>&1 | tee -a "$LOG"
