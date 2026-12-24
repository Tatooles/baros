#!/usr/bin/env python3
"""Print a Swift package folder that every checkout with the same package versions can build from.

    xcodebuild build -clonedSourcePackagesDirPath "$(scripts/shared-packages.py)" ...

Without it, each new DerivedData downloads or unpacks its own 4 GB copy of the same packages. The
folder is named after Package.resolved and the Xcode build, and filled once at its final path,
because Xcode records absolute paths in it. A folder no build has used for 3 days is deleted.

Set BAROS_SHARED_PACKAGES to keep the folders somewhere else. Needs only the Python that comes with Xcode.
"""
import fcntl
import hashlib
import os
import shutil
import subprocess
import sys
import time

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RESOLVED = 'Baros.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
FOLDER = os.environ.get('BAROS_SHARED_PACKAGES') or os.path.expanduser('~/Library/Caches/baros/packages')
KEEP_DAYS = 3
READY = '.ready'


def key():
    xcode = subprocess.run(['xcodebuild', '-version'], check=True, stdout=subprocess.PIPE).stdout
    with open(os.path.join(REPO, RESOLVED), 'rb') as resolved:
        return hashlib.sha256(xcode + resolved.read()).hexdigest()[:16]


def fill(packages):
    print(f'shared-packages: filling {packages}, once for these package versions', file=sys.stderr, flush=True)
    shutil.rmtree(packages, ignore_errors=True)
    os.makedirs(packages)
    derived = packages + '.derived'
    try:
        # Its output goes to stderr, because stdout is only the folder's path.
        subprocess.run(
            ['xcodebuild', '-resolvePackageDependencies', '-project', 'Baros.xcodeproj', '-scheme', 'Baros',
             '-disableAutomaticPackageResolution', '-derivedDataPath', derived,
             '-clonedSourcePackagesDirPath', packages],
            cwd=REPO, check=True, stdout=sys.stderr)
    finally:
        shutil.rmtree(derived, ignore_errors=True)


def prune(current):
    for name in os.listdir(FOLDER):
        ready = os.path.join(FOLDER, name, READY)
        if name != current and os.path.exists(ready) and time.time() - os.path.getmtime(ready) > KEEP_DAYS * 86400:
            shutil.rmtree(os.path.join(FOLDER, name), ignore_errors=True)


def main():
    if sys.argv[1:]:
        print(__doc__.strip())
        return 0 if sys.argv[1] in ('-h', '--help') else 2
    os.makedirs(FOLDER, exist_ok=True)
    name = key()
    packages = os.path.join(FOLDER, name)
    ready = os.path.join(packages, READY)
    # One lock for filling and pruning, so two builds never fill the same folder. Freed when this exits.
    with open(os.path.join(FOLDER, '.lock'), 'w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not os.path.exists(ready):
            try:
                fill(packages)
            except subprocess.CalledProcessError as error:
                print(f'shared-packages: package resolution failed ({error.returncode})', file=sys.stderr)
                return 1
        with open(ready, 'a'):
            os.utime(ready)
        prune(name)
    print(packages)
    return 0


if __name__ == '__main__':
    sys.exit(main())
