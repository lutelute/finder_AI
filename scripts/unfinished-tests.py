"""Lists tests that started but never ended, from Swift Testing's event stream.

Usage: unfinished-tests.py EVENTS.jsonl
"""

import json
import sys


def main(path):
    names, kinds, started = {}, {}, {}
    with open(path, encoding="utf-8", errors="replace") as events:
        for line in events:
            try:
                record = json.loads(line)
            except ValueError:
                continue  # The last line can be cut short when the run is killed.
            payload = record.get("payload", {})
            if record.get("kind") == "test":
                names[payload["id"]] = payload.get("displayName") or payload.get("name")
                kinds[payload["id"]] = payload.get("kind")
            elif payload.get("kind") == "testStarted":
                started[payload["testID"]] = True
            elif payload.get("kind") == "testEnded":
                started.pop(payload["testID"], None)
    # A suite stays open as long as anything inside it does; the tests say enough.
    left = [test for test in started if kinds.get(test) != "suite"]
    for test in left:
        print(f"  {names.get(test, test)}\n      {test}")
    if not left:
        print("  (none recorded)")


if __name__ == "__main__":
    main(sys.argv[1])
