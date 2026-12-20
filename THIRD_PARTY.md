# Third-party components

The host Swift sources and scripts are separate from the downloaded guest
components. `assets/` is generated and excluded from Git.

- Linux kernel and modules: GPL-2.0-only; distributed by Alpine Linux.
- BusyBox: GPL-2.0-only; distributed by Alpine Linux.
- Alpine initramfs scripts and packaging retain their upstream licenses.
- e2fsprogs is installed separately using Homebrew, not bundled in this repo.

The bootstrap manifest records exact guest inputs and verification data.
When redistributing guest binaries, comply with their licenses, including
corresponding-source obligations. Upstream source locations:

- https://gitlab.alpinelinux.org/alpine/aports/-/tree/3.22-stable/main/linux-lts
- https://gitlab.alpinelinux.org/alpine/aports/-/tree/3.22-stable/main/busybox
- https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git/
- https://busybox.net/downloads/
- https://git.kernel.org/pub/scm/fs/ext2/e2fsprogs.git/
