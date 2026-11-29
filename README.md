# vm-debloat

`vm-debloat.sh` strips an Ubuntu Desktop VM down to what it is used for: a
GNOME desktop where Claude Code edits code, pushes it to other machines and
drives builds and tests there. It removes support for hardware the VM does not
have, snaps, and desktop extras, and leaves GNOME, networking, SSH, git and the
remote-control tools (VNC/RDP clients, xdotool, xvfb) alone.

Written for Ubuntu 26.04 on VirtualBox. The package lists are specific to that
release; on anything else, start with `--dry-run`.

## Usage

```
./vm-debloat.sh --list        # groups, and what is installed in each
./vm-debloat.sh --dry-run     # the exact plan; no root needed
sudo ./vm-debloat.sh          # apply the default groups (asks first)
```

| Option | Effect |
|---|---|
| `--with GROUP` | add an opt-in group (repeatable) |
| `--skip GROUP` | leave a default group alone (repeatable) |
| `--only GROUP` | run just these groups (repeatable) |
| `--all` | every group, opt-in ones included |
| `--no-firefox` | with `snaps`: do not install Mozilla's Firefox `.deb` |
| `-y`, `--yes` | skip the confirmation prompt |

Close Firefox before a real run, and reboot afterwards.

## Removed by default

About 1.4 GB of packages and 3 GB of snap images on this VM, plus 512 MB of
RAM handed back after the reboot.

| Group | What goes |
|---|---|
| `snaps` | snapd and all snaps (about 3 GB). Firefox is reinstalled as a `.deb`; see below |
| `firmware` | `linux-firmware-*` and CPU microcode (about 850 MB) |
| `crash` | kdump and its reserved RAM, apport, whoopsie, Ubuntu telemetry |
| `kerneltools` | perf, bpftrace, `linux-tools`, sysprof, gdb |
| `printing` | CUPS, HPLIP, printer drivers, scanner backends |
| `bluetooth` | bluez and its helpers |
| `hardware` | ModemManager, fwupd, Thunderbolt, fingerprint, thermald, gamemode, memtest |
| `auth` | SSSD, Active Directory and LDAP login |
| `vpn` | NetworkManager OpenVPN and PPTP plugins, PPP |
| `sharing` | DLNA server, GNOME's RDP server, Windows network discovery |
| `cloud` | cloud-init |
| `a11y` | Orca screen reader, speech synthesis, braille |
| `cjk-ime` | Chinese/Japanese input-method data left behind by the installer |
| `docs` | offline help pages and the first-login wizard |

## Opt-in groups

| Group | Size | Trade-off |
|---|---|---|
| `toolchain` | about 500 MB | gcc, make, dkms, kernel headers. Do not use with Guest Additions installed from the ISO; see below |
| `ibus` | about 146 MB | Input-method framework. Only matters for typing with an input method; see below |
| `apps` | about 45 MB | Calculator, clocks, PDF and image viewers, text editor, disk utility and similar |
| `mdns` | under 1 MB | Avahi. The VM stops announcing itself as `<hostname>.local` |

## Snaps and Firefox

The `snaps` group, in order:

1. Copies the Firefox profile from `~/snap/firefox/common/.mozilla` to
   `~/.mozilla`, where a `.deb` Firefox looks for it.
2. Adds Mozilla's own APT repository (`packages.mozilla.org`), after checking
   the signing key's fingerprint, and installs Firefox from it. If this fails
   the script stops with nothing removed.
3. Removes every snap, purges `snapd`, and deletes `~/snap`.
4. Pins `snapd` so no package can pull it back in.

Ubuntu's own `firefox`, `chromium-browser` and `thunderbird` packages are stubs
that install the snap. With the pin in place they can no longer be installed.

If Firefox opens with an empty profile, the old one is listed in
`about:profiles`.

Files this group adds:

| File | Purpose |
|---|---|
| `/etc/apt/sources.list.d/mozilla.sources` | Mozilla's repository |
| `/etc/apt/keyrings/packages.mozilla.org.asc` | its signing key |
| `/etc/apt/preferences.d/mozilla` | prefers Mozilla's Firefox over Ubuntu's stub |
| `/etc/apt/apt.conf.d/52unattended-upgrades-mozilla` | lets automatic updates cover Firefox |
| `/etc/apt/preferences.d/no-snapd.pref` | blocks snapd; delete it to allow snapd again |

## kdump

