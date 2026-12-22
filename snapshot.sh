#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
VM_DIR="${IOT_VM_DIR:-$SCRIPT_DIR/iot-ubuntu-cloud-vm}"
USB_MOUNT="${IOT_USB_MOUNT:-$(findmnt -no TARGET --target "$SCRIPT_DIR" 2>/dev/null || df -P "$SCRIPT_DIR" | awk 'NR==2 {print $6}')}"
DISK="$VM_DIR/ubuntu-disk.qcow2"
BASE_IMAGE="$VM_DIR/ubuntu-24.04-server-cloudimg-amd64.img"
PUBKEY="${IOT_SSH_PUBLIC_KEY:-$HOME/.ssh/id_ed25519.pub}"

usage() {
  cat <<'EOF'
Usage:
  ./snapshot.sh list
  ./snapshot.sh create <name>
  ./snapshot.sh restore <name>
  ./snapshot.sh delete <name>
  ./snapshot.sh factory-reset

Examples:
  ./snapshot.sh create before-eval      # Save current VM state as a snapshot
  ./snapshot.sh restore before-eval     # Instantly revert to a saved snapshot
  ./snapshot.sh factory-reset           # Rebuild a brand-new clean 80G disk from the cached base Ubuntu image
EOF
}

require_stopped() {
  if pgrep -f "qemu-system-x86_64.*$DISK" >/dev/null 2>&1; then
    echo "Error: VM is still running. Shut it down cleanly first (in VM: sudo poweroff)." >&2
    exit 1
  fi
}

rebuild_seed_iso() {
  local ssh_key=""
  if [[ -f "$VM_DIR/seed/user-data" ]]; then
    ssh_key="$(awk -F'"' '/ssh-(ed25519|rsa)|ecdsa-/{print $2; exit}' "$VM_DIR/seed/user-data" || true)"
  fi
  if [[ -z "$ssh_key" && -s "$PUBKEY" ]]; then
    ssh_key="$(head -n 1 "$PUBKEY")"
  fi
  if [[ "$ssh_key" != ssh-* && "$ssh_key" != ecdsa-* ]]; then
    echo "Error: Could not find a valid SSH public key in $VM_DIR/seed/user-data or $PUBKEY" >&2
    exit 1
  fi

  local seed_tool=""
  if command -v cloud-localds >/dev/null 2>&1; then
    seed_tool=cloud-localds
  elif command -v genisoimage >/dev/null 2>&1; then
    seed_tool=genisoimage
  else
    echo "Error: Install cloud-image-utils or genisoimage to rebuild seed.iso." >&2
    exit 1
  fi

  mkdir -p "$VM_DIR/seed"
  printf 'instance-id: iot-usb-%s\nlocal-hostname: iot-host\n' "$(date +%Y%m%d%H%M%S)" > "$VM_DIR/seed/meta-data"
  {
    printf '#cloud-config\nhostname: iot-host\nmanage_etc_hosts: true\nssh_pwauth: false\ndisable_root: true\nusers:\n'
    printf '  - name: iot\n    groups: [sudo]\n    shell: /bin/bash\n    sudo: "ALL=(ALL) NOPASSWD:ALL"\n    lock_passwd: true\n    ssh_authorized_keys:\n'
    printf '      - "%s"\n' "$ssh_key"
    cat <<'EOF'
package_update: true
packages:
  - git
  - curl
  - wget
  - fish
  - gnupg
  - lsb-release
  - ca-certificates
  - python3-venv
  - python3-pip
  - python3-pytest
  - jq
  - qemu-guest-agent
  - virtualbox
  - virtualbox-dkms
runcmd:
  - - bash
    - -lc
    - |
      set -euo pipefail
      wget -qO- https://apt.releases.hashicorp.com/gpg | gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
      echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" > /etc/apt/sources.list.d/hashicorp.list
      apt-get update
      DEBIAN_FRONTEND=noninteractive apt-get install -y vagrant
      usermod -aG vboxusers iot || true
      FISH_PATH="$(command -v fish)"
      test -x "$FISH_PATH"
      usermod -s "$FISH_PATH" iot
EOF
  } > "$VM_DIR/seed/user-data"

  if [[ "$seed_tool" == cloud-localds ]]; then
    cloud-localds "$VM_DIR/seed.iso" "$VM_DIR/seed/user-data" "$VM_DIR/seed/meta-data"
  else
    genisoimage -quiet -output "$VM_DIR/seed.iso" -volid cidata -joliet -rock -graft-points \
      "user-data=$VM_DIR/seed/user-data" "meta-data=$VM_DIR/seed/meta-data"
  fi
}

