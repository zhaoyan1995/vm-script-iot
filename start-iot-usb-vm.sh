#!/usr/bin/env bash
set -Eeuo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
VM_DIR="${IOT_VM_DIR:-$SCRIPT_DIR/iot-ubuntu-cloud-vm}"
USB_MOUNT="${IOT_USB_MOUNT:-$(findmnt -no TARGET --target "$SCRIPT_DIR" 2>/dev/null || df -P "$SCRIPT_DIR" | awk 'NR==2 {print $6}')}"
DISK="$VM_DIR/ubuntu-disk.qcow2"
SEED="$VM_DIR/seed.iso"
RAM_MB="${IOT_VM_RAM_MB:-$(cat "$VM_DIR/ram-mb" 2>/dev/null || echo 10240)}"
CPUS="${IOT_VM_CPUS:-$(cat "$VM_DIR/cpus" 2>/dev/null || echo 8)}"
SSH_PORT="${IOT_SSH_PORT:-$(cat "$VM_DIR/ssh-port" 2>/dev/null || echo 2229)}"
command -v qemu-system-x86_64 >/dev/null || { echo 'QEMU missing' >&2; exit 1; }
mountpoint -q "$USB_MOUNT" || { echo 'USB not mounted' >&2; exit 1; }
[[ -f "$DISK" && -f "$SEED" ]] || { echo 'VM files missing' >&2; exit 1; }
[[ -r /dev/kvm && -w /dev/kvm ]] || { echo 'KVM access denied' >&2; exit 1; }
[[ "$RAM_MB" =~ ^[0-9]+$ && "$CPUS" =~ ^[0-9]+$ && "$SSH_PORT" =~ ^[0-9]+$ ]] || { echo 'Invalid VM parameters' >&2; exit 1; }
if command -v ss >/dev/null && ss -ltn | grep -Eq "[:.]${SSH_PORT}[[:space:]]"; then
  echo "SSH forwarding port $SSH_PORT is already in use" >&2; exit 1
fi
echo "Starting KVM VM: $CPUS vCPU, $RAM_MB MiB RAM. SSH: ssh -p $SSH_PORT iot@127.0.0.1"
echo 'Wait for cloud-init on first boot. Shutdown inside VM: sudo poweroff'
exec qemu-system-x86_64 \
  -name iot-usb-cloud -machine q35,accel=kvm -cpu host \
  -smp "$CPUS" -m "$RAM_MB" \
  -drive "file=$DISK,format=qcow2,if=virtio" \
  -drive "file=$SEED,format=raw,media=cdrom,readonly=on" \
  -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:$SSH_PORT-:22" \
  -device virtio-net-pci,netdev=net0 \
  -nographic -serial mon:stdio
