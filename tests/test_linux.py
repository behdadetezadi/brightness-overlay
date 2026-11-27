#!/usr/bin/env python3
"""Tests for linux/brightness-overlay.py. Standard library only.

    python3 -m unittest -v tests/test_linux.py

Part 1 (headless) runs anywhere on Linux. It exercises the command line, the pid/orphan
handling and the signal-based level changes with --no-window (no display needed).

Part 2 talks to a real X server if DISPLAY is set (use `xvfb-run -a` on a machine without one)
and reads back the properties of the overlay window. NOTE: it briefly maps a full-screen
window, so on a real desktop the screen will dim for a couple of seconds.
"""
import ctypes
import importlib.util
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "linux", "brightness-overlay.py")

spec = importlib.util.spec_from_file_location("brightness_overlay", SCRIPT)
bo = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bo)


@unittest.skipUnless(sys.platform.startswith("linux"), "Linux only")
class HeadlessTests(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="bo-test-")
        self.state = bo.State(self.home)
        self.addCleanup(self._cleanup)

    def _cleanup(self):
        bo.stop_daemons(self.state)
        shutil.rmtree(self.home, ignore_errors=True)

    def run_cli(self, *args, **kw):
        env = dict(os.environ, BRIGHTNESS_OVERLAY_HOME=self.home)
        return subprocess.run([sys.executable, SCRIPT, *args], env=env, capture_output=True, text=True,
                              timeout=60, **kw)

    def start(self, *extra):
        r = self.run_cli("start", "--no-window", *extra)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return r

    def daemons(self):
        return bo.find_daemons(self.state)

    # -- basics ----------------------------------------------------------------
    def test_help_and_no_arguments(self):
        r = self.run_cli("--help")
        self.assertEqual(r.returncode, 0)
        for word in ("start", "set", "up", "down", "stop", "status", "test"):
            self.assertIn(word, r.stdout)
        self.assertEqual(self.run_cli().returncode, 2)

    def test_start_set_status_stop(self):
        r = self.start("60")
        self.assertIn("60%", r.stdout)
        self.assertEqual(len(self.daemons()), 1)
        self.assertEqual(self.state.read_level(), 60)
        r = self.run_cli("status")
        self.assertEqual(r.returncode, 0)
        self.assertIn("Running", r.stdout)
        self.assertIn("60%", r.stdout)
        self.assertEqual(self.run_cli("stop").returncode, 0)
        self.assertEqual(self.daemons(), [])
        self.assertEqual(self.run_cli("status").returncode, 1)
        self.assertIn("No overlay", self.run_cli("stop").stdout)

    def test_up_down_reload_the_running_daemon_without_restarting_it(self):
        self.start("50")
        (pid,) = self.daemons()
        for command, expected in ((("up",), 60), (("down", "30"), 30), (("set", "80"), 80)):
            self.assertEqual(self.run_cli(*command).returncode, 0)
            self.assertEqual(self.state.read_level(), expected)
            self.assertTrue(self.wait_for_log("INFO level=%d" % expected, 2.0),
                            "daemon applied %d within 2 s" % expected)
        self.assertEqual(self.daemons(), [pid], "same process: it was signalled, not restarted")

    def wait_for_log(self, text, timeout):
        deadline = time.time() + timeout
        while time.time() < deadline:
            with open(self.state.log_file) as f:
                if text in f.read():
                    return True
            time.sleep(0.02)
        return False

    def test_rapid_changes_are_applied_promptly(self):
        """Tapping a keyboard shortcut quickly must not lag behind."""
        self.start("100")
        started = time.time()
        for _ in range(5):
            self.assertEqual(self.run_cli("down").returncode, 0)
        self.assertEqual(self.state.read_level(), 50)
        self.assertTrue(self.wait_for_log("INFO level=50", 1.0), "last change applied within 1 s of the last command")

    def test_limits(self):
        self.start("20")
        self.run_cli("down")
        self.assertEqual(self.state.read_level(), 10)
        self.run_cli("down")
        self.assertEqual(self.state.read_level(), 10, "never below 10%: the screen cannot go black")
        self.run_cli("set", "90")
        self.run_cli("up")
        self.assertEqual(self.state.read_level(), 100)
        self.run_cli("up")
        self.assertEqual(self.state.read_level(), 100)

    def test_bad_input_is_rejected_with_a_clear_message(self):
        for args in (("set", "5"), ("set", "101"), ("set", "abc"), ("up", "0"), ("down", "99"), ("start", "1")):
            r = self.run_cli(*args)
            self.assertEqual(r.returncode, 2, args)
            self.assertIn("error", r.stderr.lower())
            self.assertNotIn("Traceback", r.stderr)

    def test_up_starts_the_overlay_if_it_is_not_running(self):
        self.assertEqual(self.daemons(), [])
        r = self.run_cli("down", "--no-window")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(len(self.daemons()), 1)
        self.assertEqual(self.state.read_level(), 90)

    def test_repeated_restarts_leave_exactly_one_daemon(self):
        for level in ("100", "70", "40", "10", "50", "60", "60", "30"):
            self.start(level)
            self.assertEqual(len(self.daemons()), 1, "after start %s" % level)
        with open(self.state.log_file) as f:
            self.assertEqual(f.read().count(" READY "), 1, "log is fresh for each launch")

    def test_saved_level_survives_a_restart(self):
        self.start("40")
        self.run_cli("up")
        self.assertIn("50%", self.start().stdout)

    # -- the failure modes that strand an overlay on screen ---------------------
    def test_orphan_without_pid_file_is_found_and_stopped(self):
        self.start("70")
        os.remove(self.state.pid_file)
        self.assertEqual(self.run_cli("status").returncode, 0, "status still finds it")
        self.assertEqual(self.run_cli("stop").returncode, 0)
        self.assertEqual(self.daemons(), [])

    def test_stale_pid_file_with_a_reused_pid_is_ignored(self):
        victim = subprocess.Popen(["sleep", "30"])
        self.addCleanup(victim.wait)
        self.addCleanup(victim.kill)
        with open(self.state.pid_file, "w") as f:
            f.write("%d\n12345\n" % victim.pid)   # right PID, wrong start time
        self.assertEqual(self.daemons(), [])
        self.assertEqual(self.run_cli("stop").returncode, 0)
        self.assertIsNone(victim.poll(), "stop must never kill an unrelated process")

    def test_two_state_directories_do_not_interfere(self):
        other_home = tempfile.mkdtemp(prefix="bo-test-other-")
        self.addCleanup(shutil.rmtree, other_home, True)
        other = bo.State(other_home)
        self.addCleanup(bo.stop_daemons, other)
        self.start("50")
        env = dict(os.environ, BRIGHTNESS_OVERLAY_HOME=other_home)
        subprocess.run([sys.executable, SCRIPT, "start", "--no-window", "80"], env=env, check=True,
                       capture_output=True)
        self.assertEqual(len(bo.find_daemons(self.state)), 1)
        self.assertEqual(len(bo.find_daemons(other)), 1)
        self.run_cli("stop")
        self.assertEqual(len(bo.find_daemons(other)), 1, "stopping one must not stop the other")

    def test_test_command_restores_previous_state(self):
        r = self.run_cli("test", "--no-window")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.daemons(), [], "it was not running before, so it is not running after")
        self.assertEqual(self.state.read_level(), 100)
        self.start("70")
        self.assertEqual(self.run_cli("test", "--no-window").returncode, 0)
        self.assertEqual(self.state.read_level(), 70)
        self.assertEqual(len(self.daemons()), 1)

    def test_sigterm_removes_the_pid_file(self):
        self.start("50")
        (pid,) = self.daemons()
        os.kill(pid, signal.SIGTERM)
        deadline = time.time() + 3
        while time.time() < deadline and os.path.exists(self.state.pid_file):
            time.sleep(0.05)
        self.assertFalse(os.path.exists(self.state.pid_file))


