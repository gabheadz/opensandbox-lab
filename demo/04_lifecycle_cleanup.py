import asyncio
from datetime import timedelta

from lab_common import (
    banner,
    check,
    create_sandbox,
    hold_if_requested,
    passed,
)


async def main() -> None:
    banner("04 - Lifecycle, renewal, and cleanup")
    sandbox = await create_sandbox("alpine:3.20", timeout_minutes=2)
    try:
        info = await sandbox.get_info()
        print(f"sandbox id : {sandbox.id}")
        print(f"state      : {info.status.state}")
        print(f"expires_at : {info.expires_at}")
        before = info.expires_at

        renewed = await sandbox.renew(timedelta(minutes=5))
        print(f"renewed to : {renewed.expires_at}")
        if before is not None:
            check(renewed.expires_at > before, "renew should extend expires_at")

        refreshed = await sandbox.get_info()
        print(f"state after renew: {refreshed.status.state}")

        hold_if_requested([sandbox])
    finally:
        await sandbox.destroy()
        print(f"\ndestroyed sandbox: {sandbox.id}")

    passed("04 lifecycle and cleanup")


if __name__ == "__main__":
    asyncio.run(main())
