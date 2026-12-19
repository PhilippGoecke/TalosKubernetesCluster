#!/usr/bin/env bash
set -euo pipefail

# Configuration variables
NAMESPACE="${NAMESPACE:-oracle}"
APP_NAME="${APP_NAME:-oracle-db}"
DB_PASSWORD="${DB_PASSWORD:-OracleFree123}"
APP_USER="${APP_USER:-dbuser}"
APP_PASSWORD="${APP_PASSWORD:-dbpassword}"
IMAGE="${IMAGE:-container-registry.oracle.com/database/free:latest}"

echo "Deploying Oracle Database Free (${IMAGE}) into namespace '${NAMESPACE}' with user '${APP_USER}'..."

kubectl apply -f - <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: ${NAMESPACE}
---
apiVersion: v1
kind: Secret
metadata:
  name: ${APP_NAME}-secret
  namespace: ${NAMESPACE}
type: Opaque
stringData:
  ORACLE_PWD: "${DB_PASSWORD}" # SYS password
  ORACLE_PASSWORD: "${DB_PASSWORD}" # PDBADMIN password
  APP_USER: "${APP_USER}"
  APP_PASSWORD: "${APP_PASSWORD}"
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: ${APP_NAME}-init-scripts
  namespace: ${NAMESPACE}
data:
  01_create_user.sh: |
    #!/bin/bash
    set -e
    sqlplus -s / as sysdba <<EOSQL
      SET ECHO ON TERMOUT ON;
      ALTER SESSION SET CONTAINER = FREEPDB1;
      CREATE USER ${APP_USER} PROFILE DEFAULT IDENTIFIED BY "${APP_PASSWORD}" DEFAULT TABLESPACE USERS TEMPORARY TABLESPACE TEMP ACCOUNT UNLOCK;
      ALTER USER ${APP_USER} QUOTA UNLIMITED ON USERS;
      GRANT CREATE SESSION TO ${APP_USER};
      GRANT CREATE SEQUENCE TO ${APP_USER};
      GRANT CREATE TABLE TO ${APP_USER};
      GRANT CREATE VIEW TO ${APP_USER};
      GRANT UNLIMITED TABLESPACE TO ${APP_USER};
      GRANT ALTER SESSION TO ${APP_USER};
      GRANT CREATE SYNONYM TO ${APP_USER};
      GRANT QUERY REWRITE TO ${APP_USER};
      ALTER SYSTEM REGISTER;
      SELECT USERNAME, LOCK_DATE, EXPIRY_DATE, CREATED FROM DBA_USERS WHERE ORACLE_MAINTAINED = 'N' ORDER BY 1;
      EXIT;
    EOSQL
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${APP_NAME}
  namespace: ${NAMESPACE}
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
      securityContext:
        fsGroup: 54321
        fsGroupChangePolicy: OnRootMismatch
      initContainers:
        - name: prepare-oradata
          image: busybox:1.36
          command:
            - sh
            - -c
            - mkdir -p /opt/oracle/oradata && chown 54321:54321 /opt/oracle/oradata && chmod 2775 /opt/oracle/oradata
          securityContext:
            runAsUser: 0
          volumeMounts:
            - name: oradata
              mountPath: /opt/oracle/oradata
      containers:
        - name: oracle-free
          image: ${IMAGE}
          ports:
            - containerPort: 1521
              name: listener
          env:
            - name: ORACLE_PWD
              valueFrom:
                secretKeyRef:
                  name: ${APP_NAME}-secret
                  key: ORACLE_PWD
            - name: APP_USER
              valueFrom:
                secretKeyRef:
                  name: ${APP_NAME}-secret
                  key: APP_USER
            - name: APP_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: ${APP_NAME}-secret
                  key: APP_PASSWORD
          resources:
            requests:
              memory: "2Gi"
              cpu: "1000m"
            limits:
              memory: "4Gi"
              cpu: "2000m"
          volumeMounts:
            - name: oradata
              mountPath: /opt/oracle/oradata
            - name: dshm
              mountPath: /dev/shm
            - name: init-scripts
              mountPath: /opt/oracle/scripts/setup
          readinessProbe:
            exec:
              command:
                - /bin/bash
                - -c
                - "echo 'SELECT 1 FROM DUAL;' | sqlplus -s ${APP_USER}/${APP_PASSWORD}@localhost:1521/FREEPDB1 | grep -q 1"
            initialDelaySeconds: 60
            periodSeconds: 15
            timeoutSeconds: 10
            failureThreshold: 20
      volumes:
        - name: oradata
          emptyDir: {}
        - name: dshm
          emptyDir:
            medium: Memory
            sizeLimit: 1Gi
        - name: init-scripts
          configMap:
            name: ${APP_NAME}-init-scripts
            defaultMode: 0755
---
apiVersion: v1
kind: Service
metadata:
  name: ${APP_NAME}
  namespace: ${NAMESPACE}
spec:
  type: ClusterIP
  ports:
    - port: 1521
      targetPort: 1521
      protocol: TCP
      name: listener
  selector:
    app: ${APP_NAME}
---
apiVersion: v1
kind: Service
metadata:
  name: ${APP_NAME}-nodeport
  namespace: ${NAMESPACE}
spec:
  type: NodePort
  externalTrafficPolicy: Cluster
  ports:
    - port: 1521
      targetPort: 1521
      nodePort: 31521
      protocol: TCP
      name: listener
  selector:
    app: ${APP_NAME}
EOF

echo "Waiting for Oracle Database Free pod to become Ready (full image initialization may take 3-5 minutes)..."
kubectl rollout status deployment/${APP_NAME} -n ${NAMESPACE} --timeout=600s

echo ""
echo "✅ Oracle Database Free is up and running!"
echo "------------------------------------------------------------"
echo "Internal Cluster Host : ${APP_NAME}.${NAMESPACE}.svc.cluster.local"
echo "Port : 1521"
echo "PDB Service Name : FREEPDB1"
echo "App User / Password : ${APP_USER} / ${APP_PASSWORD}"
echo "Admin User / Password : SYS (or SYSTEM) / ${DB_PASSWORD}"
echo ""
echo "To connect locally via port-forwarding:"
echo " kubectl port-forward svc/${APP_NAME} 1521:1521 -n ${NAMESPACE}"
echo " sqlplus ${APP_USER}/${APP_PASSWORD}@localhost:1521/FREEPDB1"
echo "NodePort service: ${APP_NAME}-nodeport (port 31521)"
NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="ExternalIP")].address}' 2>/dev/null)
if [[ -z "${NODE_IP}" ]]; then
  NODE_IP=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null)
fi
echo "Remote SQL*Plus example: sqlplus ${APP_USER}/${APP_PASSWORD}@${NODE_IP:-<node-ip>}:31521/FREEPDB1"
