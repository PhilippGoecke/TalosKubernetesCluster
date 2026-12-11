#!/usr/bin/env bash
# Deploy OpenProject on Kubernetes using the official Helm chart.
set -euo pipefail

NAMESPACE="${NAMESPACE:-openproject}"
RELEASE="${RELEASE:-openproject}"
HOSTNAME_FQDN="${HOSTNAME_FQDN:-openproject.example.com}"
STORAGE_CLASS="${STORAGE_CLASS:-}"
HTTPS="${HTTPS:-true}"
INGRESS_CLASS="${INGRESS_CLASS:-nginx}"

for cmd in kubectl helm; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "Error: $cmd is required" >&2; exit 1; }
done

kubectl cluster-info >/dev/null || { echo "Error: cannot reach cluster" >&2; exit 1; }

echo "Adding Helm repo..."
helm repo add openproject https://charts.openproject.org >/dev/null 2>&1 || true
helm repo update

echo "Creating namespace ${NAMESPACE}..."
kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

ARGS=(
  --namespace "${NAMESPACE}"
  --set ingress.enabled=true
  --set ingress.ingressClassName="${INGRESS_CLASS}"
  --set ingress.host="${HOSTNAME_FQDN}"
  --set openproject.host="${HOSTNAME_FQDN}"
  --set openproject.https="${HTTPS}"
  --set persistence.enabled=true
)
if [[ "${HTTPS}" == "true" ]]; then
  ARGS+=(--set ingress.tls.enabled=true)
fi
if [[ -n "${STORAGE_CLASS}" ]]; then
  ARGS+=(--set persistence.storageClassName="${STORAGE_CLASS}")
fi

echo "Installing OpenProject..."
helm upgrade --install "${RELEASE}" openproject/openproject "${ARGS[@]}" --wait --timeout 15m

echo "Pod status:"
kubectl -n "${NAMESPACE}" get pods

SCHEME="http"; [[ "${HTTPS}" == "true" ]] && SCHEME="https"
echo "OpenProject deployed: ${SCHEME}://${HOSTNAME_FQDN}"
echo "Default login: admin / admin (change immediately)"
echo "Without ingress: kubectl -n ${NAMESPACE} port-forward svc/${RELEASE} 8080:8080"
