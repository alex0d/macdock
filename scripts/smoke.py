#!/usr/bin/env python3
"""Boot the actual signed CLI three times; verify persistence and lifecycle via PTY."""
import errno
import os
from pathlib import Path
import pty
import select
import shutil
import subprocess
import tempfile
import termios
import time

PROJECT = Path(__file__).resolve().parents[1]
BINARY = PROJECT / "macdock"


def terminal_settings(fd):
    settings = termios.tcgetattr(fd)
    # Darwin sets this transient kernel state even on a plain raw -> cooked
    # round trip. Compare all actual settings, including echo and signal handling.
    settings[3] &= ~termios.PENDIN
    return settings


def check_status(home, name, running):
    base = [str(BINARY), "--home", str(home), "ps"]
    for flags in ([], ["-a"], ["--all"]):
        output = subprocess.check_output(base + flags, text=True)
        rows = [line.split() for line in output.splitlines() if line.startswith(name + " ")]
        expected = ["running" if running else "stopped"] if running or flags else []
        if [row[1] for row in rows] != expected:
            raise AssertionError(f"Unexpected ps {flags} for {name}: {output}")


def boot(home, statements, expected, name="smoke"):
    master, slave = pty.openpty()
    saved_terminal = terminal_settings(slave)
    process = subprocess.Popen([str(BINARY), "--home", str(home), "start", name], stdin=slave, stdout=slave, stderr=slave, close_fds=True)
    transcript = bytearray()
    sent = False
    deadline = time.monotonic() + 90
    try:
        while time.monotonic() < deadline:
            if select.select([master], [], [], 0.2)[0]:
                try:
                    chunk = os.read(master, 65536)
                except OSError as error:
                    if error.errno == errno.EIO:
                        break
                    raise
                if not chunk:
                    break
                transcript.extend(chunk)
                # Wait until init has attached the shell before sending input.
                if not sent and b"# " in transcript:
                    check_status(home, name, True)
                    os.write(master, (statements + "\nexit\n").encode())
                    sent = True
            if process.poll() is not None:
                break
        if process.poll() is None:
            raise AssertionError("Guest did not shut down within 90 seconds")
        if process.returncode != 0:
            raise AssertionError(f"Guest process exited with {process.returncode}")
        normalized = bytes(transcript).replace(b"\r", b"")
        if not sent or b"\n" + expected.encode() + b"\n" not in normalized:
            raise AssertionError(f"Missing guest output line: {expected}")
        check_status(home, name, False)
        if terminal_settings(slave) != saved_terminal:
            raise AssertionError("Host terminal settings were not restored")
    except BaseException:
        print(transcript.decode(errors="replace"))
        raise
    finally:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        os.close(slave)
        os.close(master)


def main():
    with tempfile.TemporaryDirectory(prefix="macdock-smoke-") as temporary:
        home = Path(temporary) / "state"
        base = [str(BINARY), "--home", str(home)]
        subprocess.run(base + ["--assets", str(PROJECT / "assets"), "create", "smoke"], check=True)
        check_status(home, "smoke", False)
        boot(home, "printf '%s\\n' persisted > /root/smoke.txt; printf 'MACDOCK_%s\\n' FIRST_BOOT", "MACDOCK_FIRST_BOOT")
        boot(home, "cat /root/smoke.txt", "persisted")
        custom = Path(temporary) / "custom rootfs"
        shutil.copytree(PROJECT / "assets/rootfs", custom, symlinks=True)
        (custom / "imported.txt").write_text("custom-rootfs-ok\n")
        subprocess.run(base + ["--assets", str(PROJECT / "assets"), "create", "custom", "--rootfs", str(custom)], check=True)
        boot(home, "cat /imported.txt", "custom-rootfs-ok", name="custom")
        subprocess.run(base + ["rm", "custom"], check=True)
        duplicate = subprocess.run(base + ["--assets", str(PROJECT / "assets"), "create", "smoke"], capture_output=True)
        assert duplicate.returncode != 0, "Duplicate create must fail"
        subprocess.run(base + ["rm", "smoke"], check=True)
        assert not (home / "containers/smoke").exists(), "rm left the container behind"
    print("PASS: ps filtering, real Linux boot, shell, clean exit, terminal restore, persistence, custom rootfs, duplicate rejection, deletion")


if __name__ == "__main__":
    main()
