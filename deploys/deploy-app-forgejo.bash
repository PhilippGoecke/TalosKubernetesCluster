#!/usr/bin/env bash
# Deploy Forgejo with a Forgejo Runner (Actions) on Kubernetes.
set -euo pipefail

NAMESPACE="${NAMESPACE:-forgejo}"
FORGEJO_IMAGE="${FORGEJO_IMAGE:-codeberg.org/forgejo/forgejo:11}"
RUNNER_IMAGE="${RUNNER_IMAGE:-code.forgejo.org/forgejo/runner:6.3.1}"
STORAGE_SIZE="${STORAGE_SIZE:-10Gi}"
FORGEJO_URL="${FORGEJO_URL:-http://forgejo-http.${NAMESPACE}.svc.cluster.local:3000}"
RUNNER_NAME="${RUNNER_NAME:-k8s-runner}"
RUNNER_LABELS="${RUNNER_LABELS:-docker:docker://node:20-bookworm}"
ADMIN_USER="${ADMIN_USER:-forgejo_admin}"
ADMIN_PASS="${ADMIN_PASS:-$(openssl rand -hex 12)}"
ADMIN_EMAIL="${ADMIN_EMAIL:-admin@example.com}"

command -v kubectl >/dev/null || { echo "kubectl required"; exit 1; }

kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

echo "==> Deploying Forgejo"
kubectl apply -n "$NAMESPACE" -f - <<EOF
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: forgejo-data
spec:
  accessModes: ["ReadWriteOnce"]
  resources:
    requests:
      storage: ${STORAGE_SIZE}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: forgejo
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: forgejo
  template:
    metadata:
      labels:
        app: forgejo
    spec:
      containers:
        - name: forgejo
          image: ${FORGEJO_IMAGE}
          env:
            - name: FORGEJO__server__ROOT_URL
              value: "${FORGEJO_URL}/"
            - name: FORGEJO__security__INSTALL_LOCK
              value: "true"
            - name: FORGEJO__actions__ENABLED
              value: "true"
          ports:
            - containerPort: 3000
              name: http
            - containerPort: 22
              name: ssh
          readinessProbe:
            httpGet:
              path: /api/healthz
              port: 3000
            initialDelaySeconds: 10
            periodSeconds: 5
          volumeMounts:
            - name: data
              mountPath: /data
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: forgejo-data
---
apiVersion: v1
kind: Service
metadata:
  name: forgejo-http
spec:
  selector:
    app: forgejo
  ports:
    - name: http
      port: 3000
      targetPort: 3000
    - name: ssh
      port: 22
      targetPort: 22
EOF

kubectl -n "$NAMESPACE" rollout status deploy/forgejo --timeout=300s

echo "==> Creating admin user"
POD=$(kubectl -n "$NAMESPACE" get pod -l app=forgejo -o jsonpath='{.items[0].metadata.name}')
kubectl -n "$NAMESPACE" exec "$POD" -- su git -c \
  "forgejo admin user create --admin --username '$ADMIN_USER' --password '$ADMIN_PASS' --email '$ADMIN_EMAIL'" \
  || echo "Admin user may already exist, continuing"

echo "==> Generating runner registration token"
TOKEN=$(kubectl -n "$NAMESPACE" exec "$POD" -- su git -c "forgejo actions generate-runner-token" | tail -n1 | tr -d '\r\n')

kubectl -n "$NAMESPACE" create secret generic runner-token \
  --from-literal=token="$TOKEN" --dry-run=client -o yaml | kubectl apply -f -

echo "==> Deploying Runner (with docker-in-docker sidecar)"
kubectl apply -n "$NAMESPACE" -f - <<EOF
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: forgejo-runner
spec:
  serviceName: forgejo-runner
  replicas: 1
  selector:
    matchLabels:
      app: forgejo-runner
  template:
    metadata:
      labels:
        app: forgejo-runner
    spec:
      containers:
        - name: runner
          image: ${RUNNER_IMAGE}
          command: ["/bin/sh", "-c"]
          args:
            - |
              while [ ! -f /certs/client/ca.pem ]; do sleep 2; done
              cd /data
              if [ ! -f .runner ]; then
                forgejo-runner register --no-interactive \\
                  --instance "${FORGEJO_URL}" \\
                  --token "\$RUNNER_TOKEN" \\
                  --name "${RUNNER_NAME}" \\
                  --labels "${RUNNER_LABELS}"
              fi
              forgejo-runner daemon
          env:
            - name: RUNNER_TOKEN
              valueFrom:
                secretKeyRef:
                  name: runner-token
                  key: token
            - name: DOCKER_HOST
              value: tcp://localhost:2376
            - name: DOCKER_TLS_VERIFY
              value: "1"
            - name: DOCKER_CERT_PATH
              value: /certs/client
          volumeMounts:
            - name: runner-data
              mountPath: /data
            - name: docker-certs
              mountPath: /certs
        - name: dind
          image: docker:27-dind
          securityContext:
            privileged: true
          env:
            - name: DOCKER_TLS_CERTDIR
              value: /certs
          volumeMounts:
            - name: docker-certs
              mountPath: /certs
      volumes:
        - name: docker-certs
          emptyDir: {}
  volumeClaimTemplates:
    - metadata:
        name: runner-data
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 1Gi
EOF

kubectl -n "$NAMESPACE" rollout status sts/forgejo-runner --timeout=300s || true

cat <<EOF

Done.
Forgejo URL (in-cluster): ${FORGEJO_URL}
Access locally: kubectl -n ${NAMESPACE} port-forward svc/forgejo-http 3000:3000
Admin user: ${ADMIN_USER}
Admin pass: ${ADMIN_PASS}
EOF
