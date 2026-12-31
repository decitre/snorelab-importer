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

    def test_requires_awake_and_hidden_keyguard(self):
        phone = sl.Phone("test")
        for power, showing, monitor, expected in [
            ("Dozing", "false", "false", False),
            ("Awake", "true", "false", False),
            ("Awake", "false", "true", False),
            ("Awake", "false", "false", True),
        ]:
            state = f"  mWakefulness={power}\n    showing={showing}\n  mIsShowing={monitor}\n"
            with patch.object(phone, "shell", return_value=state):
                self.assertEqual(phone.unlocked(), expected)
        with patch.object(phone, "shell", return_value="mWakefulness=Awake"):
            with self.assertRaises(sl.ImportFailure):
                phone.unlocked()

    def test_unlock_transition_and_timeout(self):
        phone = sl.Phone("test")
        with patch("time.sleep"), patch("time.monotonic", return_value=1):
            with patch.object(phone, "unlocked", side_effect=[False, True, False, True, True]) as check:
                phone.wait_for_unlock(20)
                self.assertEqual(check.call_count, 5)
            with self.assertRaisesRegex(sl.ImportFailure, "Timed out"):
                phone.wait_for_unlock(1)

    def test_folder_requires_one_candidate(self):
        phone = sl.Phone("test")
        names = "20240101_115959\n20240102_000102\n20240102_120000\n"
        with patch.object(phone, "shell", return_value=names):
            self.assertEqual(phone.night_folder(NIGHT), "20240102_000102")
        with patch.object(phone, "shell", return_value=names + "20240101_120000\n"):
            self.assertIsNone(phone.night_folder(NIGHT))

    def test_locked_stage_then_fresh_export(self):
        phone = self.phone
        phone.unlocked = lambda: False
        phone.night_folder = lambda night: "20240102_000102"
        events = []
        def wait(deadline):
            self.assertEqual(phone.transfers, ["/samples"])
            self.assertFalse(list(self.audio.iterdir()))
            events.append("wait")
        phone.wait_for_unlock = wait
        phone.export = lambda cached: events.append(("export", cached)) or PAIR
        sl.sync(phone, self.dest, NIGHT, wait_unlock=60)
        self.assertEqual(events, ["wait", ("export", False)])
        self.assertEqual(phone.transfers.count("/samples"), 1)
        self.assertEqual((self.audio / "000103.m4a").read_bytes(), b"one")

    def test_locked_changed_recording_rechecked(self):
        phone = self.phone
        phone.unlocked = lambda: False
        phone.night_folder = lambda night: "20240102_000102"
        phone.wait_for_unlock = lambda deadline: phone.audio.update({"000103.m4a": b"new"})
        sl.sync(phone, self.dest, NIGHT, wait_unlock=60)
        self.assertEqual((self.audio / "000103.m4a").read_bytes(), b"new")

    def test_abort_discards_staged_files_without_ui(self):
        phone = self.phone
        phone.unlocked = lambda: False
        phone.night_folder = lambda night: "20240102_000102"
        def abort(deadline):
            raise sl.ImportFailure("timeout")
        phone.wait_for_unlock = abort
        with patch.object(phone, "export") as export:
            with self.assertRaisesRegex(sl.ImportFailure, "timeout"):
                sl.sync(phone, self.dest, NIGHT, wait_unlock=60)
            export.assert_not_called()
        self.assertFalse(list(self.dest.rglob("*.m4a")))
        self.assertFalse(list(self.dest.glob(".import-*")))

    def test_adjacent_export_seconds_require_same_minute_and_device(self):
        for name, stamp in zip(PAIR, (b"2024-01-02 07:00:00", b"2024-01-02 07:00:01")):
            self.phone.data[name] = self.phone.data[name].replace(b"time", stamp, 1)
        self.sync()
        valid = self.phone.data[PAIR[1]]
        for old, new in [(b"07:00:01", b"07:00:02"), (b"model", b"other"),
                         (b"07:00:01", b"06:59:59")]:
            self.phone.data[PAIR[1]] = valid.replace(old, new)
            with self.assertRaises(sl.ImportFailure):
                self.sync()
