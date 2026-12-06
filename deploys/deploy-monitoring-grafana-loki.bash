#!/usr/bin/env bash
# Deploy Grafana Loki (with Promtail and Grafana) on a Kubernetes cluster using Helm.
set -euo pipefail

NAMESPACE="${NAMESPACE:-monitoring}"
RELEASE_LOKI="${RELEASE_LOKI:-loki}"
RELEASE_GRAFANA="${RELEASE_GRAFANA:-grafana}"
LOKI_CHART_VERSION="${LOKI_CHART_VERSION:-}"
STORAGE_CLASS="${STORAGE_CLASS:-}"
PERSISTENCE_SIZE="${PERSISTENCE_SIZE:-10Gi}"

log() { echo -e "\033[1;32m[INFO]\033[0m $*"; }
err() { echo -e "\033[1;31m[ERROR]\033[0m $*" >&2; exit 1; }

command -v kubectl >/dev/null 2>&1 || err "kubectl is not installed"
command -v helm >/dev/null 2>&1 || err "helm is not installed"
kubectl cluster-info >/dev/null 2>&1 || err "Cannot connect to Kubernetes cluster"

log "Adding Grafana Helm repo..."
helm repo add grafana https://grafana.github.io/helm-charts >/dev/null 2>&1 || true
helm repo update

log "Creating namespace '${NAMESPACE}'..."
kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

VALUES_FILE="$(mktemp)"
trap 'rm -f "${VALUES_FILE}"' EXIT

cat > "${VALUES_FILE}" <<EOF
deploymentMode: SingleBinary
loki:
  auth_enabled: false
  commonConfig:
    replication_factor: 1
  storage:
    type: filesystem
  schemaConfig:
    configs:
      - from: "2024-04-01"
        store: tsdb
        object_store: filesystem
        schema: v13
        index:
          prefix: loki_index_
          period: 24h
singleBinary:
  replicas: 1
  persistence:
    enabled: true
    size: ${PERSISTENCE_SIZE}
EOF

if [ -n "${STORAGE_CLASS}" ]; then
  echo "    storageClass: ${STORAGE_CLASS}" >> "${VALUES_FILE}"
fi

cat >> "${VALUES_FILE}" <<EOF
backend:
  replicas: 0
read:
  replicas: 0
write:
  replicas: 0
chunksCache:
  enabled: false
resultsCache:
  enabled: false
lokiCanary:
  enabled: false
test:
  enabled: false
gateway:
  enabled: false
EOF

log "Installing Loki..."
helm upgrade --install "${RELEASE_LOKI}" grafana/loki \
  --namespace "${NAMESPACE}" \
  ${LOKI_CHART_VERSION:+--version "${LOKI_CHART_VERSION}"} \
  -f "${VALUES_FILE}" \
  --wait --timeout 10m

LOKI_URL="http://${RELEASE_LOKI}.${NAMESPACE}.svc.cluster.local:3100"

log "Installing Promtail..."
helm upgrade --install promtail grafana/promtail \
  --namespace "${NAMESPACE}" \
  --set "config.clients[0].url=${LOKI_URL}/loki/api/v1/push" \
  --wait --timeout 5m

log "Installing Grafana..."
helm upgrade --install "${RELEASE_GRAFANA}" grafana/grafana \
  --namespace "${NAMESPACE}" \
  --set "datasources.datasources\.yaml.apiVersion=1" \
  --set "datasources.datasources\.yaml.datasources[0].name=Loki" \
  --set "datasources.datasources\.yaml.datasources[0].type=loki" \
  --set "datasources.datasources\.yaml.datasources[0].url=${LOKI_URL}" \
  --set "datasources.datasources\.yaml.datasources[0].access=proxy" \
  --set "datasources.datasources\.yaml.datasources[0].isDefault=true" \
  --wait --timeout 5m

log "Deployment complete. Pods:"
kubectl get pods -n "${NAMESPACE}"

GRAFANA_PASSWORD="$(kubectl get secret -n "${NAMESPACE}" "${RELEASE_GRAFANA}" \
  -o jsonpath='{.data.admin-password}' | base64 --decode)"

cat <<EOF

Access Grafana:
  kubectl port-forward -n ${NAMESPACE} svc/${RELEASE_GRAFANA} 3000:80
  URL:      http://localhost:3000
  User:     admin
  Password: ${GRAFANA_PASSWORD}

Loki endpoint (in-cluster): ${LOKI_URL}
EOF
