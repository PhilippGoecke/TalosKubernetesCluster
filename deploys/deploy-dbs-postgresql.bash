#!/usr/bin/env bash
set -euo pipefail

# Configuration variables
NAMESPACE="postgresql"
APP_NAME="postgresdb"
DB_NAME="mydb"
DB_USER="myuser"
DB_PASSWORD="mypassword"
POSTGRES_IMAGE="docker.io/postgres:18-trixie"

kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

echo "Deploying PostgreSQL ($APP_NAME) to namespace '$NAMESPACE'..."

kubectl apply -n "$NAMESPACE" -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: ${APP_NAME}-secret
type: Opaque
stringData:
  POSTGRES_DB: "${DB_NAME}"
  POSTGRES_USER: "${DB_USER}"
  POSTGRES_PASSWORD: "${DB_PASSWORD}"
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${APP_NAME}
  labels:
    app: ${APP_NAME}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: ${APP_NAME}
  template:
    metadata:
      labels:
        app: ${APP_NAME}
    spec:
      initContainers:
        - name: clear-pgdata
          image: ${POSTGRES_IMAGE}
          command:
            - sh
            - -c
            - find /var/lib/postgresql -mindepth 1 -delete
          volumeMounts:
            - name: pgdata
              mountPath: /var/lib/postgresql
      containers:
        - name: postgres
          image: ${POSTGRES_IMAGE}
          ports:
            - containerPort: 5432
          envFrom:
            - secretRef:
                name: ${APP_NAME}-secret
          volumeMounts:
            - name: pgdata
              mountPath: /var/lib/postgresql
          readinessProbe:
            exec:
              command: ["pg_isready", "-U", "${DB_USER}", "-d", "${DB_NAME}"]
            initialDelaySeconds: 5
            periodSeconds: 5
      volumes:
        - name: pgdata
          emptyDir: {}
---
apiVersion: v1
kind: Service
metadata:
  name: ${APP_NAME}-clusterip
spec:
  selector:
    app: ${APP_NAME}
  ports:
    - protocol: TCP
      port: 5432
      targetPort: 5432
  type: ClusterIP
---
apiVersion: v1
kind: Service
metadata:
  name: ${APP_NAME}-nodeport
spec:
  selector:
    app: ${APP_NAME}
  ports:
    - protocol: TCP
      port: 5432
      targetPort: 5432
      nodePort: 32345
  type: NodePort
EOF

echo "Waiting for pod to become ready..."
kubectl rollout status deployment/"$APP_NAME" -n "$NAMESPACE" --timeout=60s

echo ""
echo "Deployment complete!"
echo "Internal DNS: ${APP_NAME}.${NAMESPACE}.svc.cluster.local:5432"
echo "Port-forward locally: kubectl port-forward svc/${APP_NAME} 5432:5432 -n ${NAMESPACE}"
echo "NodePort access: <NodeIP>:32345"
