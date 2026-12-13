import asyncio
import os
import posixpath
import shlex
import xml.etree.ElementTree as ET
from datetime import timedelta
from pathlib import Path

from opensandbox.models import WriteEntry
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

IMAGE = "gradle:9.3.0-jdk25"
HOST_SOURCE = Path(
    os.getenv("LAB_EXAMPLE_APP", "/app/example_app/java-demo")
).expanduser()
REMOTE_DIR = "/workspace/java-demo"
BOOT_JAR = "applications/app-service/build/libs/java-demo.jar"
TEST_REPORT = (
    f"{REMOTE_DIR}/applications/app-service/build/test-results/test/"
    "TEST-com.example.demo.config.UseCasesConfigTest.xml"
)
EXCLUDED_PARTS = {
    ".gradle",
    "build",
    "bin",
    "build-cache",
    ".git",
    ".idea",
    "__pycache__",
}


def collect_entries() -> tuple[list[WriteEntry], list[str]]:
    entries: list[WriteEntry] = []
    directories: set[str] = set()

    for path in sorted(HOST_SOURCE.rglob("*")):
        if not path.is_file():
            continue
        relative = path.relative_to(HOST_SOURCE)
        if any(part in EXCLUDED_PARTS for part in relative.parts):
            continue

        remote_path = posixpath.join(REMOTE_DIR, relative.as_posix())
        directories.add(posixpath.dirname(remote_path))
        entries.append(
            WriteEntry(
                path=remote_path,
                data=path.read_bytes(),
                mode=755 if path.name == "gradlew" else 644,
            )
        )

    return entries, sorted(directories)


def parse_suite(xml_text: str) -> dict[str, int]:
    root = ET.fromstring(xml_text)
    suite = root.find("testsuite") if root.tag == "testsuites" else root
    if suite is None:
        raise ValueError("no <testsuite> element in test report")
    return {
        key: int(suite.attrib.get(key, 0))
        for key in ("tests", "failures", "errors", "skipped")
    }


async def main() -> None:
    banner("05 - Java 25 + Gradle 9.3.0: compile and test")
    check(
        HOST_SOURCE.is_dir(),
        f"source not found at {HOST_SOURCE} "
        "(Docker mode mounts ./example_app; host mode sets LAB_EXAMPLE_APP)",
    )

    entries, directories = collect_entries()
    check(entries, f"no source files found under {HOST_SOURCE}")

    print(f"host source : {HOST_SOURCE}")
    print(f"sandbox dir : {REMOTE_DIR}")
    print(f"files       : {len(entries)}")

    sandbox = await create_sandbox(IMAGE, timeout_minutes=20)
    try:
        if directories:
            await sandbox.commands.run(f"mkdir -p {shlex.join(directories)}")
        await sandbox.files.write_files(entries)

        for entry in entries:
            print(f"  uploaded {posixpath.relpath(entry.path, REMOTE_DIR)}")

        versions = await sandbox.commands.run(
            "sh -c 'java -version 2>&1; echo; gradle --version'"
        )
        print_execution(versions, label="toolchain:")
        check(versions.exit_code == 0, f"version check exit {versions.exit_code}")
        version_text = text_of(versions.logs.stdout) + "\n" + text_of(
            versions.logs.stderr
        )
        check('version "25' in version_text, "expected a Java 25 runtime")
        check("Gradle 9.3.0" in version_text, "expected Gradle 9.3.0")

        build = await sandbox.commands.run(
            "gradle build --no-daemon --console=plain -x pitest -x jacocoTestReport",
            opts=RunCommandOpts(
                working_directory=REMOTE_DIR,
                timeout=timedelta(minutes=15),
            ),
        )
        print_execution(build, label="gradle build:")
        check(build.exit_code == 0, f"gradle build failed with exit {build.exit_code}")

        report = await sandbox.files.read_file(TEST_REPORT)
        counts = parse_suite(report)
        print(
            "test report : "
            f"tests={counts['tests']} failures={counts['failures']} "
            f"errors={counts['errors']} skipped={counts['skipped']}"
        )
        check(counts["tests"] >= 1, f"expected at least 1 test, got {counts['tests']}")
        check(counts["failures"] == 0, "no test failures expected")
        check(counts["errors"] == 0, "no test errors expected")
        check(counts["skipped"] == 0, "no skipped tests expected")

        listing = await sandbox.commands.run(
            "ls -1 applications/app-service/build/libs",
            opts=RunCommandOpts(working_directory=REMOTE_DIR),
        )
        print_execution(listing, label="build/libs:")
        check(
            posixpath.basename(BOOT_JAR) in text_of(listing.logs.stdout),
            f"expected {posixpath.basename(BOOT_JAR)} in build/libs",
        )

        hold_if_requested([sandbox])
    finally:
        await sandbox.destroy()
        print(f"\ndestroyed sandbox: {sandbox.id}")

    passed("05 java gradle build")


if __name__ == "__main__":
    asyncio.run(main())
