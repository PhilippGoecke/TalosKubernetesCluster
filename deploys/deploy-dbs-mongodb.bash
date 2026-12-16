#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="${NAMESPACE:-mongodb}"
NAME="${NAME:-mongodb}"
IMAGE="${IMAGE:-docker.io/mongo:8.3}"
MONGO_USER="${MONGO_USER:-admin}"
MONGO_PASSWORD="${MONGO_PASSWORD:-changeme}"
MONGO_APP_USER="${MONGO_APP_USER:-appuser}"
MONGO_APP_PASSWORD="${MONGO_APP_PASSWORD:-changeme-app}"
MONGO_APP_DATABASE="${MONGO_APP_DATABASE:-appdb}"

kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

kubectl -n "$NAMESPACE" create secret generic "$NAME-credentials" \
  --from-literal=username="$MONGO_USER" \
  --from-literal=password="$MONGO_PASSWORD" \
  --dry-run=client -o yaml | kubectl apply -f -

cat <<EOF | kubectl apply -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: $NAME
  namespace: $NAMESPACE
  labels:
    app: $NAME
spec:
  replicas: 1
  selector:
    matchLabels:
      app: $NAME
  template:
    metadata:
      labels:
        app: $NAME
    spec:
      containers:
        - name: mongodb
          image: $IMAGE
          ports:
            - containerPort: 27017
          env:
            - name: MONGO_INITDB_ROOT_USERNAME
              valueFrom:
                secretKeyRef:
                  name: $NAME-credentials
                  key: username
            - name: MONGO_INITDB_ROOT_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: $NAME-credentials
                  key: password
                      - name: MONGO_APP_USER
                        value: "$MONGO_APP_USER"
                      - name: MONGO_APP_PASSWORD
                        value: "$MONGO_APP_PASSWORD"
                      - name: MONGO_APP_DATABASE
                        value: "$MONGO_APP_DATABASE"
          volumeMounts:
            - name: data
              mountPath: /data/db
          readinessProbe:
            exec:
              command: ["mongosh", "--quiet", "--eval", "db.adminCommand('ping')"]
            initialDelaySeconds: 10
            periodSeconds: 10
      volumes:
        - name: data
          emptyDir: {}
---
apiVersion: v1
kind: Service
metadata:
  name: $NAME
  namespace: $NAMESPACE
spec:
  selector:
    app: $NAME
  ports:
    - port: 27017
      targetPort: 27017
---
apiVersion: v1
kind: Service
metadata:
  name: ${NAME}-nodeport
spec:
  selector:
    app: $NAME
  ports:
    - protocol: TCP
      port: 27017
      targetPort: 27017
      nodePort: 32017
  type: NodePort
EOF

kubectl -n "$NAMESPACE" rollout status deployment/"$NAME" --timeout=180s
kubectl -n "$NAMESPACE" exec deployment/"$NAME" -- mongosh --quiet \
  --username "$MONGO_USER" \
  --password "$MONGO_PASSWORD" \
  --authenticationDatabase admin \
  --eval 'const database = process.env.MONGO_APP_DATABASE; db.getSiblingDB(database).createUser({user: process.env.MONGO_APP_USER, pwd: process.env.MONGO_APP_PASSWORD, roles: [{role: "readWrite", db: database}]})'
echo "MongoDB deployed (ephemeral storage): $NAME.$NAMESPACE.svc.cluster.local:27017"