kdump reserves memory at boot for a crash kernel: 512 MB here, out of 4 GB.
The `crash` group purges it, takes `crashkernel=` out of the GRUB configuration,
and checks that `/boot/grub/grub.cfg` no longer contains it. The memory comes
back at the next reboot.

## Guest Additions and the `toolchain` group

The `devsrc` shared folders run on Guest Additions 7.2.20 installed from the
VirtualBox ISO. That installation compiles its own `vboxguest` and `vboxsf`
modules on every kernel update, which is the only reason this VM needs a
compiler and kernel headers.

The kernel also ships its own versions of both modules, and they are what
Ubuntu's `virtualbox-guest-utils` package relies on. Compared with Oracle's:

- The basics are the same, and the mount options in `/etc/fstab` here
  (`uid`, `gid`, `nofail`) work with either.
- Oracle's `vboxsf` has caching and tuning options (`cache`, `dcachettl`,
  `inodettl`, `dirbuf`, `maxiopages`) that the kernel's lacks, so large source
  trees may be slower. This has not been measured.

The kernel's modules do not mix well with the ISO installation. Its boot script
(`/sbin/rcvboxadd`) expects modules of its own version; when it finds the
kernel's instead, it deletes the `/dev/vboxguest` device nodes and tries to
reload. With shared folders already mounted that reload cannot succeed, which
would leave clipboard, display resize and time sync without a device. This is
from reading the script, not from testing it.

To drop the toolchain, switch to Ubuntu's packaging first:

```
sudo /opt/VBoxGuestAdditions-7.2.20/uninstall.sh
sudo apt install virtualbox-guest-utils virtualbox-guest-x11
sudo reboot
```

Check the shared folders, clipboard and window resize. Then:

```
sudo ./vm-debloat.sh --only toolchain
```

Ubuntu's package is version 7.2.6, older than the 7.2.20 host. To go back,
remove the two packages and reinstall from the ISO (which needs the toolchain).

## IBus

IBus is only involved in typing through an input method, such as composing
Chinese or Japanese. Copy and paste, and the display of UTF-8 text in any
script, do not go through it and are unaffected by `--with ibus`.

Typing with plain keyboard layouts keeps working. The group also removes
`im-config`, which is what sets `QT_IM_MODULE=ibus` and `XMODIFIERS=@im=ibus`
in the session, so log out and back in afterwards. To undo:
`sudo apt install ibus im-config`.

## What is kept on purpose

- **The Ubuntu metapackages.** `ubuntu-desktop-minimal`, `ubuntu-standard` and
  `ubuntu-minimal` stay, so the desktop remains coherent and release upgrades
  work. Their hard dependencies stay with them: ghostscript, wpasupplicant,
  spice-vdagent, yelp and four printer PPD packages, about 50 MB in all.
- **General-purpose tools.** `jq`, `python3-requests`, `python3-pexpect`,
  `python3-psutil` and `python3-pil` are only installed as dependencies of
  packages being removed. The script marks them as manually installed.
- **`libpam-pwquality`**, so the password-quality policy does not change when
  SSSD goes.
- **`cpp`**, which the login screen's X utilities depend on.
- **The previous kernel**, as a boot fallback. apt removes it on its own at
  the next kernel update.

## Safeguards

- The whole transaction is simulated first. The script refuses to continue if
  the plan would remove a protected package (desktop, network, SSH, boot chain,
  running kernel) or anything installed by hand that it did not name.
- All downloads happen before anything is removed.
- The kernel metapackage is swapped in the same apt transaction that removes
  the firmware, so the kernel keeps receiving updates.
- After removal it checks that `/etc/pam.d/common-*` does not reference a
  module that no longer exists, which would break sudo and login, and
  regenerates the files if it does.

## Logs and undo

Every run writes its log into the folder the script is in:

| File | Contents |
|---|---|
| `vm-debloat-<timestamp>.log` | full transcript of a real run |
| `vm-debloat-<timestamp>-removed.log` | the packages that run removed, one per line |
| `vm-debloat-<timestamp>-dryrun.log` | transcript of a dry run |

To put the packages back:

```
sudo apt install $(grep -v '^#' vm-debloat-<timestamp>-removed.log)
```

To allow snaps again, delete `/etc/apt/preferences.d/no-snapd.pref` and run
`sudo apt install snapd`. Removed snaps and their data are not restored.

## License

MIT. See `LICENSE`; the same text is at the top of `vm-debloat.sh`.
