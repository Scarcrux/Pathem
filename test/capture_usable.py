"""Decode-and-discriminate check for a captured PNG, shared by the Python native tests.

Replaces `st_size > N`, which a blank image passes: a flat 1100 x 700 PNG is over 4 KB. The
check is test/e2e/capture_quality.swift (decode, completeness, size, enough colors and detail),
compiled once per process into the system temporary directory.
"""
import pathlib
import struct
import subprocess
import tempfile
import zlib

ROOT = pathlib.Path(__file__).resolve().parents[1]
_checker = None


def _build():
    global _checker
    if _checker is None:
        out = pathlib.Path(tempfile.mkdtemp(prefix='pathem-capture-quality-')) / 'capture-quality'
        subprocess.run(['xcrun', '--toolchain', 'XcodeDefault', 'swiftc', '-swift-version', '6',
                        str(ROOT / 'test/e2e/capture_quality.swift'), '-o', str(out)],
                       check=True, capture_output=True, timeout=240)
        _checker = out
    return _checker


def usable(path):
    """(ok, one-line reason) for a PNG path."""
    run = subprocess.run([str(_build()), str(path)], capture_output=True, text=True, timeout=30)
    lines = [line for line in run.stdout.splitlines() if line.startswith('CAPTURE:')]
    return run.returncode == 0, (lines[0] if lines else run.stdout.strip() or run.stderr.strip())


def flat_png(width=1100, height=700, rgba=(30, 30, 30, 255)):
    """A valid, completely flat PNG: the planted blank capture that must be rejected."""
    raw = b''.join(b'\0' + bytes(rgba) * width for _ in range(height))

    def chunk(kind, data):
        body = struct.pack('>I', len(data)) + kind + data
        return body + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)

    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))
