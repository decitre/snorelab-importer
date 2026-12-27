#!/usr/bin/env python3
"""Trigger SnoreLab's Android export and import one night's recordings."""
import argparse
import csv
from datetime import date, datetime, timedelta
import hashlib
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

PACKAGE = "com.snorelab.app"
APP = f"Android/data/{PACKAGE}"
CACHE = f"/storage/emulated/0/{APP}/cache"
REPORTS = {"Export Data": "SnoreLab Data Export",
           "SnoreLab Remedies and Factors": "SnoreLab Remedies and Factors"}
EXPORT = re.compile(r"(Export Data|SnoreLab Remedies and Factors)-(\d{1,2} [A-Za-z]+ \d{4} \d{2} \d{2})\.csv")
CLIP = re.compile(r"(?:[01]\d|2[0-3])[0-5]\d[0-5]\d\.m4a", re.ASCII)


class ImportFailure(Exception):
    pass


def run(*args, timeout=30):
    result = subprocess.run(args, capture_output=True, timeout=timeout)
    if result.returncode:
        raise ImportFailure(f"ADB {args[3] if len(args) > 3 else 'connection'} failed. Check USB authorization and storage.")
    return result.stdout.decode()


def device(serial):
    devices = [line.split() for line in run("adb", "devices").splitlines()[1:] if line.strip()]
    if serial:
        devices = [d for d in devices if d[0] == serial]
    if len(devices) != 1 or devices[0][1:] != ["device"]:
        raise ImportFailure("Connect one authorized phone or select it with --serial.")
    return Phone(devices[0][0])


