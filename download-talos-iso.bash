#!/usr/bin/env bash
set -Eeuo pipefail

TALOS_VERSION="${TALOS_VERSION:-v1.14.7}"
TALOS_SCHEMATIC_ID="${TALOS_SCHEMATIC_ID:-}"
STATE_DIRECTORY="${STATE_DIRECTORY:-${PWD}/downloads}"

readonly ISO_PATH="${STATE_DIRECTORY}/talos-${TALOS_VERSION}-amd64-uefi.iso"
readonly ISO_PATH_NO_UEFI="${STATE_DIRECTORY}/talos-${TALOS_VERSION}-amd64.iso"

log() {
  printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*" >&2
}

die() {
  log "ERROR: $*"
  exit 1
}

download_iso() {
  local schematic_id iso_url iso_url_no_uefi
  local iso_tmp

  mkdir -p "${STATE_DIRECTORY}"
  schematic_id="${TALOS_SCHEMATIC_ID}"
  if [[ -z "${schematic_id}" ]] && [[ ! -s "${ISO_PATH}" || ! -s "${ISO_PATH_NO_UEFI}" ]]; then
    log "Creating Image Factory schematic with iscsi-tools and util-linux-tools"
    schematic_id=$(curl --fail --silent --show-error --retry 3 \
      --request POST \
      --header 'Content-Type: application/json' \
      --data '{"customization":{"systemExtensions":{"officialExtensions":["siderolabs/iscsi-tools","siderolabs/util-linux-tools"]}}}' \
      https://factory.talos.dev/schematics | jq --raw-output '.id')
    [[ -n "${schematic_id}" && "${schematic_id}" != "null" ]] || die "Image Factory did not return a schematic ID"
  fi

  if [[ ! -s "${ISO_PATH}" ]]; then
    iso_url="${TALOS_ISO_URL:-https://factory.talos.dev/image/${schematic_id}/${TALOS_VERSION}/metal-amd64-secureboot.iso}"
    log "Downloading custom Talos UEFI ISO: ${iso_url}"
    iso_tmp="${ISO_PATH}.part"
    curl --fail --location --retry 3 --output "${iso_tmp}" "${iso_url}"
    sha256sum "${iso_tmp}"
    mv "${iso_tmp}" "${ISO_PATH}"
  else
    log "Using existing custom Talos UEFI ISO: ${ISO_PATH}"
  fi

  if [[ ! -s "${ISO_PATH_NO_UEFI}" ]]; then
    iso_url_no_uefi="${TALOS_ISO_URL_NO_UEFI:-https://factory.talos.dev/image/${schematic_id}/${TALOS_VERSION}/metal-amd64.iso}"
    log "Downloading custom Talos non-UEFI ISO: ${iso_url_no_uefi}"
    iso_tmp="${ISO_PATH_NO_UEFI}.part"
    curl --fail --location --retry 3 --output "${iso_tmp}" "${iso_url_no_uefi}"
    sha256sum "${iso_tmp}"
    mv "${iso_tmp}" "${ISO_PATH_NO_UEFI}"
  else
    log "Using existing custom Talos non-UEFI ISO: ${ISO_PATH_NO_UEFI}"
  fi
}

download_iso
