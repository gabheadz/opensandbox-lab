#!/bin/sh
# Run the OpenSandbox demo scripts against the existing Kubernetes installation.
# Host-side client: no Docker daemon required.
set -eu

usage() {
    cat <<'EOF'
Usage: scripts/k8s-demo.sh [OPTIONS]

  --check         Run preflight checks only (no sandboxes created)
  --prepare       Pull the demo sandbox images into the cluster and exit
  --all           Run all demo scripts (00 -> 05) and verify cleanup (default)
  --all --verify  Run all scripts and assert the server reports zero sandboxes
  SCRIPT.py       Run one script from demo/, e.g. 03_isolation.py
  --ps            Show BatchSandbox CRs and sandbox pods
  --logs          Follow the OpenSandbox server logs
  -h, --help      Show this help

Environment overrides:
  SANDBOX_DOMAIN, SANDBOX_API_KEY, K8S_CONTEXT,
  K8S_SYSTEM_NAMESPACE, K8S_SANDBOX_NAMESPACE,
  SANDBOX_REQUEST_TIMEOUT_SECONDS, SANDBOX_READY_TIMEOUT_SECONDS,
  SANDBOX_HOLD_SECONDS, LAB_CLEANUP_WAIT_SECONDS, LAB_EXAMPLE_APP,
  K8S_NODE_IP, K8S_GATEWAY_ADDRESS
EOF
}

SELF_DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$SELF_DIR/.." && pwd)
DEMO="$ROOT/demo"
REQ="$DEMO/requirements-k8s.txt"

K8S_CONTEXT="${K8S_CONTEXT:-}"
SYS_NS="${K8S_SYSTEM_NAMESPACE:-opensandbox-system}"
BOX_NS="${K8S_SANDBOX_NAMESPACE:-opensandbox}"
SERVER_DEPLOY="${K8S_SERVER_DEPLOY:-opensandbox-server}"
GATEWAY_DEPLOY="${K8S_GATEWAY_DEPLOY:-opensandbox-ingress-gateway}"
CONTROLLER_DEPLOY="${K8S_CONTROLLER_DEPLOY:-opensandbox-controller-manager}"
SERVER_SVC="${K8S_SERVER_SERVICE:-opensandbox-server}"
GATEWAY_SVC="${K8S_GATEWAY_SERVICE:-opensandbox-ingress-gateway}"
API_KEY_SECRET="${K8S_API_KEY_SECRET:-opensandbox-api-key}"
API_KEY_FIELD="${K8S_API_KEY_SECRET_KEY:-api-key}"
SERVER_CM="${K8S_SERVER_CONFIGMAP:-opensandbox-server-config}"
LOG_DEPLOY="${K8S_LOG_DEPLOY:-opensandbox-server}"

REQUEST_TIMEOUT="${SANDBOX_REQUEST_TIMEOUT_SECONDS:-600}"
READY_TIMEOUT="${SANDBOX_READY_TIMEOUT_SECONDS:-600}"
CLEANUP_WAIT="${LAB_CLEANUP_WAIT_SECONDS:-60}"
HOLD_SECONDS="${SANDBOX_HOLD_SECONDS:-0}"
LAB_EXAMPLE_APP="${LAB_EXAMPLE_APP:-$ROOT/example_app/java-demo}"
RESOURCE_REQUESTS="${SANDBOX_RESOURCE_REQUESTS:-cpu=100m,memory=256Mi}"
RESOURCE_LIMITS="${SANDBOX_RESOURCE_LIMITS:-cpu=2,memory=2Gi}"

ALL_SCRIPTS="00_check.py 01_quickstart.py 02_files_and_python.py 03_isolation.py 04_lifecycle_cleanup.py 05_java_gradle_build.py"

MODE=all
VERIFY=0
SCRIPT=""
if [ "$#" -gt 0 ]; then
    case "$1" in
        --check) MODE=check ;;
        --prepare) MODE=prepare ;;
        --all) MODE=all ;;
        --verify) MODE=all; VERIFY=1 ;;
        --ps) MODE=ps ;;
        --logs) MODE=logs ;;
        -h|--help) usage; exit 0 ;;
        --*) usage >&2; exit 2 ;;
        *) MODE=one; SCRIPT="$1" ;;
    esac
