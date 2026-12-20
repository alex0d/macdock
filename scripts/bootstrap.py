#!/usr/bin/env python3
"""Build the aarch64 Linux boot assets consumed by macdock."""

import argparse
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import stat
import struct
import sys
import tarfile
import tempfile
from urllib.request import urlopen


PROJECT = Path(__file__).resolve().parents[1]
ALPINE = "https://dl-cdn.alpinelinux.org/alpine/v3.22"
NETBOOT = f"{ALPINE}/releases/aarch64/netboot-3.22.8"
BUSYBOX_APK = "busybox-static-1.37.0-r21.apk"
SOURCES = {
    "vmlinuz-virt": (NETBOOT, "ebf299aa6829b15166008db24b076ac0a8b3e778c72ed66be488742aaf05d741"),
    "initramfs-virt": (NETBOOT, "0f7da92ca19e6b87b8f0a250e3ce84cc8335c16b2369b18d96f68cc486d638b8"),
    "modloop-virt": (NETBOOT, "fb554a7704d5abbb7a8f2dcd8d6b09f67ceaef86a1ffa5576a9dc6a1a65ec320"),
    BUSYBOX_APK: (f"{ALPINE}/main/aarch64", "0abd6363fa000084690b08e3df5500c3ea890a641d6807666c06ad2b0fa60541"),
}
APPLETS = """
    ash awk basename cat chmod chown clear cmp cp cut date dd df dirname dmesg du
    echo env expr false find free grep head hexdump hostname id less ln ls
    md5sum mkdir mkfifo mktemp more mount mv passwd ping printf ps pwd readlink
    realpath rm rmdir sed sh sha256sum sleep sort stat sync tail tar tee test
    touch tr true tty umount uname uniq wc which whoami xargs yes
""".split()


def write_atomic(path, data, mode=0o644):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as output:
        temporary_path = Path(output.name)
    try:
        temporary_path.write_bytes(data)
        temporary_path.chmod(mode)
        os.replace(temporary_path, path)
    finally:
        temporary_path.unlink(missing_ok=True)


def download(url, expected_sha256, output):
    if output.is_file():
        existing = output.read_bytes()
        if hashlib.sha256(existing).hexdigest() == expected_sha256:
            return existing
    print(f"Downloading {output.name}...", flush=True)
    with urlopen(url, timeout=120) as response:
        data = response.read()
    actual = hashlib.sha256(data).hexdigest()
    if actual != expected_sha256:
        raise ValueError(f"SHA-256 mismatch for {output.name}: expected {expected_sha256}, got {actual}")
    write_atomic(output, data)
    return data


def read_busybox(package):
    # APK v2 stores concatenated gzip/tar streams for signature, control, and data.
    # Read a single regular-file member into memory, without extracting any paths.
    with tarfile.open(fileobj=io.BytesIO(package), mode="r:gz", ignore_zeros=True) as archive:
        member = archive.getmember("bin/busybox.static")
        if not member.isfile():
            raise ValueError("BusyBox package member must be a regular file")
        with archive.extractfile(member) as binary:
            return binary.read()


def arm64_image(data):
    if data[4:8] == b"zimg":
        # Linux drivers/firmware/efi/libstub/zboot-header.S defines these offsets.
        offset, size = struct.unpack_from("<II", data, 8)
        if data[24:29] != b"gzip\0" or size == 0 or offset < 64 or offset + size > len(data):
            raise ValueError("Invalid gzip payload in the Alpine EFI zboot kernel")
        data = gzip.decompress(data[offset:offset + size])
    if data[56:60] != b"ARM\x64":
        raise ValueError("Alpine kernel does not contain a Linux ARM64 Image")
    return data


def pad4(data):
    return data + b"\0" * (-len(data) % 4)


def newc_entry(name, number, mode, contents):
    name = name.encode("ascii") + b"\0"
    fields = (number, mode, 0, 0, 1, 0, len(contents), 0, 0, 0, 0, len(name), 0)
    header = ("070701" + "".join(f"{value:08x}" for value in fields)).encode("ascii")
    return pad4(header + name) + pad4(contents)


def initramfs(base, init, modloop):
    # Linux accepts concatenated initramfs archives and replaces a prior /init.
    archive = b"".join((
        newc_entry("init", 1, stat.S_IFREG | 0o755, init),
        newc_entry("macdock-modloop", 2, stat.S_IFREG | 0o444, modloop),
        newc_entry("TRAILER!!!", 0, 0, b""),
    ))
    return pad4(base) + gzip.compress(archive, compresslevel=1, mtime=0)


def make_rootfs(rootfs, busybox):
    for dirname in ("bin", "dev", "etc", "mnt", "proc", "root", "run", "sbin", "sys", "tmp", "usr/bin", "usr/sbin", "var"):
        (rootfs / dirname).mkdir(parents=True, exist_ok=True)
    (rootfs / "tmp").chmod(0o1777)
    write_atomic(rootfs / "bin/busybox", busybox, 0o755)
    for applet in APPLETS:
        link = rootfs / "bin" / applet
        if not (link.is_symlink() and os.readlink(link) == "busybox"):
            link.symlink_to("busybox")
    write_atomic(rootfs / "etc/passwd", b"root:x:0:0:root:/root:/bin/sh\n")
    write_atomic(rootfs / "etc/group", b"root:x:0:\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache-dir", type=Path, default=PROJECT / "assets/downloads",
                        help="location of cached Alpine source files")
    arguments = parser.parse_args()
    assets = PROJECT / "assets"
    arguments.cache_dir.mkdir(parents=True, exist_ok=True)
    inputs = {
        name: download(f"{base}/{name}", digest, arguments.cache_dir / name)
        for name, (base, digest) in SOURCES.items()
    }

    image = arm64_image(inputs["vmlinuz-virt"])
    ramdisk = initramfs(inputs["initramfs-virt"], (PROJECT / "guest/init").read_bytes(),
                        inputs["modloop-virt"])
    busybox = read_busybox(inputs[BUSYBOX_APK])
    assets.mkdir(exist_ok=True)
    write_atomic(assets / "kernel", image)
    write_atomic(assets / "initramfs.gz", ramdisk)
    make_rootfs(assets / "rootfs", busybox)
    manifest = {
        "architecture": "aarch64",
        "alpine_release": "3.22.8",
        "sources": {name: {"url": f"{base}/{name}", "sha256": digest}
                    for name, (base, digest) in SOURCES.items()},
        "output_sha256": {
            "kernel": hashlib.sha256(image).hexdigest(),
            "initramfs.gz": hashlib.sha256(ramdisk).hexdigest(),
            "rootfs/bin/busybox": hashlib.sha256(busybox).hexdigest(),
        },
    }
    write_atomic(assets / "manifest.json", (json.dumps(manifest, indent=2) + "\n").encode())
    print(f"Guest assets ready in {assets}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, tarfile.TarError, KeyError) as error:
        sys.exit(f"macdock bootstrap: {error}")