# --------------------------------------------------------------------------------------
# Part 2: a real X server
# --------------------------------------------------------------------------------------
class XWindowAttributes(ctypes.Structure):
    _fields_ = [
        ("x", ctypes.c_int), ("y", ctypes.c_int), ("width", ctypes.c_int), ("height", ctypes.c_int),
        ("border_width", ctypes.c_int), ("depth", ctypes.c_int), ("visual", ctypes.c_void_p),
        ("root", ctypes.c_ulong), ("class_", ctypes.c_int), ("bit_gravity", ctypes.c_int),
        ("win_gravity", ctypes.c_int), ("backing_store", ctypes.c_int), ("backing_planes", ctypes.c_ulong),
        ("backing_pixel", ctypes.c_ulong), ("save_under", ctypes.c_int), ("colormap", ctypes.c_ulong),
        ("map_installed", ctypes.c_int), ("map_state", ctypes.c_int), ("all_event_masks", ctypes.c_long),
        ("your_event_mask", ctypes.c_long), ("do_not_propagate_mask", ctypes.c_long),
        ("override_redirect", ctypes.c_int), ("screen", ctypes.c_void_p),
    ]


def _x_available():
    if not os.environ.get("DISPLAY"):
        return False
    try:
        x, _ = bo.load_x11()
        d = x.XOpenDisplay(None)
        if not d:
            return False
        x.XCloseDisplay(d)
        return True
    except Exception:
        return False


