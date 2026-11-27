#!/usr/bin/env python3
"""Brightness Overlay for Linux (X11, and XWayland on a best-effort basis).

Software screen brightness for machines whose backlight cannot be controlled.
It draws a black, click-through, always-on-top window over the whole screen and
changes its opacity (through the compositor). This does NOT change the real backlight.

Needs only Python 3.8+ and libX11/libXext (present on every X11 desktop).
A compositing manager must be running (GNOME, KDE, Xfce, Cinnamon and MATE all have one).

Usage:
    brightness-overlay start [LEVEL]    start (or restart) at LEVEL, or at the last saved level
    brightness-overlay set LEVEL        set brightness, 10-100
    brightness-overlay up [N]           brighter by N percent (default 10)
    brightness-overlay down [N]         dimmer by N percent (default 10)
    brightness-overlay stop             remove the overlay
    brightness-overlay status           is it running? (exit code 1 if not)
    brightness-overlay test             dim to 50% for 5 seconds, then put everything back

Bind `brightness-overlay up` and `brightness-overlay down` to keys in your desktop's
keyboard-shortcut settings (see docs/linux.md).
"""
import argparse
import ctypes
import ctypes.util
import os
import select
import signal
import socket
import subprocess
import sys
import time

__version__ = "1.0.0"
PROG = "brightness-overlay"
MIN_LEVEL, MAX_LEVEL, DEFAULT_STEP = 10, 100, 10
WINDOW_NAME = b"brightness-overlay"


class OverlayError(Exception):
    """A problem the user can act on (printed without a traceback)."""


def clamp(level):
    return max(MIN_LEVEL, min(MAX_LEVEL, int(level)))


# --------------------------------------------------------------------------------------
# State directory: level, pid file, log
# --------------------------------------------------------------------------------------
class State:
    def __init__(self, directory=None):
        base = (
            directory
            or os.environ.get("BRIGHTNESS_OVERLAY_HOME")
            or os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"), PROG)
        )
        self.dir = os.path.abspath(base)
        os.makedirs(self.dir, exist_ok=True)
        self.level_file = os.path.join(self.dir, "level")
        self.pid_file = os.path.join(self.dir, "overlay.pid")
        self.log_file = os.path.join(self.dir, "overlay.log")

    def read_level(self):
        try:
            with open(self.level_file) as f:
                return clamp(f.read().strip())
        except (OSError, ValueError):
            return MAX_LEVEL

    def write_level(self, level):
        tmp = self.level_file + ".tmp"
        with open(tmp, "w") as f:
            f.write(str(clamp(level)))
        os.replace(tmp, self.level_file)

    def write_pid(self):
        with open(self.pid_file, "w") as f:
            f.write("%d\n%s\n" % (os.getpid(), proc_start_time(os.getpid())))

    def pid_file_process(self):
        """PID from the pid file, only if it is still the same process (start time matches)."""
        try:
            with open(self.pid_file) as f:
                pid_text, stamp_text = f.read().split()[:2]
            pid = int(pid_text)
        except (OSError, ValueError):
            return None
        return pid if str(proc_start_time(pid)) == stamp_text else None


def proc_start_time(pid):
    """Process start time in clock ticks since boot (identifies a process even if the PID is reused)."""
    try:
        with open("/proc/%d/stat" % pid) as f:
            data = f.read()
        return int(data.rsplit(")", 1)[1].split()[19])
    except (OSError, IndexError, ValueError):
        return None


def find_daemons(state):
    """Every overlay daemon using this state directory: the pid-file one plus any orphan."""
    found = set()
    pid = state.pid_file_process()
    if pid:
        found.add(pid)
    try:
        entries = os.listdir("/proc")
    except OSError:
        return sorted(found)
    for entry in entries:
        if not entry.isdigit() or int(entry) == os.getpid():
            continue
        try:
            with open("/proc/%s/cmdline" % entry, "rb") as f:
                args = [a.decode("utf-8", "replace") for a in f.read().split(b"\0")]
        except OSError:
            continue
        if "daemon" in args and "--state-dir" in args:
            i = args.index("--state-dir")
            if i + 1 < len(args) and args[i + 1] == state.dir:
                found.add(int(entry))
    return sorted(found)


def log(kind, message):
    print("%s %s %s" % (time.strftime("%H:%M:%S"), kind, message), flush=True)


