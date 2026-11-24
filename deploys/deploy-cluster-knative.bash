#!/usr/bin/env bash
set -euo pipefail

# Deploy Knative Serving with Kourier to the current Kubernetes context.
KNATIVE_VERSION="${KNATIVE_VERSION:-v1.16.0}"
KNATIVE_DOMAIN="${KNATIVE_DOMAIN:-example.com}"
SERVING_RELEASE="https://github.com/knative/serving/releases/download/knative-${KNATIVE_VERSION}"
KOURIER_RELEASE="https://github.com/knative-extensions/net-kourier/releases/download/knative-${KNATIVE_VERSION}"

command -v kubectl >/dev/null 2>&1 || { echo "kubectl is required." >&2; exit 1; }
kubectl cluster-info >/dev/null 2>&1 || { echo "No reachable Kubernetes cluster in the current context." >&2; exit 1; }

kubectl apply -f "${SERVING_RELEASE}/serving-crds.yaml"
kubectl apply -f "${SERVING_RELEASE}/serving-core.yaml"
kubectl apply -f "${KOURIER_RELEASE}/kourier.yaml"

kubectl patch configmap/config-network -n knative-serving --type merge \
	-p '{"data":{"ingress-class":"kourier.ingress.networking.knative.dev"}}'
kubectl patch configmap/config-domain -n knative-serving --type merge \
	-p "{\"data\":{\"${KNATIVE_DOMAIN}\":\"\"}}"

kubectl wait -n knative-serving --for=condition=Available deployment --all --timeout=5m
kubectl wait -n kourier-system --for=condition=Available deployment --all --timeout=5m

echo "Knative Serving is ready. Kourier service address:"
kubectl get service kourier -n kourier-system
echo "Point DNS for *.${KNATIVE_DOMAIN} at the Kourier address."
