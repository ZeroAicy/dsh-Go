#!/usr/bin/env python3
"""Run from native Termux against an installed ARM64 rootfs (same Android UID).

python -IB runtime/uproot/build.py --github-prefix https://gh-proxy.com/
python -IB runtime/tests/uproot_probe.py /data/user/0/io.github.ccch1mneyyy.dsh_app/files/runtime/rootfs
"""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / 'lib'))
from rtbuild import launch_template  # noqa: E402


def probe(base, rootfs, launcher):
    for sub in ('home', 'tmp', 'shm', 'empty', 'host-tmp'):
        (base / sub).mkdir()
    binary = base / 'libuproot.so'
    shutil.copyfile(launcher, binary)
    binary.chmod(0o700)
    home = base / 'home'
    marker = base.name
    (home / marker).touch()
    shutil.copyfile(HERE / 'uproot_stack_probe.c', home / 'stack.c')
    shutil.copyfile(HERE / 'tawcroot_shm_probe.py', home / 'shm.py')
    env = dict(PATH='/system/bin', ANDROID_ROOT='/system', ANDROID_DATA='/data',
               HOME=str(base), TMPDIR=str(base / 'host-tmp'))
    template = launch_template()['argv']
    args = [s.replace('{ROOTFS}/var/lib/dsh-app/', str(base) + '/').replace('{ROOTFS}', str(rootfs))
            for s in template[1:template.index('{GUEST_ENV}')]]
    split = args.index('/usr/bin/env')

    def run(command):
        # Check the actual bind before writing anything in a potentially live home.
        binds = ['-b', f'{home}:/root', '-b', f'{base}/tmp:/tmp',
                 '-b', f'{base}/shm:/var/lib/dsh-app/shm']
        subprocess.run([binary, *args[:split], *binds, *args[split:], 'PREFIX=' + os.environ['PREFIX'],
                        'ANDROID_ROOT=/system', 'ANDROID_DATA=/data', 'DSH_GO_RUNTIME_ROOT=' + str(rootfs),
                        '/bin/sh', '-ec', f'test -f /root/{marker} && test "$PWD" = /root || exit 10\n' + command],
                       cwd=rootfs, env=env, check=True, timeout=60)

    run(r'''
        test /etc/dsh-app/runtime.json -ef "$DSH_GO_RUNTIME_ROOT/etc/dsh-app/runtime.json"
        if command -v codex >/dev/null; then codex --version; fi
        export PATH="$PREFIX/bin:$PATH:/system/bin"
        "$PREFIX/bin/clang" -Wall -Werror stack.c -o stack
        ./stack
        /system/bin/sh -c 'exec /root/stack'
        "$PREFIX/bin/node" -e '
            const {execFileSync} = require("node:child_process");
            const {Worker} = require("node:worker_threads");
            const result = execFileSync(process.execPath, ["-p", "21*2"]);
            if (result.toString().trim() !== "42") process.exit(1);
            new Worker("21*2", {eval:true}).on("exit", code => {process.exitCode = code});
            console.log(process.platform, process.version);
        '
        /system/bin/sh -c 'exec "$PREFIX/bin/node" -p "process.version"'
        /usr/local/bin/node -p 'process.version'
        if test -x "$PREFIX/bin/javac"; then
            cat > Spawn.java <<'EOF'
class Spawn {
    public static void main(String[] args) throws Exception {
        int code = new ProcessBuilder("/system/bin/sh", "-c", "exit 42").start().waitFor();
        if (code != 42) throw new AssertionError("JDK child exit " + code);
        System.out.println("JDK subprocess OK");
    }
}
EOF
            "$PREFIX/bin/javac" Spawn.java
            "$PREFIX/bin/java" Spawn
        fi
        /usr/bin/python3 /root/shm.py
        /usr/bin/printf ok > original
        /usr/bin/ln original alias
    ''')
    # Only the home tree survives a rootfs replacement. Its backing store must travel with it.
    alias = home / 'alias'
    if alias.is_symlink() and not alias.readlink().is_relative_to('/root/.uphl_store'):
        raise RuntimeError('emulated hard link points outside the preserved home')
    moved = base / 'moved'
    home.rename(moved)
    home = moved
    run('test "$(cat alias)" = ok; echo changed > alias; test "$(cat original)" = changed')
    print('uProot probe OK')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('rootfs', type=Path)
    parser.add_argument('--launcher', type=Path,
                        default=HERE.parent / 'out-uproot/jniLibs/arm64-v8a/libuproot.so')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='dsh-uproot-') as tmp:
        probe(Path(tmp), args.rootfs.resolve(), args.launcher)