# --------------------------------------------------------------------------------------
# X11 overlay window (ctypes, no third-party packages)
# --------------------------------------------------------------------------------------
class XSetWindowAttributes(ctypes.Structure):
    _fields_ = [
        ("background_pixmap", ctypes.c_ulong), ("background_pixel", ctypes.c_ulong),
        ("border_pixmap", ctypes.c_ulong), ("border_pixel", ctypes.c_ulong),
        ("bit_gravity", ctypes.c_int), ("win_gravity", ctypes.c_int), ("backing_store", ctypes.c_int),
        ("backing_planes", ctypes.c_ulong), ("backing_pixel", ctypes.c_ulong),
        ("save_under", ctypes.c_int), ("event_mask", ctypes.c_long), ("do_not_propagate_mask", ctypes.c_long),
        ("override_redirect", ctypes.c_int), ("colormap", ctypes.c_ulong), ("cursor", ctypes.c_ulong),
    ]


CWBackPixel = 1 << 1
CWOverrideRedirect = 1 << 9
InputOutput = 1
XA_CARDINAL = 6
PropModeReplace = 0
ShapeInput = 2
ShapeSet = 0
Unsorted = 0

_ERROR_HANDLER = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p)


def load_x11():
    """Load libX11 and libXext and declare the few functions we use. Returns (x11, xext)."""
    def load(soname, short):
        for name in (ctypes.util.find_library(short), soname):
            if name:
                try:
                    return ctypes.CDLL(name)
                except OSError:
                    pass
        raise OverlayError("%s was not found. Install your distribution's libx11 / libxext package." % soname)

    x11, xext = load("libX11.so.6", "X11"), load("libXext.so.6", "Xext")
    dpy, win, ul, ci, cu = ctypes.c_void_p, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_int, ctypes.c_uint

    def sig(lib, name, restype, *argtypes):
        fn = getattr(lib, name)
        fn.restype, fn.argtypes = restype, list(argtypes)

    sig(x11, "XOpenDisplay", dpy, ctypes.c_char_p)
    sig(x11, "XCloseDisplay", ci, dpy)
    sig(x11, "XDefaultScreen", ci, dpy)
    sig(x11, "XRootWindow", win, dpy, ci)
    sig(x11, "XBlackPixel", ul, dpy, ci)
    sig(x11, "XInternAtom", ul, dpy, ctypes.c_char_p, ci)
    sig(x11, "XGetSelectionOwner", win, dpy, ul)
    sig(x11, "XGetGeometry", ci, dpy, ul, ctypes.POINTER(ul), ctypes.POINTER(ci), ctypes.POINTER(ci),
        ctypes.POINTER(cu), ctypes.POINTER(cu), ctypes.POINTER(cu), ctypes.POINTER(cu))
    sig(x11, "XCreateWindow", win, dpy, win, ci, ci, cu, cu, cu, ci, cu, ctypes.c_void_p, ul,
        ctypes.POINTER(XSetWindowAttributes))
    sig(x11, "XStoreName", ci, dpy, win, ctypes.c_char_p)
    sig(x11, "XChangeProperty", ci, dpy, win, ul, ul, ci, ci, ctypes.c_void_p, ci)
    sig(x11, "XMapRaised", ci, dpy, win)
    sig(x11, "XUnmapWindow", ci, dpy, win)
    sig(x11, "XRaiseWindow", ci, dpy, win)
    sig(x11, "XMoveResizeWindow", ci, dpy, win, ci, ci, cu, cu)
    sig(x11, "XDestroyWindow", ci, dpy, win)
    sig(x11, "XFlush", ci, dpy)
    sig(x11, "XSync", ci, dpy, ci)
    sig(x11, "XSetErrorHandler", ctypes.c_void_p, _ERROR_HANDLER)
    sig(xext, "XShapeCombineRectangles", None, dpy, win, ci, ci, ci, ctypes.c_void_p, ci, ci, ci)
    return x11, xext


