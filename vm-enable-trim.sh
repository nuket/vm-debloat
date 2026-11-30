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
# vm-enable-trim.sh - run on the VirtualBox HOST, as the user who owns the VM
# (not with sudo: VirtualBox keeps a separate list of VMs for every user).
#
# Given a VM's folder it finds the VM that is registered there, shows whether
# each of its disks passes TRIM (discard) through to the image file, and after
# confirmation turns that on. See README.md, 'VM host: disk encryption and TRIM'.
#
# The VM and its disks are read from "VBoxManage showvminfo --machinereadable".
# The key names used below are the ones VBoxManageInfo.cpp prints. It avoids
# bash 4 features so that a macOS host can run it, but has only been run with
# bash 5.

set -euo pipefail
export LC_ALL=C

VBOX=${VBOXMANAGE:-VBoxManage}
DRY_RUN=0 ASSUME_YES=0 TARGET=''

usage() {
    cat <<EOF
Usage: ./vm-enable-trim.sh [options] <VM folder | .vbox file>

Run on the VirtualBox host, as the user who owns the VM, with the VM shut down.
Shows the TRIM (discard) setting of every disk of the VM kept in that folder
and, after asking, turns it on.

Options:
  -n, --dry-run   show the status and the plan, change nothing
  -y, --yes       do not ask for confirmation
  -h, --help      this text

Set VBOXMANAGE=/path/to/VBoxManage if it is not in PATH.
EOF
}

die() { echo "!! $*" >&2; exit 1; }

while (($#)); do
    case $1 in
        -n|--dry-run) DRY_RUN=1 ;;
        -y|--yes)     ASSUME_YES=1 ;;
        -h|--help)    usage; exit 0 ;;
        --)           shift; break ;;
        -*)           echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
        *)            [[ -z $TARGET ]] || { echo "Only one VM folder at a time." >&2; exit 2; }
                      TARGET=$1 ;;
    esac
    shift
