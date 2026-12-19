#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="${NAMESPACE:-debian}"
NAME="${NAME:-debian-trixie}"
IMAGE="${IMAGE:-docker.io/debian:trixie-slim}"

command -v kubectl >/dev/null 2>&1 || {
  echo "kubectl is required" >&2
  exit 1
}

kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1 || kubectl create namespace "${NAMESPACE}"

cat <<EOF | kubectl apply -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${NAME}
  namespace: ${NAMESPACE}
  labels:
    app: ${NAME}
spec:
  replicas: 1
  selector:
    matchLabels:
      app: ${NAME}
  template:
    metadata:
      labels:
        app: ${NAME}
    spec:
      volumes:
        - name: apt-lists
          emptyDir: {}
      initContainers:
        - name: apt-update
          image: ${IMAGE}
          command: ["/bin/sh", "-c"]
          args: ["apt update && apt -y upgrade"]
          imagePullPolicy: IfNotPresent
          volumeMounts:
            - name: apt-lists
              mountPath: /var/lib/apt/lists
      containers:
        - name: debian
          image: ${IMAGE}
          command: ["/bin/sh", "-c"]
          args: ["trap : TERM INT; sleep infinity & wait"]
          imagePullPolicy: IfNotPresent
          volumeMounts:
            - name: apt-lists
              mountPath: /var/lib/apt/lists
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              cpu: 500m
              memory: 256Mi
EOF

kubectl rollout status \
  --namespace "${NAMESPACE}" \
  deployment/"${NAME}" \
  --timeout=120s

echo "Debian is running. Open a shell with:"
echo "  kubectl exec -n ${NAMESPACE} -it deployment/${NAME} -- /bin/bash"
