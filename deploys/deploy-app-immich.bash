#!/bin/bash

# Exit immediately if a command exits with a non-zero status
set -e

# Configuration Variables
NAMESPACE="immich"
RELEASE_NAME="immich"
CHART_NAME="oci://ghcr.io/immich-app/immich-charts/immich"
VALUES_FILE="values.yaml"

# 1. Check if kubectl is installed
if ! command -v kubectl &> /dev/null; then
    echo "❌ Error: kubectl is not installed. Please install it before running this script."
    exit 1
fi

# 2. Check if helm is installed
if ! command -v helm &> /dev/null; then
    echo "❌ Error: Helm is not installed. Please install it before running this script."
    exit 1
fi

# 3. Create Namespace if it doesn't exist
echo "🚀 Creating namespace '${NAMESPACE}'..."
kubectl create namespace ${NAMESPACE} --dry-run=client -o yaml | kubectl apply -f -

# 4. Create the persistent volume claim required by the Immich chart
PVC_NAME="immich-data"
echo "💾 Creating persistent volume claim '${PVC_NAME}'..."
cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: ${PVC_NAME}
  namespace: ${NAMESPACE}
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 100Gi
EOF

# 5. Install Immich using Helm with custom configurations
echo "⚡ Deploying Immich to Kubernetes via Helm..."
helm upgrade --install ${RELEASE_NAME} ${CHART_NAME} \
  --namespace ${NAMESPACE} \
  --set immich.persistence.library.existingClaim="${PVC_NAME}" \
  --set env.DB_HOSTNAME=immich-postgresql-rw \
  --set env.DB_USERNAME=immich \
  --set env.DB_DATABASE_NAME=immich \
  --set env.DB_PASSWORD.valueFrom.secretKeyRef.name=immich-postgres-user \
  --set env.DB_PASSWORD.valueFrom.secretKeyRef.key=password \
  --set env.jwtSecret="$(openssl rand -base64 24)"

echo "========================================================="
echo "🎉 Immich deployment initiated successfully!"
echo "========================================================="
echo "📌 Namespace: ${NAMESPACE}"
echo "📈 Track deployment status using:"
echo "   kubectl get pods -n ${NAMESPACE} -w"
echo "========================================================="
