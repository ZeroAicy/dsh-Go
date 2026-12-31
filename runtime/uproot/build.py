#!/usr/bin/env python3
"""Build the experimental ARM64 launcher in native Termux with clang, lld and make."""

import argparse
import hashlib
import io
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / 'lib'))
from rtbuild import Elf, apply_hunks, parse_unified_diff  # noqa: E402

COMMIT = '05236e615678963d08c294751d7243b519a2c92d'
URL = f'https://github.com/wahyuzero/uproot/archive/{COMMIT}.tar.gz'
SHA256 = '66eace4a4f4230c6c309fc9c3d85890ecd6717f0bda225a793100378c667c50e'
OUTPUT = HERE.parent / 'out-uproot/jniLibs/arm64-v8a/libuproot.so'


def build(archive, output):
    if hashlib.sha256(archive).hexdigest() != SHA256:
        raise ValueError('uProot source SHA-256 mismatch')
    with tempfile.TemporaryDirectory(prefix='uproot-build-') as tmp:
        source = Path(tmp) / f'uproot-{COMMIT}'
        with tarfile.open(fileobj=io.BytesIO(archive), mode='r:gz') as tar:
            tar.extractall(tmp, filter='data')
        patch = HERE / 'android-stack.diff'
        for name, hunks in parse_unified_diff(patch.read_text()):
            path = source / name
            path.write_text(apply_hunks(path.read_text(), hunks, patch.name))
        subprocess.run(['make', '-s', '-j4', 'ARCH=aarch64'], cwd=source / 'src', check=True)
        launcher = source / 'uproot'
        elf = Elf(launcher.read_bytes())
        loads = [p for p in elf.phdrs if p['type'] == 1]
        if elf.machine != 183 or elf.type != 2 or elf.interp() or not loads or loads[0]['offset']:
            raise ValueError('expected static AArch64 executable with mapped ELF headers')
        output.parent.mkdir(parents=True, exist_ok=True)
        if output == OUTPUT:
            # Ship the exact source, local changes and licence with the optional executable.
            assets = HERE.parent / 'out-uproot/assets/uproot'
            assets.mkdir(parents=True, exist_ok=True)
            # Android's asset merger transparently inflates .gz and strips the suffix.
            (assets / 'source.tgz').write_bytes(archive)
            shutil.copyfile(source / 'LICENSE', assets / 'LICENSE')
            shutil.copyfile(patch, assets / patch.name)
        shutil.copy(launcher, output)
    print(output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    origin = parser.add_mutually_exclusive_group()
    origin.add_argument('--archive', type=Path, help='build offline from the pinned tar.gz')
    origin.add_argument('--github-prefix', default='', help='URL prefix for the GitHub download')
    parser.add_argument('--output', type=Path, default=OUTPUT)
    args = parser.parse_args()
    if args.archive:
        data = args.archive.read_bytes()
    else:
        with urllib.request.urlopen(args.github_prefix + URL, timeout=60) as response:
            data = response.read()
    build(data, args.output)