done
if (($#)); then
    [[ -z $TARGET && $# -eq 1 ]] || { echo "Only one VM folder at a time." >&2; exit 2; }
    TARGET=$1
fi
[[ -n $TARGET ]] || { usage >&2; exit 2; }

command -v "$VBOX" >/dev/null 2>&1 ||
    die "$VBOX not found. This script runs on the VirtualBox host, not inside the VM."

TARGET_DIR='' TARGET_FILE=''
if [[ -d $TARGET ]]; then
    TARGET_DIR=$(cd -- "$TARGET" && pwd -P)
elif [[ -f $TARGET ]]; then
    TARGET_DIR=$(cd -- "$(dirname -- "$TARGET")" && pwd -P)
    TARGET_FILE=$TARGET_DIR/$(basename -- "$TARGET")
else
    die "'$TARGET' is neither a folder nor a file."
fi

# --------------------------------------------------------------------------
# Reading VBoxManage
# --------------------------------------------------------------------------

# Machine-readable values have a backslash in front of every " and \.
unescape() {
    local s=$1
    s=${s//\\\\/$'\001'}
    s=${s//\\\"/\"}
    s=${s//$'\001'/\\}
    printf '%s' "$s"
}

# The registered VM whose .vbox file is in TARGET_DIR. Asking VirtualBox,
# rather than reading the .vbox file, means a copied VM folder is never
# mistaken for the original it shares a UUID with.
VM_UUID=''
find_vm() {
    local vms line name uuid cfg dir matches=0 known='' re='^"(.*)" \{([0-9a-fA-F-]+)\}$'
    vms=$("$VBOX" list vms </dev/null) || die "'$VBOX list vms' failed."
    while IFS= read -r line; do
        line=${line%$'\r'}
        [[ $line =~ $re ]] || continue
        name=${BASH_REMATCH[1]} uuid=${BASH_REMATCH[2]}
        cfg=$("$VBOX" showvminfo "$uuid" --machinereadable </dev/null 2>/dev/null |
            tr -d '\r' | sed -n 's/^CfgFile="\(.*\)"$/\1/p') || continue
        [[ -n $cfg ]] || continue
        cfg=$(unescape "$cfg")
        dir=$(cd -- "$(dirname -- "$cfg")" 2>/dev/null && pwd -P) || dir=$(dirname -- "$cfg")
        known+="    $name: $dir"$'\n'
        [[ $dir == "$TARGET_DIR" ]] || continue
        if [[ -n $TARGET_FILE && $dir/$(basename -- "$cfg") != "$TARGET_FILE" ]]; then continue; fi
        matches=$((matches + 1))
        VM_UUID=$uuid
    done <<<"$vms"

    if ((matches > 1)); then
        die "More than one registered VM keeps its .vbox file in $TARGET_DIR; pass the .vbox file instead of the folder."
    fi
    ((matches == 1)) && return 0

    echo "!! No VM registered with VirtualBox for user $(id -un) lives in $TARGET_DIR" >&2
    if ((EUID == 0)); then
        echo "!! This is running as root. VirtualBox keeps a separate list of VMs for every" >&2
        echo "!! user: run it without sudo, as the user who owns the VM." >&2
    fi
    if compgen -G "$TARGET_DIR/*.vbox" >/dev/null; then
        echo "!! There is a .vbox file in that folder, but it is not the registered one. If this" >&2
        echo "!! is a copy of a VM, point the script at the original's folder." >&2
    else
        echo "!! There is no .vbox file in that folder." >&2
    fi
    if [[ -n $known ]]; then
        echo "   Registered VMs and their folders:" >&2
        printf '%s' "$known" >&2
    fi
    exit 1
}

MR_KEYS=() MR_VALS=()
mr() { # value of a key, or nothing
    local i
    for ((i = 0; i < ${#MR_KEYS[@]}; i++)); do
        if [[ ${MR_KEYS[i]} == "$1" ]]; then printf '%s' "${MR_VALS[i]}"; return 0; fi
    done
    return 0
}
mr_has() {
    local i
    for ((i = 0; i < ${#MR_KEYS[@]}; i++)); do
        if [[ ${MR_KEYS[i]} == "$1" ]]; then return 0; fi
    done
    return 1
}

load_vm() { # fills MR_KEYS / MR_VALS from showvminfo
    local info line re_quoted='^"([^"]*)"="(.*)"$' re_bare='^([^="]+)="(.*)"$' re_plain='^([^="]+)=(.*)$'
    info=$("$VBOX" showvminfo "$VM_UUID" --machinereadable </dev/null) ||
        die "'$VBOX showvminfo $VM_UUID' failed."
    MR_KEYS=() MR_VALS=()
    while IFS= read -r line; do
        line=${line%$'\r'}
        if [[ $line =~ $re_quoted || $line =~ $re_bare ]]; then
            MR_KEYS+=("${BASH_REMATCH[1]}")
            MR_VALS+=("$(unescape "${BASH_REMATCH[2]}")")
        elif [[ $line =~ $re_plain ]]; then
            MR_KEYS+=("${BASH_REMATCH[1]}")
            MR_VALS+=("${BASH_REMATCH[2]}")
        fi
    done <<<"$info"
}

medium_field() { # $1 = output of showmediuminfo, $2 = label
    awk -v l="$2:" 'index($0, l) == 1 { sub(/^[^:]*:[ \t]*/, ""); sub(/\r$/, ""); print; exit }' <<<"$1"
}

# One entry per attached hard disk image. PLAN is "enable", "on" (nothing to
# do) or "skip"; NOTE says why. CTYPE is the controller type as showvminfo
# prints it: IntelAhci, NVMe, VirtioSCSI, LsiLogic, ...
D_CTL=() D_CTYPE=() D_PORT=() D_DEV=() D_PATH=() D_DISCARD=() D_NONROT=() D_DESC=() D_PLAN=() D_NOTE=()

collect_disks() {
    local n=0 i ctl ctype key rest port dev path uuid minfo fmt variant cap size parent
    local discard nonrot desc plan note re='^([0-9]+)-([0-9]+)$'
    D_CTL=() D_CTYPE=() D_PORT=() D_DEV=() D_PATH=() D_DISCARD=() D_NONROT=() D_DESC=() D_PLAN=() D_NOTE=()

    while mr_has "storagecontrollername$n"; do
        ctl=$(mr "storagecontrollername$n")
        ctype=$(mr "storagecontrollertype$n")
        n=$((n + 1))
        [[ $ctype == I82078 ]] && continue   # the floppy controller
        for ((i = 0; i < ${#MR_KEYS[@]}; i++)); do
            # "<controller>-<port>-<device>" = path of the image, or "none" /
            # "emptydrive" for a slot with nothing in it.
            key=${MR_KEYS[i]}
            [[ $key == "$ctl-"* ]] || continue
            rest=${key#"$ctl-"}
            [[ $rest =~ $re ]] || continue
            port=${BASH_REMATCH[1]} dev=${BASH_REMATCH[2]}
            path=${MR_VALS[i]}
            [[ $path == none || $path == emptydrive ]] && continue
            # Only DVD drives get these two keys.
            mr_has "$ctl-IsEjected-$port-$dev" && continue
            mr_has "$ctl-tempeject-$port-$dev" && continue
            uuid=$(mr "$ctl-ImageUUID-$port-$dev")
            [[ -n $uuid ]] || continue
            minfo=$("$VBOX" showmediuminfo disk "$uuid" </dev/null 2>/dev/null) || continue

            fmt=$(medium_field "$minfo" "Storage format")
            variant=$(medium_field "$minfo" "Format variant")
            cap=$(medium_field "$minfo" "Capacity")
            size=$(medium_field "$minfo" "Size on disk")
            parent=$(medium_field "$minfo" "Parent UUID")
            # If the labels are not in English, go by the file name.
            [[ -n $fmt ]] || fmt=${path##*.}
            fmt=$(printf '%s' "$fmt" | tr '[:lower:]' '[:upper:]')
            desc=$fmt
            [[ -n $variant ]] && desc+=" ($variant)"
            [[ -n $cap ]] && desc+=", $cap"
            [[ -n $size ]] && desc+=", $size on disk"

            discard=$(mr "$ctl-discard-$port-$dev")
            nonrot=$(mr "$ctl-nonrotational-$port-$dev")
            note=''
            if [[ $ctype == NVMe ]]; then
                # The NVMe emulation (DevNVMe.cpp) advertises no optional NVM
                # commands, and Dataset Management is one, so the guest never
                # sees TRIM on it. The discard setting is stored but unused.
                plan=skip
                note="VirtualBox's NVMe controller does not implement TRIM, whatever this setting says. Move the disk to a SATA controller; see README, 'VM host: disk encryption and TRIM'."
            elif [[ $fmt != VDI ]]; then
                plan=skip
                note="VirtualBox only passes TRIM through for VDI images. Convert it with 'VBoxManage clonemedium --format VDI' and attach the copy."
            elif [[ $discard == on && $nonrot == on ]]; then
                plan=on
            else
                plan=enable
            fi
            if [[ $plan != skip && -n $parent && $parent != base ]]; then
                note="This is the differencing image of a snapshot. Only it can shrink; the images the snapshot is made of never change."
            fi

            D_CTL+=("$ctl") D_CTYPE+=("$ctype") D_PORT+=("$port") D_DEV+=("$dev") D_PATH+=("$path")
            D_DISCARD+=("${discard:-unknown}") D_NONROT+=("${nonrot:-unknown}")
            D_DESC+=("$desc") D_PLAN+=("$plan") D_NOTE+=("$note")
        done
    done
}

show_disks() {
    local i trim
    for ((i = 0; i < ${#D_CTL[@]}; i++)); do
        if [[ ${D_CTYPE[i]} == NVMe ]]; then trim="never on an NVMe controller"
        elif [[ ${D_DISCARD[i]} == on ]]; then trim=ON; else trim=off; fi
        echo "  ${D_CTL[i]}, port ${D_PORT[i]}, device ${D_DEV[i]}"
        echo "      image:   ${D_PATH[i]}"
        echo "      format:  ${D_DESC[i]}"
        echo "      TRIM:    $trim  (discard ${D_DISCARD[i]}, nonrotational ${D_NONROT[i]})"
        case ${D_PLAN[i]} in
            enable) echo "      plan:    turn on" ;;
            on)     echo "      plan:    nothing to do" ;;
            skip)   echo "      plan:    left alone" ;;
        esac
        if [[ -n ${D_NOTE[i]} ]]; then
            printf '%s\n' "${D_NOTE[i]}" | fold -s -w 66 |
                sed -e '1s/^/      note:    /' -e '2,$s/^/               /'
        fi
    done
}

count_plan() { # number of disks whose plan is $1
    local i c=0
    for ((i = 0; i < ${#D_PLAN[@]}; i++)); do
        if [[ ${D_PLAN[i]} == "$1" ]]; then c=$((c + 1)); fi
    done
    echo "$c"
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------
find_vm
load_vm
collect_disks

STATE=$(mr VMState)
echo "VM:      $(mr name)  {$VM_UUID}"
echo "Config:  $(mr CfgFile)"
echo "State:   ${STATE:-unknown}"
echo
if ((${#D_CTL[@]} == 0)); then
    echo "This VM has no hard disk images attached."
    exit 0
fi
echo "Disks:"
show_disks

TODO=$(count_plan enable)
if ((TODO == 0)); then
    echo
    if (($(count_plan skip))); then
        echo "Nothing to do: no disk can have TRIM turned on that does not have it already."
    else
        echo "Nothing to do: TRIM is on for every disk."
    fi
    exit 0
fi

echo
echo "To turn it on, this runs:"
for ((i = 0; i < ${#D_CTL[@]}; i++)); do
    [[ ${D_PLAN[i]} == enable ]] || continue
    echo "    $VBOX storageattach $VM_UUID --storagectl \"${D_CTL[i]}\" --port ${D_PORT[i]} --device ${D_DEV[i]} --nonrotational on --discard on"
done

# VirtualBox only lets storage settings change while the VM is off.
if [[ $STATE != poweroff && $STATE != aborted ]]; then
    echo
    if [[ $STATE == *saved* ]]; then
        echo "The VM has a saved state ($STATE). Start it and shut it down properly, then run this again."
    else
        echo "The VM is not powered off ($STATE). Shut it down, then run this again."
    fi
    ((DRY_RUN)) && exit 0
    exit 1
fi

if ((DRY_RUN)); then
    echo
    echo "Dry run: nothing was changed."
    exit 0
fi

echo
echo "VirtualBox documents this setting, but it is not widely used. If you have no"
echo "backup, copy the image files first and keep the copy until the VM has trimmed"
echo "and rebooted cleanly."
if ((!ASSUME_YES)); then
    echo
    answer=''
    read -r -p "Turn TRIM on for $TODO disk(s)? [y/N] " answer || true
    [[ ${answer:-} == [yY]* ]] || { echo "Aborted; nothing was changed."; exit 0; }
fi

echo
FAILED=0
for ((i = 0; i < ${#D_CTL[@]}; i++)); do
    [[ ${D_PLAN[i]} == enable ]] || continue
    if "$VBOX" storageattach "$VM_UUID" --storagectl "${D_CTL[i]}" \
        --port "${D_PORT[i]}" --device "${D_DEV[i]}" --nonrotational on --discard on </dev/null; then
        echo "  ${D_CTL[i]}, port ${D_PORT[i]}, device ${D_DEV[i]}: done"
    else
        echo "!! ${D_CTL[i]}, port ${D_PORT[i]}, device ${D_DEV[i]}: VBoxManage storageattach failed." >&2
        FAILED=1
    fi
done

# Read the settings back rather than trusting the exit codes.
load_vm
collect_disks
echo
echo "Disks now:"
show_disks
if (($(count_plan enable))); then
    echo
    echo "!! TRIM is still off on $(count_plan enable) disk(s); see above." >&2
    exit 1
fi
((FAILED)) && exit 1

echo
echo "Done. Start the VM, then in a Linux guest:"
echo "    lsblk -D           DISC-GRAN and DISC-MAX are no longer 0B"
echo "    sudo fstrim -av    hands back everything that is already free"
echo
echo "In a Windows guest, in PowerShell run as administrator:"
echo "    fsutil behavior query DisableDeleteNotify"
echo "                       0 means Windows sends TRIM, which is the default"
echo "    Get-PhysicalDisk | Select-Object FriendlyName, MediaType"
echo "                       the disk is now listed as SSD"
echo "    Optimize-Volume -DriveLetter C -ReTrim -Verbose"
echo "                       hands back everything that is already free; repeat"
echo "                       for every other drive letter"