class XOverlay:
    """A black override-redirect window with an empty input shape; opacity set via _NET_WM_WINDOW_OPACITY."""

    def __init__(self, force=False):
        if not os.environ.get("DISPLAY"):
            raise OverlayError("DISPLAY is not set: run this from inside your graphical session (not over plain SSH).")
        self.x, self.xext = load_x11()
        self._on_error = _ERROR_HANDLER(lambda d, e: log("WARN", "X protocol error ignored") or 0)
        self.x.XSetErrorHandler(self._on_error)   # a stale window id must not kill the daemon
        self.dpy = self.x.XOpenDisplay(None)
        if not self.dpy:
            raise OverlayError("Cannot open the X display %r." % os.environ.get("DISPLAY"))
        self.screen = self.x.XDefaultScreen(self.dpy)
        self.root = self.x.XRootWindow(self.dpy, self.screen)
        self.force = force
        self.mapped = False
        self.size = self.root_size()
        self.window = self._create()

    def has_compositor(self):
        if os.environ.get("WAYLAND_DISPLAY"):
            return True   # Wayland sessions always composite; X11 windows are XWayland clients
        atom = self.x.XInternAtom(self.dpy, b"_NET_WM_CM_S%d" % self.screen, 0)
        return bool(self.x.XGetSelectionOwner(self.dpy, atom))

    def wait_for_compositor(self, timeout=None):
        """Without a compositor the window would be solid black, so refuse to run (unless forced).

        Waits a while first: at login the compositor may start a moment after us.
        """
        if self.force:
            return
        if timeout is None:
            timeout = float(os.environ.get("BRIGHTNESS_OVERLAY_CM_TIMEOUT", "20"))
        deadline = time.time() + timeout
        warned = False
        while not self.has_compositor():
            if time.time() > deadline:
                raise OverlayError(
                    "No compositing manager is running, so the overlay would be solid black. Enable "
                    "compositing in your desktop/window manager (or run 'picom'/'xcompmgr'), or use --force "
                    "if you are sure your setup composites.")
            if not warned:
                log("INFO", "waiting for a compositing manager to start...")
                warned = True
            time.sleep(0.5)

    def root_size(self):
        root, x, y, w, h, border, depth = (ctypes.c_ulong(), ctypes.c_int(), ctypes.c_int(),
                                           ctypes.c_uint(), ctypes.c_uint(), ctypes.c_uint(), ctypes.c_uint())
        self.x.XGetGeometry(self.dpy, self.root, ctypes.byref(root), ctypes.byref(x), ctypes.byref(y),
                            ctypes.byref(w), ctypes.byref(h), ctypes.byref(border), ctypes.byref(depth))
        return w.value, h.value

    def _create(self):
        attrs = XSetWindowAttributes()
        attrs.override_redirect = 1                      # no window-manager frame, never takes focus
        attrs.background_pixel = self.x.XBlackPixel(self.dpy, self.screen)
        w, h = self.size
        win = self.x.XCreateWindow(self.dpy, self.root, 0, 0, w, h, 0, 0, InputOutput, None,
                                   CWBackPixel | CWOverrideRedirect, ctypes.byref(attrs))
        self.x.XStoreName(self.dpy, win, WINDOW_NAME)
        # Empty input region: every click and key passes straight through to the windows below.
        self.xext.XShapeCombineRectangles(self.dpy, win, ShapeInput, 0, 0, None, 0, ShapeSet, Unsorted)
        self.x.XSync(self.dpy, 0)
        return win

    def apply(self, level):
        level = clamp(level)
        if level >= MAX_LEVEL:
            if self.mapped:
                self.x.XUnmapWindow(self.dpy, self.window)
                self.mapped = False
        else:
            opacity = ctypes.c_ulong(int((MAX_LEVEL - level) / 100.0 * 0xFFFFFFFF))
            atom = self.x.XInternAtom(self.dpy, b"_NET_WM_WINDOW_OPACITY", 0)
            self.x.XChangeProperty(self.dpy, self.window, atom, XA_CARDINAL, 32, PropModeReplace,
                                   ctypes.byref(opacity), 1)
            self.x.XMapRaised(self.dpy, self.window)
            self.mapped = True
        self.x.XFlush(self.dpy)

    def keep_on_top(self):
        """Re-raise above anything that was raised since, and follow screen-size changes."""
        size = self.root_size()
        if size != self.size:
            self.size = size
            self.x.XMoveResizeWindow(self.dpy, self.window, 0, 0, size[0], size[1])
            log("INFO", "screen size changed to %dx%d" % size)
        if self.mapped:
            self.x.XRaiseWindow(self.dpy, self.window)
        self.x.XFlush(self.dpy)

    def describe(self):
        return "x11 %dx%d" % self.size

    def close(self):
        try:
            self.x.XDestroyWindow(self.dpy, self.window)
            self.x.XCloseDisplay(self.dpy)
        except Exception:
            pass


class NullOverlay:
    """No window at all. For tests and CI machines without a display."""

    size = (0, 0)

    def wait_for_compositor(self, timeout=0):
        pass

    def apply(self, level):
        log("INFO", "(no-window) level=%d" % level)

    def keep_on_top(self):
        pass

    def describe(self):
        return "no-window"

    def close(self):
        pass


