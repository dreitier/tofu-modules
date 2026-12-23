"""Full dump of an OpenViking server (>= v0.5.10) as one tar file.

Submits POST /api/v1/admin/full-backup with the root key, waits for the task and streams the files of the dump
(full-dump.json + accounts/<id>/data/*) into the tar, checking size and SHA-256 of each. Standard library only.
The tar appears under its final name only when it is complete; any failure exits non-zero.

Environment: OPENVIKING_CLI_CONFIG_FILE (JSON with url and root_api_key), BACKUP_FILE, BACKUP_DIR_NAME (top directory
in the tar), MAX_PART_SIZE_BYTES, TASK_TIMEOUT_SECONDS, POLL_SECONDS.
"""

import hashlib
import json
import os
import sys
import tarfile
import time
import urllib.error
import urllib.request

with open(os.environ["OPENVIKING_CLI_CONFIG_FILE"], encoding="utf-8") as f:
    config = json.load(f)
URL = config["url"].rstrip("/")
KEY = config["root_api_key"]
TARGET = os.environ["BACKUP_FILE"]
TOP = os.environ.get("BACKUP_DIR_NAME", "openviking-full")
PART_SIZE = int(os.environ.get("MAX_PART_SIZE_BYTES", str(256 * 1024 * 1024)))
TIMEOUT = int(os.environ.get("TASK_TIMEOUT_SECONDS", "3600"))
POLL = float(os.environ.get("POLL_SECONDS", "5"))


def request(path, body=None):
    data = None if body is None else json.dumps(body).encode()
    headers = {"X-API-Key": KEY, "Content-Type": "application/json"}
    return urllib.request.urlopen(urllib.request.Request(URL + path, data=data, headers=headers), timeout=300)


def call(path, body=None):
    with request(path, body) as response:
        return json.load(response)["result"]


def submit():
    try:
        return call("/api/v1/admin/full-backup", {"max_part_size": PART_SIZE})["task_id"]
    except urllib.error.HTTPError as exc:
        if exc.code == 412:
            # v0.5.10: the root key acts as user "default" of account "default"; tasks need a registered user and
            # the server reports a missing one as "Identity deletion is in progress"
            print('HTTP 412: is the user "default" registered in the account "default"? (module README)', flush=True)
        raise


def wait(task_id):
    deadline = time.monotonic() + TIMEOUT
    while time.monotonic() < deadline:
        try:
            task = call(f"/api/v1/tasks/{task_id}")
        except urllib.error.HTTPError as exc:
            if exc.code < 500:
                raise
            print(f"task status: HTTP {exc.code}, retrying", flush=True)
        except (urllib.error.URLError, TimeoutError, ConnectionError) as exc:
            print(f"task status: {exc}, retrying", flush=True)
        else:
            if task["status"] == "completed":
                return
            if task["status"] in ("failed", "cancelled"):
                sys.exit(f"full backup {task['status']}: {task.get('error')}")
        time.sleep(POLL)
    sys.exit(f"full backup not finished after {TIMEOUT} s (task {task_id})")


class Hashing:
    """File object that hashes what tarfile reads from the HTTP response."""

    def __init__(self, stream):
        self.stream = stream
        self.sha256 = hashlib.sha256()

    def read(self, size=-1):
        chunk = self.stream.read(size)
        self.sha256.update(chunk)
        return chunk


def main():
    task_id = submit()
    print(f"full backup submitted: task {task_id}", flush=True)
    wait(task_id)

    files = call(f"/api/v1/pack/download/{task_id}")["files"]
    if len(files) < 2 or files[0]["path"] != "full-dump.json":
        sys.exit("full backup: unexpected file list")
    partial = TARGET + ".partial"
    now = int(time.time())
    with tarfile.open(partial, "w") as tar:
        for entry in files:
            info = tarfile.TarInfo(f"{TOP}/{entry['path']}")
            info.size, info.mtime, info.mode = entry["size"], now, 0o600
            with request(entry["download_path"]) as response:
                source = Hashing(response)
                tar.addfile(info, source)  # raises if the stream is shorter than size
            if source.sha256.hexdigest() != entry["sha256"]:
                sys.exit(f"checksum mismatch: {entry['path']}")
    os.replace(partial, TARGET)
    print(f"{len(files)} files, {os.path.getsize(TARGET)} bytes: {TARGET}", flush=True)


try:
    main()
except urllib.error.HTTPError as exc:
    sys.exit(f"HTTP {exc.code} {exc.url}: {exc.read(2000).decode(errors='replace')}")
