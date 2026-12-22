#!/usr/bin/env python3
"""Test when cosmic-idle turns the screen off, against a mock Wayland compositor.

Usage: test-cosmic-idle.py /path/to/cosmic-idle

Speaks just enough of the Wayland wire protocol to act as cosmic-comp for one
client, so it needs no GPU, session or Python packages, only dbus-daemon and
gdbus (for the org.freedesktop.ScreenSaver inhibitor). Like cosmic-comp, the
mock doesn't draw layer surfaces while the session is locked, so the
fade-to-black surface gets no frame callbacks then. "loginctl" is a fake that
creates the lock file cosmic-greeter keeps while the session is locked.
"""

import os
import selectors
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor

GLOBALS = {
    1: ("wl_compositor", 5),
    2: ("wl_seat", 7),
    3: ("zwlr_layer_shell_v1", 4),
    4: ("wp_viewporter", 1),
    5: ("wp_single_pixel_buffer_manager_v1", 1),
    6: ("ext_idle_notifier_v1", 2),
    7: ("zwlr_output_power_manager_v1", 1),
}
IDLE_MS = 1000
FADE = 5.0
# Idle time + fade + the patch's 1 s of slack + room for a slow machine
OFF_WAIT = IDLE_MS / 1000 + FADE + 4


class Compositor(threading.Thread):
    def __init__(self, path, locked):
        super().__init__(daemon=True)
        self.listener = socket.socket(socket.AF_UNIX)
        self.listener.bind(path)
        self.listener.listen()
        self.locked = locked  # callable
        self.mutex = threading.RLock()
        self.conn = None
        self.registry = None
        self.objects = {1: ("wl_display", None)}
        self.next_name = 100
        self.outputs = {}  # global name -> powered on?
        self.log = []  # (global name, powered on?) for every set_mode
        self.idle = {}  # notification id -> dict
        self.frames = []  # (due, callback id, surface id)
        self.pending = {}  # surface id -> callback ids
        self.inhibited = False
        self.error = None

    # --- things that happen to the compositor

    def add_output(self):
        with self.mutex:
            name = self.next_name
            self.next_name += 1
            self.outputs[name] = True
            if self.registry:
                self.send_global(name, "wl_output", 4)
            return name

    def remove_output(self, name):
        with self.mutex:
            del self.outputs[name]
            self.event(self.registry, 1, struct.pack("=I", name))

    def input(self):
        with self.mutex:
            for id_, n in self.idle.items():
                self.resume(id_, n)

    def set_inhibited(self, value):
        with self.mutex:
            self.inhibited = value
            for id_, n in self.idle.items():
                if not n["ignore_inhibitor"]:
                    self.resume(id_, n)

    def resume(self, id_, n):
        if n["idled"]:
            self.event(id_, 1)
        n["idled"] = False
        n["since"] = time.monotonic()

    def is_off(self):
        with self.mutex:
            return bool(self.outputs) and not any(self.outputs.values())

    def is_on(self):
        with self.mutex:
            return all(self.outputs.values())

    # --- wire protocol

    def event(self, obj, opcode, payload=b""):
        head = struct.pack("=II", obj, (len(payload) + 8) << 16 | opcode)
        try:
            self.conn.sendall(head + payload)
        except OSError:
            pass  # the client is gone

    def send_global(self, name, interface, version):
        raw = interface.encode() + b"\0"
        raw = struct.pack("=I", len(raw)) + raw + b"\0" * (-len(raw) % 4)
        self.event(self.registry, 0, struct.pack("=I", name) + raw + struct.pack("=I", version))

    def run(self):
        try:
            self.serve()
        except Exception as err:  # reported by the test
            self.error = err
            raise

    def serve(self):
        self.conn, _ = self.listener.accept()
        selector = selectors.DefaultSelector()
        selector.register(self.conn, selectors.EVENT_READ)
        buffer = b""
        while True:
            if selector.select(0.01):
                try:
                    data = self.conn.recv(65536)
                except ConnectionResetError:
                    return
                if not data:
                    return
                buffer += data
            with self.mutex:
                while len(buffer) >= 8:
                    obj, word = struct.unpack_from("=II", buffer)
                    size = word >> 16
                    if len(buffer) < size:
                        break
                    self.request(obj, word & 0xFFFF, buffer[8:size])
                    buffer = buffer[size:]
                self.timers()

    def timers(self):
        now = time.monotonic()
        for id_, n in self.idle.items():
            blocked = self.inhibited and not n["ignore_inhibitor"]
            if not n["idled"] and not blocked and now - n["since"] >= n["timeout"]:
                n["idled"] = True
                self.event(id_, 0)
        if not self.locked():
            due = [f for f in self.frames if f[0] <= now]
            self.frames = [f for f in self.frames if f[0] > now]
            for _, callback, surface in due:
                if surface in self.objects:
                    self.event(callback, 0, struct.pack("=I", int(now * 1000) & 0xFFFFFFFF))
                self.delete(callback)

    def delete(self, id_):
        self.objects.pop(id_, None)
        self.event(1, 1, struct.pack("=I", id_))

    def request(self, obj, opcode, body):
        interface, data = self.objects[obj]
        u32 = lambda i: struct.unpack_from("=I", body, i * 4)[0]
        key = (interface, opcode)
        if key == ("wl_display", 0):  # sync
            self.event(u32(0), 0, struct.pack("=I", 0))
            self.event(1, 1, struct.pack("=I", u32(0)))
        elif key == ("wl_display", 1):  # get_registry
            self.registry = u32(0)
            self.objects[self.registry] = ("wl_registry", None)
            for name, (iface, version) in GLOBALS.items():
                self.send_global(name, iface, version)
            for name in self.outputs:
                self.send_global(name, "wl_output", 4)
        elif key == ("wl_registry", 0):  # bind
            length = u32(1)
            iface = body[8 : 8 + length - 1].decode()
            new_id = struct.unpack_from("=I", body, len(body) - 4)[0]
            self.objects[new_id] = (iface, u32(0))
        elif key == ("wl_compositor", 0):
            self.objects[u32(0)] = ("wl_surface", None)
        elif key == ("wl_seat", 0):
            self.objects[u32(0)] = ("wl_pointer", None)
        elif key == ("wl_surface", 3):  # frame
            self.objects[u32(0)] = ("wl_callback", None)
            self.pending.setdefault(obj, []).append(u32(0))
        elif key == ("wl_surface", 6):  # commit
            layer = next(
                (i for i, o in self.objects.items() if o[0] == "zwlr_layer_surface_v1" and o[1]["surface"] == obj),
                None,
            )
            if layer and not self.objects[layer][1]["configured"]:
                self.objects[layer][1]["configured"] = True
                self.event(layer, 0, struct.pack("=III", 1, 1920, 1080))
            for callback in self.pending.pop(obj, []):
                self.frames.append((time.monotonic() + 0.016, callback, obj))
        elif key == ("zwlr_layer_shell_v1", 0):
            self.objects[u32(0)] = ("zwlr_layer_surface_v1", {"surface": u32(1), "configured": False})
        elif key == ("wp_viewporter", 1):
            self.objects[u32(0)] = ("wp_viewport", None)
        elif key == ("wp_single_pixel_buffer_manager_v1", 1):
            self.objects[u32(0)] = ("wl_buffer", None)
        elif interface == "ext_idle_notifier_v1" and opcode in (1, 2):
            self.objects[u32(0)] = ("ext_idle_notification_v1", None)
            self.idle[u32(0)] = {
                "timeout": u32(1) / 1000,
                "since": time.monotonic(),
                "idled": False,
                "ignore_inhibitor": opcode == 2,
            }
        elif key == ("zwlr_output_power_manager_v1", 0):
            self.objects[u32(0)] = ("zwlr_output_power_v1", self.objects[u32(1)][1])
        elif key == ("zwlr_output_power_v1", 0):  # set_mode
            if data in self.outputs:
                self.outputs[data] = bool(u32(0))
                self.log.append((data, bool(u32(0))))
        elif key in (
            ("wl_surface", 0),
            ("zwlr_layer_surface_v1", 7),
            ("wp_viewport", 0),
            ("wl_buffer", 0),
            ("ext_idle_notification_v1", 0),
        ):  # destroy
            self.idle.pop(obj, None)
            self.delete(obj)


