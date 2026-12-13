# OpenSandbox Local Lab — Docker and Kubernetes

A self-contained demonstration of [OpenSandbox](https://github.com/opensandbox-group/OpenSandbox) — a sandbox platform for AI agents — with two interchangeable run modes:

- **Docker mode:** a Compose-managed OpenSandbox server and a containerized demo client.
- **Kubernetes mode:** the existing OpenSandbox Helm release in a local k3s cluster, driven from the host with `uv`.

Both modes run the same six scripts: sandbox lifecycle, shell commands, file upload/download, Python execution, two-sandbox isolation, and a Java 25 / Gradle 9.3.0 build.

## Modes

| Mode | OpenSandbox server | Demo client | SDK | Docker required? |
| --- | --- | --- | --- | --- |
| Docker | Compose `opensandbox/server:release-1.3.0` at `127.0.0.1:8090` | Container on `opensandbox-net` | `1.3.0` | Yes |
| Kubernetes | Existing Helm release `1.2.0` at `192.168.64.2:30080` | Host scripts via `uv` | `1.2.0` | No |

The current Colima profile is `containerd+k3s` and has **no Docker daemon**, so Kubernetes mode is the one that runs as-is. Docker mode remains available when a Docker-capable daemon is active.

## What it demonstrates

| Script | Shows |
| --- | --- |
| `00_check.py` | Server connectivity and API-key configuration |
| `01_quickstart.py` | Create a sandbox, read its state/expiry, run commands, capture stdout/stderr/exit codes, destroy |
| `02_files_and_python.py` | Upload files, read them back, execute a Python script, handle a failing process |
| `03_isolation.py` | Two sandboxes: separate filesystems and hostnames; one cannot read the other's file |
| `04_lifecycle_cleanup.py` | Inspect a sandbox, renew its expiry, destroy it |
| `05_java_gradle_build.py` | Upload `example_app/java-demo`, compile and test it with Java 25 + Gradle 9.3.0, parse the JUnit XML, check the boot jar |

Every script destroys its sandboxes in a `finally` block. `make verify` (Docker) and `make k8s-verify` (Kubernetes) additionally assert that no sandboxes leak.

## Architecture

### Docker mode

```
macOS host
├── 127.0.0.1:8090 ──> opensandbox-server (Compose, FastAPI)
│                        └── /var/run/docker.sock (host Docker daemon)
├── demo container (Compose profile "demo")
│     SANDBOX_DOMAIN=opensandbox-server:8090
│     └── Python SDK 1.3.0 ──HTTP──> sandbox execd at host.docker.internal:<40000-60000>
└── sandbox containers (host daemon): sandbox-<id>
      images: alpine:3.20, python:3.12-slim, gradle:9.3.0-jdk25
```

The server creates **sibling** sandbox containers on the host Docker daemon through the mounted socket. The client must be containerized because macOS hosts cannot resolve `host.docker.internal`, which the server uses for sandbox endpoints.

### Kubernetes mode

```
macOS host
├── uv run (SDK 1.2.0)
│     ├── HTTP ──> 192.168.64.2:30080  (server NodePort)
│     └── HTTP + route headers ──> 192.168.64.2:30081  (ingress gateway NodePort)
├── kubectl ──> namespace opensandbox
│                BatchSandbox CRs -> sandbox pods (execd injected)
└── opensandbox-system
     server + controller + ingress gateway (Helm release 1.2.0)
```

The server runs the Kubernetes runtime and exposes sandboxes through the ingress gateway (`[ingress] mode="gateway"`, header routing). The SDK automatically attaches the gateway route headers to command/file requests. An unauthenticated request to the gateway root returns HTTP 400 — expected.

## Prerequisites

### Docker mode

- Docker Desktop or another Docker engine with Compose v2+. Tested with Docker 29.2 / Compose 5.0.1.
- `make` and `curl`.
- Disk space for the server/execd/egress images, sandbox images, and the local demo image.
- No host Python/uv installation required.

### Kubernetes mode

- A running OpenSandbox Helm release (tested: `opensandbox` 1.2.0 in `opensandbox-system`).
- `kubectl` pointing at the cluster (tested context `colima`, node `192.168.64.2`).
- Host access to the server NodePort (30080) and gateway NodePort (30081).
- `uv`, `python3`, `curl`, and `make` on the host. **No Docker daemon needed.**
- The API key is read automatically from `opensandbox-system/opensandbox-api-key`; no key is committed to the repo.

## Quickstart

### Docker mode

```sh
make prepare   # pull images and build the demo client
make up        # start the server and wait for health
make demo      # run scripts 00 -> 05
```

Useful targets:

```sh
make ps                        # lab services + live sandbox-* containers
make logs                      # follow server logs
make run SCRIPT=01_quickstart.py
make verify                    # demo + health + no-leaked-sandboxes assertion
make down                      # stop the lab
make clean                     # down + remove leftover sandbox-* containers
```

### Kubernetes mode

```sh
kubectl config use-context colima
make k8s-check     # preflight: context, deployments, config, health, auth, gateway, SDK
make k8s-prepare   # pull sandbox images into the cluster (first run)
make k8s-demo      # run scripts 00 -> 05 against Kubernetes
make k8s-verify    # demo + CR/API cleanup assertions
```

Useful targets:

```sh
make k8s-ps                    # BatchSandbox CRs + sandbox pods
make k8s-logs                  # follow the OpenSandbox server logs
make k8s-run SCRIPT=03_isolation.py
```

Overrides:

```sh
SANDBOX_DOMAIN=192.168.64.2:30080 make k8s-check
SANDBOX_API_KEY=... make k8s-check          # instead of reading the secret
K8S_CONTEXT=colima make k8s-check
SANDBOX_HOLD_SECONDS=60 make k8s-run SCRIPT=03_isolation.py
```

`make k8s-demo` automatically ensures the sandbox images are cached; `make k8s-prepare` does it explicitly. This matters because the server's Kubernetes runtime enforces a 60-second pod-ready timeout: a cold pull of `gradle:9.3.0-jdk25` (~1 GB) would otherwise fail before the sandbox is Running.

### Watch sandboxes while the demo runs

Docker:

```sh
SANDBOX_HOLD_SECONDS=30 make run SCRIPT=03_isolation.py
# another terminal:
make ps
```

Kubernetes:

```sh
SANDBOX_HOLD_SECONDS=60 make k8s-run SCRIPT=03_isolation.py
# another terminal:
make k8s-ps
```

The hold helper prints "make ps" from the shared Python code; in Kubernetes use `make k8s-ps`. You should see two BatchSandbox CRs and their pods, which disappear after the script exits.

## Java 25 / Gradle 9.3.0 build demo

`example_app/java-demo` is a scaffolded clean-architecture Gradle project (Spring Boot, Reactor, Lombok, JUnit 5) targeting Java 25. Script `05_java_gradle_build.py`:

1. Uploads the project into `/workspace/java-demo` in a fresh `gradle:9.3.0-jdk25` sandbox.
2. Verifies the toolchain (`openjdk 25…`, `Gradle 9.3.0`).
3. Runs `gradle build --no-daemon --console=plain -x pitest -x jacocoTestReport` — compile, unit tests, and boot jar, without mutation/coverage tasks.
4. Parses `applications/app-service/build/test-results/test/*.xml` and asserts zero failures/errors/skips.
5. Checks `applications/app-service/build/libs/java-demo.jar`.

The sandbox resolves Gradle plugins and Maven dependencies over the network. The first build in a fresh sandbox takes roughly 2–3 minutes.

```sh
# Docker
make run SCRIPT=05_java_gradle_build.py

# Kubernetes
make k8s-run SCRIPT=05_java_gradle_build.py
```

The project can also be built outside the sandbox with its wrapper (`./gradlew build`).

## Configuration

### Docker configuration

`config/sandbox.toml`:

| Key | Value | Why |
| --- | --- | --- |
| `[server] port` | `8090` | Server API port (bound to `127.0.0.1` by Compose) |
| `[proxy] resolve_internal` | `false` | Server is containerized; use host-published sandbox ports |
| `[runtime] execd_image` | `opensandbox/execd:release-1.3.0` | Injected into every sandbox |
| `[egress] image` | `opensandbox/egress:release-1.3.0` | Egress gateway image |
| `[docker] host_ip` | `host.docker.internal` | Endpoint host returned to in-container clients |
| `[docker] publish_host` | `0.0.0.0` | Loopback-only publishes are unreachable from containers on Docker Desktop macOS |
| `[docker] port_range_*` | `40000-60000` | Host ports allocated per sandbox |
| `[ingress] mode` | `direct` | Clients talk straight to sandbox ports |

Docker API key: `docker-compose.yaml` sets `OPENSANDBOX_SERVER_API_KEY` on the server and `SANDBOX_API_KEY` on the client. The default is `opensandbox-lab-local-key`. Override both via `.env` (copy `.env.example`). Never set it to an empty string.

### Kubernetes configuration

`scripts/k8s-demo.sh` reads the cluster at runtime; nothing is evaluated at Make parse time.

| Variable | Default | Purpose |
| --- | --- | --- |
| `K8S_CONTEXT` | current context | kubectl context |
| `SANDBOX_DOMAIN` | node InternalIP + server NodePort | Lifecycle server address (scheme optional) |
| `SANDBOX_API_KEY` | secret `opensandbox-api-key` key `api-key` | API key override; never printed |
| `K8S_SYSTEM_NAMESPACE` | `opensandbox-system` | OpenSandbox control-plane namespace |
| `K8S_SANDBOX_NAMESPACE` | `opensandbox` | Namespace containing BatchSandbox CRs/pods |
| `SANDBOX_REQUEST_TIMEOUT_SECONDS` | `600` | Management/upload request timeout |
| `SANDBOX_READY_TIMEOUT_SECONDS` | `600` | SDK readiness polling budget |
| `SANDBOX_RESOURCE_REQUESTS` | `cpu=100m,memory=256Mi` | Kubernetes pod requests; low values let two sandboxes fit on a 4-CPU node |
| `SANDBOX_RESOURCE_LIMITS` | `cpu=2,memory=2Gi` | Kubernetes pod limits |
| `SANDBOX_HOLD_SECONDS` | `0` | Keep sandboxes alive for `make k8s-ps` |
| `LAB_CLEANUP_WAIT_SECONDS` | `60` | Leak-check polling window |
| `LAB_EXAMPLE_APP` | `$ROOT/example_app/java-demo` | Host path uploaded by the Java demo |

The server's Kubernetes runtime defaults each sandbox to 1 CPU / 2 GiB requests, which prevents two sandboxes from scheduling on this 4-CPU node (system pods already reserve ~2.2 CPU). The lab therefore sends explicit low requests with 2 CPU / 2 GiB limits. Docker mode ignores these variables.

### Version pins

- Docker: server/execd/egress `release-1.3.0`; SDK `opensandbox==1.3.0` (`demo/requirements.txt`).
- Kubernetes: Helm release/server/execd `1.2.0`; SDK `opensandbox==1.2.0` (`demo/requirements-k8s.txt`).

Keep each mode's SDK aligned with its server. Do not share requirements files across modes.

## Cleanup and leak verification

Docker: every script destroys its sandboxes; `make verify` asserts no `sandbox-*` containers remain.

Kubernetes:

- The runner snapshots the BatchSandbox CR names **before** the run and diffs the set afterward. Pre-existing sandboxes are ignored and never touched.
- `make k8s-verify` additionally asserts the server reports `totalItems == 0` when the baseline was empty.
- Nothing is deleted automatically. If a script is interrupted, inspect with `make k8s-ps` and delete only the specific leftover ID:
  ```sh
  kubectl -n opensandbox delete batchsandbox <sandbox-id>
  ```

## Troubleshooting

Docker:

- **First run is slow** — `make prepare` warms the server/execd/egress/sandbox image cache.
- **Server never becomes healthy** — `make logs`; check `docker compose ps`.
- **Sandbox stuck in `Pending`** — `docker ps -a`; usually the execd image is missing or pulling.
- **Transient `retrying GET .../ping` warnings** — normal during startup; the SDK retries.
- **Gradle dependency resolution fails** — the Java sandbox needs internet for the plugin portal and Maven Central.
- **Config changes not picked up** — `make down && make up`.
- **Port conflict** — free 8090 or adjust `port_range_*` in `config/sandbox.toml`.
- **`No services to build` warnings** — harmless Compose notices.

Kubernetes:

- **401 from preflight** — check `opensandbox-system/opensandbox-api-key` or pass `SANDBOX_API_KEY`.
- **Pods stuck `Pending` / server returns `POD_READY_TIMEOUT`** — inspect `kubectl -n opensandbox describe pod <id>-0`; look for `Insufficient cpu` and the image pull state. `make k8s-prepare` caches images before the 60-second pod-ready timeout. The lab's low requests avoid CPU scheduling failures.
- **Gateway root returns 400** — expected without a route header; the SDK adds it. If sandbox commands fail with routing errors, check `[ingress] mode="gateway"`, `gateway.address`, and the SDK version.
- **Gradle egress failures** — node internet is necessary but not sufficient if an egress policy blocks the sandbox; inspect server/controller logs.
- **CRs stuck `Terminating`** — inspect controller logs; do not delete unrelated sandboxes.
- **No Docker daemon** — expected in the current Colima `containerd+k3s` profile. Use Kubernetes mode; switching to Docker mode is a separate environment change that stops the k3s cluster.

## Security notes

This is a **local lab**, not a hardened deployment.

- Docker mode mounts `/var/run/docker.sock` into the server; anything that can call the API has root-equivalent host Docker access. The API is bound to `127.0.0.1:8090`.
- Kubernetes mode exposes the server and gateway as NodePorts on the node network (`192.168.64.2:30080/30081`). Keep the cluster local; do not expose these ports publicly.
- The Kubernetes API key lives in the `opensandbox-api-key` Secret. The runner reads it at runtime, never prints it, and does not send it into sandbox execd traffic.
- There are no NetworkPolicies or quotas in this local cluster; treat the host and cluster as trusted.
- Sandboxes are not a security boundary against hostile code; hardened runtimes (gVisor, Kata, Firecracker) are out of scope.
- `make clean` / manual deletion remove lab containers or sandboxes, not pulled images.

## Layout

```
opensandbox-lab/
├── Makefile
├── docker-compose.yaml
├── config/sandbox.toml
├── demo/
│   ├── Dockerfile
│   ├── requirements.txt          # Docker SDK 1.3.0
│   ├── requirements-k8s.txt      # Kubernetes SDK 1.2.0
│   ├── lab_common.py
│   └── 00_check.py … 05_java_gradle_build.py
├── scripts/
│   └── k8s-demo.sh               # Kubernetes preflight/runner/cleanup
├── example_app/java-demo/        # Java 25 / Gradle 9.3.0 sample project
└── .env.example
```

## References

- [OpenSandbox repository](https://github.com/opensandbox-group/OpenSandbox)
- [Getting started](https://open-sandbox.ai/getting-started/)
- [Kubernetes deployment](https://open-sandbox.ai/deployment/)
- [Docker configuration reference](https://github.com/opensandbox-group/OpenSandbox/blob/release-1.3.0/server/configuration.md)
- [Kubernetes server chart values](https://github.com/opensandbox-group/OpenSandbox/blob/release-1.2.0/manifests/charts/server/values.yaml)
- [Python SDK 1.2.0](https://github.com/opensandbox-group/OpenSandbox/tree/release-1.2.0/sdks/sandbox/python)
- [opensandbox on PyPI](https://pypi.org/project/opensandbox/)
