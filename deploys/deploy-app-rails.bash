#!/usr/bin/env bash
# Deploys a Rails app to Kubernetes. An init container runs `rails new`
# to generate the app into a shared volume; the main container then serves it.
set -euo pipefail

APP_NAME="${APP_NAME:-myrailsapp}"
NAMESPACE="${NAMESPACE:-rails}"
RUBY_IMAGE="${RUBY_IMAGE:-ruby:4.0.10}"
REPLICAS="${REPLICAS:-1}"
PORT="${PORT:-3000}"
DB_NAME="${DB_NAME:-mydb}"
DB_USER="${DB_USER:-myuser}"
DB_PASSWORD="${DB_PASSWORD:-mypassword}"
DB_HOST="${DB_HOST:-postgresdb.postgresql.svc.cluster.local}"
DB_PORT="${DB_PORT:-5432}"
DB_ADAPTER="${DB_ADAPTER:-postgresql}"
DATABASE_URL="postgresql://${DB_USER}:${DB_PASSWORD}@${DB_HOST}:${DB_PORT}/${DB_NAME}"

command -v kubectl >/dev/null 2>&1 || { echo "kubectl is required" >&2; exit 1; }

kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

cat <<EOF | kubectl apply -n "$NAMESPACE" -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${APP_NAME}
  labels:
    app: ${APP_NAME}
spec:
  replicas: ${REPLICAS}
  selector:
    matchLabels:
      app: ${APP_NAME}
  template:
    metadata:
      labels:
        app: ${APP_NAME}
    spec:
      volumes:
        - name: app-volume
          emptyDir: {}
      initContainers:
        - name: rails-new
          image: ${RUBY_IMAGE}
          workingDir: /workspace
          command: ["/bin/bash", "-c"]
          args:
            - |
              set -e
              if [ ! -f /workspace/${APP_NAME}/Gemfile ]; then
                apt update
                apt install -y --no-install-recommends libpq-dev libmariadb-dev
                rm -rf /var/lib/apt/lists/*
                gem install rails --no-document
                rails new ${APP_NAME} --database=${DB_ADAPTER} --skip-git --skip-bundle
                cd ${APP_NAME}
                bundle config set --local path /workspace/${APP_NAME}/vendor/bundle
                bundle install
                bundle exec rails generate scaffold Post title:string body:text
                bundle exec rails db:prepare
              fi
          env:
            - name: RAILS_ENV
              value: development
            - name: DATABASE_URL
              value: ${DATABASE_URL}
          volumeMounts:
            - name: app-volume
              mountPath: /workspace
      containers:
        - name: rails
          image: ${RUBY_IMAGE}
          workingDir: /workspace/${APP_NAME}
          command: ["/bin/bash", "-c"]
          args:
            - |
              apt update
              apt install -y --no-install-recommends libpq-dev libmariadb-dev
              rm -rf /var/lib/apt/lists/*
              gem install rails --no-document >/dev/null 2>&1 || true
              bundle config set --local path /workspace/${APP_NAME}/vendor/bundle
              bundle exec rails server -b 0.0.0.0 -p ${PORT}
          env:
            - name: RAILS_ENV
              value: development
            - name: RAILS_LOG_TO_STDOUT
              value: "1"
            - name: DATABASE_URL
              value: ${DATABASE_URL}
          ports:
            - containerPort: ${PORT}
          readinessProbe:
            httpGet:
              path: /up
              port: ${PORT}
            initialDelaySeconds: 15
            periodSeconds: 10
          volumeMounts:
            - name: app-volume
              mountPath: /workspace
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
      nodePort: 30000
  type: NodePort
EOF

echo "Waiting for rollout..."
kubectl rollout status deployment/"$APP_NAME" -n "$NAMESPACE" --timeout=600s

echo "Deployed. Access with:"
echo "  kubectl port-forward -n $NAMESPACE svc/$APP_NAME 8080:80"
echo "  NodePort access: <NodeIP>:30000"
