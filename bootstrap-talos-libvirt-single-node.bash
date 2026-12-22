#!/usr/bin/env bash
# Bootstrap a single-node Talos Kubernetes cluster on a libvirt host.
#
# Prerequisites on the *Linux libvirt host*:
set -Eeuo pipefail

readonly SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly CREATE_SCRIPT="${SCRIPT_DIR}/create-single-node.bash"
readonly DOWNLOAD_TALOS_ISO_SCRIPT="${SCRIPT_DIR}/download-talis-iso.bash"
readonly LIBVIRT_NETWORK="${LIBVIRT_NETWORK:-default}"

CLUSTER_NAME="${CLUSTER_NAME:-singlenode-virtcluster}"
TALOS_VERSION="${TALOS_VERSION:-v1.14.7}"
KUBERNETES_VERSION="${KUBERNETES_VERSION:-v1.36.1}"
NODE_IP="${NODE_IP:-}"
INSTALL_DISK="${INSTALL_DISK:-}"
WAIT_TIMEOUT_SECONDS="${WAIT_TIMEOUT_SECONDS:-600}"
LOCAL_PATH_VERSION="${LOCAL_PATH_VERSION:-}"
VM_MEMORY_MIB="${VM_MEMORY_MIB:-4096}"
VM_VCPUS="${VM_VCPUS:-2}"
VM_DISK_GIB="${VM_DISK_GIB:-20}"
TALOS_ISO_PATH="${TALOS_ISO_PATH:-${SCRIPT_DIR}/downloads/talos-${TALOS_VERSION}-amd64-uefi.iso}"

log() {
  printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*" >&2
}

