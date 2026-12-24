#!/usr/bin/env python3
import os
from pathlib import Path
import struct
import subprocess
import sys


def main(arguments):
    result = subprocess.run(['/usr/bin/clang', *arguments])
    if result.returncode:
        return result.returncode
    if '-o' not in arguments:
        return 0
    output = Path(arguments[arguments.index('-o') + 1]).resolve()
    if not output.is_file():
        return 0
    with output.open('rb') as stream:
        header = stream.read(16)
    if len(header) != 16 or struct.unpack('<I', header[:4])[0] != 0xFEEDFACF or struct.unpack('<I', header[12:])[0] != 2:
        return 0
    root = Path(os.environ['ANDROID_RELAY_LOCAL_SIGN_BUILD']).resolve()
    if not output.is_relative_to(root):
        raise RuntimeError('Refusing to sign a compiler output outside this build')
    identity = os.environ['ANDROID_RELAY_TEST_SIGN_IDENTITY']
    if not identity:
        raise RuntimeError('An existing local signing identity is required')
    return subprocess.run(['/usr/bin/codesign', '--force', '--sign', identity, str(output)]).returncode


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
