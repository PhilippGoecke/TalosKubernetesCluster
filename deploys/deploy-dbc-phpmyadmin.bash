#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="mariadb"
RELEASE_NAME="mariadb"
DB_ROOT_PASSWORD="ChangeMeRoot123!"
DB_NAME="myapp_db"
DB_USER="myapp_user"
DB_PASSWORD="myapp_password"

PMA_NAME="phpmyadmin"
PMA_IMAGE="phpmyadmin:latest"
PMA_PORT="8080"
DB_HOST="${RELEASE_NAME}.${NAMESPACE}.svc.cluster.local"

kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1 || kubectl create namespace "${NAMESPACE}"

echo "Checking MariaDB service ${RELEASE_NAME}..."
kubectl -n "${NAMESPACE}" get svc "${RELEASE_NAME}" >/dev/null

echo "Deploying phpMyAdmin..."
cat <<EOF | kubectl apply -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${PMA_NAME}
  namespace: ${NAMESPACE}
  labels:
    app: ${PMA_NAME}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: ${PMA_NAME}
  template:
    metadata:
      labels:
        app: ${PMA_NAME}
    spec:
      containers:
        - name: ${PMA_NAME}
          image: ${PMA_IMAGE}
          ports:
            - containerPort: 80
          env:
            - name: PMA_HOST
              value: "${DB_HOST}"
            - name: PMA_PORT
              value: "3306"
          readinessProbe:
            httpGet:
              path: /
              port: 80
            initialDelaySeconds: 5
            periodSeconds: 10
---
apiVersion: v1
kind: Service
metadata:
  name: ${PMA_NAME}
  namespace: ${NAMESPACE}
spec:
  type: NodePort
  selector:
    app: ${PMA_NAME}
  ports:
    - port: 80
      targetPort: 80
      nodePort: 30305
EOF

kubectl -n "${NAMESPACE}" rollout status deployment/"${PMA_NAME}" --timeout=180s

echo
echo "phpMyAdmin deployed. Access it at http://localhost:${PMA_PORT}"
echo "Login: ${DB_USER} / ${DB_PASSWORD} (database: ${DB_NAME})"
echo "Or root / ${DB_ROOT_PASSWORD}"
echo "Press Ctrl+C to stop port-forwarding."
kubectl -n "${NAMESPACE}" port-forward svc/"${PMA_NAME}" "${PMA_PORT}":80
