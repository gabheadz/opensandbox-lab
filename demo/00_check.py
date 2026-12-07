import os

from lab_common import banner, passed, server_domain, wait_for_server


def main() -> None:
    banner("00 - Connectivity check")
    print(f"Server URL: http://{server_domain()}")
    print(
        "API key   : "
        + ("configured" if os.getenv("SANDBOX_API_KEY") else "not configured")
    )
    wait_for_server()
    print("health    : OK")
    passed("00 connectivity")


if __name__ == "__main__":
    main()
