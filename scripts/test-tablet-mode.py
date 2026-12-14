#!/usr/bin/python3 -I
"""Host-side tests for scripts/tablet-mode (issue #55), against fake sysfs
trees and fake cosmic-randr / monitor-sensor commands. No convertible, root,
uinput or COSMIC session needed.

    python3 scripts/test-tablet-mode.py
"""

import importlib.machinery
import importlib.util
import os
import struct
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "tablet-mode")


def load_module():
    loader = importlib.machinery.SourceFileLoader("tablet_mode", SCRIPT)
    spec = importlib.util.spec_from_loader("tablet_mode", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


tm = load_module()

KDL = """\
output "eDP-1" enabled=#true {{
  description make="BOE" model="0x0abc"
  physical 290 170
  position 0 0
  scale 1.25
  transform "{transform}"
  modes {{
    mode 1920 1200 48000
    mode 1920 1200 60001 current=#true preferred=#true
  }}
}}
output "DP-1" enabled=#true {{
  description make="Dell" model="U2720Q"
  physical 600 340
  position 1536 0
  scale 1.00
  modes {{
    mode 3840 2160 60000 current=#true preferred=#true
  }}
}}
"""


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


class Pure(unittest.TestCase):
    def test_tablet_mode_bit(self):
        self.assertFalse(tm.has_tablet_mode_bit("1"))       # lid switch only
        self.assertTrue(tm.has_tablet_mode_bit("2"))
        self.assertTrue(tm.has_tablet_mode_bit("3"))        # lid + tablet
        self.assertTrue(tm.has_tablet_mode_bit("10 2"))     # last word counts
        self.assertFalse(tm.has_tablet_mode_bit("2 0"))
        self.assertFalse(tm.has_tablet_mode_bit(""))
        self.assertFalse(tm.has_tablet_mode_bit("zz"))

    def test_ioctl_numbers(self):
        self.assertEqual(struct.calcsize("HHHH80sI"), 92)
        self.assertEqual(tm.UI_DEV_SETUP, (1 << 30) | (92 << 16) | (ord("U") << 8) | 3)
        self.assertEqual(tm.UI_SET_EVBIT, (1 << 30) | (4 << 16) | (ord("U") << 8) | 100)
        self.assertEqual(tm.UI_SET_SWBIT, (1 << 30) | (4 << 16) | (ord("U") << 8) | 109)
        self.assertEqual(tm.EVIOCGSW(8), 0x8008451B)

    def test_hysteresis(self):
        state = False
        seen = []
        for angle in (0, 120, 185, 199, 200, 260, 180, 161, 500, 160, 359, -1):
            state = tm.next_tablet_state(state, angle)
            seen.append(state)
        self.assertEqual(seen, [False, False, False, False, True, True, True, True,
                                True, False, True, True])
        self.assertTrue(tm.next_tablet_state(True, None))

    def test_kdl(self):
        outputs = tm.parse_randr_kdl(KDL.format(transform="rotate90"))
        self.assertEqual(outputs["eDP-1"]["mode"], (1920, 1200, 60001))
        self.assertEqual(outputs["eDP-1"]["transform"], "rotate90")
        self.assertEqual(outputs["DP-1"]["transform"], "normal")
        name, info = tm.internal_output(outputs)
        self.assertEqual(name, "eDP-1")
        self.assertEqual(tm.internal_output({"DP-1": outputs["DP-1"]}), (None, None))

    def test_rotation(self):
        self.assertEqual(tm.rotated_transform("normal", "normal"), "normal")
        self.assertEqual(tm.rotated_transform("normal", "left-up"), "rotate90")
        self.assertEqual(tm.rotated_transform("normal", "right-up"), "rotate270")
        self.assertEqual(tm.rotated_transform("normal", "bottom-up"), "rotate180")
        # Portrait panels (DRM panel orientation) start from their own transform.
        self.assertEqual(tm.rotated_transform("rotate270", "left-up"), "normal")
        self.assertIsNone(tm.rotated_transform("flipped", "left-up"))
        self.assertIsNone(tm.rotated_transform("normal", "undefined"))

    def test_orientation_lines(self):
        self.assertEqual(tm.parse_orientation(
            "=== Has accelerometer (orientation: normal, tilt: vertical)"), "normal")
        self.assertEqual(tm.parse_orientation(
            "    Accelerometer orientation changed: left-up"), "left-up")
        self.assertIsNone(tm.parse_orientation("    Tilt changed: tilted-down"))


class WithTree(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = self.tmp.name
        tm.SYS_INPUT = os.path.join(self.root, "sys/class/input")
        tm.SYS_IIO = os.path.join(self.root, "sys/bus/iio/devices")
        tm.DEV_INPUT = "/dev/input"
        tm.CONF = os.path.join(self.root, "tablet-mode.conf")
        os.environ["XDG_STATE_HOME"] = os.path.join(self.root, "state")

    def tearDown(self):
        os.environ.pop("XDG_STATE_HOME", None)
        self.tmp.cleanup()

    def add_input(self, n, name, sw, event):
        base = os.path.join(tm.SYS_INPUT, f"input{n}")
        write(os.path.join(base, "name"), name + "\n")
        write(os.path.join(base, "capabilities/sw"), sw + "\n")
        os.makedirs(os.path.join(base, f"event{event}"))

    def test_find_switches(self):
        self.add_input(0, "Lid Switch", "1", 0)
        self.add_input(4, "Intel Virtual Switches", "2", 6)
        self.add_input(9, tm.UINPUT_NAME, "2", 12)
        self.assertEqual(tm.find_switches(), [("Intel Virtual Switches", "/dev/input/event6")])
        self.assertEqual(len(tm.find_switches(include_ours=True)), 2)

    def test_lid_angle(self):
        self.assertIsNone(tm.find_lid_angle())
        write(os.path.join(tm.SYS_IIO, "iio:device0/name"), "cros-ec-accel\n")
        write(os.path.join(tm.SYS_IIO, "iio:device2/name"), "cros-ec-lid-angle\n")
        write(os.path.join(tm.SYS_IIO, "iio:device2/in_angl_raw"), "273\n")
        path = tm.find_lid_angle()
        self.assertTrue(path.endswith("iio:device2/in_angl_raw"))
        self.assertEqual(tm.read_angle(path), 273)

    def test_conf(self):
        self.assertEqual(tm.load_conf(), {"TABLET_MODE": True, "OSK": True, "ROTATE": True})
        write(tm.CONF, "# written by ujust\nROTATE=off\nOSK = \"no\"\nBOGUS=1\n")
        self.assertEqual(tm.load_conf(), {"TABLET_MODE": True, "OSK": False, "ROTATE": False})

    def test_osk_default_user(self):
        tm.osk_enter()
        self.assertTrue(tm.osk_get("ime_activation"))
        tm.osk_set("always_shown", True)
        tm.osk_leave()
        self.assertFalse(tm.osk_get("ime_activation"))
        self.assertFalse(tm.osk_get("always_shown"))
        with open(os.path.join(tm.osk_dir(), "ime_activation")) as f:
            self.assertEqual(f.read(), "false")

    def test_osk_user_already_on(self):
        tm.osk_set("ime_activation", True)
        tm.osk_enter()
        tm.osk_leave()
        self.assertTrue(tm.osk_get("ime_activation"), "a setting the user chose must survive")


class Commands(unittest.TestCase):
    """Runs the script itself, as systemd would, with fake helpers on PATH."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        r = self.tmp.name
        self.bin = os.path.join(r, "bin")
        self.log = os.path.join(r, "randr.log")
        self.transform = os.path.join(r, "transform")
        self.state_dir = os.path.join(r, "run")
        self.xdg = os.path.join(r, "state")
        write(self.transform, "normal")
        write(os.path.join(r, "kdl.tmpl"), KDL)
        write(os.path.join(self.bin, "cosmic-randr"), textwrap.dedent(f"""\
            #!/bin/bash
            if [ "$1" = list ]; then
              t=$(cat {self.transform}); sed "s/{{transform}}/$t/; s/{{{{/{{/g; s/}}}}/}}/g" {r}/kdl.tmpl
            elif [ "$1" = mode ]; then
              echo "$*" >> {self.log}
              while [ $# -gt 0 ]; do [ "$1" = --transform ] && echo "$2" > {self.transform}; shift; done
            fi
            """))
        write(os.path.join(self.bin, "monitor-sensor"), textwrap.dedent("""\
            #!/bin/bash
            echo "    Waiting for iio-sensor-proxy to appear"
            echo "=== Has accelerometer (orientation: normal, tilt: vertical)"
            sleep 0.5
            echo "    Accelerometer orientation changed: left-up"
            exec sleep 60
            """))
        for f in ("cosmic-randr", "monitor-sensor"):
            os.chmod(os.path.join(self.bin, f), 0o755)
        self.env = dict(os.environ,
                        PATH=self.bin + os.pathsep + os.environ["PATH"],
                        XDG_STATE_HOME=self.xdg,
                        FEDORA_MOJO_TABLET_STATE_DIR=self.state_dir,
                        FEDORA_MOJO_TABLET_CONF=os.path.join(r, "tablet-mode.conf"),
                        FEDORA_MOJO_TABLET_SYS_INPUT=os.path.join(r, "sys/class/input"),
                        FEDORA_MOJO_TABLET_SYS_IIO=os.path.join(r, "sys/bus/iio/devices"),
                        FEDORA_MOJO_TABLET_QUIRKS=os.path.join(r, "local-overrides.quirks"))

    def tearDown(self):
        self.tmp.cleanup()

    def run_cmd(self, *args):
        return subprocess.run([sys.executable, "-I", SCRIPT, *args], env=self.env,
                              capture_output=True, text=True, timeout=30)

    def osk(self, key):
        try:
            with open(os.path.join(self.xdg, "cosmic/com.system76.CosmicOSK/v1", key)) as f:
                return f.read()
        except FileNotFoundError:
            return None

    def wait_for(self, check, what, seconds=8):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if check():
                return
            time.sleep(0.1)
        self.fail(f"timed out waiting for {what}; session log:\n{self.session_log()}")

    def session_log(self):
        if self.proc.poll() is None:
            return "(still running)"
        return self.proc.stdout.read()

    def randr_log(self):
        try:
            with open(self.log) as f:
                return f.read()
        except FileNotFoundError:
            return ""

    def test_daemon_exits_on_a_normal_laptop(self):
        os.makedirs(os.path.join(self.tmp.name, "sys/class/input/input0/event0"))
        write(os.path.join(self.tmp.name, "sys/class/input/input0/capabilities/sw"), "1\n")
        res = self.run_cmd("daemon")
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn("not a convertible", res.stdout)
        self.assertFalse(os.path.exists(os.path.join(self.state_dir, "state")))

    def test_daemon_turned_off(self):
        write(self.env["FEDORA_MOJO_TABLET_CONF"], "TABLET_MODE=off\n")
        res = self.run_cmd("daemon")
        self.assertEqual(res.returncode, 0)
        self.assertIn("turned off", res.stdout)

    def test_status_runs_without_root(self):
        res = self.run_cmd("status")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("Tablet-mode switch: none", res.stdout)
        self.assertIn("doesn't report tablet mode", res.stdout)

    def test_session_flip_and_back(self):
        os.makedirs(self.state_dir)
        write(os.path.join(self.state_dir, "state"), "0\n")
        self.proc = subprocess.Popen([sys.executable, "-I", SCRIPT, "session"], env=self.env,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        try:
            time.sleep(0.5)
            self.assertIsNone(self.osk("ime_activation"), "laptop mode must not touch the OSK")

            with open(os.path.join(self.state_dir, "state.tmp"), "w") as f:
                f.write("1\n")
            os.replace(os.path.join(self.state_dir, "state.tmp"), os.path.join(self.state_dir, "state"))
            self.wait_for(lambda: self.osk("ime_activation") == "true", "OSK pop-up on")
            self.wait_for(lambda: "--transform rotate90" in self.randr_log(), "rotation to left-up")
            self.assertIn("mode eDP-1 1920 1200 --refresh 60.001 --transform rotate90", self.randr_log())
            self.assertNotIn("DP-1 3840", self.randr_log())

            write(os.path.join(self.state_dir, "state"), "0\n")
            self.wait_for(lambda: self.osk("ime_activation") == "false", "OSK pop-up off")
            self.wait_for(lambda: self.randr_log().rstrip().endswith("--transform normal"),
                          "screen back to normal")

            # The daemon stopping (runtime directory removed) ends the session helper.
            os.unlink(os.path.join(self.state_dir, "state"))
            os.rmdir(self.state_dir)
            self.proc.wait(timeout=8)
            self.assertEqual(self.proc.returncode, 0)
        finally:
            if self.proc.poll() is None:
                self.proc.kill()
                self.proc.wait()
            self.proc.stdout.close()

    def test_session_cleans_up_after_a_crash_in_tablet_mode(self):
        os.makedirs(self.state_dir)
        write(os.path.join(self.state_dir, "state"), "0\n")
        write(os.path.join(self.xdg, "cosmic/com.system76.CosmicOSK/v1/ime_activation"), "true")
        write(os.path.join(self.xdg, "fedora-mojo/tablet-mode-osk"), "ime_activation\n")
        write(os.path.join(self.xdg, "fedora-mojo/tablet-mode-rotation"), "eDP-1 normal\n")
        write(self.transform, "rotate270")
        self.proc = subprocess.Popen([sys.executable, "-I", SCRIPT, "session"], env=self.env,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        try:
            self.wait_for(lambda: self.osk("ime_activation") == "false", "stale OSK setting undone")
            self.wait_for(lambda: "--transform normal" in self.randr_log(), "stale rotation undone")
        finally:
            self.proc.terminate()
            self.proc.wait(timeout=8)
            self.proc.stdout.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