class Session:
    """One cosmic-idle, with its own compositor, D-Bus and lock state."""

    def __init__(self, binary, locked=False, screen_off=f"Some({IDLE_MS})"):
        self.tmp = tempfile.TemporaryDirectory(prefix="cosmic-idle-")
        root = self.tmp.name
        self.lockfile = f"{root}/run/cosmic-greeter-7.lock"
        os.mkdir(f"{root}/run", 0o700)
        os.mkdir(f"{root}/bin")
        conf = f"{root}/config/cosmic/com.system76.CosmicIdle/v1"
        os.makedirs(conf)
        # No suspend time: the test must never suspend the machine it runs on
        for key, value in {
            "screen_off_time": screen_off,
            "suspend_on_battery_time": "None",
            "suspend_on_ac_time": "None",
        }.items():
            with open(f"{conf}/{key}", "w") as f:
                f.write(value)
        for name, script in {
            "loginctl": f'[ "$1" = lock-session ] && : > {self.lockfile}',
            "systemctl": "exit 1",
        }.items():
            with open(f"{root}/bin/{name}", "w") as f:
                f.write(f"#!/bin/sh\n{script}\n")
            os.chmod(f"{root}/bin/{name}", 0o755)
        if locked:
            self.lock()
        self.comp = Compositor(f"{root}/run/wayland-test", self.is_locked)
        self.output = self.comp.add_output()
        self.comp.start()
        self.env = {
            "PATH": f"{root}/bin:/usr/bin:/bin",
            "HOME": root,
            "XDG_RUNTIME_DIR": f"{root}/run",
            "XDG_CONFIG_HOME": f"{root}/config",
            "XDG_STATE_HOME": f"{root}/state",
            "XDG_SESSION_ID": "7",
            "WAYLAND_DISPLAY": "wayland-test",
            "DBUS_SYSTEM_BUS_ADDRESS": f"unix:path={root}/no-system-bus",
            "RUST_BACKTRACE": "1",
        }
        self.bus = subprocess.Popen(
            ["dbus-daemon", "--session", "--nofork", "--print-address=1"],
            env=self.env, stdout=subprocess.PIPE, text=True,
        )
        self.env["DBUS_SESSION_BUS_ADDRESS"] = self.bus.stdout.readline().strip()
        self.idle = subprocess.Popen([binary], env=self.env)
        self.apps = []

    def __enter__(self):
        subprocess.run(
            ["gdbus", "wait", "--session", "--timeout", "10", "org.freedesktop.ScreenSaver"],
            env=self.env, check=True,
        )
        return self

    def __exit__(self, *_):
        for process in [*self.apps, self.idle, self.bus]:
            process.kill()
            process.wait()
        self.tmp.cleanup()

    def lock(self):
        open(self.lockfile, "w").close()

    def is_locked(self):
        return os.path.exists(self.lockfile)

    def app_inhibits(self):
        """An app (a browser playing video, say) asks to keep the screen on.

        cosmic-idle drops an inhibitor when its app leaves the bus, and gdbus
        leaves right after the call, so keep one connection open instead.
        """
        self.apps.append(InhibitingApp(self.env["DBUS_SESSION_BUS_ADDRESS"]))
        time.sleep(0.3)

    def expect(self, condition, timeout, message):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            assert self.idle.poll() is None, "cosmic-idle exited"
            assert self.comp.error is None, f"mock compositor failed: {self.comp.error!r}"
            if condition():
                return
            time.sleep(0.05)
        raise AssertionError(message)

    def expect_steady(self, condition, duration, message):
        end = time.monotonic() + duration
        while time.monotonic() < end:
            assert self.idle.poll() is None, "cosmic-idle exited"
            assert self.comp.error is None, f"mock compositor failed: {self.comp.error!r}"
            assert condition(), message
            time.sleep(0.05)

    def expect_off(self):
        self.expect(self.comp.is_off, OFF_WAIT, "the screen stayed on")


