#!/usr/bin/env bash
# Upgrade a Talos node to a given (newer) Talos version.
# Usage: ./upgrade-talos-node.bash <node-ip> <target-version> [--preserve] [--stage]
# Example: TALOSCONFIG=./config/talosconfig bash upgrade-talos-node.bash 192.168.177.230 v1.14.7

set -euo pipefail

NODE="${1:-}"
TARGET="${2:-}"
shift 2 || true

TALOSCONFIG="${TALOSCONFIG:-$HOME/.talos/config}"
if [[ ! -f "$TALOSCONFIG" ]]; then
  echo "Talos config not found: $TALOSCONFIG" >&2
  exit 1
fi

EXTRA_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --preserve) EXTRA_ARGS+=("--preserve") ;;
    --stage)    EXTRA_ARGS+=("--stage") ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

if [[ -z "$NODE" || -z "$TARGET" ]]; then
  echo "Usage: $0 <node-ip> <target-version> [--preserve] [--stage]" >&2
  exit 1
fi

command -v talosctl >/dev/null || { echo "talosctl not found" >&2; exit 1; }
command -v kubectl >/dev/null || { echo "kubectl not found" >&2; exit 1; }

[[ "$TARGET" == v* ]] || TARGET="v${TARGET}"

get_version() {
  talosctl -n "$NODE" -e "$NODE" version 2>/dev/null \
    | awk '/Server:/{s=1} s && /Tag:/{print $2; exit}'
}

CURRENT=$(get_version)

if [[ -z "$CURRENT" ]]; then
  echo "Unable to determine current version of $NODE" >&2
  exit 1
fi

echo "Node: $NODE | Current: $CURRENT | Target: $TARGET"

if [[ "$CURRENT" == "$TARGET" ]]; then
  echo "Node already at target version."
  exit 0
fi

# Ensure target is newer
HIGHEST=$(printf '%s\n%s\n' "$CURRENT" "$TARGET" | sort -V | tail -n1)
if [[ "$HIGHEST" != "$TARGET" ]]; then
  echo "Target $TARGET is not newer than current $CURRENT" >&2
  exit 1
fi

# Reuse the factory schematic ID from the configured metal-installer image.
CURRENT_IMAGE=$(talosctl -n "$NODE" -e "$NODE" get machineconfig -o yaml 2>/dev/null \
  | awk '/^ *image: .*metal-installer\//{print $2; exit}' || true)
if [[ "$CURRENT_IMAGE" =~ /metal-installer/([^:]+): ]]; then
  SCHEMATIC_ID="${BASH_REMATCH[1]}"
else
  echo "Unable to determine factory schematic ID from machine config installer image; using the default schematic ID" >&2
  # https://docs.siderolabs.com/talos/v1.14/learn-more/image-factory
  SCHEMATIC_ID="376567988ad370138ad8b2698212367b8edcb69b5fd68c80be1f2ec7d603b4ba"
fi
IMAGE="factory.talos.dev/metal-installer/${SCHEMATIC_ID}:${TARGET}"

# Mark the node unschedulable before upgrading it.
NODE_NAME=$(kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{range .status.addresses[?(@.type=="InternalIP")]}{.address}{"\n"}{end}{end}' \
  | awk -v ip="$NODE" '$2 == ip {print $1; exit}')
if [[ -z "$NODE_NAME" ]]; then
  echo "Unable to find a Kubernetes node name for IP $NODE" >&2
  exit 1
fi

# Mark the node unschedulable before upgrading it.
echo "Cordoning node: $NODE"
kubectl cordon "$NODE_NAME"
# Evict the node's workloads before upgrading it.
echo "Draining node: $NODE"
kubectl drain "$NODE_NAME" --ignore-daemonsets --delete-emptydir-data

echo "Upgrading using image: $IMAGE"

talosctl -n "$NODE" -e "$NODE" upgrade --image "$IMAGE" --wait ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}

echo "Waiting for node health..."
talosctl -n "$NODE" -e "$NODE" health --wait-timeout 10m || true

NEW=$(get_version)
echo "Node $NODE is now running: $NEW"

if [[ "$NEW" != "$TARGET" ]]; then
  echo "Warning: version does not match target (may be staged)." >&2
  exit 1
fi

echo "Upgrade completed successfully."

# Uncordon the node after upgrade
echo "Uncordoning node: $NODE_NAME"
kubectl uncordon "$NODE_NAME"
