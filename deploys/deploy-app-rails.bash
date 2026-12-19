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
#DB_ADAPTER="oracle_enhanced"
#DATABASE_URL="oracle://PDBADMIN:OracleFree123@oracle-db.oracle.svc.cluster.local:1521/FREEPDB1"
#DB_ADAPTER="mongodb"
#DATABASE_URL="mongodb://appuser:changeme-app@mongodb.mongodb.svc.cluster.local:27017/appdb"
DB_ADAPTER="${DB_ADAPTER:-sqlite}"
DATABASE_URL="${DATABASE_URL:-sqlite3:/workspace/${APP_NAME}/storage/development.sqlite3}"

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
              ln -s /usr/lib/x86_64-linux-gnu/libaio.so.1t64 /usr/lib/libaio.so.1
              rm -rf /var/lib/apt/lists/*
              mkdir -p /workspace/instantclient /tmp/oracle-client
              curl -fsSL https://download.oracle.com/otn_software/linux/instantclient/2326400/instantclient-basic-linux.x64-23.26.4.0.0.zip -o /tmp/instantclient-basic.zip
              curl -fsSL https://download.oracle.com/otn_software/linux/instantclient/2326400/instantclient-sdk-linux.x64-23.26.4.0.0.zip -o /tmp/instantclient-sdk.zip
              unzip -q /tmp/instantclient-basic.zip -d /tmp/oracle-client
              unzip -oq /tmp/instantclient-sdk.zip -d /tmp/oracle-client
              cp -a /tmp/oracle-client/instantclient_*/* /workspace/instantclient/
              ls -lisah /workspace/instantclient/
              test -f /workspace/instantclient/sdk/include/oci.h || { echo "Oracle SDK header oci.h is missing" >&2; exit 1; }
              client_lib=\$(find /workspace/instantclient -maxdepth 1 -name 'libclntsh.so.*' -print -quit)
              test -n "\${client_lib}" || { echo "Oracle client library libclntsh.so.* is missing" >&2; exit 1; }
              ln -sf "\${client_lib}" /workspace/instantclient/libclntsh.so
              rm -rf /tmp/oracle-client /tmp/instantclient-basic.zip /tmp/instantclient-sdk.zip
              gem install rails --no-document
              if [ "${DB_ADAPTER}" = "mongodb" ]; then
                rails new ${APP_NAME} --skip-git --skip-bundle --skip-active-record
              elif [ "${DB_ADAPTER}" = "oracle_enhanced" ]; then
                rails new ${APP_NAME} --skip-git --skip-bundle
              elif [ "${DB_ADAPTER}" = "postgresql" ]; then
                rails new ${APP_NAME} --database=postgresql --skip-git --skip-bundle
              elif [ "${DB_ADAPTER}" = "mysql" ]; then
                rails new ${APP_NAME} --database=mysql --skip-git --skip-bundle
              elif [ "${DB_ADAPTER}" = "sqlite" ]; then
                rails new ${APP_NAME} --database=sqlite3 --skip-git --skip-bundle
              fi
              cd ${APP_NAME}
              if [ "${DB_ADAPTER}" = "oracle_enhanced" ]; then
                bundle add activerecord-oracle_enhanced-adapter
                bundle config set --local build.ruby-oci8 "--with-instant-client=/workspace/instantclient --with-instant-client-include=/workspace/instantclient/sdk/include --with-instant-client-lib=/workspace/instantclient"
              elif [ "${DB_ADAPTER}" = "mongodb" ]; then
                bundle add mongoid
                bundle exec rails generate mongoid:config
                sed -i -e 's/myrailsapp_test/appdb/g' -e 's/localhost/mongodb.mongodb.svc.cluster.local/g' config/mongoid.yml
                sed -i -e '/^      options:\$/a\\        user: appuser\\n        password: changeme-app\\n        auth_source: appdb' config/mongoid.yml
              fi
              bundle config set --local path /workspace/${APP_NAME}/vendor/bundle
              bundle install
              bundle exec rails generate scaffold Post title:string body:text
              if [ "${DB_ADAPTER}" != "mongodb" ]; then
                bundle exec rails db:prepare
              fi
              chown -R 1000:1000 /workspace
          env:
            - name: RAILS_ENV
              value: development
            - name: DATABASE_URL
              value: ${DATABASE_URL}
            - name: ORACLE_HOME
              value: /workspace/instantclient
            - name: LD_LIBRARY_PATH
              value: /workspace/instantclient
            - name: NLS_LANG
              value: .AL32UTF8
          volumeMounts:
            - name: app-volume
              mountPath: /workspace
      containers:
        - name: rails
          image: ${RUBY_IMAGE}
          securityContext:
            runAsNonRoot: true
            runAsUser: 1000
            runAsGroup: 1000
            allowPrivilegeEscalation: false
          workingDir: /workspace/${APP_NAME}
          command: ["/bin/bash", "-c"]
          args:
            - |
              set -e
              apt update
              apt install -y --no-install-recommends libpq-dev libmariadb-dev libaio1t64 libaio-dev
              ln -s /usr/lib/x86_64-linux-gnu/libaio.so.1t64 /usr/lib/libaio.so.1
              rm -rf /var/lib/apt/lists/*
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