fi
if [ "$#" -ge 2 ]; then
    if [ "$MODE" = all ] && [ "$2" = "--verify" ]; then
        VERIFY=1
    else
        usage >&2
        exit 2
    fi
fi
[ "$#" -le 2 ] || { usage >&2; exit 2; }

kc() {
    if [ -n "$K8S_CONTEXT" ]; then
        kubectl --context "$K8S_CONTEXT" "$@"
    else
        kubectl "$@"
    fi
}

die() {
    echo "ERROR: $*" >&2
    exit 1
}

info() {
    echo "==> $*"
}

need() {
    command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"
}

if [ "$MODE" = ps ]; then
    need kubectl
    if ! kc get namespace "$BOX_NS" >/dev/null 2>&1; then
        echo "Namespace $BOX_NS not found; no sandboxes."
        exit 0
    fi
    kc -n "$BOX_NS" get batchsandboxes,pods -o wide
    exit 0
fi

if [ "$MODE" = logs ]; then
    need kubectl
    exec kc -n "$SYS_NS" logs -f --tail=200 "deploy/$LOG_DEPLOY"
fi

need kubectl
need uv
need curl
need python3

if [ "$MODE" = one ]; then
    case "$SCRIPT" in
        */*|*..*) die "script must be a basename in demo/ (for example 03_isolation.py)" ;;
    esac
    [ -f "$DEMO/$SCRIPT" ] || die "script not found: demo/$SCRIPT"
fi
for _s in $ALL_SCRIPTS; do
    [ -f "$DEMO/$_s" ] || die "missing demo script: demo/$_s"
done
[ -f "$LAB_EXAMPLE_APP/settings.gradle" ] || die "example app not found at $LAB_EXAMPLE_APP (set LAB_EXAMPLE_APP)"

info "Checking Kubernetes context"
kc get --raw=/version --request-timeout=5s >/dev/null 2>&1 \
    || die "cannot reach the Kubernetes context (${K8S_CONTEXT:-current})"

wait_available() {
    _wa_name=$1
    _wa_deadline=$(( $(date +%s) + 30 ))
    while :; do
        _wa_ready=$(kc -n "$SYS_NS" get deploy "$_wa_name" \
            -o jsonpath='{.status.availableReplicas}' 2>/dev/null || true)
        case "$_wa_ready" in
            ''|*[!0-9]*) _wa_ready=0 ;;
        esac
        if [ "$_wa_ready" -ge 1 ]; then
            return 0
        fi
        if [ "$(date +%s)" -ge "$_wa_deadline" ]; then
            die "deployment $SYS_NS/$_wa_name is not available"
        fi
        sleep 1
    done
}
for _d in "$SERVER_DEPLOY" "$GATEWAY_DEPLOY" "$CONTROLLER_DEPLOY"; do
    wait_available "$_d"
done

info "Reading OpenSandbox configuration"
CONFIG=$(kc -n "$SYS_NS" get cm "$SERVER_CM" -o json 2>/dev/null | python3 -c '
import json, sys
print(json.load(sys.stdin).get("data", {}).get("config.toml", ""))
' 2>/dev/null || true)
[ -n "$CONFIG" ] || die "ConfigMap $SYS_NS/$SERVER_CM not found or has no config.toml"

cfg_get() {
    printf '%s\n' "$CONFIG" | awk -v section="$1" -v key="$2" '
        /^[[:space:]]*\[/ {
            line = $0
            sub(/[[:space:]]*#.*/, "", line)
            gsub(/[[:space:]]/, "", line)
            in_section = (line == "[" section "]")
            next
        }
        in_section {
            line = $0
            sub(/[[:space:]]*#.*/, "", line)
            pattern = "^[[:space:]]*" key "[[:space:]]*="
            if (line ~ pattern) {
                sub(/^[^=]*=[[:space:]]*/, "", line)
                gsub(/^"|"$/, "", line)
                sub(/[[:space:]]+$/, "", line)
                print line
                exit
            }
        }
    '
}

RUNTIME_TYPE=$(cfg_get runtime type)
[ "$RUNTIME_TYPE" = "kubernetes" ] \
    || die "OpenSandbox runtime is '${RUNTIME_TYPE:-unknown}', not 'kubernetes'; use Docker mode (make demo)"

WORKLOAD=$(cfg_get kubernetes workload_provider)
[ "$WORKLOAD" = "batchsandbox" ] \
    || die "workload provider '${WORKLOAD:-unknown}' is not supported; expected 'batchsandbox'"

