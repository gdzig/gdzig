"""Regenerate the GDExtension module without adding translator dependencies to gdzig."""

import argparse
import hashlib
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
HEADER = HERE.parents[1] / 'vendor/gdextension_interface.h'
OUTPUT = HEADER.with_suffix('.zig')
ARO = 'd0c8c4d9c55daa7ef6e40cf0f630a5b5e900989b'


def unpack(dest, repo, commit, digest):
    archive = dest.with_suffix('.tar.gz')
    url = f'https://github.com/{repo}/archive/{commit}.tar.gz'
    subprocess.run(['curl', '-fsSL', '--retry', '3', '--max-time', '90', url, '-o', archive], check=True)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
        raise SystemExit(f'Unexpected archive for {repo} at {commit}')
    dest.mkdir()
    subprocess.run(['tar', '-xzf', archive, '-C', dest, '--strip-components=1'], check=True)


def translate(work):
    tc = work / 'translate_c'
    unpack(tc, 'ziglang/translate-c', '02ff0c523fb92a38939b04d0145c4a9602a74d56',
           '40545712b6064475611d5ee0123070ac4cc724f76bfae51b5ed771ec5daea14f')
    unpack(tc / 'aro', 'Vexu/arocc', ARO,
           '423d54bb68d08b457459e9467832ddf8049611563ebb0fef9867e13d94513d98')

    # Override the transitive URL before Zig resolves any dependencies.
    manifest = tc / 'build.zig.zon'
    text = manifest.read_text()
    if f'/arocc#{ARO}"' not in text:
        raise SystemExit('Review the translator dependency before updating arocc')
    manifest.write_text(re.sub(r'\.url = "[^"]+",\s*\.hash = "[^"]+",', '.path = "aro",', text, count=1))

    for source in [HERE / 'build.zig', HERE / 'build.zig.zon', HEADER]:
        shutil.copyfile(source, work / source.name)
    subprocess.run(['zig', 'build'], cwd=work, check=True)
    return (work / 'zig-out/interface.zig').read_text()


def portable(source):
    # The pinned translator emits standard headers, then the input, then macros.
    start = source.index('pub const char32_t = u32;')
    body = source[start:source.index('pub const __VERSION__', start)]
    if re.search(r'^pub const (?!GD|char(?:16|32)_t )|@import(?!\("std"\))|@compileError|\bc_u?long\b', body, re.M):
        raise SystemExit('Review unexpected declarations in the translated header')
    if body.count('usize') != len(re.findall(r'\bsize_t\b', HEADER.read_text())):
        raise SystemExit('Check pointer-sized arguments in the translated header')

    # The Linux translation uses unsigned int for these C enums. MSVC uses int.
    body, enums = re.subn(r'^(pub const GD\w+ = )c_uint;', r'\1EnumTag;', body, flags=re.M)
    if enums != 6:
        raise SystemExit('Review target-specific enum types in the translated header')

    # C declarations with unspecified arguments translate to non-variadic
    # functions on wasm. Keep their native type everywhere else.
    body = re.sub(r'= (\?\*const fn )\(\.\.\.\)( callconv\(\.c\) \w+);',
                  r'= if (target.cpu.arch.isWasm()) \1()\2 else \1(...)\2;', body)

    return '''//! Generated from gdextension_interface.h by tools/translate/regenerate.py.
const target = @import("builtin").target;
const arch = target.cpu.arch;
// Match the pinned C translator's fixedEnumTagType and wchar_t rules.
const EnumTag = if (target.abi == .msvc) c_int else c_uint;
pub const wchar_t = switch (target.os.tag) {
    .windows, .uefi, .ps4, .ps5 => c_ushort,
    .openbsd, .netbsd => c_int,
    else => if (target.os.tag.isDarwin()) c_int else switch (arch) {
        .ve, .msp430 => c_uint,
        .xcore => u8,
        else => if (arch.isArm() or arch.isAarch64()) c_uint else c_int,
    },
};
''' + body


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true')
    args = parser.parse_args()
    if subprocess.check_output(['zig', 'version'], text=True).strip() != '0.17.1':
        raise SystemExit('Regeneration requires Zig 0.17.1')

    cache = HERE.parents[1] / '.zig-cache'
    cache.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache) as folder:
        work = Path(folder)
        generated = work / OUTPUT.name
        generated.write_text(portable(translate(work)))
        subprocess.run(['zig', 'fmt', generated], check=True)
        subprocess.run(['zig', 'test', '-fno-emit-bin', generated], check=True)

        if args.check:
            if not OUTPUT.exists() or generated.read_bytes() != OUTPUT.read_bytes():
                raise SystemExit('Stale interface: run python3 tools/translate/regenerate.py')
        else:
            shutil.copyfile(generated, OUTPUT)


if __name__ == '__main__':
    main()
