#!/usr/bin/env bash
set -euo pipefail

# Configuration variables
NAMESPACE="postgresql"
APP_NAME="postgresql"
DB_NAME="mydb"
DB_USER="myuser"
DB_PASSWORD="mypassword"
POSTGRES_IMAGE="docker.io/postgres:17.12-trixie"

echo "Deploying PostgreSQL ($APP_NAME) to namespace '$NAMESPACE'..."

if ! command -v skopeo >/dev/null 2>&1; then
  echo "Error: skopeo is required to resolve and pin the PostgreSQL image digest." >&2
  exit 1
fi

POSTGRES_IMAGE="docker.io/postgres:17.12-trixie"
POSTGRES_IMAGE_DIGEST="$(skopeo inspect --format '{{.Digest}}' "docker://$POSTGRES_IMAGE")"
POSTGRES_IMAGE="docker.io/postgres@${POSTGRES_IMAGE_DIGEST}"

echo "Resolved PostgreSQL image: $POSTGRES_IMAGE"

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
              mountPath: /var/lib/postgresql/data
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
  name: ${APP_NAME}
spec:
  selector:
    app: ${APP_NAME}
  ports:
    - protocol: TCP
      port: 5432
      targetPort: 5432
  type: ClusterIP
EOF

echo "Waiting for pod to become ready..."
kubectl rollout status deployment/"$APP_NAME" -n "$NAMESPACE" --timeout=60s

echo ""
echo "Deployment complete!"
echo "Internal DNS: ${APP_NAME}.${NAMESPACE}.svc.cluster.local:5432"
echo "Port-forward locally: kubectl port-forward svc/${APP_NAME} 5432:5432 -n ${NAMESPACE}"
