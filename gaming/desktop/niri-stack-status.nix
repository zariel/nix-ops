{ pkgs }:
pkgs.writeTextFile {
  name = "niri-stack-status";
  executable = true;
  text = ''
    #!${pkgs.python3}/bin/python3
    import html
    import json
    import re
    import subprocess
    import time

    NIRI = "${pkgs.niri}/bin/niri"
    INTERESTING_EVENTS = {
        "WindowsChanged",
        "WindowOpenedOrChanged",
        "WindowClosed",
        "WindowFocusChanged",
        "WindowLayoutsChanged",
        "WorkspaceActiveWindowChanged",
        "WorkspaceActivated",
        "WorkspacesChanged",
    }
    last_payload = None
    windows = []


    def label(window):
        value = window.get("title") or window.get("app_id") or "Window"
        return re.sub(r" {2,}", " ", re.sub(r"[\r\n\t]+", " ", value)).strip()


    def markup_label(window, focused):
        title = html.escape(label(window), quote=False)
        if focused:
            return f'<span foreground="#cdd6f4" weight="bold">‹{title}›</span>'
        return f'<span foreground="#6c7086">{title}</span>'


    def separator():
        return '<span foreground="#45475a">  ·  </span>'


    def timestamp(window):
        ts = window.get("focus_timestamp") or {}
        return (ts.get("secs") or 0) * 1_000_000_000 + (ts.get("nanos") or 0)


    def column_x(window):
        layout = window.get("layout") or {}
        pos = layout.get("pos_in_scrolling_layout")
        if not pos:
            return None
        return pos[0]


    def emit(payload):
        global last_payload
        if payload == last_payload:
            return
        last_payload = payload
        print(json.dumps(payload, separators=(",", ":")), flush=True)


    def empty(text):
        emit({"text": "", "tooltip": text, "class": "empty"})


    def load_windows():
        try:
            result = subprocess.run(
                [NIRI, "msg", "--json", "windows"],
                check=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
            )
            return json.loads(result.stdout)
        except Exception:
            return None


    def window_for_column(windows, x, focused):
        column = [window for window in windows if column_x(window) == x]
        if any(window.get("id") == focused.get("id") for window in column):
            return focused
        return max(column, key=timestamp)


    def render(current_windows):
        if not current_windows:
            empty("Niri window stack unavailable")
            return

        focused = next((window for window in current_windows if window.get("is_focused")), None)
        if focused is None:
            empty("No focused Niri window")
            return

        focused_x = column_x(focused)
        if focused_x is None:
            title = label(focused)
            emit(
                {
                    "text": markup_label(focused, True),
                    "tooltip": title,
                    "class": "single",
                }
            )
            return

        tiled = [
            window
            for window in current_windows
            if window.get("workspace_id") == focused.get("workspace_id")
            and not window.get("is_floating")
            and column_x(window) is not None
        ]
        columns = sorted({column_x(window) for window in tiled})
        left = max((x for x in columns if x < focused_x), default=None)
        right = min((x for x in columns if x > focused_x), default=None)

        stack = []
        if left is not None:
            stack.append(window_for_column(tiled, left, focused))
        stack.append(focused)
        if right is not None:
            stack.append(window_for_column(tiled, right, focused))

        focused_id = focused.get("id")
        parts = [
            markup_label(window, window.get("id") == focused_id)
            for window in stack
        ]
        tooltip = "\n".join(
            (
                "Focused: " if window.get("id") == focused_id else ""
            )
            + label(window)
            + (
                f" — {window.get('app_id')}"
                if window.get("app_id")
                else ""
            )
            for window in stack
        )

        emit(
            {
                "text": separator().join(parts),
                "tooltip": tooltip,
                "class": "stack" if len(stack) > 1 else "single",
            }
        )


    def replace_window(current_windows, changed):
        changed_id = changed.get("id")
        if changed_id is None:
            return current_windows

        found = False
        updated = []
        for window in current_windows:
            if window.get("id") == changed_id:
                updated.append(changed)
                found = True
            else:
                updated.append(window)

        if not found:
            updated.append(changed)

        return updated


    def remove_window(current_windows, closed):
        closed_id = closed.get("id") if isinstance(closed, dict) else closed
        if closed_id is None:
            return current_windows
        return [window for window in current_windows if window.get("id") != closed_id]


    def refresh_windows():
        loaded = load_windows()
        return loaded if loaded is not None else []


    def watch_events():
        global windows

        while True:
            try:
                process = subprocess.Popen(
                    [NIRI, "msg", "--json", "event-stream"],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                    text=True,
                    bufsize=1,
                )
            except Exception:
                empty("Niri event stream unavailable")
                time.sleep(2)
                continue

            assert process.stdout is not None
            for line in process.stdout:
                try:
                    event = json.loads(line)
                except json.JSONDecodeError:
                    continue

                if "WindowsChanged" in event:
                    windows = event["WindowsChanged"].get("windows") or []
                elif "WindowOpenedOrChanged" in event:
                    changed = event["WindowOpenedOrChanged"].get("window")
                    if changed is not None:
                        windows = replace_window(windows, changed)
                elif "WindowClosed" in event:
                    windows = remove_window(windows, event["WindowClosed"])
                elif INTERESTING_EVENTS.intersection(event.keys()):
                    windows = refresh_windows()
                else:
                    continue

                render(windows)

            process.wait()
            time.sleep(1)
            windows = refresh_windows()
            render(windows)


    windows = refresh_windows()
    render(windows)
    watch_events()
  '';
}
