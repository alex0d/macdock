import hashlib
import io
from pathlib import Path
import tarfile
import tempfile
import unittest

from bootstrap import download, read_busybox


def busybox_package(contents, member_type=tarfile.REGTYPE):
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as archive:
        member = tarfile.TarInfo("bin/busybox.static")
        member.type = member_type
        member.linkname = "/bin/sh"
        member.size = len(contents)
        archive.addfile(member, io.BytesIO(contents))
    return buffer.getvalue()


class BootstrapInputTests(unittest.TestCase):
    def test_digest_mismatch_keeps_existing_input_untouched(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "download"
            source.write_bytes(b"corrupted")
            output = Path(directory) / "verified-input"
            output.write_bytes(b"verified")
            digest = hashlib.sha256(b"expected download").hexdigest()

            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                download(source.as_uri(), digest, output)

            self.assertEqual(output.read_bytes(), b"verified")

    def test_package_does_not_follow_links(self):
        archive = busybox_package(b"", tarfile.SYMTYPE)
        with self.assertRaisesRegex(ValueError, "regular file"):
            read_busybox(archive)


if __name__ == "__main__":
    unittest.main()