CFG_NS=$(cfg_get kubernetes namespace)
[ "$CFG_NS" = "$BOX_NS" ] \
    || die "configured sandbox namespace '$CFG_NS' != '$BOX_NS'; set K8S_SANDBOX_NAMESPACE"

INGRESS_MODE=$(cfg_get ingress mode)
[ "$INGRESS_MODE" = "gateway" ] \
    || die "ingress mode '${INGRESS_MODE:-unknown}' is not 'gateway'; host access requires gateway mode"

info "Resolving API key"
if [ -n "${SANDBOX_API_KEY:-}" ]; then
    KEY_SOURCE="environment"
else
    SANDBOX_API_KEY=$(kc -n "$SYS_NS" get secret "$API_KEY_SECRET" \
        -o "go-template={{index .data \"$API_KEY_FIELD\" | base64decode}}" 2>/dev/null || true)
    KEY_SOURCE="secret $SYS_NS/$API_KEY_SECRET"
fi
[ -n "$SANDBOX_API_KEY" ] \
    || die "API key is empty; set SANDBOX_API_KEY or check secret $SYS_NS/$API_KEY_SECRET"

NODE_IP="${K8S_NODE_IP:-}"
if [ -z "$NODE_IP" ]; then
    NODE_IP=$(kc get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null | awk '{print $1}' || true)
fi

if [ -n "${SANDBOX_DOMAIN:-}" ]; then
    case "$SANDBOX_DOMAIN" in
        http://*) DOMAIN="${SANDBOX_DOMAIN#http://}"; SERVER_URL="${SANDBOX_DOMAIN%/}" ;;
        https://*) DOMAIN="${SANDBOX_DOMAIN#https://}"; SERVER_URL="${SANDBOX_DOMAIN%/}" ;;
        *) DOMAIN="${SANDBOX_DOMAIN%/}"; SERVER_URL="http://$DOMAIN" ;;
    esac
else
    [ -n "$NODE_IP" ] || die "cannot determine node InternalIP; set SANDBOX_DOMAIN"
    SERVER_NODEPORT=$(kc -n "$SYS_NS" get svc "$SERVER_SVC" \
        -o jsonpath='{.spec.ports[0].nodePort}' 2>/dev/null || true)
    [ -n "$SERVER_NODEPORT" ] || die "service $SYS_NS/$SERVER_SVC has no NodePort; set SANDBOX_DOMAIN"
    DOMAIN="$NODE_IP:$SERVER_NODEPORT"
    SERVER_URL="http://$DOMAIN"
fi
DOMAIN="${DOMAIN%/}"

info "Checking server health and authentication"
HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$SERVER_URL/health" || true)
[ "$HTTP_CODE" = "200" ] || die "server $SERVER_URL/health returned HTTP ${HTTP_CODE:-000}"

AUTH_CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
    -H "OPEN-SANDBOX-API-KEY: $SANDBOX_API_KEY" "$SERVER_URL/v1/sandboxes" || true)
[ "$AUTH_CODE" = "200" ] \
    || die "authenticated /v1/sandboxes returned HTTP ${AUTH_CODE:-000}; check the API key"

VERSION_RAW=$(curl -s --max-time 10 "$SERVER_URL/version" || true)
VERSION=$(printf '%s' "$VERSION_RAW" | python3 -c \
    'import json,sys; print(json.load(sys.stdin).get("version", ""))' 2>/dev/null || true)
if [ -z "$VERSION" ]; then
    VERSION=$(printf '%s' "$VERSION_RAW" | tr -d '[:space:]')
fi
case "$VERSION" in
    1.2.*) : ;;
    *) echo "WARNING: server version '${VERSION:-unknown}' may not match SDK 1.2.0" >&2 ;;
esac

GATEWAY_ADDR="${K8S_GATEWAY_ADDRESS:-$(cfg_get ingress gateway.address)}"
if [ -z "$GATEWAY_ADDR" ]; then
    [ -n "$NODE_IP" ] || die "cannot determine node InternalIP; set K8S_GATEWAY_ADDRESS"
    GW_NODEPORT=$(kc -n "$SYS_NS" get svc "$GATEWAY_SVC" \
        -o jsonpath='{.spec.ports[0].nodePort}' 2>/dev/null || true)
    [ -n "$GW_NODEPORT" ] || die "cannot determine gateway address; set K8S_GATEWAY_ADDRESS"
    GATEWAY_ADDR="$NODE_IP:$GW_NODEPORT"
