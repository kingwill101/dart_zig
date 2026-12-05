#!/usr/bin/env python3
"""Check vendored Dart API integrity; optionally compare the pinned upstream."""

import argparse
import hashlib
import json
from pathlib import Path
import urllib.request


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", action="store_true",
                        help="also download and verify the immutable SDK snapshot")
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent / "zig/vendor/dart"
    manifest = json.loads((root / "provenance.json").read_text())
    revision = manifest["verified_revision"]
    for name, entry in manifest["files"].items():
        local = (root / name).read_bytes()
        if hashlib.sha256(local).hexdigest() != entry["sha256"]:
            raise SystemExit(f"Vendored Dart API checksum mismatch: {name}")
        if args.upstream:
            url = f"https://raw.githubusercontent.com/dart-lang/sdk/{revision}/{entry['source']}"
            with urllib.request.urlopen(url, timeout=30) as response:
                upstream = response.read()
            expected = entry.get("upstream_sha256", entry["sha256"])
            if hashlib.sha256(upstream).hexdigest() != expected:
                raise SystemExit(f"Upstream Dart API checksum mismatch: {url}")
            # The historical copy removed one trailing space in dart_api.h.
            normalized = b"\n".join(line.rstrip(b" \t") for line in upstream.split(b"\n"))
            if local != upstream and local != normalized:
                raise SystemExit(f"Unexpected local changes relative to upstream: {name}")
    print(f"Verified {len(manifest['files'])} Dart API files against manifest ({revision}).")
    if args.upstream:
        print("Immutable upstream contents also verified.")


if __name__ == "__main__":
    main()
