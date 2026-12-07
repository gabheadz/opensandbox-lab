# OpenSandbox Local Docker Lab

A self-contained, local demonstration of [OpenSandbox](https://github.com/opensandbox-group/OpenSandbox) — a sandbox platform for AI agents — running entirely with Docker on macOS (Apple Silicon included).

The lab starts an OpenSandbox lifecycle server in a container, then runs a scripted CLI walkthrough from a second container. Sandboxes are real Docker containers created on the host daemon: they can run shell commands, execute Python, and hold files, while staying isolated from each other and from the host.

## What it demonstrates

| Script | Shows |
| --- | --- |
| `00_check.py` | Server connectivity and API-key configuration |
| `01_quickstart.py` | Create a sandbox, read its state/expiry, run commands, capture stdout/stderr/exit codes, destroy |
| `02_files_and_python.py` | Upload files, read them back, execute a Python script, handle a failing process |
| `03_isolation.py` | Two sandboxes: separate filesystems and hostnames; one cannot read the other's file |
| `04_lifecycle_cleanup.py` | Inspect a sandbox, renew its expiry, destroy it |
| `05_java_gradle_build.py` | Upload `example_app/java-demo`, compile and test it with Java 25 + Gradle 9.3.0, parse the JUnit XML, check the boot jar |

Every script destroys its sandboxes in a `finally` block. `make verify` additionally asserts that no `sandbox-*` containers leak.

## Architecture

```
macOS host
├── 127.0.0.1:8090 ──> opensandbox-server (Compose, FastAPI)
│                        └── /var/run/docker.sock (host Docker daemon)
├── demo container (Compose profile "demo")
│     SANDBOX_DOMAIN=opensandbox-server:8090
│     └── Python SDK ──HTTP──> sandbox execd at host.docker.internal:<40000-60000>
└── sandbox containers (host daemon): sandbox-<id>
      images: alpine:3.20, python:3.12-slim, gradle:9.3.0-jdk25
```

The server runs in a container but creates **sibling** sandbox containers on the host Docker daemon through the mounted socket. Sandbox endpoints are published on host ports in `40000-60000`.

**Why is the demo client also a container?** The server returns sandbox endpoints using `host.docker.internal` (set via `[docker] host_ip`). macOS hosts cannot resolve that name, so the client must run in a container on the Compose network, where it resolves to the Docker host. The demo service is therefore run with `docker compose run`, not from the host shell.

## Prerequisites

- Docker Desktop (or another Docker engine) with Compose v2+. Tested with Docker 29.2 and Compose 5.0.1.
- `make` and `curl` on the host.
- Disk space for images: `opensandbox/server`, `opensandbox/execd`, `opensandbox/egress`, `alpine:3.20`, `python:3.12-slim`, `gradle:9.3.0-jdk25`, plus the local demo image.
- No host Python/uv installation is required.

## Quickstart

```sh
make prepare   # pull all images and build the demo client
make up        # start the server and wait for its health check
make demo      # run scripts 00 -> 04 in one container
```

Expected tail of `make demo`:

```
PASS: 00 connectivity
...
PASS: 01 quickstart
...
PASS: 02 files and python
...
PASS: 03 isolation
...
PASS: 04 lifecycle and cleanup
...
PASS: 05 java gradle build
```

`make demo` includes the Java build, which downloads Gradle dependencies into a fresh sandbox and takes roughly 2–3 minutes. Run the other scripts individually if you want a quicker walkthrough.

Useful targets:

```sh
make ps                        # lab services + live sandbox-* containers
make logs                      # follow server logs
make run SCRIPT=01_quickstart.py
make verify                    # demo + health + no-leaked-sandboxes assertion
make down                      # stop the lab
make clean                     # down + remove leftover sandbox-* containers
```

### Watch sandboxes while the demo runs

```sh
# Terminal 1
SANDBOX_HOLD_SECONDS=30 make run SCRIPT=03_isolation.py

# Terminal 2
make ps
```

During the hold, `make ps` shows two `sandbox-*` containers, each mapping host ports in `40000-60000` to container ports `8080` and `44772`. When the script exits, they are gone.

## Java 25 / Gradle 9.3.0 build demo

`example_app/java-demo` is a scaffolded clean-architecture Gradle project (Spring Boot, Reactor, Lombok, JUnit 5) targeting Java 25. Script `05_java_gradle_build.py`:

1. Uploads the project into `/workspace/java-demo` in a fresh `gradle:9.3.0-jdk25` sandbox.
2. Verifies the sandbox toolchain (`openjdk 25…`, `Gradle 9.3.0`).
3. Runs `gradle build --no-daemon --console=plain -x pitest -x jacocoTestReport` — compile, unit tests, and boot jar, without the slower mutation/coverage tasks.
4. Parses `applications/app-service/build/test-results/test/*.xml` and asserts zero failures/errors/skips.
5. Checks `applications/app-service/build/libs/java-demo.jar`.

The sandbox has outbound network access to resolve Gradle plugins and Maven dependencies; the first build in a fresh sandbox takes roughly 2–3 minutes.

```sh
make run SCRIPT=05_java_gradle_build.py
# or hold the sandbox open for inspection:
SANDBOX_HOLD_SECONDS=30 make run SCRIPT=05_java_gradle_build.py
```

The project itself can also be built outside the sandbox with its wrapper (`./gradlew build`).

## Configuration

### `config/sandbox.toml`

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

### API key

`docker-compose.yaml` sets `OPENSANDBOX_SERVER_API_KEY` on the server and `SANDBOX_API_KEY` on the client. The default is `opensandbox-lab-local-key`. Override both by copying `.env.example` to `.env` and editing `SANDBOX_API_KEY`. Never set it to an empty string — the server's env override is presence-based.

The `/health` endpoint is unauthenticated; lifecycle endpoints (`/v1/sandboxes`) require the `OPEN-SANDBOX-API-KEY` header.

### Version pins

- Server / execd / egress: `release-1.3.0`
- Python SDK: `opensandbox==1.3.0`
- Sandbox images: `alpine:3.20`, `python:3.12-slim`, `gradle:9.3.0-jdk25`

Keep the SDK and server versions aligned when bumping.

## Security notes

This is a **local lab**, not a hardened deployment.

- The server container has `/var/run/docker.sock` mounted. Anything that can talk to the server API has root-equivalent control of the host Docker daemon. Do not expose port `8090` beyond localhost.
- The server API is bound to `127.0.0.1:8090` and protected with a demo API key. Change the key if you reuse this setup.
- Sandbox containers publish ports on `0.0.0.0:40000-60000` via the host daemon (required by the Docker Desktop networking topology). Treat the machine as trusted while the lab is running.
- Sandboxes are not a substitute for a security boundary against hostile code; OpenSandbox's hardened runtimes (gVisor, Kata, Firecracker) are out of scope for this demo.
- `make clean` removes leftover sandbox containers but not the pulled images.

## Troubleshooting

- **First run is slow** — pulling server/execd/egress and sandbox images. `make prepare` warms the cache.
- **Server never becomes healthy** — `make logs`; check `docker compose ps`. The health check uses the server image's bundled Python against `http://127.0.0.1:8090/health`.
- **Sandbox stuck in `Pending`** — in another terminal, `docker ps -a` and `make logs`. Most often the `execd` image is missing or still pulling.
- **Transient `retrying GET .../ping` warnings** — normal during sandbox startup while the published execd port becomes reachable; the SDK retries and the scripts proceed.
- **Gradle dependency resolution fails** — the Java sandbox needs outbound internet for the Gradle plugin portal and Maven Central. Check `make logs` and the sandbox's network reachability; the lab config leaves sandbox egress open.
- **Config changes not picked up** — Compose may not recreate the server on a config-file edit: `make down && make up`.
- **Port conflict on 8090** — stop the conflicting service or change the published port and `SANDBOX_DOMAIN` together. If ports in `40000-60000` are busy, adjust `port_range_*` in `config/sandbox.toml`.
- **`No services to build` warnings** — harmless Compose notices emitted while waiting on the server.

## Layout

```
opensandbox-lab/
├── Makefile
├── docker-compose.yaml
├── config/sandbox.toml
├── demo/
│   ├── Dockerfile
│   ├── requirements.txt
│   ├── lab_common.py
│   └── 00_check.py … 05_java_gradle_build.py
├── example_app/java-demo/       # Java 25 / Gradle 9.3.0 sample project
└── .env.example
```

## References

- [OpenSandbox repository](https://github.com/opensandbox-group/OpenSandbox)
- [Getting started](https://open-sandbox.ai/getting-started/)
- [Server configuration reference](https://github.com/opensandbox-group/OpenSandbox/blob/release-1.3.0/server/configuration.md)
- [Python SDK](https://github.com/opensandbox-group/OpenSandbox/tree/release-1.3.0/sdks/sandbox/python)
- [opensandbox on PyPI](https://pypi.org/project/opensandbox/)
