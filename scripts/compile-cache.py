#!/usr/bin/env python3
"""Print the build settings that let every checkout on this Mac reuse compiled files.

    xcodebuild build $(scripts/compile-cache.py) ...

Xcode's compile cache is off by default, and would sit inside each DerivedData. This shares one, so a
new worktree doesn't compile the packages again. Xcode looks files up by a hash of everything that goes
into compiling them, so a change to any of it is a miss, not a stale result.

Xcode doesn't keep the cache to a size, so this does. At 5 GB it starts a new folder and deletes all but
the one before it, which a running build may still use. BAROS_COMPILE_CACHE=off builds without the
cache, and any other value moves it. The path can't contain spaces. Needs only the Python that comes
with Xcode.
"""
import fcntl
import os
import shutil
import sys

SETTING = os.environ.get('BAROS_COMPILE_CACHE')
FOLDER = SETTING or os.path.expanduser('~/Library/Caches/baros/compile')
LIMIT = float(os.environ.get('BAROS_COMPILE_CACHE_LIMIT_GB') or 5) * 1024 ** 3


def size(folder):
    """Space used on disk. The cache's files are sparse, so their length says little."""
    total = 0
    for parent, _, names in os.walk(folder):
        for name in names:
            try:
                total += os.lstat(os.path.join(parent, name)).st_blocks * 512
            except FileNotFoundError:
                pass  # A running build replaced it.
    return total


def main():
    if sys.argv[1:]:
        print(__doc__.strip())
        return 0 if sys.argv[1] in ('-h', '--help') else 2
    if SETTING == 'off':
        return 0
    os.makedirs(FOLDER, exist_ok=True)
    with open(os.path.join(FOLDER, '.lock'), 'w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        numbers = sorted(int(name) for name in os.listdir(FOLDER) if name.isdigit())
        current = numbers[-1] if numbers else 1
        if size(os.path.join(FOLDER, str(current))) > LIMIT:
            current += 1
        os.makedirs(os.path.join(FOLDER, str(current)), exist_ok=True)
        for number in numbers:
            if number < current - 1:
                shutil.rmtree(os.path.join(FOLDER, str(number)), ignore_errors=True)
    print(f'COMPILATION_CACHE_ENABLE_CACHING=YES COMPILATION_CACHE_CAS_PATH={FOLDER}/{current}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
