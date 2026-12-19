#!/usr/bin/env bash
# Create a new Phoenix hello world app, containerize it, and deploy to Kubernetes.
set -euo pipefail

APP_NAME="${APP_NAME:-hello_phoenix}"
APP_DASH="${APP_NAME//_/-}"
IMAGE="${IMAGE:-${APP_DASH}:latest}"
NAMESPACE="${NAMESPACE:-phoenix}"
PORT=4000

for cmd in mix docker kubectl; do
  command -v "$cmd" >/dev/null || { echo "Missing: $cmd" >&2; exit 1; }
done

# 1. Generate the Phoenix app (no ecto/db for simplicity)
if [ ! -d "$APP_NAME" ]; then
  mix local.hex --force
  mix archive.install hex phx_new --force
  mix phx.new "$APP_NAME" --no-ecto --install
fi
cd "$APP_NAME"

# 2. Generate Dockerfile via Phoenix release generator
mix phx.gen.release --docker

# 3. Build image
SECRET_KEY_BASE="${SECRET_KEY_BASE:-$(mix phx.gen.secret)}"
docker build -t "$IMAGE" .

# 4. Make image available to the cluster
if command -v minikube >/dev/null && minikube status >/dev/null 2>&1; then
  minikube image load "$IMAGE"
elif command -v kind >/dev/null && kind get clusters 2>/dev/null | grep -q .; then
  kind load docker-image "$IMAGE"
elif [ -n "${REGISTRY:-}" ]; then
  docker tag "$IMAGE" "$REGISTRY/$IMAGE"
  docker push "$REGISTRY/$IMAGE"
  IMAGE="$REGISTRY/$IMAGE"
fi

# 5. Deploy
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

kubectl -n "$NAMESPACE" create secret generic "${APP_DASH}-secret" \
  --from-literal=SECRET_KEY_BASE="$SECRET_KEY_BASE" \
  --dry-run=client -o yaml | kubectl apply -f -

cat <<EOF | kubectl apply -n "$NAMESPACE" -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${APP_DASH}
spec:
  replicas: 2
  selector:
    matchLabels:
      app: ${APP_DASH}
  template:
    metadata:
      labels:
        app: ${APP_DASH}
    spec:
      containers:
        - name: ${APP_DASH}
          image: ${IMAGE}
          imagePullPolicy: IfNotPresent
          ports:
            - containerPort: ${PORT}
          env:
            - name: PHX_SERVER
              value: "true"
            - name: PHX_HOST
              value: "localhost"
            - name: PORT
              value: "${PORT}"
            - name: SECRET_KEY_BASE
              valueFrom:
                secretKeyRef:
                  name: ${APP_DASH}-secret
                  key: SECRET_KEY_BASE
          readinessProbe:
            httpGet:
              path: /
              port: ${PORT}
            initialDelaySeconds: 5
            periodSeconds: 10
---
apiVersion: v1
kind: Service
metadata:
  name: ${APP_DASH}
spec:
  type: ClusterIP
  selector:
    app: ${APP_DASH}
  ports:
    - port: 80
      targetPort: ${PORT}
EOF

kubectl -n "$NAMESPACE" rollout status deployment/"$APP_DASH" --timeout=180s

echo "Deployed. Access it with:"
echo "  kubectl -n $NAMESPACE port-forward svc/$APP_DASH 8080:80"
echo "  then open http://localhost:8080"