fi
case "$GATEWAY_ADDR" in
    http://*|https://*) GATEWAY_URL="${GATEWAY_ADDR%/}" ;;
    *) GATEWAY_URL="http://$GATEWAY_ADDR" ;;
esac
GW_CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$GATEWAY_URL/" || true)
[ "$GW_CODE" != "000" ] || die "gateway $GATEWAY_URL is unreachable"

info "Bootstrapping SDK environment (opensandbox 1.2.0)"
if ! SDK_VERSION=$(cd "$DEMO" && uv run --no-project --python 3.12 \
        --with-requirements requirements-k8s.txt \
        python -c 'from importlib.metadata import version; print(version("opensandbox"))'); then
    die "failed to bootstrap the Kubernetes SDK environment"
fi
[ "$SDK_VERSION" = "1.2.0" ] || die "expected opensandbox 1.2.0, got '$SDK_VERSION'"

kc get namespace "$BOX_NS" >/dev/null 2>&1 || die "namespace $BOX_NS not found"

node_has_image() {
    _nhi_image=$1
    _nhi_names=$(kc get nodes \
        -o jsonpath='{range .items[*]}{.status.images[*].names}{"\n"}{end}' 2>/dev/null || true)
    printf '%s\n' "$_nhi_names" | tr ' ' '\n' | grep -Fq "$_nhi_image"
}

prepull_image() {
    _pi_image=$1
    if node_has_image "$_pi_image"; then
        echo "image cached : $_pi_image"
        return 0
    fi
    _pi_slug=$(printf '%s' "$_pi_image" | tr '[:upper:]' '[:lower:]' \
        | tr -c 'a-z0-9' '-' | sed 's/--*/-/g; s/^-//; s/-$//')
    _pi_pod="opensandbox-lab-pull-$_pi_slug-$$"
    info "Pulling sandbox image (first run may take minutes): $_pi_image"
    kc -n "$SYS_NS" delete pod "$_pi_pod" --ignore-not-found --wait=true >/dev/null 2>&1 || true
    kc -n "$SYS_NS" run "$_pi_pod" --image="$_pi_image" --restart=Never \
        --command -- sleep 300 >/dev/null
    if ! kc -n "$SYS_NS" wait --for=condition=Ready "pod/$_pi_pod" --timeout=900s >/dev/null; then
        kc -n "$SYS_NS" describe pod "$_pi_pod" >&2 || true
        kc -n "$SYS_NS" delete pod "$_pi_pod" --ignore-not-found --wait=true >/dev/null 2>&1 || true
        die "failed to pull image $_pi_image"
    fi
    kc -n "$SYS_NS" delete pod "$_pi_pod" --ignore-not-found --wait=true >/dev/null 2>&1 || true
    echo "image ready  : $_pi_image"
}

prepull_images() {
    for _pre_img in alpine:3.20 python:3.12-slim gradle:9.3.0-jdk25; do
        prepull_image "$_pre_img"
    done
}

TMP=$(mktemp -d "${TMPDIR:-/tmp}/opensandbox-lab.XXXXXX") || die "cannot create a temp directory"
trap 'rm -rf "$TMP"' EXIT INT TERM HUP

kc -n "$BOX_NS" get batchsandboxes \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
    | LC_ALL=C sort -u > "$TMP/baseline-crs" || : > "$TMP/baseline-crs"
BASELINE_COUNT=$(wc -l < "$TMP/baseline-crs" | tr -d ' ')

CONTEXT=$(kc config current-context 2>/dev/null || true)
cat <<EOF
context        : ${CONTEXT:-unknown}
server         : $SERVER_URL (version ${VERSION:-unknown})
gateway        : $GATEWAY_URL (HTTP $GW_CODE; 400 is expected without a route header)
sandbox ns     : $BOX_NS (baseline CRs: $BASELINE_COUNT)
api key        : configured via $KEY_SOURCE
sdk            : opensandbox $SDK_VERSION
timeouts       : request=${REQUEST_TIMEOUT}s ready=${READY_TIMEOUT}s cleanup=${CLEANUP_WAIT}s
resources      : requests=$RESOURCE_REQUESTS limits=$RESOURCE_LIMITS
EOF

