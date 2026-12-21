#!/usr/bin/env bash
# Deploys a Rails app to Kubernetes. An init container runs `rails new`
# to generate the app into a shared volume; the main container then serves it.
set -euo pipefail

APP_NAME="${APP_NAME:-rails2dbs}"
NAMESPACE="${NAMESPACE:-rails}"
RUBY_IMAGE="${RUBY_IMAGE:-ruby:4.0.10}"
REPLICAS="${REPLICAS:-1}"
PORT="${PORT:-3000}"
TLS_HOST="${TLS_HOST:-rails.local}"
TLS_SECRET_NAME="${TLS_SECRET_NAME:-rails-tls}"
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
SECOND_DATABASE_URL="${SECOND_DATABASE_URL:-sqlite3:/workspace/${APP_NAME}/storage/secondary_development.sqlite3}"

command -v kubectl >/dev/null 2>&1 || { echo "kubectl is required" >&2; exit 1; }
command -v openssl >/dev/null 2>&1 || { echo "openssl is required to generate a self-signed TLS certificate" >&2; exit 1; }

kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

# Create a self-signed certificate with the ingress hostname in its SAN.
tls_dir="$(mktemp -d)"
trap 'rm -rf "$tls_dir"' EXIT
openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
  -keyout "$tls_dir/tls.key" \
  -out "$tls_dir/tls.crt" \
  -subj "/CN=${TLS_HOST}" \
  -addext "subjectAltName=DNS:${TLS_HOST}"
