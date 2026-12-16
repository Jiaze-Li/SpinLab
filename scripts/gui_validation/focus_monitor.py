#!/usr/bin/env python3
"""Event-driven foreground preemption monitor for SpinLab GUI validation.

Subscribes to NSWorkspaceDidActivateApplicationNotification (zero polling) and
records every activation of the target app (by PID, or by bundle id before PID
is known during launch) along with its duration and the latest trigger action
marker from --action-log. Fails closed with status != "ok" if aborted.
"""
import argparse
import datetime
import json
import os
import signal
import sys
import time
import traceback

from AppKit import NSWorkspace, NSWorkspaceDidActivateApplicationNotification, NSWorkspaceApplicationKey
from Foundation import NSObject, NSRunLoop, NSDate, NSDefaultRunLoopMode


def iso_now():
    return datetime.datetime.now(datetime.timezone.utc).astimezone().isoformat(timespec="milliseconds")


def mono_now():
    """System-wide monotonic clock shared across processes (CLT Python 3.9 and Homebrew Python 3.11+)."""
    return time.clock_gettime(time.CLOCK_MONOTONIC)


def read_last_action(path):
    if not path or not os.path.exists(path):
        return None
    try:
        with open(path, "r", encoding="utf-8") as f:
            lines = [ln.strip() for ln in f if ln.strip()]
        return lines[-1] if lines else None
    except Exception:
        return None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", required=True, help="Output JSON summary path")
    parser.add_argument("--bundle-id", default="com.spinlab.guitest")
    parser.add_argument("--pid-file", default=None, help="Optional file containing target PID")
    parser.add_argument("--action-log", default=None, help="Optional file whose last line names the trigger action")
    parser.add_argument("--abort-file", default=None, help="Optional path created atomically on target preemption")
    parser.add_argument("--timeline", default=None, help="Optional timeline.jsonl path")
    parser.add_argument("--inject-preemption", action="store_true", help="Fault injection: simulate one target preemption event without activating any app")
    args = parser.parse_args()

    def log_timeline(event, ok=None, detail=None):
        if not args.timeline:
            return
        try:
            rec = {
                "ts": iso_now(),
                "mono_ms": int(mono_now() * 1000),
                "phase": "focus_monitor",
                "event": event,
            }
            tpid = current_target_pid()
            if tpid is not None:
                rec["pid"] = int(tpid)
            if ok is not None:
                rec["ok"] = bool(ok)
            if detail:
                rec["detail"] = detail
            with open(args.timeline, "a", encoding="utf-8") as tf:
                tf.write(json.dumps(rec, ensure_ascii=False) + "\n")
        except Exception:
            pass

    def write_abort(reason, trigger):
        if not args.abort_file:
            return
        try:
            payload = {
                "ts": iso_now(),
                "reason": reason,
                "trigger_action": trigger,
                "target_pid": current_target_pid(),
                "bundle_id": args.bundle_id,
            }
            tmp = args.abort_file + ".tmp"
            with open(tmp, "w", encoding="utf-8") as af:
                json.dump(payload, af, ensure_ascii=False)
            os.replace(tmp, args.abort_file)
        except Exception:
            pass

    state = {
        "status": "running",
        "error": None,
        "bundle_id": args.bundle_id,
        "started_at": iso_now(),
        "stopped_at": None,
        "stopped_cleanly": False,
        "target_pid": None,
        "pid_matched": False,
        "active_since": None,
        "active_since_iso": None,
        "active_trigger": None,
        "active_previous_app": None,
        "last_app": None,
        "events": [],
    }

    def current_target_pid():
        if state["target_pid"] is not None:
            return state["target_pid"]
        if args.pid_file and os.path.exists(args.pid_file):
            try:
                raw = open(args.pid_file, "r", encoding="utf-8").read().strip()
                if raw:
                    val = int(raw)
                    state["target_pid"] = val
                    state["pid_matched"] = True
                    return val
            except Exception:
                return None
        return None

    def is_target(app):
        if app is None:
            return False
        tpid = current_target_pid()
        if tpid is not None and int(app.processIdentifier()) == tpid:
            return True
        bid = str(app.bundleIdentifier() or "")
        return bid == args.bundle_id

    def app_desc(app):
        if app is None:
            return None
        return {
            "name": str(app.localizedName() or ""),
            "bundle_id": str(app.bundleIdentifier() or ""),
            "pid": int(app.processIdentifier()),
        }

    def close_active(next_app_info, now_mono, now_iso):
        if state["active_since"] is None:
            return
        dur_ms = round((now_mono - state["active_since"]) * 1000, 1)
        state["events"].append({
            "activated_at": state["active_since_iso"],
            "deactivated_at": now_iso,
            "duration_ms": dur_ms,
            "trigger_action": state["active_trigger"],
            "previous_app": state["active_previous_app"],
            "next_app": next_app_info,
        })
        state["active_since"] = None
        state["active_since_iso"] = None
        state["active_trigger"] = None
        state["active_previous_app"] = None

    def write_summary():
        total_ms = round(sum(e["duration_ms"] for e in state["events"]), 1)
        summary = {
            "status": state["status"],
            "error": state["error"],
            "bundle_id": state["bundle_id"],
            "target_pid": current_target_pid(),
            "pid_matched": state["pid_matched"],
            "started_at": state["started_at"],
            "heartbeat_at": iso_now(),
            "heartbeat_mono": round(mono_now(), 3),
            "stopped_at": state["stopped_at"],
            "stopped_cleanly": state["stopped_cleanly"],
            "preemption_count": len(state["events"]),
            "total_foreground_ms": total_ms,
            "events": state["events"],
        }
        tmp = args.out + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(summary, f, indent=2, ensure_ascii=False)
        os.replace(tmp, args.out)

    observer = None
    nc = None
    try:
        class Observer(NSObject):
            def appActivated_(self, note):
                info = note.userInfo()
                app = info.get(NSWorkspaceApplicationKey) if info else None
                now_mono = mono_now()
                now_iso = iso_now()
                desc = app_desc(app)
                if is_target(app):
                    if state["active_since"] is None:
                        state["active_since"] = now_mono
                        state["active_since_iso"] = now_iso
                        state["active_trigger"] = read_last_action(args.action_log) or "launch_or_unknown"
                        state["active_previous_app"] = state["last_app"]
                        write_abort("target_app_activated", state["active_trigger"])
                        log_timeline("focus_preemption", ok=False, detail=f"trigger={state['active_trigger']}")
                        write_summary()
                else:
                    if state["active_since"] is not None:
                        close_active(desc, now_mono, now_iso)
                    state["last_app"] = desc

        ws = NSWorkspace.sharedWorkspace()
        front = ws.frontmostApplication()
        if is_target(front):
            state["active_since"] = mono_now()
            state["active_since_iso"] = iso_now()
            state["active_trigger"] = "already_frontmost_at_monitor_start"
            write_abort("already_frontmost_at_monitor_start", state["active_trigger"])
            log_timeline("focus_preemption", ok=False, detail="already_frontmost_at_monitor_start")
        else:
            state["last_app"] = app_desc(front)

        if args.inject_preemption:
            state["events"].append({
                "activated_at": iso_now(),
                "deactivated_at": iso_now(),
                "duration_ms": 0.0,
                "trigger_action": "injected_fault",
                "previous_app": state["last_app"],
                "next_app": {"name": "InjectedFault", "bundle_id": args.bundle_id, "pid": current_target_pid()},
            })
            write_abort("injected_preemption", "injected_fault")
            log_timeline("focus_preemption", ok=False, detail="injected_preemption")

        observer = Observer.alloc().init()
        nc = ws.notificationCenter()
        nc.addObserver_selector_name_object_(
            observer,
            "appActivated:",
            NSWorkspaceDidActivateApplicationNotification,
            None,
        )

        running = [True]

        def stop(_signum, _frame):
            running[0] = False

        signal.signal(signal.SIGTERM, stop)
        signal.signal(signal.SIGINT, stop)

        write_summary()

        rl = NSRunLoop.currentRunLoop()
        while running[0]:
            rl.runMode_beforeDate_(NSDefaultRunLoopMode, NSDate.dateWithTimeIntervalSinceNow_(1.0))
            write_summary()

        now_mono = mono_now()
        now_iso = iso_now()
        if state["active_since"] is not None:
            close_active(None, now_mono, now_iso)
        current_target_pid()
        state["stopped_at"] = now_iso
        state["stopped_cleanly"] = True
        state["status"] = "ok"
    except Exception as exc:
        state["status"] = "error"
        state["error"] = f"{type(exc).__name__}: {exc}\n{traceback.format_exc()}"
        state["stopped_at"] = iso_now()
        state["stopped_cleanly"] = False
        sys.exit(1)
    finally:
        if nc is not None and observer is not None:
            try:
                nc.removeObserver_(observer)
            except Exception:
                pass
        write_summary()


if __name__ == "__main__":
    main()