command -v qemu-img >/dev/null 2>&1 || { echo 'qemu-img not installed' >&2; exit 1; }
mountpoint -q "$USB_MOUNT" || { echo "USB not mounted: $USB_MOUNT" >&2; exit 1; }
[[ -d "$VM_DIR" ]] || { echo "VM directory missing: $VM_DIR" >&2; exit 1; }

cmd="${1:-}"
name="${2:-}"

case "$cmd" in
  list)
    [[ -f "$DISK" ]] || { echo "Disk image missing: $DISK" >&2; exit 1; }
    out="$(qemu-img snapshot -U -l "$DISK")"
    if [[ -z "$out" ]]; then
      echo 'No snapshots found.'
    else
      printf '%s\n' "$out"
    fi
    ;;
  create)
    [[ -n "$name" ]] || { usage >&2; exit 1; }
    [[ -f "$DISK" ]] || { echo "Disk image missing: $DISK" >&2; exit 1; }
    require_stopped
    qemu-img snapshot -c "$name" "$DISK"
    echo "Created snapshot '$name'."
    qemu-img snapshot -l "$DISK"
    ;;
  restore)
    [[ -n "$name" ]] || { usage >&2; exit 1; }
    [[ -f "$DISK" ]] || { echo "Disk image missing: $DISK" >&2; exit 1; }
    require_stopped
    qemu-img snapshot -a "$name" "$DISK"
    echo "Restored VM disk to snapshot '$name'."
    ;;
  delete)
    [[ -n "$name" ]] || { usage >&2; exit 1; }
    [[ -f "$DISK" ]] || { echo "Disk image missing: $DISK" >&2; exit 1; }
    require_stopped
    qemu-img snapshot -d "$name" "$DISK"
    echo "Deleted snapshot '$name'."
    ;;
  factory-reset)
    [[ -f "$BASE_IMAGE" ]] || { echo "Cached base image missing: $BASE_IMAGE" >&2; exit 1; }
    require_stopped
    echo "WARNING: This will ERASE all data and snapshots in $DISK"
    echo "and reset the VM to a brand-new clean Ubuntu 24.04 state (with Vagrant + VirtualBox via cloud-init)."
    read -r -p "Type RESET to confirm: " confirm
    [[ "$confirm" == "RESET" ]] || { echo "Aborted." >&2; exit 1; }

    tmp_disk="$DISK.new"
    rm -f "$tmp_disk"
    trap 'rm -f "$tmp_disk"' ERR
    qemu-img convert -f qcow2 -O qcow2 "$BASE_IMAGE" "$tmp_disk"
    qemu-img resize -f qcow2 "$tmp_disk" 80G
    qemu-img snapshot -c fresh "$tmp_disk"
    rebuild_seed_iso
    mv -f "$tmp_disk" "$DISK"
    trap - ERR

    echo "Factory reset complete! Initial snapshot 'fresh' created."
    echo "Next: start VM with 'bash start-iot-usb-vm.sh', wait for 'cloud-init status --wait',"
    echo "then poweroff and run './snapshot.sh create clean' for instant clean restores."
    ;;
  *)
    usage >&2
    exit 1
    ;;
esac