kubectl create secret tls "$TLS_SECRET_NAME" -n "$NAMESPACE" \
  --cert="$tls_dir/tls.crt" --key="$tls_dir/tls.key" \
  --dry-run=client -o yaml | kubectl apply -f -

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
        - name: app-volume-2dbrails
          emptyDir: {}
      initContainers:
        - name: rails-new
          image: ${RUBY_IMAGE}
          imagePullPolicy: IfNotPresent
          workingDir: /workspace
          command: ["/bin/bash", "-c"]
          args:
            - |
              set -e
              if [ -f /workspace/.rails-deploy-initialized ]; then
                chown -R 1000:1000 /workspace
                exit 0
              fi
              apt update
              apt install -y --no-install-recommends libpq-dev libmariadb-dev libaio1t64 libaio-dev curl unzip
              ln -sfn /usr/lib/x86_64-linux-gnu/libaio.so.1t64 /usr/lib/libaio.so.1
              mkdir -p /workspace/apt-libs
              cp -a /usr/lib/x86_64-linux-gnu/* /workspace/apt-libs/
              ln -sfn /workspace/apt-libs/libaio.so.1t64 /workspace/apt-libs/libaio.so.1
              rm -rf /var/lib/apt/lists/*
              mkdir -p /workspace/instantclient /tmp/oracle-client
              curl -fsSL https://download.oracle.com/otn_software/linux/instantclient/2326400/instantclient-basic-linux.x64-23.26.4.0.0.zip -o /tmp/instantclient-basic.zip
              curl -fsSL https://download.oracle.com/otn_software/linux/instantclient/2326400/instantclient-sdk-linux.x64-23.26.4.0.0.zip -o /tmp/instantclient-sdk.zip
              unzip -q /tmp/instantclient-basic.zip -d /tmp/oracle-client
              unzip -oq /tmp/instantclient-sdk.zip -d /tmp/oracle-client
              cp -a /tmp/oracle-client/instantclient_*/* /workspace/instantclient/
              client_lib=\$(find /workspace/instantclient -maxdepth 1 -name 'libclntsh.so.*' -print -quit)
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

              # Configure one application database and one secondary database.
              cat > config/database.yml <<'YAML'
              default: &default
                pool: 5

              development:
                primary:
                  <<: *default
                  url: "<%= ENV.fetch("DATABASE_URL") %>"
                secondary:
                  <<: *default
                  url: "<%= ENV.fetch("SECOND_DATABASE_URL") %>"
                  migrations_paths: db/secondary_migrate

              test:
                primary:
                  <<: *default
                  url: "<%= ENV.fetch("DATABASE_URL") %>"
                secondary:
                  <<: *default
                  url: "<%= ENV.fetch("SECOND_DATABASE_URL") %>"
                  migrations_paths: db/secondary_migrate

              production:
                primary:
                  <<: *default
                  url: "<%= ENV.fetch("DATABASE_URL") %>"
                secondary:
                  <<: *default
                  url: "<%= ENV.fetch("SECOND_DATABASE_URL") %>"
                  migrations_paths: db/secondary_migrate
              YAML

              cat > app/models/secondary_record.rb <<'RUBY'
              class SecondaryRecord < ActiveRecord::Base
                self.abstract_class = true

                connects_to database: { writing: :secondary, reading: :secondary }
              end
              RUBY

              mkdir -p db/secondary_migrate
              cat > db/secondary_migrate/20250101000000_create_secondary_posts.rb <<'RUBY'
              class CreateSecondaryPosts < ActiveRecord::Migration[8.0]
                def change
                  create_table :secondary_posts do |t|
                    t.string :title
                    t.text :body
                    t.timestamps
                  end
                end
              end
              RUBY
              bundle exec rails generate scaffold Post title:string body:text --skip-collision-check --force
              if [ "${DB_ADAPTER}" != "mongodb" ]; then
                bundle exec rails db:prepare
                bundle exec rails db:migrate:secondary
              fi
              touch /workspace/.rails-deploy-initialized
              chown -R 1000:1000 /workspace
          env:
            - name: RAILS_ENV
              value: development
            - name: DATABASE_URL
              value: ${DATABASE_URL}
            - name: SECOND_DATABASE_URL
              value: ${SECOND_DATABASE_URL}
            - name: ORACLE_HOME
              value: /workspace/instantclient
            - name: LD_LIBRARY_PATH
              value: /workspace/instantclient
            - name: NLS_LANG
              value: .AL32UTF8
          volumeMounts:
            - name: app-volume-2dbrails
              mountPath: /workspace
      containers:
        - name: rails
          image: ${RUBY_IMAGE}
          securityContext:
            allowPrivilegeEscalation: false
            capabilities:
              drop:
                - ALL
            seccompProfile:
              type: RuntimeDefault
            runAsNonRoot: true
            runAsUser: 1000
            runAsGroup: 1000
          workingDir: /workspace/${APP_NAME}
          command: ["/bin/bash", "-c"]
          args:
            - |
              bundle config set --local path /workspace/${APP_NAME}/vendor/bundle
              bundle exec rails server -b 0.0.0.0 -p ${PORT}
          env:
            - name: RAILS_ENV
              value: development
            - name: RAILS_LOG_TO_STDOUT
              value: "1"
            - name: DATABASE_URL
              value: ${DATABASE_URL}
            - name: SECOND_DATABASE_URL
              value: ${SECOND_DATABASE_URL}
            - name: ORACLE_HOME
              value: /workspace/instantclient
            - name: LD_LIBRARY_PATH
              value: /workspace/instantclient:/workspace/apt-libs
          ports:
            - containerPort: ${PORT}
          readinessProbe:
            httpGet:
              path: /up
              port: ${PORT}
            initialDelaySeconds: 15
            periodSeconds: 10
          volumeMounts:
            - name: app-volume-2dbrails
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
      nodePort: 30002
  type: NodePort
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: ${APP_NAME}
  labels:
    app: ${APP_NAME}
spec:
  tls:
    - hosts:
        - ${TLS_HOST}
      secretName: ${TLS_SECRET_NAME}
  rules:
    - host: ${TLS_HOST}
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: ${APP_NAME}
                port:
                  number: 80
EOF

echo "Waiting for rollout..."
kubectl rollout status deployment/"$APP_NAME" -n "$NAMESPACE" --timeout=600s

echo "Deployed. Access with:"
echo "  HTTPS ingress: https://$TLS_HOST (self-signed certificate; configure DNS and an Ingress controller)"
echo "  kubectl port-forward -n $NAMESPACE svc/$APP_NAME 8080:80"
echo "  NodePort access: <NodeIP>:30002"