# --------------------------------------------------------------------------------------
# Daemon
# --------------------------------------------------------------------------------------
class Flags:
    stop = False
    reload = True


def run_daemon(state, force, no_window):
    flags = Flags()

    def on_term(signum, frame):
        flags.stop = True

    def on_hup(signum, frame):
        flags.reload = True

    wake_r, wake_w = socket.socketpair()
    wake_r.setblocking(False)
    wake_w.setblocking(False)
    signal.set_wakeup_fd(wake_w.fileno())   # a signal makes wake_r readable, ending the select() below
    signal.signal(signal.SIGTERM, on_term)
    signal.signal(signal.SIGINT, on_term)
    signal.signal(signal.SIGHUP, on_hup)

    log("INFO", "starting, pid=%d, python %s" % (os.getpid(), sys.version.split()[0]))
    overlay = None
    try:
        overlay = NullOverlay() if no_window else XOverlay(force=force)
        overlay.wait_for_compositor()
        state.write_pid()
        level = state.read_level()
        overlay.apply(level)
        log("READY", "level=%d backend=%s" % (level, overlay.describe()))
        last_raise = time.time()
        while not flags.stop:
            # Sleep until a signal arrives (instantly, via the wakeup socket) or 2 s pass.
            select.select([wake_r], [], [], 2.0)
            try:
                wake_r.recv(4096)
            except BlockingIOError:
                pass
            if flags.reload:
                flags.reload = False
                level = state.read_level()
                overlay.apply(level)
                log("INFO", "level=%d" % level)
            if time.time() - last_raise >= 2.0:
                overlay.keep_on_top()
                last_raise = time.time()
        return 0
    except OverlayError as e:
        log("ERROR", str(e))
        return 1
    except Exception as e:  # noqa: BLE001 - last-resort log line for the user
        log("ERROR", "%s: %s" % (type(e).__name__, e))
        return 1
    finally:
        if overlay is not None:
            overlay.close()
        if state.pid_file_process() == os.getpid():
            try:
                os.remove(state.pid_file)
            except OSError:
                pass


# --------------------------------------------------------------------------------------
# Commands (run in the user's terminal / keyboard shortcut)
# --------------------------------------------------------------------------------------
def stop_daemons(state):
    pids = find_daemons(state)
    for pid in pids:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
    deadline = time.time() + 3.0
    while time.time() < deadline and any(_alive(p) for p in pids):
        time.sleep(0.05)
    for pid in pids:
        if _alive(pid):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
    try:
        os.remove(state.pid_file)
    except OSError:
        pass
    return len(pids)


def _alive(pid):
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    try:   # a zombie (exited but not yet reaped) is not alive for our purposes
        with open("/proc/%d/stat" % pid) as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"
    except (OSError, IndexError):
        return True


def start_daemon(state, args):
    """Launch the background process and wait until it reports READY or ERROR."""
    cmd = [sys.executable, os.path.abspath(__file__), "daemon", "--state-dir", state.dir]
    if getattr(args, "force", False):
        cmd.append("--force")
    if getattr(args, "no_window", False):
        cmd.append("--no-window")
    logfile = open(state.log_file, "w")   # truncated: an old READY line must not look like this run's
    child = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=logfile, stderr=subprocess.STDOUT,
                             start_new_session=True, close_fds=True)
    logfile.close()
    deadline = time.time() + 30
    outcome = "timeout"
    while time.time() < deadline:
        time.sleep(0.1)
        try:
            with open(state.log_file) as f:
                text = f.read()
        except OSError:
            text = ""
        if " READY " in text:
            outcome = "ready"
            break
        if " ERROR " in text:
            outcome = "error"
            break
        if child.poll() is not None:
            outcome = "exited"
            break
    for line in text.splitlines():
        if " WARN " in line or " ERROR " in line:
            print(line, file=sys.stderr)
    if outcome != "ready":
        print("The overlay did not start (%s). See the log: %s" % (outcome, state.log_file), file=sys.stderr)
        return 1
    print("Brightness %d%%  (overlay running, PID %d)" % (state.read_level(), child.pid))
    return 0


def ensure_running(state, args):
    """Tell a running daemon to reload the level, or start one."""
    pids = find_daemons(state)
    if pids:
        for pid in pids:
            os.kill(pid, signal.SIGHUP)
        print("Brightness %d%%" % state.read_level())
        return 0
    return start_daemon(state, args)


