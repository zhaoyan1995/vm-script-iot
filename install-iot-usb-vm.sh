#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
VM_DIR="${IOT_VM_DIR:-$SCRIPT_DIR/iot-ubuntu-cloud-vm}"
USB_MOUNT="${IOT_USB_MOUNT:-$(findmnt -no TARGET --target "$SCRIPT_DIR" 2>/dev/null || df -P "$SCRIPT_DIR" | awk 'NR==2 {print $6}')}"
PUBKEY="${IOT_SSH_PUBLIC_KEY:-$HOME/.ssh/id_ed25519.pub}"
IMAGE_URL='https://cloud-images.ubuntu.com/releases/noble/release'
IMAGE_NAME='ubuntu-24.04-server-cloudimg-amd64.img'
VM_RAM_MB="${IOT_VM_RAM_MB:-10240}"
VM_CPUS="${IOT_VM_CPUS:-8}"
SSH_PORT="${IOT_SSH_PORT:-2229}"

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || fail "Missing command: $1"; }
for cmd in qemu-img qemu-system-x86_64 curl sha256sum awk df mountpoint ssh-keygen stat findmnt; do need "$cmd"; done
[[ -r /dev/kvm && -w /dev/kvm ]] || fail 'KVM is unavailable to this user. Check /dev/kvm permissions and kvm group.'
mountpoint -q "$USB_MOUNT" || fail "USB not mounted: $USB_MOUNT"
VM_PARENT="$(dirname -- "$VM_DIR")"
[[ -d "$VM_PARENT" && -w "$VM_PARENT" ]] || fail "Target directory is not writable: $VM_PARENT"
[[ ! -e "$VM_DIR" && ! -L "$VM_DIR" ]] || fail "VM directory already exists; refusing to overwrite: $VM_DIR"
[[ -s "$PUBKEY" ]] || fail "SSH public key missing: $PUBKEY"
SSH_KEY="$(head -n 1 "$PUBKEY")"
[[ "$SSH_KEY" == ssh-* || "$SSH_KEY" == ecdsa-* ]] || fail 'Invalid SSH public key.'
[[ "$VM_CPUS" =~ ^[0-9]+$ && "$VM_CPUS" -ge 1 ]] || fail 'Invalid CPU count.'
[[ "$VM_RAM_MB" =~ ^[0-9]+$ && "$VM_RAM_MB" -ge 4096 ]] || fail 'Invalid memory size.'
[[ "$SSH_PORT" =~ ^[0-9]+$ && "$SSH_PORT" -ge 1024 && "$SSH_PORT" -le 65535 ]] || fail 'Invalid SSH port.'

FS_TYPE="$(findmnt -no FSTYPE --target "$USB_MOUNT")"
[[ "$FS_TYPE" != vfat && "$FS_TYPE" != msdos && "$FS_TYPE" != fuseblk ]] || fail "USB filesystem $FS_TYPE may not support large VM files reliably; use ext4 or another suitable filesystem."
FREE_KB="$(df -Pk "$USB_MOUNT" | awk 'NR==2 {print $4}')"
(( FREE_KB >= 45 * 1024 * 1024 )) || fail 'Require at least 45 GiB free on USB before installation.'
HOST_MEM_KB="$(awk '/MemAvailable:/ {print $2}' /proc/meminfo)"
if (( HOST_MEM_KB < (VM_RAM_MB + 2048) * 1024 )); then
  printf 'WARNING: Available host memory (%s MiB) is low for VM_RAM_MB=%s MiB; consider freeing memory or lowering IOT_VM_RAM_MB before starting the VM.\n' "$((HOST_MEM_KB / 1024))" "$VM_RAM_MB" >&2
fi

if command -v cloud-localds >/dev/null 2>&1; then
  SEED_TOOL=cloud-localds
elif command -v genisoimage >/dev/null 2>&1; then
  SEED_TOOL=genisoimage
else
  fail 'Install cloud-image-utils or genisoimage to create the cloud-init seed.'
fi

printf 'USB: %s\nFilesystem: %s\nVM: %s\nRAM: %s MiB\nCPUs: %s\n' "$USB_MOUNT" "$FS_TYPE" "$VM_DIR" "$VM_RAM_MB" "$VM_CPUS"
printf 'This creates a NEW directory and does not format the USB.\n'
mkdir -- "$VM_DIR"
mkdir -- "$VM_DIR/seed"
# An interrupted install leaves its own directory for inspection; never delete user data automatically.
trap 'printf "Installation interrupted. Partial files retained at %s; inspect before retrying.\n" "$VM_DIR" >&2' ERR

curl --fail --location --retry 3 --output "$VM_DIR/$IMAGE_NAME" "$IMAGE_URL/$IMAGE_NAME"
curl --fail --location --retry 3 --output "$VM_DIR/SHA256SUMS" "$IMAGE_URL/SHA256SUMS"
EXPECTED="$(awk -v name="$IMAGE_NAME" '$2 == "*"name || $2 == name {print $1; exit}' "$VM_DIR/SHA256SUMS")"
[[ "$EXPECTED" =~ ^[0-9a-fA-F]{64}$ ]] || fail 'No valid checksum entry found.'
ACTUAL="$(sha256sum "$VM_DIR/$IMAGE_NAME" | awk '{print $1}')"
[[ "${EXPECTED,,}" == "${ACTUAL,,}" ]] || fail 'Ubuntu image checksum mismatch.'
[[ "$(qemu-img info --output=json "$VM_DIR/$IMAGE_NAME" | grep -o '"format": "qcow2"' | head -n 1)" == '"format": "qcow2"' ]] || fail 'Unexpected image format.'
qemu-img convert -f qcow2 -O qcow2 "$VM_DIR/$IMAGE_NAME" "$VM_DIR/ubuntu-disk.qcow2"
qemu-img resize -f qcow2 "$VM_DIR/ubuntu-disk.qcow2" 80G
qemu-img snapshot -c fresh "$VM_DIR/ubuntu-disk.qcow2"

printf 'instance-id: iot-usb-01\nlocal-hostname: iot-host\n' > "$VM_DIR/seed/meta-data"
{
  printf '#cloud-config\nhostname: iot-host\nmanage_etc_hosts: true\nssh_pwauth: false\ndisable_root: true\nusers:\n'
  printf '  - name: iot\n    groups: [sudo]\n    shell: /bin/bash\n    sudo: "ALL=(ALL) NOPASSWD:ALL"\n    lock_passwd: true\n    ssh_authorized_keys:\n'
  printf '      - "%s"\n' "$SSH_KEY"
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
if [[ "$SEED_TOOL" == cloud-localds ]]; then
  cloud-localds "$VM_DIR/seed.iso" "$VM_DIR/seed/user-data" "$VM_DIR/seed/meta-data"
else
  genisoimage -quiet -output "$VM_DIR/seed.iso" -volid cidata -joliet -rock -graft-points \
    "user-data=$VM_DIR/seed/user-data" "meta-data=$VM_DIR/seed/meta-data"
fi
printf '%s\n' "$VM_RAM_MB" > "$VM_DIR/ram-mb"
printf '%s\n' "$VM_CPUS" > "$VM_DIR/cpus"
printf '%s\n' "$SSH_PORT" > "$VM_DIR/ssh-port"
trap - ERR
printf '\nVM installed: %s\nStart with: bash start-iot-usb-vm.sh\n' "$VM_DIR"