class InhibitingApp:
    """A D-Bus client that calls ScreenSaver.Inhibit and stays connected."""

    def __init__(self, address):
        path = dict(p.split("=", 1) for p in address.split(":", 1)[1].split(","))["path"]
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(path)
        self.sock.sendall(b"\0AUTH EXTERNAL " + str(os.getuid()).encode().hex().encode() + b"\r\n")
        assert self.sock.recv(4096).startswith(b"OK")
        self.sock.sendall(b"BEGIN\r\n")
        self.call(1, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "Hello")
        self.call(2, "org.freedesktop.ScreenSaver", "/ScreenSaver", "org.freedesktop.ScreenSaver", "Inhibit",
                  "test", "video")

    def call(self, serial, destination, path, interface, member, *strings):
        def text(value):
            return struct.pack("<I", len(value)) + value.encode() + b"\0"

        def pad(data, n):
            return data + b"\0" * (-len(data) % n)

        body = b""
        for value in strings:
            body = pad(body, 4) + text(value)
        fields = b""
        for code, kind, value in ((1, "o", path), (2, "s", interface), (3, "s", member), (6, "s", destination)):
            fields = pad(fields, 8) + bytes([code, 1]) + kind.encode() + b"\0" + text(value)
        if strings:
            signature = "s" * len(strings)
            fields = pad(fields, 8) + bytes([8, 1]) + b"g\0" + bytes([len(signature)]) + signature.encode() + b"\0"
        head = b"l\1\0\1" + struct.pack("<III", len(body), serial, len(fields)) + fields
        self.sock.sendall(pad(head, 8) + body)

    def kill(self):
        self.sock.close()

    def wait(self):
        pass


