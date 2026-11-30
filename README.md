# vm-debloat

`vm-debloat.sh` strips an Ubuntu Desktop VM down to what it is used for: a
GNOME desktop where Claude Code edits code, pushes it to other machines and
drives builds and tests there. It removes support for hardware the VM does not
have, snaps, swap, and desktop extras, and leaves GNOME, networking, SSH, git
and the remote-control tools (VNC/RDP clients, xdotool, xvfb) alone.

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

About 1.4 GB of packages, 3 GB of snap images and a 4 GB swap file on this VM,
plus 512 MB of RAM handed back after the reboot.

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
| `swap` | every swap area: `/swap.img` (4 GB) and its line in `/etc/fstab`; see below |

Every run also reports whether `/` is encrypted and whether the virtual disk
accepts TRIM; see [Disk encryption and TRIM](#disk-encryption-and-trim).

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

## Swap

A VM that runs short of memory should be given more RAM by the host. Swap
inside the guest only moves the shortage onto the virtual disk, and a swap file
is 4 GB of the disk image that the host can never get back.

The `swap` group, in order:

1. Checks that what is currently swapped out fits into available RAM. If it
   does not, it stops there and changes nothing.
2. Runs `swapoff` on every active swap area and deletes the ones that are
   files. A swap partition is turned off and otherwise left alone.
3. Copies `/etc/fstab` to `/etc/fstab.vm-debloat-<timestamp>`, then removes the
   swap lines from it, so nothing is switched back on at boot.

It takes effect immediately; no reboot is needed. To get a swap file back:

```
sudo fallocate -l 4G /swap.img && sudo chmod 600 /swap.img && sudo mkswap /swap.img
echo '/swap.img none swap sw 0 0' | sudo tee -a /etc/fstab
sudo swapon -a
```

## Disk encryption and TRIM

Space freed inside the guest only shrinks the disk image if the host hears
about it. Two things prevent that, and every run checks for both under `/`:

- **Encryption in the guest.** With LUKS, every block the host sees is random
  data. Zeroed blocks are not zero on the host, so the image cannot be
  compacted. Encrypt on the host instead if the data needs it.
- **A virtual disk that does not accept discard.** Then `fstrim` has nothing
  to talk to and freed blocks stay allocated in the image. Either discard is
  off for the disk, or the disk hangs off VirtualBox's NVMe controller, which
  cannot do it at all; see below.

The check is read-only. If `/` is encrypted the script says so and stops
there: decrypting a root filesystem rewrites the whole partition and then
needs `/etc/crypttab`, the initramfs and the boot configuration changed to
match, and an interruption loses the disk. For a VM, reinstalling without
encryption is the simple route. The alternative is to snapshot the VM and run
`cryptsetup reencrypt --decrypt` from a live ISO. An Ubuntu install with
TPM-backed encryption boots from a kernel snap and cannot be converted.

VirtualBox leaves discard off by default, and this VM was found that way
(`lsblk -D` shows `0B` for the disk). `vm-enable-trim.sh` turns it on. It runs
on the **host**, as the user who owns the VM (not with sudo), with the VM shut
down:

```
./vm-enable-trim.sh --dry-run "$HOME/VirtualBox VMs/<vm>"   # status and plan only
./vm-enable-trim.sh "$HOME/VirtualBox VMs/<vm>"             # asks, then enables
```

It finds the VM registered in that folder, lists each attached disk image with
its format and current setting, and after confirmation runs this for each one,
then reads the settings back:

```
VBoxManage storageattach <uuid> --storagectl "<controller>" --port <n> --device <n> \
    --nonrotational on --discard on
```

- Only VDI images are changed, because the VirtualBox manual limits discard to
  that format. Other images are listed with the reason and left alone.
- Disks on an NVMe controller are listed and left alone too, because the
  setting does nothing there; see the next section.
- It refuses while the VM is running or has a saved state.
- A copy of a VM folder is not accepted in place of the registered original,
  even though both carry the same UUID.
- VirtualBox documents the setting but it is not widely used. Copy the image
  first if there is no backup.

The script has been tested against a stand-in for `VBoxManage` that follows
the output formats in VirtualBox's source, not against a real host. Start with
`--dry-run`.

### The NVMe controller has no TRIM

VirtualBox's NVMe emulation does not implement TRIM. In its reply to Identify
Controller it sets the optional-command field (ONCS) to zero, and the only I/O
commands it handles are Flush, Read and Write; the Dataset Management command
that carries TRIM in NVMe is not among them, and the namespace code carries a
`@todo ... implement discarding`. This is in
`src/VBox/Devices/Storage/DevNVMe.cpp`, open source since VirtualBox 7.2.0
(the file was in the extension pack before). The SATA (AHCI) emulation and the
SCSI ones ask the medium for the discard feature and advertise TRIM or UNMAP
when it is on; the NVMe one never asks.

The result is a VM where the host says `discard on` for the disk and the guest
says the opposite at the same time:

```
$ cat /sys/class/nvme/nvme0/model
ORCL-VBOX-NVME-VER12
$ lsblk -D /dev/nvme0n1
NAME    DISC-ALN DISC-GRAN DISC-MAX DISC-ZERO
nvme0n1        0        0B       0B         0
```

The guest kernel sets `DISC-MAX` from the ONCS bit, so `0B` here is the
controller, not a guest setting. Both scripts recognise the case:
`vm-debloat.sh` names the NVMe controller in its warning, and
`vm-enable-trim.sh` lists the disk as `never on an NVMe controller` and does
not touch it.

The fix is to attach the disk to a SATA controller instead, on the host, with
the VM shut down. The controller names below are the defaults; `--dry-run`
prints the real ones.

```
VBoxManage storagectl <vm> --name SATA --add sata --portcount 1   # if the VM has no SATA controller
VBoxManage storageattach <vm> --storagectl NVMe --port 0 --device 0 --medium none
VBoxManage storageattach <vm> --storagectl SATA --port 0 --device 0 --type hdd \
    --medium "<path to the .vdi>" --nonrotational on --discard on
```

Ubuntu mounts `/` and the EFI partition by UUID, so the disk turning from
`nvme0n1` into `sda` does not matter to the guest. The boot entry in the VM's
EFI variable store does name the NVMe path, though; if the VM does not boot
afterwards, start the "UEFI VirtualBox Hard Disk" entry from the firmware's
boot menu once and Ubuntu's shim takes it from there. This move has not been
tested here; take a snapshot first.

Back in the guest:

```
lsblk -D             # DISC-GRAN and DISC-MAX are no longer 0B
sudo fstrim -av      # hand back everything that is already free
```

After that Ubuntu's weekly `fstrim.timer`, enabled by default, keeps doing it.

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
- Swap is only turned off if what is swapped out fits into available RAM, and
  `/etc/fstab` is copied before it is edited.
- A run that was interrupted can be repeated: it picks up whatever is left,
  including the snapd pin and `~/snap`.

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
