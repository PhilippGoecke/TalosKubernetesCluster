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
  APP_USER_PASSWORD: "${APP_PASSWORD}"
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
            - name: APP_USER_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: ${APP_NAME}-secret
                  key: APP_USER_PASSWORD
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
          readinessProbe:
            exec:
              command:
                - /bin/bash
                - -c
                - "echo 'WHENEVER SQLERROR EXIT 1; SET HEADING OFF FEEDBACK OFF PAGESIZE 0; ALTER SESSION SET CONTAINER=FREEPDB1; SELECT 1 FROM DUAL;' | sqlplus -s ${APP_USER}/${APP_PASSWORD}@localhost:1521/FREEPDB1"
            initialDelaySeconds: 60
            periodSeconds: 15
            timeoutSeconds: 10
            failureThreshold: 20
          startupProbe:
            tcpSocket:
              port: 1521
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 60
      volumes:
        - name: oradata
          emptyDir: {}
        - name: dshm
          emptyDir:
            medium: Memory
            sizeLimit: 1Gi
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

echo "Granting privileges (fixes ORA-01031 for PDBADMIN / app user)..."
kubectl exec -i deployment/${APP_NAME} -n ${NAMESPACE} -- sqlplus -s / as sysdba <<SQL
WHENEVER SQLERROR EXIT 1
ALTER SESSION SET CONTAINER=FREEPDB1;
DECLARE n NUMBER;
BEGIN
  SELECT COUNT(*) INTO n FROM dba_users WHERE username = UPPER('${APP_USER}');
  IF n = 0 THEN
    EXECUTE IMMEDIATE 'CREATE USER ${APP_USER} IDENTIFIED BY "${APP_PASSWORD}"';
  END IF;
END;
/
GRANT CREATE SESSION, CONNECT, RESOURCE, UNLIMITED TABLESPACE TO ${APP_USER};
GRANT CREATE SESSION, CONNECT, RESOURCE, UNLIMITED TABLESPACE TO PDBADMIN;
EXIT
SQL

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
