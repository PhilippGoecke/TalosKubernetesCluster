#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="postgresql"
APP_NAME="postgresdb"
DB_NAME="mydb"
DB_USER="myuser"
DB_PASSWORD="mypassword"

PGADMIN_EMAIL="admin@example.com"
PGADMIN_PASSWORD="adminpassword"
PGADMIN_PORT=8080
PGADMIN_IMAGE="dpage/pgadmin4:latest"

kubectl get namespace "$NAMESPACE" >/dev/null 2>&1 || kubectl create namespace "$NAMESPACE"

# Secret for pgAdmin login
kubectl -n "$NAMESPACE" create secret generic pgadmin-secret \
  --from-literal=PGADMIN_DEFAULT_PASSWORD="$PGADMIN_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -

# Preconfigured server list so pgAdmin connects to the database automatically
cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: ConfigMap
metadata:
  name: pgadmin-servers
  namespace: ${NAMESPACE}
data:
  servers.json: |
    {
      "Servers": {
        "1": {
          "Name": "${APP_NAME}",
          "Group": "Servers",
          "Host": "${APP_NAME}.${NAMESPACE}.svc.cluster.local",
          "Port": 5432,
          "MaintenanceDB": "${DB_NAME}",
          "Username": "${DB_USER}",
          "SSLMode": "prefer"
        }
      }
    }
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: pgadmin
  namespace: ${NAMESPACE}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: pgadmin
  template:
    metadata:
      labels:
        app: pgadmin
    spec:
      containers:
        - name: pgadmin
          image: "${PGADMIN_IMAGE}"
          imagePullPolicy: Always
          ports:
            - containerPort: 80
          env:
            - name: PGADMIN_DEFAULT_EMAIL
              value: "${PGADMIN_EMAIL}"
            - name: PGADMIN_DEFAULT_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: pgadmin-secret
                  key: PGADMIN_DEFAULT_PASSWORD
          volumeMounts:
            - name: servers
              mountPath: /pgadmin4/servers.json
              subPath: servers.json
      volumes:
        - name: servers
          configMap:
            name: pgadmin-servers
---
apiVersion: v1
kind: Service
metadata:
  name: pgadmin
  namespace: ${NAMESPACE}
spec:
  type: NodePort
  selector:
    app: pgadmin
  ports:
    - port: 80
      targetPort: 80
      nodePort: 32344
EOF

kubectl -n "$NAMESPACE" rollout status deployment/pgadmin --timeout=180s

echo "pgAdmin deployed."
echo "URL:      http://localhost:${PGADMIN_PORT}"
echo "Login:    ${PGADMIN_EMAIL} / ${PGADMIN_PASSWORD}"
echo "DB:       ${APP_NAME}.${NAMESPACE}.svc.cluster.local:5432 (db=${DB_NAME}, user=${DB_USER})"
echo "When prompted for the server password, use: ${DB_PASSWORD}"

# kubectl -n "$NAMESPACE" port-forward svc/pgadmin "${PGADMIN_PORT}:80"