# --- tests


def unlocked_idle_blanks_then_locks(binary):
    with Session(binary) as s:
        s.expect_off()
        s.expect(s.is_locked, 3, "the session was not locked after the screen went off")
        s.expect_steady(s.comp.is_off, 2, "the screen came back on after locking")
        s.comp.input()
        s.expect(s.comp.is_on, 2, "input did not turn the screen on")


def locked_idle_blanks(binary):
    with Session(binary, locked=True) as s:
        s.expect_off()


def locked_blanks_again_after_input(binary):
    with Session(binary, locked=True) as s:
        s.expect_off()
        s.comp.input()
        s.expect(s.comp.is_on, 2, "input did not turn the screen on")
        s.expect_off()


def locked_ignores_dbus_inhibitor(binary):
    with Session(binary, locked=True) as s:
        s.app_inhibits()
        s.expect_off()


def locked_ignores_wayland_inhibitor(binary):
    with Session(binary, locked=True) as s:
        s.comp.set_inhibited(True)
        s.expect_off()


def new_inhibitor_does_not_wake_locked_screen(binary):
    with Session(binary, locked=True) as s:
        s.expect_off()
        s.app_inhibits()
        s.comp.set_inhibited(True)
        s.expect_steady(s.comp.is_off, 2, "an app turned the locked screen on")
        s.comp.input()
        s.expect(s.comp.is_on, 2, "input did not turn the screen on")


def unlocked_respects_inhibitors(binary):
    with Session(binary) as dbus, Session(binary) as wayland:
        dbus.app_inhibits()
        wayland.comp.set_inhibited(True)
        for s in dbus, wayland:
            s.expect_steady(s.comp.is_on, OFF_WAIT / 2, "the screen went off during a video")
            assert not s.is_locked(), "the session was locked during a video"


def reconnected_output_is_turned_off(binary):
    with Session(binary, locked=True) as s:
        s.expect_off()
        s.comp.remove_output(s.output)
        s.comp.add_output()
        s.expect(s.comp.is_off, 2, "a monitor that reconnected stayed on")
        s.comp.input()
        s.expect(s.comp.is_on, 2, "input did not turn the screen on")


def reconnect_loop_ends(binary):
    with Session(binary, locked=True) as s:
        s.expect_off()
        name = s.output
        for _ in range(8):
            s.comp.remove_output(name)
            name = s.comp.add_output()
            time.sleep(0.2)
        assert s.comp.is_on(), "a monitor that keeps reconnecting is still being turned off"


def input_cancels_the_fade(binary):
    with Session(binary, locked=True) as s:
        # Input every 3 s: idle starts each time, but the fade never finishes
        for _ in range(4):
            s.expect_steady(s.comp.is_on, 3, "the screen went off in spite of input")
            s.comp.input()


def never_means_never(binary):
    with Session(binary, locked=True, screen_off="None") as s:
        s.expect_steady(s.comp.is_on, OFF_WAIT, "the screen went off with the timeout set to never")


TESTS = [
    unlocked_idle_blanks_then_locks,
    locked_idle_blanks,
    locked_blanks_again_after_input,
    locked_ignores_dbus_inhibitor,
    locked_ignores_wayland_inhibitor,
    new_inhibitor_does_not_wake_locked_screen,
    unlocked_respects_inhibitors,
    reconnected_output_is_turned_off,
    reconnect_loop_ends,
    input_cancels_the_fade,
    never_means_never,
]


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    binary = os.path.abspath(sys.argv[1])
    failed = 0
    # The tests mostly wait, so run them side by side
    with ThreadPoolExecutor(len(TESTS)) as pool:
        for test, future in [(t, pool.submit(t, binary)) for t in TESTS]:
            err = future.exception()
            failed += err is not None
            print(f"FAIL {test.__name__}: {err!r}" if err else f"ok   {test.__name__}", flush=True)
    sys.exit(f"{failed} of {len(TESTS)} tests failed" if failed else 0)


if __name__ == "__main__":
    main()
