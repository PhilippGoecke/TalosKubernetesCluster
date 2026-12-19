#!/usr/bin/env bash
# Deploys a Django hello world app to Kubernetes.
# An init container creates the Django project into a shared emptyDir volume;
# the main container then serves it.
set -euo pipefail

NAMESPACE="${NAMESPACE:-django-hello}"
APP_NAME="${APP_NAME:-django-hello}"
IMAGE="${IMAGE:-python:3.12-slim}"
PORT=8000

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
      volumes:
        - name: app-code
          emptyDir: {}
        - name: pip-packages
          emptyDir: {}
      initContainers:
        - name: create-django-app
          image: ${IMAGE}
          workingDir: /app
          volumeMounts:
            - name: app-code
              mountPath: /app
            - name: pip-packages
              mountPath: /pypackages
          command: ["/bin/bash", "-c"]
          args:
            - |
              set -euo pipefail
              pip install --no-cache-dir --target /pypackages django
              export PYTHONPATH=/pypackages
              python -m django startproject hello /app
              printf '%s\n' \
                'from django.http import HttpResponse' \
                '' \
                'def index(request):' \
                '    return HttpResponse("Hello, World from Django!")' \
                > /app/hello/views.py
              printf '%s\n' \
                'from django.urls import path' \
                'from . import views' \
                '' \
                'urlpatterns = [path("", views.index)]' \
                > /app/hello/urls.py
              sed -i "s/ALLOWED_HOSTS = \[\]/ALLOWED_HOSTS = ['*']/" /app/hello/settings.py
      containers:
        - name: django
          image: ${IMAGE}
          workingDir: /app
          env:
            - name: PYTHONPATH
              value: /pypackages
          command: ["python", "manage.py", "runserver", "0.0.0.0:${PORT}"]
          ports:
            - containerPort: ${PORT}
          volumeMounts:
            - name: app-code
              mountPath: /app
            - name: pip-packages
              mountPath: /pypackages
          readinessProbe:
            httpGet:
              path: /
              port: ${PORT}
            initialDelaySeconds: 5
            periodSeconds: 5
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
    - port: 80
      targetPort: ${PORT}
      nodePort: 30800
  type: NodePort
EOF

echo "Waiting for rollout..."
kubectl rollout status deployment/"$APP_NAME" -n "$NAMESPACE" --timeout=300s

echo "Deployed. To access it run:"
echo "  kubectl port-forward -n $NAMESPACE svc/$APP_NAME 8080:80"
echo "  curl http://localhost:8080"
