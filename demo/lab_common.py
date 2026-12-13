"""Shared helpers for the OpenSandbox demo scripts."""

from __future__ import annotations

import os
import time
import urllib.error
import urllib.request
from datetime import timedelta

from opensandbox import Sandbox
from opensandbox.config import ConnectionConfig
from opensandbox.models import OutputMessage

DEFAULT_DOMAIN = "localhost:8090"


def server_domain() -> str:
    """Return the server domain without a URL scheme."""
    raw = os.getenv("SANDBOX_DOMAIN", DEFAULT_DOMAIN).strip()
    for prefix in ("http://", "https://"):
        if raw.startswith(prefix):
            raw = raw[len(prefix) :]
    return raw.rstrip("/")


def connection_config() -> ConnectionConfig:
    return ConnectionConfig(
        domain=server_domain(),
        protocol="http",
        api_key=os.getenv("SANDBOX_API_KEY") or None,
        request_timeout=timedelta(
            seconds=_float_env("SANDBOX_REQUEST_TIMEOUT_SECONDS", 180)
        ),
    )


async def create_sandbox(image: str, *, timeout_minutes: float = 5) -> Sandbox:
    return await Sandbox.create(
        image,
        connection_config=connection_config(),
        timeout=timedelta(minutes=timeout_minutes),
        ready_timeout=ready_timeout(),
        resource=_resource_map("SANDBOX_RESOURCE_LIMITS"),
        resource_requests=_resource_map("SANDBOX_RESOURCE_REQUESTS"),
    )


def _resource_map(name: str) -> dict[str, str] | None:
    """Parse 'cpu=100m,memory=256Mi' style env values for sandbox resources."""
    raw = os.getenv(name, "").strip()
    if not raw:
        return None
    resources: dict[str, str] = {}
    for item in raw.split(","):
        key, sep, value = item.partition("=")
        if sep and key.strip() and value.strip():
            resources[key.strip()] = value.strip()
    return resources or None


def ready_timeout() -> timedelta:
    return timedelta(seconds=_float_env("SANDBOX_READY_TIMEOUT_SECONDS", 180))


def wait_for_server(timeout_seconds: float | None = None) -> None:
    """Poll the unauthenticated /health endpoint until the server is ready."""
    timeout = (
        timeout_seconds
        if timeout_seconds is not None
        else _float_env("SANDBOX_REQUEST_TIMEOUT_SECONDS", 180)
    )
    url = f"http://{server_domain()}/health"
    deadline = time.monotonic() + timeout
    last_error: Exception | None = None

    while time.monotonic() < deadline:
        try:
            with urllib.request.urlopen(url, timeout=3) as response:
                if response.status == 200:
                    return
        except (urllib.error.URLError, OSError) as exc:
            last_error = exc
        time.sleep(1)

    raise SystemExit(f"Server is not healthy at {url} after {timeout:.0f}s: {last_error}")


def hold_if_requested(sandboxes: list[Sandbox]) -> None:
    """Keep sandboxes alive so their containers can be inspected with `make ps`."""
    seconds = _float_env("SANDBOX_HOLD_SECONDS", 0)
    if seconds <= 0 or not sandboxes:
        return
    print(f"\nHolding {len(sandboxes)} sandbox(es) for {seconds:.0f}s.")
    print("From another terminal run: make ps")
    time.sleep(seconds)


def banner(title: str) -> None:
    print(f"\n{'=' * 68}\n{title}\n{'=' * 68}")


def passed(name: str) -> None:
    print(f"\nPASS: {name}")


def check(condition: bool, message: str) -> None:
    if not condition:
        print(f"FAIL: {message}")
        raise SystemExit(1)


def text_of(messages: list[OutputMessage]) -> str:
    return "\n".join(message.text for message in messages)


def print_execution(execution, label: str | None = None) -> None:
    if label:
        print(f"\n{label}")
    print(f"  exit_code: {execution.exit_code}")
    for message in execution.logs.stdout:
        print(f"  stdout: {message.text}")
    for message in execution.logs.stderr:
        print(f"  stderr: {message.text}")


def _float_env(name: str, default: float) -> float:
    raw = os.getenv(name)
    if not raw:
        return default
    try:
        return float(raw)
    except ValueError:
        return default
