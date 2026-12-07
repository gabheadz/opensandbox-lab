import asyncio
from datetime import timedelta

from opensandbox.models.execd import RunCommandOpts

from lab_common import (
    banner,
    check,
    create_sandbox,
    hold_if_requested,
    passed,
    print_execution,
    text_of,
)


async def main() -> None:
    banner("01 - Quickstart: create, execute, destroy")
    sandbox = await create_sandbox("alpine:3.20")
    try:
        info = await sandbox.get_info()
        print(f"sandbox id : {sandbox.id}")
        print(f"state      : {info.status.state}")
        print(f"expires_at : {info.expires_at}")

        execution = await sandbox.commands.run("echo 'Hello OpenSandbox!'")
        print_execution(execution, label="echo command:")
        check(execution.exit_code == 0, f"echo should exit 0, got {execution.exit_code}")
        check(
            "Hello OpenSandbox!" in text_of(execution.logs.stdout),
            "expected greeting on stdout",
        )

        failing = await sandbox.commands.run(
            "sh -c 'echo oops >&2; exit 7'",
            opts=RunCommandOpts(timeout=timedelta(seconds=30)),
        )
        print_execution(failing, label="failing command:")
        check(failing.exit_code == 7, f"expected exit 7, got {failing.exit_code}")
        check("oops" in text_of(failing.logs.stderr), "expected 'oops' on stderr")

        hold_if_requested([sandbox])
    finally:
        await sandbox.destroy()
        print(f"\ndestroyed sandbox: {sandbox.id}")

    passed("01 quickstart")


if __name__ == "__main__":
    asyncio.run(main())
