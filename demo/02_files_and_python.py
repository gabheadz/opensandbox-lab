import asyncio

from opensandbox.models import WriteEntry

from lab_common import (
    banner,
    check,
    create_sandbox,
    hold_if_requested,
    passed,
    print_execution,
    text_of,
)

NOTES = "line1\nline2\ncafé\n"

DEMO_SCRIPT = """\
import sys

name = sys.argv[1] if len(sys.argv) > 1 else "world"
print(f"hello {name}")
print("sum=" + str(sum(range(10))))
"""

FAIL_SCRIPT = """\
import sys

print("boom", file=sys.stderr)
sys.exit(4)
"""


async def main() -> None:
    banner("02 - Files and Python execution")
    sandbox = await create_sandbox("python:3.12-slim")
    try:
        await sandbox.files.write_files(
            [
                WriteEntry(path="/tmp/notes.txt", data=NOTES, mode=644),
                WriteEntry(path="/tmp/demo.py", data=DEMO_SCRIPT, mode=755),
                WriteEntry(path="/tmp/fail.py", data=FAIL_SCRIPT, mode=755),
            ]
        )
        print("wrote 3 files into the sandbox")

        read_back = await sandbox.files.read_file("/tmp/notes.txt")
        print(f"read back {len(read_back)} characters")
        check(read_back == NOTES, "file round-trip mismatch")

        execution = await sandbox.commands.run("python /tmp/demo.py OpenSandbox")
        print_execution(execution, label="python /tmp/demo.py OpenSandbox:")
        check(execution.exit_code == 0, f"demo.py exit {execution.exit_code}")
        output = text_of(execution.logs.stdout)
        check("hello OpenSandbox" in output, "expected greeting from demo.py")
        check("sum=45" in output, "expected sum=45 from demo.py")

        failing = await sandbox.commands.run("python /tmp/fail.py")
        print_execution(failing, label="python /tmp/fail.py:")
        check(failing.exit_code == 4, f"expected exit 4, got {failing.exit_code}")
        check("boom" in text_of(failing.logs.stderr), "expected 'boom' on stderr")

        hold_if_requested([sandbox])
    finally:
        await sandbox.destroy()
        print(f"\ndestroyed sandbox: {sandbox.id}")

    passed("02 files and python")


if __name__ == "__main__":
    asyncio.run(main())
