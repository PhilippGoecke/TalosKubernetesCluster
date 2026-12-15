#!/usr/bin/env bash
set -euo pipefail

# Configuration variables
APP_NAME="myrailsapp"
NAMESPACE="rails"
APP_PORT="3000"
DOMAIN="example.com"          # Replace with your actual domain
EMAIL="admin@example.com"     # Required for Let's Encrypt TLS certificates
CADDY_IMAGE="caddy:2-alpine"

echo "Deploying Caddy reverse proxy for ${APP_NAME} in namespace '${NAMESPACE}'..."

# Ensure namespace exists
kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1 || kubectl create namespace "${NAMESPACE}"

# Apply Kubernetes manifests
cat <<EOF | kubectl apply -n "${NAMESPACE}" -f -
apiVersion: v1
kind: ConfigMap
metadata:
  name: caddy-config
  labels:
    app: caddy-${APP_NAME}
data:
  Caddyfile: |
    {
      email ${EMAIL}
    }

    ${DOMAIN} {
      reverse_proxy ${APP_NAME}.${NAMESPACE}.svc.cluster.local:${APP_PORT}
    }
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: caddy-data-pvc
  labels:
    app: caddy-${APP_NAME}
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 1Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: caddy-${APP_NAME}
  labels:
    app: caddy-${APP_NAME}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: caddy-${APP_NAME}
  template:
    metadata:
      labels:
        app: caddy-${APP_NAME}
    spec:
      containers:
        - name: caddy
          image: ${CADDY_IMAGE}
          ports:
            - name: http
              containerPort: 80
            - name: https
              containerPort: 443
          volumeMounts:
            - name: caddy-config
              mountPath: /etc/caddy/Caddyfile
              subPath: Caddyfile
            - name: caddy-data
              mountPath: /data
      volumes:
        - name: caddy-config
          configMap:
            name: caddy-config
        - name: caddy-data
          persistentVolumeClaim:
            claimName: caddy-data-pvc
---
apiVersion: v1
kind: Service
metadata:
  name: caddy-${APP_NAME}
  labels:
    app: caddy-${APP_NAME}
spec:
  type: LoadBalancer
  selector:
    app: caddy-${APP_NAME}
  ports:
    - name: http
      port: 80
      targetPort: 80
    - name: https
      port: 443
      targetPort: 443
EOF

echo "Waiting for Caddy rollout to complete..."
kubectl rollout status deployment/caddy-${APP_NAME} -n "${NAMESPACE}"

echo "Deployment complete. Check external IP with:"
echo "kubectl get svc caddy-${APP_NAME} -n ${NAMESPACE}"
