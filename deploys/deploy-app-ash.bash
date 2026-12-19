#!/usr/bin/env bash
set -Eeuo pipefail

# Deploys a Kubernetes Deployment whose init container builds an Ash app
# into a shared volume; the main container runs it.

NAMESPACE="${NAMESPACE:-hello-ash}"
APP_NAME="${APP_NAME:-hello-ash}"
IMAGE="${ELIXIR_IMAGE:-hexpm/elixir:1.18.6-erlang-26.0.2-debian-trixie-20261218-slim}"

command -v kubectl >/dev/null 2>&1 || {
  echo "kubectl is required" >&2
  exit 1
}

manifest="$(mktemp)"
trap 'rm -f "$manifest"' EXIT

cat >"$manifest" <<YAML
apiVersion: v1
kind: Namespace
metadata:
  name: ${NAMESPACE}
---
apiVersion: v1
kind: Service
metadata:
  name: ${APP_NAME}
  namespace: ${NAMESPACE}
spec:
  selector:
    app: ${APP_NAME}
  ports:
    - name: http
      port: 80
      targetPort: 4000
---
apiVersion: v1
kind: Service
metadata:
  name: ${APP_NAME}-nodeport
  namespace: ${NAMESPACE}
spec:
  type: NodePort
  selector:
    app: ${APP_NAME}
  ports:
    - name: http
      port: 80
      targetPort: 4000
      nodePort: 30401
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: ${APP_NAME}
  namespace: ${NAMESPACE}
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
        - name: app
          emptyDir: {}
      initContainers:
        - name: create-app
          image: ${IMAGE}
          workingDir: /workspace
          volumeMounts:
            - name: app
              mountPath: /workspace
          command: ["/bin/sh", "-ec"]
          args:
            - |
              apt update && apt install -y build-essential git
              mix local.hex --force
              mix local.rebar --force

              rm -rf hello_ash
              mix new hello_ash --sup
              cd hello_ash

              cat > mix.exs <<'ELIXIR'
              defmodule HelloAsh.MixProject do
                use Mix.Project

                def project do
                  [
                    app: :hello_ash,
                    version: "0.1.0",
                    elixir: "~> 1.18",
                    start_permanent: Mix.env() == :prod,
                    deps: deps()
                  ]
                end

                def application do
                  [
                    extra_applications: [:logger],
                    mod: {HelloAsh.Application, []}
                  ]
                end

                defp deps do
                  [
                    {:ash, "~> 3.0"},
                    {:plug_cowboy, "~> 2.7"}
                  ]
                end
              end
              ELIXIR

              cat > lib/hello_ash/greeting.ex <<'ELIXIR'
              defmodule HelloAsh.Greeting do
                use Ash.Resource, domain: HelloAsh.Domain

                actions do
                  action :hello, :string do
                    argument :name, :string, default: "World"

                    run fn input, _context ->
                      {:ok, "Hello, #{input.arguments.name}!"}
                    end
                  end
                end
              end
              ELIXIR

              cat > lib/hello_ash/domain.ex <<'ELIXIR'
              defmodule HelloAsh.Domain do
                use Ash.Domain

                resources do
                  resource HelloAsh.Greeting
                end
              end
              ELIXIR

              cat > lib/hello_ash/router.ex <<'ELIXIR'
              defmodule HelloAsh.Router do
                use Plug.Router

                plug :match
                plug :dispatch

                get "/" do
                  input = Ash.ActionInput.for_action(HelloAsh.Greeting, :hello, %{})
                  {:ok, message} = Ash.run_action(input)
                  send_resp(conn, 200, message <> "\\n")
                end

                match _ do
                  send_resp(conn, 404, "Not Found\\n")
                end
              end
              ELIXIR

              cat > lib/hello_ash/application.ex <<'ELIXIR'
              defmodule HelloAsh.Application do
                use Application

                @impl true
                def start(_type, _args) do
                  children = [
                    {Plug.Cowboy,
                     scheme: :http, plug: HelloAsh.Router, options: [port: 4000]}
                  ]

                  Supervisor.start_link(children,
                    strategy: :one_for_one,
                    name: HelloAsh.Supervisor
                  )
                end
              end
              ELIXIR

              MIX_ENV=prod mix do deps.get, compile
      containers:
        - name: app
          image: ${IMAGE}
          imagePullPolicy: IfNotPresent
          workingDir: /workspace/hello_ash
          volumeMounts:
            - name: app
              mountPath: /workspace
          env:
            - name: MIX_ENV
              value: prod
          command: ["mix", "run", "--no-halt"]
          ports:
            - name: http
              containerPort: 4000
          readinessProbe:
            httpGet:
              path: /
              port: http
          livenessProbe:
            httpGet:
              path: /
              port: http
YAML

kubectl apply -f "$manifest"
kubectl -n "$NAMESPACE" rollout status deployment/"$APP_NAME" --timeout=10m

cat <<EOF

Deployed ${APP_NAME} in namespace ${NAMESPACE}.
Open it locally with:
  kubectl -n ${NAMESPACE} port-forward service/${APP_NAME} 8080:80
  curl http://127.0.0.1:8080/
EOF
