#!/usr/bin/env python3
"""Prints the xcodebuild test-selection flags for one shard of BarosUITests, one per line.

    ci_scripts/ui_test_shard.py <shard, from 1> <shard count>

Test names come from the source, dealt out round-robin so slow neighbours land on different
shards. Every shard but the last runs a named list. The last skips the other shards' lists and
runs the rest of the target, so a test this script fails to find still runs there.
"""

import re
import sys
from pathlib import Path

TARGET = "BarosUITests"
CLASS = re.compile(r"^(?:@\w+\s+)*(?:final\s+)?(?:class|extension)\s+(\w+)")
TEST = re.compile(r"^\s+(?:@\w+\s+)*func\s+(test\w+)\s*\(")


def find_tests(root):
    tests = set()
    for path in sorted((root / TARGET).rglob("*.swift")):
        current = None
        for line in path.read_text(encoding="utf-8").splitlines():
            if match := CLASS.match(line):
                current = match.group(1)
            elif current and (match := TEST.match(line)):
                tests.add(f"{TARGET}/{current}/{match.group(1)}")
    return sorted(tests)


def shard_flags(tests, shard, count):
    if not 1 <= shard <= count:
        raise SystemExit(f"shard {shard} is not between 1 and {count}")
    if len(tests) < count:
        raise SystemExit(f"found only {len(tests)} tests in {TARGET}, too few for {count} shards")
    if shard < count:
        return [f"-only-testing:{test}" for test in tests[shard - 1 :: count]]
    others = [test for index in range(count - 1) for test in tests[index::count]]
    return [f"-only-testing:{TARGET}"] + [f"-skip-testing:{test}" for test in others]


if __name__ == "__main__":
    repository = Path(__file__).resolve().parent.parent
    print("\n".join(shard_flags(find_tests(repository), int(sys.argv[1]), int(sys.argv[2]))))
