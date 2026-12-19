#!/usr/bin/env bash
# Deploys a new Phoenix "hello world" app to Kubernetes.
# An init container generates the app; the main container runs it.
set -euo pipefail

NAMESPACE="${NAMESPACE:-phoenix}"
APP_NAME="${APP_NAME:-phoenixhello}"
IMAGE="${IMAGE:-docker.io/elixir:1.20}"
PORT="${PORT:-4000}"

if [[ ! "$APP_NAME" =~ ^[a-z][a-z0-9_]*$ ]]; then
  echo "APP_NAME must start with a letter and contain only lowercase letters, numbers, and underscores." >&2
  exit 1
fi

kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

cat <<EOF | kubectl apply -n "$NAMESPACE" -f -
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
        - name: phoenix-generator
          image: ${IMAGE}
          workingDir: /workspace
          command: ["/bin/bash", "-c"]
          args:
            - |
              set -e
              mix local.hex --force
              mix local.rebar --force
              mix archive.install hex phx_new --force
              mix phx.new ${APP_NAME} --no-ecto --no-mailer --install
              cd ${APP_NAME}
              sed -i 's/ip: {127, 0, 0, 1}/ip: {0, 0, 0, 0}/' config/dev.exs
              mix deps.get
              mix compile
          volumeMounts:
            - name: workspace
              mountPath: /workspace
      containers:
        - name: phoenix
          image: ${IMAGE}
          workingDir: /workspace/${APP_NAME}
          command: ["/bin/bash", "-c"]
          args:
            - |
              mix local.hex --force
              mix local.rebar --force
              exec mix phx.server
          env:
            - name: MIX_ENV
              value: dev
          ports:
            - containerPort: ${PORT}
          volumeMounts:
            - name: workspace
              mountPath: /workspace
          readinessProbe:
            httpGet:
              path: /
              port: ${PORT}
            initialDelaySeconds: 20
            periodSeconds: 10
      volumes:
        - name: workspace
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
    - port: 80
      targetPort: ${PORT}
---
apiVersion: v1
kind: Service
metadata:
  name: ${APP_NAME}-nodeport
spec:
  type: NodePort
  selector:
    app: ${APP_NAME}
  ports:
    - port: 80
      targetPort: ${PORT}
      nodePort: 30400
EOF

echo "Waiting for rollout..."
kubectl rollout status deployment/"$APP_NAME" -n "$NAMESPACE" --timeout=600s

echo "Deployed. Access with:"
echo "kubectl port-forward -n $NAMESPACE svc/$APP_NAME 8080:80"
echo "Then open http://localhost:8080"
