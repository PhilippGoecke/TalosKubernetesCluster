#!/bin/bash
set -e

# --- Configuration ---
NAMESPACE="mariadb"
RELEASE_NAME="mariadb"
DB_ROOT_PASSWORD="ChangeMeRoot123!"
DB_NAME="myapp_db"
DB_USER="myapp_user"
DB_PASSWORD="myapp_password"
MARIADB_IMAGE="docker.io/mariadb:13.1"

echo "Creating namespace '$NAMESPACE'..."
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

echo "Creating Secret for database credentials..."
kubectl create secret generic "${RELEASE_NAME}-secret" \
  --namespace "$NAMESPACE" \
  --from-literal=mariadb-root-password="$DB_ROOT_PASSWORD" \
  --from-literal=mariadb-database="$DB_NAME" \
  --from-literal=mariadb-user="$DB_USER" \
  --from-literal=mariadb-password="$DB_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "Deploying MariaDB Deployment and Service (ephemeral storage)..."
cat <<EOF | kubectl apply -n "$NAMESPACE" -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${RELEASE_NAME}
  labels:
    app: ${RELEASE_NAME}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: ${RELEASE_NAME}
  template:
    metadata:
      labels:
        app: ${RELEASE_NAME}
    spec:
      containers:
        - name: mariadb
          image: ${MARIADB_IMAGE}
          ports:
            - containerPort: 3306
              name: mysql
          env:
            - name: MARIADB_ROOT_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: ${RELEASE_NAME}-secret
                  key: mariadb-root-password
            - name: MARIADB_DATABASE
              valueFrom:
                secretKeyRef:
                  name: ${RELEASE_NAME}-secret
                  key: mariadb-database
            - name: MARIADB_USER
              valueFrom:
                secretKeyRef:
                  name: ${RELEASE_NAME}-secret
                  key: mariadb-user
            - name: MARIADB_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: ${RELEASE_NAME}-secret
                  key: mariadb-password
          volumeMounts:
            - name: ephemeral-data
              mountPath: /var/lib/mysql
      volumes:
        - name: ephemeral-data
          emptyDir: {}
---
apiVersion: v1
kind: Service
metadata:
  name: ${RELEASE_NAME}
spec:
  type: ClusterIP
  ports:
    - port: 3306
      targetPort: 3306
  selector:
    app: ${RELEASE_NAME}
---
apiVersion: v1
kind: Service
metadata:
  name: ${RELEASE_NAME}-nodeport
spec:
  type: NodePort
  ports:
    - port: 3306
      targetPort: 3306
      nodePort: 30306
  selector:
    app: ${RELEASE_NAME}
EOF

echo "Waiting for MariaDB pod to be ready..."
kubectl rollout status deployment/"$RELEASE_NAME" -n "$NAMESPACE" --timeout=120s

echo "----------------------------------------------------"
echo "MariaDB deployed successfully!"
echo "Internal Hostname: ${RELEASE_NAME}.${NAMESPACE}.svc.cluster.local"
echo "Port: 3306"
echo "Database: ${DB_NAME}"
echo "Username: ${DB_USER}"
echo "----------------------------------------------------"
