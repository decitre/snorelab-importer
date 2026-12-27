import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

import snorelab_adb as sl


NIGHT = sl.date(2024, 1, 1)
PAIR = tuple(f"{name}-2 Jan 2024 07 00.csv" for name in sl.REPORTS)


class FakePhone:
    def __init__(self):
        self.data = {
            PAIR[0]: b'"SnoreLab Data Export"\n"time"\n"model"\n"Start time"\n"2024-01-02 00:01:02"\n',
            PAIR[1]: b'"SnoreLab Remedies and Factors"\n"time"\n"model"\n\n"Groups"\n',
        }
        self.audio = {"000103.m4a": b"one", "000133.m4a": b"two"}
        self.transfers = []

    def export(self, cached):
        return PAIR

    def inventory(self):
        return {name: (1, len(content)) for name, content in self.data.items()}

    def recordings(self, session):
        self.session = session
        return "/samples", {n: hashlib.sha256(v).hexdigest() for n, v in self.audio.items()}

    def pull(self, source, target):
        self.transfers.append(source)
        if source == "/samples":
            target.mkdir()
            for name, content in self.audio.items():
                (target / name).write_bytes(content)
        elif source.startswith("/samples/"):
            target.write_bytes(self.audio[target.name])
        else:
            target.write_bytes(self.data[target.name])


class ImportTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.dest = Path(temp.name)
        self.phone = FakePhone()
        self.audio = self.dest / "Audio" / str(NIGHT)

    def sync(self):
        sl.sync(self.phone, self.dest, NIGHT)

    def test_midnight_repeat_and_resume(self):
        self.sync()
        self.assertEqual(self.phone.session, "20240102_000102")
        for p in [*self.audio.iterdir(), *self.dest.glob("*.csv")]:
            self.assertEqual(p.stat().st_mode & 0o777, 0o600)
        self.phone.transfers.clear()
        self.sync()
        self.assertEqual(len(self.phone.transfers), 2)
        (self.audio / "000103.m4a").unlink()
        self.sync()
        self.assertEqual(self.phone.transfers[-1], "/samples/000103.m4a")
        self.assertEqual((self.audio / "000103.m4a").read_bytes(), b"one")

    def test_changed_audio_refused(self):
        self.sync()
        self.phone.audio["000103.m4a"] = b"changed"
        with self.assertRaises(sl.ImportFailure):
            self.sync()
        self.assertEqual((self.audio / "000103.m4a").read_bytes(), b"one")

    def test_corruption_after_manifest(self):
        original = self.phone.pull

        def corrupt(source, target):
            original(source, target)
            if source == "/samples":
                (target / "000133.m4a").write_bytes(b"bad")

        self.phone.pull = corrupt
        with self.assertRaises(sl.ImportFailure):
            self.sync()
        self.assertFalse(list(self.audio.iterdir()))
        self.assertFalse(list(self.dest.glob(".import-*")))

    def test_invalid_pair(self):
        self.phone.data[PAIR[1]] = self.phone.data[PAIR[1]].replace(b"time", b"other")
        with self.assertRaises(sl.ImportFailure):
            self.sync()
        self.assertFalse(list(self.dest.iterdir()))

    def test_multiple_sessions(self):
        self.phone.data[PAIR[0]] += b'"2024-01-01 23:00:00"\n'
        with self.assertRaises(sl.ImportFailure):
            self.sync()

    def test_missing_night(self):
        with self.assertRaises(sl.ImportFailure):
            sl.sync(self.phone, self.dest, sl.date(2024, 1, 2))

    def test_symlink_refused(self):
        (self.dest / PAIR[1]).symlink_to(self.dest / "other")
        with self.assertRaises(sl.ImportFailure):
            self.sync()
        self.assertFalse((self.dest / "other").exists())

    def test_stale_pair(self):
        files = self.phone.inventory()
        self.assertEqual(sl.complete_pairs(files, {}), [PAIR])
        self.assertFalse(sl.complete_pairs(files, files))
        self.assertFalse(sl.complete_pairs(files, {PAIR[1]: files[PAIR[1]]}))

    @patch("snorelab_adb.run", return_value="List of devices attached\na device\nb device\n")
    def test_multiple_devices(self, _):
        with self.assertRaises(sl.ImportFailure):
            sl.device(None)
        self.assertEqual(sl.device("b").adb[-1], "b")

    def test_export_ui(self):
        phone = sl.Phone("test")
        def node(text, resource=""):
            return ET.Element("node", text=text, bounds="[10,40][30,60]",
                              **{"resource-id": resource})
        views = iter([[node("Settings")], [node("Settings")], [node("Export Data")],
                      [node("Export Data", sl.PACKAGE + ":id/export_start")]])
        phone.screen = lambda: next(views)
        actions = []
        phone.input = actions.append
        phone.shell = lambda command: None
        with patch("time.sleep"):
            self.assertEqual(phone.open_export(), "tap 20 50")
        self.assertEqual(len(actions), 3)
        self.assertTrue(actions[1].startswith("swipe "))