def cmd_start(state, args):
    stop_daemons(state)
    if args.level is not None:
        state.write_level(args.level)
    return start_daemon(state, args)


def cmd_set(state, args):
    state.write_level(args.level)
    return ensure_running(state, args)


def cmd_adjust(sign):
    def run(state, args):
        state.write_level(state.read_level() + sign * (args.amount or DEFAULT_STEP))
        return ensure_running(state, args)
    return run


def cmd_stop(state, args):
    print("Overlay stopped." if stop_daemons(state) else "No overlay was running.")
    return 0


def cmd_status(state, args):
    pids = find_daemons(state)
    if not pids:
        print("Not running. Start it with: %s start" % PROG)
        return 1
    print("Running (PID %s) at %d%% brightness." % (", ".join(map(str, pids)), state.read_level()))
    if len(pids) > 1:
        print("More than one overlay is running. Run '%s start' to reset to one." % PROG, file=sys.stderr)
    print("Settings folder: %s" % state.dir)
    return 0


def cmd_test(state, args):
    """Show 50% for five seconds and then restore exactly what was there before."""
    was_running = bool(find_daemons(state))
    previous = state.read_level()
    print("Dimming to 50% for 5 seconds. If the screen goes completely black, press Ctrl+C or wait.")
    try:
        state.write_level(50)
        if ensure_running(state, args) != 0:
            return 1
        time.sleep(5)
    except KeyboardInterrupt:
        pass
    finally:
        state.write_level(previous)
        if was_running:
            ensure_running(state, args)
        else:
            stop_daemons(state)
    print("Back to %d%%%s." % (previous, "" if was_running else " (overlay stopped)"))
    return 0


def cmd_daemon(state, args):
    return run_daemon(state, args.force, args.no_window)


def build_parser():
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--force", action="store_true", help="skip the compositing-manager check")
    common.add_argument("--no-window", action="store_true", help=argparse.SUPPRESS)   # for tests
    common.add_argument("--state-dir", default=None, help=argparse.SUPPRESS)

    parser = argparse.ArgumentParser(prog=PROG, description=__doc__.split("\n\n")[0],
                                     epilog="Full guide: docs/linux.md")
    parser.add_argument("--version", action="version", version="%(prog)s " + __version__)
    sub = parser.add_subparsers(dest="command", metavar="COMMAND")

    def level_type(text):
        try:
            value = int(text)
        except ValueError:
            raise argparse.ArgumentTypeError("%r is not a number" % text)
        if not MIN_LEVEL <= value <= MAX_LEVEL:
            raise argparse.ArgumentTypeError("must be between %d and %d" % (MIN_LEVEL, MAX_LEVEL))
        return value

    def percent_type(text):
        try:
            value = int(text)
        except ValueError:
            raise argparse.ArgumentTypeError("%r is not a number" % text)
        if not 1 <= value <= 90:
            raise argparse.ArgumentTypeError("must be between 1 and 90")
        return value

    p = sub.add_parser("start", parents=[common], help="start (or restart) the overlay")
    p.add_argument("level", nargs="?", type=level_type, help="10-100 (default: last saved level)")
    p.set_defaults(func=cmd_start)
    p = sub.add_parser("set", parents=[common], help="set brightness (10-100)")
    p.add_argument("level", type=level_type)
    p.set_defaults(func=cmd_set)
    p = sub.add_parser("up", parents=[common], help="brighter (default step 10)")
    p.add_argument("amount", nargs="?", type=percent_type)
    p.set_defaults(func=cmd_adjust(+1))
    p = sub.add_parser("down", parents=[common], help="dimmer (default step 10)")
    p.add_argument("amount", nargs="?", type=percent_type)
    p.set_defaults(func=cmd_adjust(-1))
    sub.add_parser("stop", parents=[common], help="remove the overlay").set_defaults(func=cmd_stop)
    sub.add_parser("status", parents=[common], help="show whether it is running").set_defaults(func=cmd_status)
    sub.add_parser("test", parents=[common], help="dim to 50%% for 5 seconds, then restore").set_defaults(func=cmd_test)
    sub.add_parser("daemon", parents=[common], help=argparse.SUPPRESS).set_defaults(func=cmd_daemon)
    return parser


def main(argv=None):
    parser = build_parser()
    args = parser.parse_args(argv)
    if not getattr(args, "func", None):
        parser.print_help()
        return 2
    try:
        return args.func(State(args.state_dir), args)
    except OverlayError as e:
        print("error: %s" % e, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
