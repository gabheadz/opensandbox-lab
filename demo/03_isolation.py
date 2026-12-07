import asyncio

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
    banner("03 - Isolation between two sandboxes")
    sandbox_a = await create_sandbox("alpine:3.20")
    sandbox_b = None
    try:
        sandbox_b = await create_sandbox("alpine:3.20")
        print(f"sandbox A  : {sandbox_a.id}")
        print(f"sandbox B  : {sandbox_b.id}")

        await sandbox_a.files.write_file("/tmp/whoami.txt", "alpha\n")
        await sandbox_b.files.write_file("/tmp/whoami.txt", "beta\n")

        a_content = await sandbox_a.files.read_file("/tmp/whoami.txt")
        b_content = await sandbox_b.files.read_file("/tmp/whoami.txt")
        print(f"A reads    : {a_content.strip()}")
        print(f"B reads    : {b_content.strip()}")
        check(a_content == "alpha\n", f"A should read alpha, got {a_content!r}")
        check(b_content == "beta\n", f"B should read beta, got {b_content!r}")

        await sandbox_b.files.write_file("/tmp/only-in-b.txt", "beta secret\n")
        cross_read = await sandbox_a.commands.run("cat /tmp/only-in-b.txt")
        print_execution(cross_read, label="A tries to read B's file:")
        check(cross_read.exit_code != 0, "A must not see B's file")

        host_a = text_of((await sandbox_a.commands.run("hostname")).logs.stdout).strip()
        host_b = text_of((await sandbox_b.commands.run("hostname")).logs.stdout).strip()
        print(f"A hostname : {host_a}")
        print(f"B hostname : {host_b}")
        check(host_a != host_b, "sandboxes should have different hostnames")

        hold_if_requested([sandbox_a, sandbox_b])
    finally:
        for sandbox in (sandbox_b, sandbox_a):
            if sandbox is not None:
                await sandbox.destroy()
                print(f"destroyed sandbox: {sandbox.id}")

    passed("03 isolation")


if __name__ == "__main__":
    asyncio.run(main())
