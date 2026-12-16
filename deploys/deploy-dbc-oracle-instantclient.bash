#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="oracle"
APP_NAME="oracle-db"
APP_USER="dbuser"
APP_PASSWORD="dbpassword"
DB_PORT="1521"
DB_SERVICE="${DB_SERVICE:-ORCLPDB1}"
IMAGE="container-registry.oracle.com/database/instantclient:latest"
CLIENT_POD="sqlplus-client"

# Ensure namespace exists
kubectl get namespace "$NAMESPACE" >/dev/null 2>&1 || kubectl create namespace "$NAMESPACE"

# Remove any previous client pod
kubectl -n "$NAMESPACE" delete pod "$CLIENT_POD" --ignore-not-found

# Deploy the instant client pod
kubectl -n "$NAMESPACE" run "$CLIENT_POD" \
  --image="$IMAGE" \
  --restart=Never \
  --command -- sleep infinity

kubectl -n "$NAMESPACE" wait --for=condition=Ready pod/"$CLIENT_POD" --timeout=300s

# Connect with sqlplus -L (single logon attempt)
kubectl -n "$NAMESPACE" exec -it "$CLIENT_POD" -- \
  sqlplus -L "${APP_USER}/${APP_PASSWORD}@//${APP_NAME}.${NAMESPACE}.svc.cluster.local:${DB_PORT}/${DB_SERVICE}"