class Phone:
    def __init__(self, serial):
        self.adb = ("adb", "-s", serial)

    def shell(self, command, timeout=30):
        return run(*self.adb, "shell", command, timeout=timeout)

    def pull(self, source, target):
        run(*self.adb, "pull", source, str(target), timeout=900)

    def focus(self):
        return self.shell("dumpsys window | grep mCurrentFocus")

    def input(self, action):
        # Check again on the device immediately before every gesture.
        self.shell(f"dumpsys window | grep -F mCurrentFocus | grep -Fq ' {PACKAGE}/' && input {action}")
        time.sleep(0.7)

    def screen(self):
        xml = self.shell('''f=$(mktemp /data/local/tmp/snorelab.XXXXXX) || exit 1
trap 'unlink "$f"' EXIT
uiautomator dump "$f" >/dev/null && cat "$f"''')
        root = ET.fromstring(xml)
        nodes = list(root.iter("node"))
        if not nodes or nodes[0].get("package") != PACKAGE:
            raise ImportFailure("Unlock the phone and bring SnoreLab to the foreground.")
        return [n for n in nodes if n.get("package") == PACKAGE and n.get("enabled") == "true"]

    def open_export(self):
        self.shell(f"am start -W -n {PACKAGE}/.ui.launch.LaunchActivity")
        time.sleep(1)
        settings = False
        for _ in range(6):
            nodes = self.screen()
            button = control(nodes, "Export Data", PACKAGE + ":id/export_start")
            if button:
                return button
            entry = control(nodes, "Export Data")
            if entry:
                self.input(entry)
                continue
            if not settings:
                tab = control(nodes, "Settings", bottom=True)
                if not tab:
                    break
                self.input(tab)
                settings = True
            else:
                if not control(nodes, "Settings", bottom=True):
                    break
                width = max(bounds(n)[2] for n in nodes)
                height = max(bounds(n)[3] for n in nodes)
                self.input(f"swipe {width//2} {height*4//5} {width//2} {height//4} 500")
        raise ImportFailure("Export Data not found. Open SnoreLab's English Settings screen and retry.")

    def inventory(self):
        listing = self.shell(f"cd {CACHE} && for f in *.csv; do "
                             'if [ -f "$f" ] && [ ! -L "$f" ]; then stat -c "%Y %s %n" "$f"; fi; done')
        files = {}
        for line in listing.splitlines():
            modified, size, name = line.split(" ", 2)
            if EXPORT.fullmatch(name) and 0 < int(size) <= 32 * 1024**2:
                files[name] = (int(modified), int(size))
        return files

    def export(self, cached):
        if cached:
            pairs = complete_pairs(self.inventory(), {})
            if pairs:
                return pairs[-1]
            raise ImportFailure("No complete cached export pair.")
        button = self.open_export()
        before = self.inventory()
        self.input(button)
        previous = None
        for _ in range(30):
            current = self.inventory()
            pairs = complete_pairs(current, before)
            if pairs and current == previous:
                if "android/com.android.internal.app.ChooserActivity" in self.focus():
                    self.shell("dumpsys window | grep mCurrentFocus | grep -Fq "
                               "'android/com.android.internal.app.ChooserActivity' && input keyevent BACK")
                return pairs[-1]
            previous = current
            time.sleep(1)
        raise ImportFailure("No fresh stable CSV pair. Check the phone and retry after a minute.")

    def recordings(self, session):
        # Expand only Android volume names. Session is generated from a parsed datetime.
        paths = self.shell(f"for d in /storage/emulated/0/{APP}/files/samples/{session} "
                           f"/storage/*/{APP}/files/samples/{session}; do "
                           'if [ -d "$d" ]; then echo "$d"; fi; done').splitlines()
        if len(paths) != 1:
            raise ImportFailure(f"Expected one recording directory for {session}, found {len(paths)}.")
        remote = paths[0]
        if not re.fullmatch(r"/storage/(?:emulated/0|[A-Za-z0-9_-]+)/" + re.escape(f"{APP}/files/samples/{session}"), remote):
            raise ImportFailure("Unexpected storage path.")
        output = self.shell(f"cd {shlex.quote(remote)} && "
                            'for f in ./*; do [ -f "$f" ] && [ ! -L "$f" ] || exit 1; done; '
                            'sha256sum ./*', timeout=300)
        manifest = {}
        for line in output.splitlines():
            digest, name = line.split(maxsplit=1)
            name = name.removeprefix("./")
            if not CLIP.fullmatch(name) or not re.fullmatch("[a-f0-9]{64}", digest):
                raise ImportFailure("Unexpected recording name or checksum.")
            manifest[name] = digest
        if not manifest:
            raise ImportFailure("No recordings found.")
        return remote, manifest


def bounds(node):
    return tuple(map(int, re.findall(r"-?\d+", node.get("bounds"))))


def control(nodes, label, resource=None, bottom=False):
    matches = [n for n in nodes if n.get("text") == label and
               (resource is None or n.get("resource-id") == resource)]
    if not matches or (not bottom and len(matches) != 1):
        return None
    x, y, right, low = max(map(bounds, matches), key=lambda box: box[3])
    if x < 0 or y < 0 or right <= x or low <= y:
        return None
    return f"tap {(x+right)//2} {(y+low)//2}"


def complete_pairs(files, before):
    pairs = []
    for name in files:
        match = EXPORT.fullmatch(name)
        if not match or match[1] != "Export Data":
            continue
        pair = tuple(f"{prefix}-{match[2]}.csv" for prefix in REPORTS)
        if all(n in files and files[n] != before.get(n) for n in pair):
            pairs.append(pair)
    return sorted(pairs, key=lambda pair: files[pair[0]][0])


def session_for(paths, night):
    reports = []
    for path, title in zip(paths, REPORTS.values()):
        with path.open(encoding="utf-8-sig", newline="") as stream:
            rows = list(csv.reader(stream, strict=True))
        if len(rows) < 5 or rows[0] != [title] or not rows[1] or not rows[2]:
            raise ImportFailure("Unexpected SnoreLab CSV format.")
        reports.append(rows)
    data, groups = reports
    if data[1:3] != groups[1:3]:
        raise ImportFailure("CSV export timestamps or devices differ.")
    column = data[3].index("Start time")
    starts = set()
    for row in data[4:]:
        if row:
            start = datetime.strptime(row[column], "%Y-%m-%d %H:%M:%S")
            if (start - timedelta(hours=12)).date() == night:
                starts.add(start)
    if len(starts) != 1:
        raise ImportFailure(f"Expected one session for {night}, found {len(starts)}.")
    return starts.pop().strftime("%Y%m%d_%H%M%S")


