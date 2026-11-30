#!/usr/bin/env python3
"""Verify the scratch image contains only the public backend executable."""
import json
import sys
import tarfile

with tarfile.open(sys.argv[1]) as archive:
    manifests = json.load(archive.extractfile("manifest.json"))
    if len(manifests) != 1:
        raise SystemExit("Expected exactly one image.")
    manifest = manifests[0]
    config = json.load(archive.extractfile(manifest["Config"]))["config"]
    if config.get("User") != "65532:65532" or config.get("Entrypoint") != ["/backend"]:
        raise SystemExit("Unexpected image user/entrypoint.")
    expected_env = ["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"]
    if config.get("Env") != expected_env or config.get("Cmd") or config.get("Volumes"):
        raise SystemExit("Unexpected embedded environment, command or volumes.")
    files = []
    for layer in manifest["Layers"]:
        with tarfile.open(fileobj=archive.extractfile(layer)) as contents:
            for entry in contents:
                if entry.isdir():
                    continue
                if not entry.isfile() or entry.name.removeprefix("./") != "backend":
                    raise SystemExit("Unexpected image layer content.")
                files.append(entry.name)
    if len(files) != 1:
        raise SystemExit("Expected only one backend binary.")
print("Image check passed: one non-root backend binary, no embedded runtime configuration.")