for _img in alpine:3.20 python:3.12-slim gradle:9.3.0-jdk25; do
    if node_has_image "$_img"; then
        echo "image          : $_img (cached)"
    else
        echo "image          : $_img (not reported cached; run/prepare verifies)"
    fi
done

if [ "$MODE" = check ]; then
    echo "Preflight OK (no sandboxes created)."
    exit 0
fi

if [ "$MODE" = prepare ]; then
    prepull_images
    echo "Images ready. OK"
    exit 0
fi

prepull_images

export SANDBOX_DOMAIN="$DOMAIN"
export SANDBOX_API_KEY
export SANDBOX_REQUEST_TIMEOUT_SECONDS="$REQUEST_TIMEOUT"
export SANDBOX_READY_TIMEOUT_SECONDS="$READY_TIMEOUT"
export SANDBOX_HOLD_SECONDS="$HOLD_SECONDS"
export SANDBOX_RESOURCE_REQUESTS="$RESOURCE_REQUESTS"
export SANDBOX_RESOURCE_LIMITS="$RESOURCE_LIMITS"
export LAB_EXAMPLE_APP

run_script() {
    _rs_script=$1
    info "Running demo/$_rs_script"
    ( cd "$DEMO" && uv run --no-project --python 3.12 \
        --with-requirements requirements-k8s.txt python "$_rs_script" )
}

STATUS=0
if [ "$MODE" = one ]; then
    run_script "$SCRIPT" || STATUS=$?
else
    for _s in $ALL_SCRIPTS; do
        run_script "$_s" || { STATUS=$?; break; }
    done
fi

info "Checking for leaked sandboxes"
_deadline=$(( $(date +%s) + CLEANUP_WAIT ))
while :; do
    kc -n "$BOX_NS" get batchsandboxes \
        -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null \
        | LC_ALL=C sort -u > "$TMP/current-crs" || : > "$TMP/current-crs"
    LC_ALL=C comm -13 "$TMP/baseline-crs" "$TMP/current-crs" > "$TMP/leaked-crs"
    [ -s "$TMP/leaked-crs" ] || break
    if [ "$(date +%s)" -ge "$_deadline" ]; then
        break
    fi
    sleep 2
done

if [ -s "$TMP/leaked-crs" ]; then
    echo "WARNING: sandboxes from this run are still present:" >&2
    sed 's/^/  - /' "$TMP/leaked-crs" >&2
    echo "Inspect with: make k8s-ps" >&2
    echo "Delete one with: kubectl -n $BOX_NS delete batchsandbox <id>" >&2
    [ "$STATUS" -ne 0 ] || STATUS=1
else
    echo "No sandbox CRs leaked. OK"
fi

if [ "$VERIFY" -eq 1 ]; then
    if [ "$BASELINE_COUNT" -ne 0 ]; then
        echo "Baseline had $BASELINE_COUNT sandbox(es); skipping totalItems==0 assertion (CR diff is authoritative)."
    else
        info "Verifying the server reports zero sandboxes"
        _deadline=$(( $(date +%s) + CLEANUP_WAIT ))
        while :; do
            _resp=$(curl -s --max-time 10 -H "OPEN-SANDBOX-API-KEY: $SANDBOX_API_KEY" \
                "$SERVER_URL/v1/sandboxes?page=1&pageSize=1" || true)
            _total=$(printf '%s' "$_resp" | python3 -c \
                'import json,sys; d=json.load(sys.stdin); p=d.get("pagination") or {}; print(p.get("totalItems", d.get("totalItems", "unknown")))' \
                2>/dev/null || echo unknown)
            case "$_total" in
                0)
                    echo "Server reports 0 sandboxes. OK"
                    break
                    ;;
                unknown)
                    echo "WARNING: could not parse the sandbox list total; relying on the CR diff" >&2
                    break
                    ;;
            esac
            if [ "$(date +%s)" -ge "$_deadline" ]; then
                echo "ERROR: server still reports $_total sandbox(es)" >&2
                STATUS=1
                break
            fi
            sleep 2
        done
    fi
fi

if [ "$STATUS" -ne 0 ]; then
    echo "Kubernetes demo FAILED (exit $STATUS)" >&2
else
    echo "Kubernetes demo PASSED"
fi
exit "$STATUS"