def checksum(path):
    if path.is_symlink() or not path.is_file() or not path.stat().st_size:
        raise ImportFailure(f"Invalid file: {path.name}")
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def directory(path):
    if path.is_symlink():
        raise ImportFailure("Refusing a symbolic link as import directory.")
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    return path


def existing(path, digest):
    if not os.path.lexists(path):
        return False
    if checksum(path) != digest:
        raise ImportFailure(f"Conflicting local file: {path.name}. Nothing overwritten.")
    return True


def publish(source, target):
    source.chmod(0o600)
    os.link(source, target)


def sync(phone, dest, night, cached=False):
    root = Path(__file__).resolve().parent
    if dest.resolve().is_relative_to(root) or any((p / ".git").exists() for p in (dest.resolve(), *dest.resolve().parents)):
        raise ImportFailure("Choose a private destination outside the source tree and Git repositories.")
    directory(dest)
    print("Checking cached reports…" if cached else "Opening SnoreLab export…", flush=True)
    pair = phone.export(cached)
    with tempfile.TemporaryDirectory(dir=dest, prefix=".import-") as tmp:
        stage = Path(tmp)
        reports = [stage / name for name in pair]
        inventory = phone.inventory()
        for path in reports:
            phone.pull(f"{CACHE}/{path.name}", path)
            if path.is_symlink() or not path.is_file() or path.stat().st_size != inventory[path.name][1]:
                raise ImportFailure("Incomplete CSV transfer.")
        after = phone.inventory()
        if any(after.get(name) != inventory[name] for name in pair):
            raise ImportFailure("Reports changed during transfer.")
        session = session_for(reports, night)
        pending = [p for p in reports if not existing(dest / p.name, checksum(p))]
        for path in pending:
            publish(path, dest / path.name)
        print(f"Verified both CSVs ({len(pending)} new). Checking phone recordings…", flush=True)
        remote, manifest = phone.recordings(session)
        audio = directory(directory(dest / "Audio") / night.isoformat())
        missing = [n for n, digest in manifest.items() if not existing(audio / n, digest)]
        clips = stage / "clips"
        print(f"Transferring {len(missing)} of {len(manifest)} clips…", flush=True)
        if len(missing) == len(manifest):
            phone.pull(remote, clips)
        elif missing:
            clips.mkdir()
            for name in missing:
                phone.pull(f"{remote}/{name}", clips / name)
        if missing:
            if set(p.name for p in clips.iterdir()) != set(missing):
                raise ImportFailure("Recording folder changed during transfer.")
            for name in missing:
                if checksum(clips / name) != manifest[name]:
                    raise ImportFailure(f"Recording verification failed: {name}")
            for name in missing:
                publish(clips / name, audio / name)
        print(f"{night}: {len(manifest)} verified recordings, {len(missing)} added.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--night", type=date.fromisoformat, default=date.today()-timedelta(days=1),
                        help="evening YYYY-MM-DD (default yesterday)")
    parser.add_argument("--serial", help="ADB device serial")
    parser.add_argument("--cached", action="store_true", help="use latest complete cached pair without UI")
    args = parser.parse_args()
    os.umask(0o077)
    try:
        sync(device(args.serial), args.destination, args.night, args.cached)
    except (ImportFailure, OSError, ValueError, IndexError, KeyError, csv.Error,
            ET.ParseError, subprocess.TimeoutExpired) as exc:
        print(f"Import failed: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