@unittest.skipUnless(sys.platform.startswith("linux") and _x_available(), "needs a running X server (set DISPLAY)")
class XServerTests(unittest.TestCase):
    """Starts the real overlay (with --force: a bare X server has no compositor) and inspects its window."""

    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="bo-xtest-")
        self.state = bo.State(self.home)
        self.addCleanup(lambda: (bo.stop_daemons(self.state), shutil.rmtree(self.home, ignore_errors=True)))
        self.x, self.xext = bo.load_x11()
        x = self.x
        ul, ci, cu, vp = ctypes.c_ulong, ctypes.c_int, ctypes.c_uint, ctypes.c_void_p
        x.XQueryTree.restype, x.XQueryTree.argtypes = ci, [vp, ul, ctypes.POINTER(ul), ctypes.POINTER(ul),
                                                          ctypes.POINTER(ctypes.POINTER(ul)), ctypes.POINTER(cu)]
        x.XFetchName.restype, x.XFetchName.argtypes = ci, [vp, ul, ctypes.POINTER(ctypes.c_char_p)]
        x.XGetWindowAttributes.restype, x.XGetWindowAttributes.argtypes = ci, [vp, ul, ctypes.POINTER(XWindowAttributes)]
        x.XGetWindowProperty.restype = ci
        x.XGetWindowProperty.argtypes = [vp, ul, ul, ctypes.c_long, ctypes.c_long, ci, ul, ctypes.POINTER(ul),
                                         ctypes.POINTER(ci), ctypes.POINTER(ul), ctypes.POINTER(ul),
                                         ctypes.POINTER(ctypes.POINTER(ctypes.c_ubyte))]
        x.XFree.restype, x.XFree.argtypes = ci, [vp]
        self.xext.XShapeGetRectangles.restype = vp
        self.xext.XShapeGetRectangles.argtypes = [vp, ul, ci, ctypes.POINTER(ci), ctypes.POINTER(ci)]
        self.dpy = x.XOpenDisplay(None)
        self.addCleanup(x.XCloseDisplay, self.dpy)
        self.root = x.XRootWindow(self.dpy, x.XDefaultScreen(self.dpy))

    def run_cli(self, *args):
        env = dict(os.environ, BRIGHTNESS_OVERLAY_HOME=self.home)
        return subprocess.run([sys.executable, SCRIPT, *args], env=env, capture_output=True, text=True, timeout=60)

    def root_size(self):
        root, x, y, w, h, border, depth = (ctypes.c_ulong(), ctypes.c_int(), ctypes.c_int(),
                                           ctypes.c_uint(), ctypes.c_uint(), ctypes.c_uint(), ctypes.c_uint())
        self.x.XGetGeometry(self.dpy, self.root, ctypes.byref(root), ctypes.byref(x), ctypes.byref(y),
                            ctypes.byref(w), ctypes.byref(h), ctypes.byref(border), ctypes.byref(depth))
        return w.value, h.value

    def find_window(self):
        x = self.x
        root_r, parent_r, count = ctypes.c_ulong(), ctypes.c_ulong(), ctypes.c_uint()
        kids = ctypes.POINTER(ctypes.c_ulong)()
        x.XQueryTree(self.dpy, self.root, ctypes.byref(root_r), ctypes.byref(parent_r), ctypes.byref(kids),
                     ctypes.byref(count))
        found = None
        for i in range(count.value):
            name = ctypes.c_char_p()
            if x.XFetchName(self.dpy, kids[i], ctypes.byref(name)) and name.value == bo.WINDOW_NAME:
                found = kids[i]
            if name:
                x.XFree(name)
        if kids:
            x.XFree(kids)
        return found

    def attrs(self, win):
        a = XWindowAttributes()
        self.assertTrue(self.x.XGetWindowAttributes(self.dpy, win, ctypes.byref(a)))
        return a

    def opacity(self, win):
        x = self.x
        atom = x.XInternAtom(self.dpy, b"_NET_WM_WINDOW_OPACITY", 1)
        if not atom:
            return None
        t, fmt, n, rest = ctypes.c_ulong(), ctypes.c_int(), ctypes.c_ulong(), ctypes.c_ulong()
        data = ctypes.POINTER(ctypes.c_ubyte)()
        x.XGetWindowProperty(self.dpy, win, atom, 0, 1, 0, 0, ctypes.byref(t), ctypes.byref(fmt), ctypes.byref(n),
                             ctypes.byref(rest), ctypes.byref(data))
        if not n.value:
            return None
        # Xlib hands 32-bit property items back as a C long, sign-extended on 64-bit: keep the low 32 bits.
        value = ctypes.cast(data, ctypes.POINTER(ctypes.c_ulong))[0] & 0xFFFFFFFF
        x.XFree(data)
        return value

    def input_rectangles(self, win):
        count, ordering = ctypes.c_int(), ctypes.c_int()
        rects = self.xext.XShapeGetRectangles(self.dpy, win, bo.ShapeInput, ctypes.byref(count), ctypes.byref(ordering))
        if rects:
            self.x.XFree(rects)
        return count.value

    def test_overlay_window_properties(self):
        r = self.run_cli("start", "--force", "60")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        win = self.find_window()
        self.assertIsNotNone(win, "overlay window exists as a child of the root window")
        a = self.attrs(win)
        self.assertEqual((a.width, a.height), self.root_size(), "covers the whole screen")
        self.assertEqual((a.x, a.y), (0, 0))
        self.assertEqual(a.override_redirect, 1, "unmanaged: no frame, no focus")
        self.assertEqual(a.map_state, 2, "viewable at 60%")
        self.assertEqual(self.opacity(win), int(0.4 * 0xFFFFFFFF), "opacity = 1 - 60%")
        self.assertEqual(self.input_rectangles(win), 0, "empty input region: clicks pass through")

        self.assertEqual(self.run_cli("down", "20").returncode, 0)
        time.sleep(0.6)
        self.assertEqual(self.opacity(win), int(0.6 * 0xFFFFFFFF), "level 40% gives opacity 0.6 (same window)")

        self.assertEqual(self.run_cli("set", "100").returncode, 0)
        time.sleep(0.6)
        self.assertEqual(self.attrs(win).map_state, 0, "unmapped at 100%: no overlay at all")

        self.assertEqual(self.run_cli("stop").returncode, 0)
        self.assertIsNone(self.find_window(), "window is gone after stop")

    def test_compositor_check_refuses_when_none_is_present(self):
        """The logic that prevents a solid-black screen (the real-X-server variant below skips if one exists)."""
        os.environ["BRIGHTNESS_OVERLAY_CM_TIMEOUT"] = "0.3"
        self.addCleanup(os.environ.pop, "BRIGHTNESS_OVERLAY_CM_TIMEOUT", None)
        probe = bo.XOverlay(force=False)
        self.addCleanup(probe.close)
        probe.has_compositor = lambda: False
        with self.assertRaises(bo.OverlayError) as caught:
            probe.wait_for_compositor()
        self.assertIn("compositing", str(caught.exception))
        self.assertIn("--force", str(caught.exception), "tells the user how to override")
        probe.force = True
        probe.wait_for_compositor()   # forced: returns immediately

    def test_refuses_to_run_without_a_compositor(self):
        """Without a compositor an opacity-based overlay would be solid black. It must refuse, not try."""
        wayland = os.environ.pop("WAYLAND_DISPLAY", None)    # emulate a plain X11 session
        os.environ["BRIGHTNESS_OVERLAY_CM_TIMEOUT"] = "1"
        try:
            probe = bo.XOverlay(force=True)
            try:
                composited = probe.has_compositor()
            finally:
                probe.close()
            if composited:
                self.skipTest("this X server has a compositing manager")
            r = self.run_cli("start", "60")   # no --force
        finally:
            os.environ.pop("BRIGHTNESS_OVERLAY_CM_TIMEOUT", None)
            if wayland is not None:
                os.environ["WAYLAND_DISPLAY"] = wayland
        self.assertEqual(r.returncode, 1)
        self.assertIn("compositing", r.stderr)
        self.assertEqual(bo.find_daemons(self.state), [])


if __name__ == "__main__":
    unittest.main(verbosity=2)
