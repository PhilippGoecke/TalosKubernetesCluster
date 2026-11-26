#!/usr/bin/env bash
#
# Usage:
#   ./install-kubectl-debian.bash
#   KUBERNETES_MINOR_VERSION=v1.37 ./install-kubectl-debian.sh

set -euo pipefail

KUBERNETES_MINOR_VERSION="${KUBERNETES_MINOR_VERSION:-v1.37}"
KEYRING_DIRECTORY="/etc/apt/keyrings"
KEYRING_PATH="${KEYRING_DIRECTORY}/kubernetes-apt-keyring.gpg"
REPOSITORY_FILE="/etc/apt/sources.list.d/kubernetes.list"
REPOSITORY_URL="https://pkgs.k8s.io/core:/stable:/${KUBERNETES_MINOR_VERSION}/deb/"
KEY_URL="${REPOSITORY_URL}Release.key"
KUBERNETES_KEY_FINGERPRINT="${KUBERNETES_KEY_FINGERPRINT:-DE15B14486CD377B9E876E1A234654DA9A296436}"

if [[ ! "${KUBERNETES_MINOR_VERSION}" =~ ^v[0-9]+\.[0-9]+$ ]]; then
  echo "Error: KUBERNETES_MINOR_VERSION must use the format v<major>.<minor> (for example, v1.37)." >&2
  exit 1
fi

echo "Updating the APT package index..."
apt update

echo "Installing repository prerequisites..."
apt install -y apt-transport-https ca-certificates curl gnupg

echo "Installing the Kubernetes repository signing key..."
mkdir -p -m 755 "${KEYRING_DIRECTORY}"
TEMP_KEY_FILE="$(mktemp)"
trap 'rm -f "${TEMP_KEY_FILE}"' EXIT
curl -fsSL "${KEY_URL}" -o "${TEMP_KEY_FILE}"

echo "Verifying the Kubernetes repository signing key..."
if ! gpg --batch --show-keys --with-colons "${TEMP_KEY_FILE}" | grep -q '^fpr:'; then
  echo "Error: the downloaded file is not a valid GPG key." >&2
  exit 1
fi
if [[ -n "${KUBERNETES_KEY_FINGERPRINT:-}" ]]; then
  ACTUAL_FINGERPRINTS="$(gpg --batch --show-keys --with-colons "${TEMP_KEY_FILE}" | awk -F: '/^fpr:/ {print $10}')"
  EXPECTED_FINGERPRINT="$(echo "${KUBERNETES_KEY_FINGERPRINT}" | tr -d ' ' | tr '[:lower:]' '[:upper:]')"
  if ! grep -qx "${EXPECTED_FINGERPRINT}" <<<"${ACTUAL_FINGERPRINTS}"; then
    echo "Error: GPG key fingerprint mismatch." >&2
    echo "Expected: ${EXPECTED_FINGERPRINT}" >&2
    echo "Actual:   ${ACTUAL_FINGERPRINTS}" >&2
    exit 1
  fi
  echo "GPG key fingerprint verified."
else
  echo "Warning: KUBERNETES_KEY_FINGERPRINT not set; only key validity was checked." >&2
fi

gpg --dearmor --batch --yes -o "${KEYRING_PATH}" "${TEMP_KEY_FILE}"
chmod 644 "${KEYRING_PATH}"

echo "Configuring the Kubernetes ${KUBERNETES_MINOR_VERSION} APT repository..."
echo "deb [signed-by=${KEYRING_PATH}] ${REPOSITORY_URL} /" | tee "${REPOSITORY_FILE}" >/dev/null
chmod 644 "${REPOSITORY_FILE}"

echo "Updating the APT package index with the Kubernetes repository..."
apt update

echo "Installing kubectl..."
apt install -y kubectl

echo "kubectl installed successfully: $(kubectl version --client 2>/dev/null || kubectl version --client=true)"
