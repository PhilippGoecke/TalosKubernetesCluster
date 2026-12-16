#!/usr/bin/env bash
# Deploys a Rails app to Kubernetes. An init container runs `rails new`
# to generate the app into a shared volume; the main container then serves it.
set -euo pipefail

APP_NAME="${APP_NAME:-myrailsapp}"
NAMESPACE="${NAMESPACE:-rails}"
RUBY_IMAGE="${RUBY_IMAGE:-ruby:4.0.10}"
REPLICAS="${REPLICAS:-1}"
PORT="${PORT:-3000}"
#DB_ADAPTER="mysql"
#DATABASE_URL="mysql2://myapp_user:myapp_password@mariadb.mariadb.svc.cluster.local:3306/myapp_db"
#DB_ADAPTER="postgresql"
#DATABASE_URL="postgresql://myuser:mypassword@postgresdb.postgresql.svc.cluster.local:5432/mydb"
DB_ADAPTER="oracle_enhanced"
DATABASE_URL="oracle_enhanced://dbuser:dbpassword@oracle-free.oracle-free.svc.cluster.local:1521/FREEPDB1"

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
              apt update
              apt install -y --no-install-recommends libpq-dev libmariadb-dev libaio1t64 libaio-dev curl unzip
              rm -rf /var/lib/apt/lists/*
              if [ ! -f /workspace/instantclient/libclntsh.so ]; then
                mkdir -p /workspace/instantclient /tmp/oracle-client
                curl -fsSL https://download.oracle.com/otn_software/linux/instantclient/2390000/instantclient-basiclite-linux.x64-23.9.0.25.07.zip -o /tmp/instantclient-basic.zip
                curl -fsSL https://download.oracle.com/otn_software/linux/instantclient/2390000/instantclient-sdk-linux.x64-23.9.0.25.07.zip -o /tmp/instantclient-sdk.zip
                unzip -q /tmp/instantclient-basic.zip -d /tmp/oracle-client
                unzip -oq /tmp/instantclient-sdk.zip -d /tmp/oracle-client
                mkdir -p /workspace/instantclient
                cp -a /tmp/oracle-client/instantclient_*/* /workspace/instantclient/
                client_lib=""
                candidate=""
                shopt -s nullglob
                for candidate in /workspace/instantclient/libclntsh.so.*; do
                  if [ -e "$candidate" ]; then
                    client_lib="$candidate"
                    break
                  fi
                done
                shopt -u nullglob
                test -n "$client_lib" || { echo "Oracle Instant Client library libclntsh.so.* not found" >&2; exit 1; }
                ln -sfn "$(basename "$client_lib")" /workspace/instantclient/libclntsh.so
                rm -rf /tmp/oracle-client /tmp/instantclient-basic.zip /tmp/instantclient-sdk.zip
              fi
              if [ ! -f /workspace/${APP_NAME}/Gemfile ]; then
                gem install rails --no-document
                rails new ${APP_NAME} --skip-git --skip-bundle
                cd ${APP_NAME}
                bundle add activerecord-oracle_enhanced-adapter
                bundle config set --local path /workspace/${APP_NAME}/vendor/bundle
                bundle config set --local build.ruby-oci8 --with-instant-client=/workspace/instantclient
                bundle install
                bundle exec rails generate scaffold Post title:string body:text
                bundle exec rails db:prepare
              fi
          env:
            - name: RAILS_ENV
              value: development
            - name: DATABASE_URL
              value: ${DATABASE_URL}
            - name: ORACLE_HOME
              value: /workspace/instantclient
            - name: LD_LIBRARY_PATH
              value: /workspace/instantclient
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
              apt install -y --no-install-recommends libpq-dev libmariadb-dev libaio1t64 libaio-dev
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
            - name: ORACLE_HOME
              value: /workspace/instantclient
            - name: LD_LIBRARY_PATH
              value: /workspace/instantclient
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
