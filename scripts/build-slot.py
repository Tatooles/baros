#!/usr/bin/env python3
"""Run one heavy build when this Mac has room for it.

    scripts/build-slot.py xcodebuild build-for-testing ...
    scripts/build-slot.py --status

Every xcodebuild or swift build uses all the cores, and a cold one takes gigabytes of memory. When
agents in several worktrees build at once, the Mac swaps and everything slows down. Each build
takes one of a few slots shared by all of this user's checkouts, and the rest wait in line.

Slots: one per 6 cores or 16 GB of memory, whichever is fewer. BAROS_BUILD_SLOTS overrides it, and 0
turns the queue off. CI never queues. After 20 minutes a waiting build starts anyway.
Needs only the Python that comes with Xcode.
"""
import fcntl
import os
import signal
import subprocess
import sys
import time

FOLDER = os.environ.get('BAROS_BUILD_SLOT_DIR') or os.path.expanduser('~/Library/Caches/baros/build-slots')
HELD = 'BAROS_BUILD_SLOT_HELD'
MAX_WAIT = float(os.environ.get('BAROS_BUILD_SLOT_MAX_WAIT') or 20 * 60)
POLL = 1.0


def slot_count(cores=None, memory=None):
    override = os.environ.get('BAROS_BUILD_SLOTS')
    if override:
        return int(override)
    cores = cores or os.cpu_count() or 1
    memory = memory or os.sysconf('SC_PAGE_SIZE') * os.sysconf('SC_PHYS_PAGES')
    # Rounded, because an 18 GB Mac should get the one slot it has room for.
    return max(1, min(cores // 6, round(memory / 1024 ** 3 / 16)))


def try_slots(count):
    """An open, locked slot file, or None. The lock ends with this process, even if it is killed."""
    for number in range(1, count + 1):
        slot = open(os.path.join(FOLDER, f'slot-{number}'), 'a+')
        try:
            fcntl.flock(slot, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return slot
        except BlockingIOError:
            slot.close()
    return None


def holders(count):
    for number in range(1, count + 1):
        path = os.path.join(FOLDER, f'slot-{number}')
        try:
            with open(path) as slot:
                fcntl.flock(slot, fcntl.LOCK_SH | fcntl.LOCK_NB)
        except FileNotFoundError:
            pass
        except BlockingIOError:
            with open(path) as slot:
                yield slot.read().strip() or 'starting'


def say(message):
    print(f'build-slot: {message}', file=sys.stderr, flush=True)


def wait_for_slot(count):
    os.makedirs(FOLDER, exist_ok=True)
    started, announced = time.monotonic(), False
    while True:
        slot = try_slots(count)
        waited = time.monotonic() - started
        if slot:
            if announced:
                say(f'starting after {waited:.0f} s')
            return slot
        if waited > MAX_WAIT:
            say(f'no slot after {waited / 60:.0f} minutes, so starting anyway')
            return None
        if not announced:
            say(f'waiting, {count} of {count} in use. This is normal: leave it running.')
            for holder in holders(count):
                say(f'  {holder}')
            announced = True
        time.sleep(POLL)


def run(command):
    """Run the command as a child that doesn't inherit the lock, so nothing it leaves running keeps the slot."""
    child = subprocess.Popen(command, env={**os.environ, HELD: '1'})
    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(number, lambda received, _: child.send_signal(received))
    code = child.wait()
    return 128 - code if code < 0 else code


def main():
    command = sys.argv[1:]
    if not command or command[0] in ('-h', '--help'):
        print(__doc__.strip())
        return 0 if command else 2
    count = slot_count()
    if command == ['--status']:
        in_use = list(holders(count))
        print(f'{len(in_use)} of {count} build slots in use')
        for holder in in_use:
            print(f'  {holder}')
        return 0
    if count < 1 or os.environ.get('CI') or os.environ.get(HELD):
        os.environ[HELD] = '1'
        os.execvp(command[0], command)
    slot = wait_for_slot(count)
    if slot:
        slot.truncate(0)
        slot.write(f'{time.strftime("%-I:%M %p")}  pid {os.getpid()}  {os.getcwd()}: {" ".join(command)[:80]}\n')
        slot.flush()
    return run(command)


if __name__ == '__main__':
    sys.exit(main())