die() {
  log "ERROR: $*"
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

bootstrap_libvirt() {
  local network_info start_error

  network_info="$(virsh --connect qemu:///system net-info "${LIBVIRT_NETWORK}")" ||
    die "Libvirt network does not exist or is inaccessible: ${LIBVIRT_NETWORK}"

  if ! grep -Eq '^[[:space:]]*Active:[[:space:]]*yes[[:space:]]*$' <<<"${network_info}"; then
    log "Starting libvirt network: ${LIBVIRT_NETWORK}"
    if ! start_error="$(virsh --connect qemu:///system net-start "${LIBVIRT_NETWORK}" 2>&1)"; then
      network_info="$(virsh --connect qemu:///system net-info "${LIBVIRT_NETWORK}" 2>/dev/null || true)"
      if ! grep -Eq '^[[:space:]]*Active:[[:space:]]*yes[[:space:]]*$' <<<"${network_info}"; then
        printf '%s\n' "${start_error}" >&2
        die "Failed to start libvirt network: ${LIBVIRT_NETWORK}"
      fi
    fi
  fi

  virsh --connect qemu:///system net-autostart "${LIBVIRT_NETWORK}" >/dev/null
  log "Libvirt network is ready: ${LIBVIRT_NETWORK}"
}

validate_talos_iso() {
  [[ -f "${TALOS_ISO_PATH}" ]] || die "Talos ISO not found: ${TALOS_ISO_PATH}; set TALOS_ISO_PATH to a bootable Talos ISO"
  [[ -r "${TALOS_ISO_PATH}" ]] || die "Talos ISO is not readable: ${TALOS_ISO_PATH}"
  [[ -s "${TALOS_ISO_PATH}" ]] || die "Talos ISO is empty: ${TALOS_ISO_PATH}"

  TALOS_ISO_PATH="$(cd -- "$(dirname -- "${TALOS_ISO_PATH}")" && pwd)/$(basename -- "${TALOS_ISO_PATH}")"

  # ISO 9660 carries a CD001 identifier in sector 16.  Checking the image
  # itself avoids confusing the user with stale or non-ISO CD-ROM media.
  if command -v dd >/dev/null 2>&1; then
    if ! dd if="${TALOS_ISO_PATH}" bs=2048 skip=16 count=1 status=none 2>/dev/null | grep -aq 'CD001'; then
      die "Talos image is not a readable ISO 9660 CD-ROM image: ${TALOS_ISO_PATH}"
    fi
  elif command -v file >/dev/null 2>&1; then
    if ! file -b "${TALOS_ISO_PATH}" | grep -qi 'ISO 9660'; then
      die "Talos image is not an ISO 9660 CD-ROM image: ${TALOS_ISO_PATH}"
    fi
  fi
}

ensure_virtual_machine() {
  local boot_option="${BOOT_MODE:-auto},menu=on" uefi_loader="${UEFI_LOADER:-}" uefi_vars="${UEFI_VARS:-}" candidate

  if virsh --connect qemu:///system dominfo "${CLUSTER_NAME}" >/dev/null 2>&1; then
    if ! virsh --connect qemu:///system domstate "${CLUSTER_NAME}" | grep -qi '^running$'; then
      log "Starting virtual machine: ${CLUSTER_NAME}"
      virsh --connect qemu:///system start "${CLUSTER_NAME}" >/dev/null
    fi
    return
  fi

  require_command virt-install
  if [[ ! -f "${TALOS_ISO_PATH}" ]]; then
    [[ -f "${DOWNLOAD_TALOS_ISO_SCRIPT}" ]] || die "Talos ISO not found and downloader script is missing: ${DOWNLOAD_TALOS_ISO_SCRIPT}"
    log "Talos ISO not found; downloading with ${DOWNLOAD_TALOS_ISO_SCRIPT}"
    bash "${DOWNLOAD_TALOS_ISO_SCRIPT}"
  fi
  validate_talos_iso

  if [[ -z "${uefi_loader}" ]]; then
    for candidate in \
      /usr/share/OVMF/OVMF_CODE_4M.fd \
      /usr/share/OVMF/OVMF_CODE.fd \
      /usr/share/edk2/ovmf/OVMF_CODE.fd \
      /usr/share/edk2/x64/OVMF_CODE.fd \
      /usr/share/AAVMF/AAVMF_CODE.fd \
      /usr/share/qemu/OVMF_CODE.fd
    do
      if [[ -r "${candidate}" ]]; then
        uefi_loader="${candidate}"
        break
      fi
    done
  fi

  if [[ -n "${uefi_loader}" ]]; then
    if [[ -z "${uefi_vars}" ]]; then
      for candidate in \
        "${uefi_loader%CODE*}VARS_4M.fd" \
        "${uefi_loader%CODE*}VARS.fd" \
        "${uefi_loader%OVMF_CODE*}OVMF_VARS.fd" \
        "${uefi_loader%AAVMF_CODE*}AAVMF_VARS.fd"
      do
        if [[ -r "${candidate}" ]]; then
          uefi_vars="${candidate}"
          break
        fi
      done
    fi
    boot_option="loader=${uefi_loader},menu=on"
    [[ -z "${uefi_vars}" ]] || boot_option="${boot_option%,menu=on},nvram.template=${uefi_vars},menu=on"
    log "Using UEFI firmware: ${uefi_loader}"
  elif [[ "${BOOT_MODE:-auto}" == "uefi" ]]; then
    die "UEFI was requested, but no OVMF/AAVMF firmware was found; install the distro's qemu-efi package or set BOOT_MODE=bios"
  else
    # BIOS is virt-install's default; "bios" is not a valid --boot option.
    boot_option="menu=on"
    log "No UEFI firmware found; using BIOS boot"
  fi

  log "Creating virtual machine ${CLUSTER_NAME} (${VM_VCPUS} vCPUs, ${VM_MEMORY_MIB} MiB RAM, ${VM_DISK_GIB} GiB disk)"
  virt-install \
    --connect qemu:///system \
    --name "${CLUSTER_NAME}" \
    --machine q35 \
    --memory "${VM_MEMORY_MIB}" \
    --vcpus "${VM_VCPUS}" \
    --disk "size=${VM_DISK_GIB},bus=virtio,boot.order=2" \
    --disk "path=${TALOS_ISO_PATH},device=cdrom,boot.order=1" \
    --network "network=${LIBVIRT_NETWORK}" \
    --os-variant generic \
    --boot "${boot_option}" \
    --graphics vnc,listen=127.0.0.1,port=-1 \
    --noautoconsole
}

main() {
  require_command virsh
  require_command grep
  require_command awk
  [[ -f "${CREATE_SCRIPT}" ]] || die "Single-node script not found: ${CREATE_SCRIPT}"

  bootstrap_libvirt
  ensure_virtual_machine

  if [[ -z "${INSTALL_DISK}" ]]; then
    log "INSTALL_DISK is not set; querying block devices for ${CLUSTER_NAME}"
    if block_devices="$(virsh --connect qemu:///system domblklist --details "${CLUSTER_NAME}" 2>&1)"; then
      log "Block devices reported by libvirt:"
      while IFS= read -r line; do
        log "  ${line}"
      done <<<"${block_devices}"
      INSTALL_DISK="$(awk '$2 == "disk" && ($3 ~ /^(vd|sd|hd|xvd)[a-z]+$/ || $3 ~ /^nvme[0-9]+n[0-9]+$/ || $3 ~ /^mmcblk[0-9]+$/) { print "/dev/" $3; exit }' <<<"${block_devices}")"
      if [[ -n "${INSTALL_DISK}" ]]; then
        log "Automatically selected install disk: ${INSTALL_DISK}"
      else
        log "No supported install disk device was found in the libvirt block-device list"
      fi
    else
      log "Could not query libvirt block devices: ${block_devices}"
    fi
  fi

  if [[ -z "${NODE_IP}" ]]; then
    log "NODE_IP is not set; waiting for a DHCP lease for domain ${CLUSTER_NAME}"
    for ((elapsed = 0; elapsed < WAIT_TIMEOUT_SECONDS; elapsed++)); do
      NODE_IP="$(virsh --connect qemu:///system domifaddr "${CLUSTER_NAME}" --source lease 2>/dev/null | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(\/[0-9]+)?$/) { sub(/\/.*/, "", $i); print $i; exit } }' || true)"
      [[ -n "${NODE_IP}" ]] && break
      sleep 1
    done
    [[ -n "${NODE_IP}" ]] || die "Could not determine the node IP from the DHCP lease after ${WAIT_TIMEOUT_SECONDS}s; set NODE_IP to the node's address"
    log "Detected node IP: ${NODE_IP}"
  else
    log "Using configured node IP: ${NODE_IP}"
  fi

  CONTROL_PLANE_VIP="${CONTROL_PLANE_VIP:-${NODE_IP}}"
  log "Control-plane VIP: ${CONTROL_PLANE_VIP}"
  log "Cluster: ${CLUSTER_NAME}; Talos: ${TALOS_VERSION}; Kubernetes: ${KUBERNETES_VERSION}"
  log "Install disk: ${INSTALL_DISK:-automatic}; wait timeout: ${WAIT_TIMEOUT_SECONDS}s"
  if [[ -n "${LOCAL_PATH_VERSION}" ]]; then
    log "Local-path provisioner version: ${LOCAL_PATH_VERSION}"
  else
    log "Local-path provisioner version: not specified"
  fi

  export CLUSTER_NAME TALOS_VERSION KUBERNETES_VERSION NODE_IP
  export CONTROL_PLANE_VIP INSTALL_DISK WAIT_TIMEOUT_SECONDS LOCAL_PATH_VERSION
  log "Starting single-node cluster creation with ${CREATE_SCRIPT}"
  exec bash "${CREATE_SCRIPT}" "$@"
}

main "$@"
