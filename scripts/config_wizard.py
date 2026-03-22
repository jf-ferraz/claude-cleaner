#!/usr/bin/env python3

from __future__ import annotations

import argparse
import copy
import curses
import json
import os
import sys
import textwrap
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


SECTIONS = [
    (
        "Paths",
        "Core locations for Claude state, cache output, and the pin/state file.",
        [
            ("paths", "root", "path", "Claude root", "Root directory containing Claude state, usually ~/.claude."),
            ("paths", "cache_base", "path", "Cache base", "Where inventories, locks, and archives are written."),
            ("paths", "state_file", "path", "State file", "JSON state file used for pinned projects."),
        ],
    ),
    (
        "Policy",
        "Retention and budget rules that define recommended cleanup candidates.",
        [
            ("policy", "keep_recent_projects", "int", "Keep recent projects", "Protect this many most-recent projects from whole-project cleanup."),
            ("policy", "keep_sessions_per_project", "int", "Keep sessions per project", "Always keep this many most-recent sessions in active projects."),
            ("policy", "project_retention_days", "int", "Project retention days", "Minimum project age before whole-project cleanup is recommended."),
            ("policy", "session_retention_days", "int", "Session retention days", "Minimum session age before session-bundle cleanup is recommended."),
            ("policy", "debug_retention_days", "int", "Debug retention days", "Age threshold for orphan debug logs."),
            ("policy", "file_history_retention_days", "int", "File-history retention days", "Age threshold for orphan file-history data."),
            ("policy", "ephemeral_retention_days", "int", "Ephemeral retention days", "Age threshold for cache-like Claude artifacts."),
            ("policy", "session_env_retention_days", "int", "Session-env retention days", "Age threshold for orphan session-env directories."),
            ("policy", "project_max_size_mb", "int", "Project max size MB", "Project footprint budget before size-driven session cleanup begins."),
            ("policy", "project_min_size_mb", "int", "Project min size MB", "Ignore whole-project recommendations smaller than this size."),
            ("policy", "session_min_size_mb", "int", "Session min size MB", "Ignore session recommendations smaller than this size."),
            ("policy", "artifact_min_size_kb", "int", "Artifact min size KiB", "Ignore artifact recommendations smaller than this size."),
            ("policy", "size_prune_grace_days", "int", "Size-prune grace days", "Never prune oversized-project sessions newer than this."),
        ],
    ),
    (
        "Interactive",
        "Controls for the interactive manager and preview density.",
        [
            ("interactive", "show_report_on_start", "bool", "Show report on start", "Print the scan summary before the interactive menu opens."),
            ("interactive", "rescan_after_actions", "bool", "Rescan after actions", "Refresh inventory automatically after interactive archive, delete, pin, or restore actions."),
            ("interactive", "project_preview_top_sessions", "int", "Project preview top sessions", "Number of sessions shown in each project preview."),
            ("interactive", "archive_preview_entries", "int", "Archive preview entries", "Number of archived paths shown in archive previews."),
        ],
    ),
    (
        "Report",
        "Controls for the plain-text report output.",
        [
            ("report", "top_projects_limit", "int", "Top projects limit", "How many projects the text report should show."),
        ],
    ),
]

MIN_TUI_WIDTH = 80
MIN_TUI_HEIGHT = 22
KEY_ENTER = {10, 13, curses.KEY_ENTER}
KEY_BACKSPACE = {8, 127, curses.KEY_BACKSPACE}


@dataclass
class WizardState:
    config: dict[str, Any]
    defaults: dict[str, Any]
    config_file: str
    section_index: int = 0
    field_index: int = 0
    message: str = ""
    dirty: bool = False


def wizard_print(message: str = "") -> None:
    print(message, file=sys.stderr)


def deep_get(data: dict[str, Any], path: tuple[str, str]) -> Any:
    value: Any = data
    for key in path:
        value = value[key]
    return value


def deep_set(data: dict[str, Any], path: tuple[str, str], value: Any) -> None:
    target = data
    for key in path[:-1]:
        target = target.setdefault(key, {})
    target[path[-1]] = value


def normalize_path(value: str) -> str:
    path = Path(value).expanduser()
    if not path.is_absolute():
        path = (Path.cwd() / path).resolve(strict=False)
    else:
        path = path.resolve(strict=False)
    return str(path)


def set_generated_at(config: dict[str, Any]) -> None:
    config["generated_at"] = datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")


def write_config(config: dict[str, Any], config_file: str) -> None:
    set_generated_at(config)
    config_path = Path(config_file)
    config_path.parent.mkdir(parents=True, exist_ok=True)
    config_path.write_text(json.dumps(config, indent=2) + "\n", encoding="utf-8")


def ellipsize(text: str, width: int) -> str:
    if width <= 3 or len(text) <= width:
        return text[:width]
    return text[: width - 3] + "..."


def wrapped_lines(text: str, width: int) -> list[str]:
    if width <= 0:
        return [""]
    lines = textwrap.wrap(text, width=width, break_long_words=False, break_on_hyphens=False)
    return lines or [""]


def format_field_value(field_type: str, value: Any, width: int) -> str:
    if field_type == "bool":
        return "enabled" if value else "disabled"
    return ellipsize(str(value), width)


def field_meta(section_index: int, field_index: int) -> tuple[str, str, str, str, str]:
    return SECTIONS[section_index][2][field_index]


def current_field(state: WizardState) -> tuple[str, str, str, str, str]:
    return field_meta(state.section_index, state.field_index)


def current_value(state: WizardState) -> Any:
    parent, key, _, _, _ = current_field(state)
    return deep_get(state.config, (parent, key))


def current_default_value(state: WizardState) -> Any:
    parent, key, _, _, _ = current_field(state)
    return deep_get(state.defaults, (parent, key))


def update_current_value(state: WizardState, value: Any, message: str) -> None:
    parent, key, _, _, _ = current_field(state)
    if deep_get(state.config, (parent, key)) == value:
        state.message = message
        return
    deep_set(state.config, (parent, key), value)
    state.dirty = True
    state.message = message


def validate_value(field_type: str, raw_value: str) -> Any:
    if field_type == "path":
        if raw_value.strip() == "":
            raise ValueError("Path must not be empty.")
        return normalize_path(raw_value)
    if field_type == "int":
        if raw_value.isdigit():
            return int(raw_value)
        raise ValueError("Value must be a non-negative integer.")
    if field_type == "bool":
        raw = raw_value.strip().lower()
        if raw in {"y", "yes", "true", "1", "on"}:
            return True
        if raw in {"n", "no", "false", "0", "off"}:
            return False
        raise ValueError("Value must be true/false, yes/no, on/off, or 1/0.")
    raise ValueError(f"Unknown field type: {field_type}")


def prompt_text(label: str, current: str, help_text: str) -> str:
    wizard_print(f"{label}")
    wizard_print(f"  {help_text}")
    while True:
        try:
            raw = input(f"  [{current}] ").strip()
        except EOFError as exc:
            raise SystemExit("Wizard aborted while reading input.") from exc
        if raw == "":
            return current
        return raw


def prompt_path(label: str, current: str, help_text: str) -> str:
    while True:
        value = prompt_text(label, current, help_text)
        try:
            return normalize_path(value)
        except OSError as exc:
            wizard_print(f"  Invalid path: {exc}")


def prompt_int(label: str, current: int, help_text: str) -> int:
    wizard_print(f"{label}")
    wizard_print(f"  {help_text}")
    while True:
        try:
            raw = input(f"  [{current}] ").strip()
        except EOFError as exc:
            raise SystemExit("Wizard aborted while reading input.") from exc
        if raw == "":
            return current
        if raw.isdigit():
            return int(raw)
        wizard_print("  Enter a non-negative integer or press Enter to keep the current value.")


def prompt_bool(label: str, current: bool, help_text: str) -> bool:
    wizard_print(f"{label}")
    wizard_print(f"  {help_text}")
    default_label = "Y/n" if current else "y/N"
    while True:
        try:
            raw = input(f"  [{default_label}] ").strip().lower()
        except EOFError as exc:
            raise SystemExit("Wizard aborted while reading input.") from exc
        if raw == "":
            return current
        if raw in {"y", "yes", "true", "1"}:
            return True
        if raw in {"n", "no", "false", "0"}:
            return False
        wizard_print("  Enter y/n, true/false, 1/0, or press Enter to keep the current value.")


def render_summary(config: dict[str, Any], config_file: str) -> None:
    wizard_print("")
    wizard_print("Summary")
    wizard_print(f"  Target file: {config_file}")
    for section_name, _, fields in SECTIONS:
        wizard_print(f"  [{section_name}]")
        for parent, key, _, label, _ in fields:
            value = deep_get(config, (parent, key))
            wizard_print(f"    {label}: {value}")
    wizard_print("")
    wizard_print("JSON preview")
    wizard_print(json.dumps(config, indent=2))


def confirm_save(config_file: str) -> bool:
    while True:
        try:
            raw = input(f"Write config to {config_file}? [Y/n] ").strip().lower()
        except EOFError as exc:
            raise SystemExit("Wizard aborted before save confirmation.") from exc
        if raw in {"", "y", "yes"}:
            return True
        if raw in {"n", "no"}:
            return False
        wizard_print("Enter y or n.")


def run_plain_wizard(base_config: dict[str, Any], config_file: str) -> int:
    config = copy.deepcopy(base_config)
    config.setdefault("paths", {})
    config["paths"]["config_file"] = config_file

    wizard_print("Claude Cleaner Config Wizard")
    wizard_print(f"Target file: {config_file}")
    wizard_print("Press Enter to keep the current value shown in brackets.")
    wizard_print("Boolean values accept y/n, true/false, or 1/0.")

    for section_name, description, fields in SECTIONS:
        wizard_print("")
        wizard_print(section_name)
        wizard_print("-" * len(section_name))
        wizard_print(description)
        for parent, key, field_type, label, help_text in fields:
            current = deep_get(config, (parent, key))
            if field_type == "path":
                new_value = prompt_path(label, str(current), help_text)
            elif field_type == "int":
                new_value = prompt_int(label, int(current), help_text)
            elif field_type == "bool":
                new_value = prompt_bool(label, bool(current), help_text)
            else:
                raise ValueError(f"Unknown field type: {field_type}")
            deep_set(config, (parent, key), new_value)

    render_summary(config, config_file)
    if not confirm_save(config_file):
        wizard_print("Config wizard aborted without writing changes.")
        return 1

    write_config(config, config_file)
    wizard_print(f"Config written to {config_file}")
    return 0


def is_interactive_terminal() -> bool:
    return (
        sys.stdin.isatty()
        and sys.stdout.isatty()
        and os.environ.get("TERM", "") not in {"", "dumb"}
    )


def init_colors() -> dict[str, int]:
    colors = {
        "title": curses.A_BOLD,
        "highlight": curses.A_REVERSE,
        "muted": curses.A_DIM,
        "ok": curses.A_BOLD,
        "warn": curses.A_BOLD,
        "accent": curses.A_BOLD,
        "danger": curses.A_BOLD,
        "info": curses.A_BOLD,
        "path": curses.A_UNDERLINE,
        "soft": curses.A_DIM,
        "section_paths": curses.A_BOLD,
        "section_policy": curses.A_BOLD,
        "section_interactive": curses.A_BOLD,
        "section_report": curses.A_BOLD,
        "changed": curses.A_BOLD,
        "label": curses.A_BOLD,
    }
    if curses.has_colors():
        curses.start_color()
        curses.use_default_colors()
        curses.init_pair(1, curses.COLOR_CYAN, -1)
        curses.init_pair(2, curses.COLOR_BLACK, curses.COLOR_CYAN)
        curses.init_pair(3, curses.COLOR_BLUE, -1)
        curses.init_pair(4, curses.COLOR_GREEN, -1)
        curses.init_pair(5, curses.COLOR_YELLOW, -1)
        curses.init_pair(6, curses.COLOR_RED, -1)
        curses.init_pair(7, curses.COLOR_MAGENTA, -1)
        curses.init_pair(8, curses.COLOR_WHITE, -1)
        colors.update(
            {
                "title": curses.color_pair(1) | curses.A_BOLD,
                "highlight": curses.color_pair(2) | curses.A_BOLD,
                "muted": curses.color_pair(3),
                "ok": curses.color_pair(4) | curses.A_BOLD,
                "warn": curses.color_pair(5) | curses.A_BOLD,
                "accent": curses.color_pair(7) | curses.A_BOLD,
                "danger": curses.color_pair(6) | curses.A_BOLD,
                "info": curses.color_pair(1) | curses.A_BOLD,
                "path": curses.color_pair(3) | curses.A_UNDERLINE,
                "soft": curses.color_pair(8),
                "section_paths": curses.color_pair(1) | curses.A_BOLD,
                "section_policy": curses.color_pair(5) | curses.A_BOLD,
                "section_interactive": curses.color_pair(7) | curses.A_BOLD,
                "section_report": curses.color_pair(4) | curses.A_BOLD,
                "changed": curses.color_pair(7) | curses.A_BOLD,
                "label": curses.color_pair(1) | curses.A_BOLD,
            }
        )
    return colors


def tone_attr(colors: dict[str, int], tone: str, fallback: int = curses.A_NORMAL) -> int:
    return colors.get(tone, fallback)


def section_tone(section_name: str) -> str:
    return {
        "Paths": "section_paths",
        "Policy": "section_policy",
        "Interactive": "section_interactive",
        "Report": "section_report",
    }.get(section_name, "soft")


def is_field_changed(state: WizardState, field: tuple[str, str, str, str, str]) -> bool:
    parent, key, _, _, _ = field
    return deep_get(state.config, (parent, key)) != deep_get(state.defaults, (parent, key))


def field_value_tone(field_type: str, key: str, value: Any, default_value: Any) -> str:
    if field_type == "bool":
        return "ok" if bool(value) else "warn"
    if field_type == "path":
        return "path" if value else "muted"
    if field_type == "int":
        numeric = int(value)
        if "retention_days" in key or "grace_days" in key:
            if numeric <= 7:
                return "danger"
            if numeric <= 21:
                return "warn"
        if key.startswith("keep_") and numeric <= 1:
            return "warn"
        if key.endswith("_min_size_mb") or key.endswith("_min_size_kb"):
            return "soft" if numeric == 0 else "accent"
    if value != default_value:
        return "changed"
    return "soft"


def wizard_message_tone(message: str) -> str:
    lowered = message.lower()
    if any(token in lowered for token in ("unsupported", "invalid", "aborted", "unchanged")):
        return "warn"
    if any(token in lowered for token in ("written", "updated", "set to", "reset", "ready")):
        return "ok"
    return "soft"


def modified_field_count(state: WizardState) -> int:
    count = 0
    for _, _, fields in SECTIONS:
        for field in fields:
            if is_field_changed(state, field):
                count += 1
    return count


def safe_addstr(window: curses.window, y: int, x: int, text: str, attr: int = 0) -> None:
    height, width = window.getmaxyx()
    if y < 0 or y >= height or x >= width:
        return
    max_len = max(0, width - x - 1)
    if max_len == 0:
        return
    snippet = text[:max_len]
    try:
        window.addstr(y, x, snippet, attr)
    except curses.error:
        pass


def draw_box(window: curses.window, top: int, left: int, height: int, width: int, title: str | None = None, attr: int = 0) -> None:
    if height < 2 or width < 2:
        return
    try:
        window.hline(top, left + 1, curses.ACS_HLINE, width - 2)
        window.hline(top + height - 1, left + 1, curses.ACS_HLINE, width - 2)
        window.vline(top + 1, left, curses.ACS_VLINE, height - 2)
        window.vline(top + 1, left + width - 1, curses.ACS_VLINE, height - 2)
        window.addch(top, left, curses.ACS_ULCORNER)
        window.addch(top, left + width - 1, curses.ACS_URCORNER)
        window.addch(top + height - 1, left, curses.ACS_LLCORNER)
        window.addch(top + height - 1, left + width - 1, curses.ACS_LRCORNER)
    except curses.error:
        return
    if title:
        safe_addstr(window, top, left + 2, f" {title} ", attr)


def prompt_popup(stdscr: curses.window, title: str, prompt: str, initial: str) -> str | None:
    curses.curs_set(1)
    height, width = stdscr.getmaxyx()
    box_height = 9
    box_width = min(max(70, len(initial) + 10), max(72, width - 6))
    start_y = max(0, (height - box_height) // 2)
    start_x = max(0, (width - box_width) // 2)
    window = curses.newwin(box_height, box_width, start_y, start_x)
    window.keypad(True)
    colors = init_colors()

    text = initial
    cursor = len(text)
    error = ""

    while True:
        window.erase()
        draw_box(window, 0, 0, box_height, box_width, title, colors["title"])
        for index, line in enumerate(wrapped_lines(prompt, box_width - 4)[:2]):
            safe_addstr(window, 1 + index, 2, line, colors["soft"])
        safe_addstr(window, box_height - 2, 2, "Enter save | Esc cancel | Ctrl-U clear", colors["muted"])
        safe_addstr(window, 4, 2, ellipsize(text, box_width - 4), colors["info"])
        if error:
            safe_addstr(window, 6, 2, ellipsize(error, box_width - 4), colors["danger"])
        visible_cursor = min(cursor, box_width - 5)
        window.move(4, 2 + visible_cursor)
        window.refresh()

        key = window.getch()
        if key in KEY_ENTER:
            curses.curs_set(0)
            return text
        if key == 27:
            curses.curs_set(0)
            return None
        if key in KEY_BACKSPACE:
            if cursor > 0:
                text = text[: cursor - 1] + text[cursor:]
                cursor -= 1
            continue
        if key == curses.KEY_DC:
            if cursor < len(text):
                text = text[:cursor] + text[cursor + 1 :]
            continue
        if key == curses.KEY_LEFT:
            cursor = max(0, cursor - 1)
            continue
        if key == curses.KEY_RIGHT:
            cursor = min(len(text), cursor + 1)
            continue
        if key == curses.KEY_HOME:
            cursor = 0
            continue
        if key == curses.KEY_END:
            cursor = len(text)
            continue
        if key == 21:
            text = ""
            cursor = 0
            continue
        if 32 <= key <= 126:
            text = text[:cursor] + chr(key) + text[cursor:]
            cursor += 1
            error = ""
            continue
        error = "Unsupported key for this editor."


def confirm_popup(stdscr: curses.window, title: str, message: str, options: dict[int, str]) -> str:
    curses.curs_set(0)
    height, width = stdscr.getmaxyx()
    lines = wrapped_lines(message, min(width - 10, 64))
    box_height = max(8, len(lines) + 5)
    box_width = min(max(52, max(len(line) for line in lines) + 6), width - 4)
    start_y = max(0, (height - box_height) // 2)
    start_x = max(0, (width - box_width) // 2)
    window = curses.newwin(box_height, box_width, start_y, start_x)
    window.keypad(True)
    option_text = " | ".join(options.values())
    colors = init_colors()

    while True:
        window.erase()
        draw_box(window, 0, 0, box_height, box_width, title, colors["title"])
        for index, line in enumerate(lines):
            safe_addstr(window, 2 + index, 2, line, colors["soft"])
        safe_addstr(window, box_height - 2, 2, ellipsize(option_text, box_width - 4), colors["warn"])
        window.refresh()
        key = window.getch()
        lowered = ord(chr(key).lower()) if 0 <= key <= 255 else None
        if lowered is not None and lowered in options:
            return chr(lowered)
        if key == 27 and ord("c") in options:
            return "c"


def draw_sections(stdscr: curses.window, state: WizardState, top: int, left: int, height: int, width: int, colors: dict[str, int]) -> None:
    draw_box(stdscr, top, left, height, width, "Sections", colors["title"])
    for index, section in enumerate(SECTIONS):
        marker = ">" if index == state.section_index else " "
        row = f"{marker} {section[0]}"
        attr = colors["highlight"] if index == state.section_index else tone_attr(colors, section_tone(section[0]), colors["soft"])
        safe_addstr(stdscr, top + 1 + index, left + 2, ellipsize(row, width - 4), attr)


def draw_fields(stdscr: curses.window, state: WizardState, top: int, left: int, height: int, width: int, colors: dict[str, int]) -> None:
    section_name, section_description, fields = SECTIONS[state.section_index]
    draw_box(stdscr, top, left, height, width, section_name, colors["title"])

    description_lines = wrapped_lines(section_description, width - 4)
    for index, line in enumerate(description_lines[:2]):
        safe_addstr(stdscr, top + 1 + index, left + 2, line, colors["muted"])

    row_y = top + 4
    label_width = max(18, min(28, width // 3))
    for index, field in enumerate(fields):
        parent, key, field_type, label, _ = field
        value = deep_get(state.config, (parent, key))
        default_value = deep_get(state.defaults, (parent, key))
        prefix = ">" if index == state.field_index else " "
        changed = is_field_changed(state, field)
        changed_marker = "*" if changed else " "
        label_text = ellipsize(f"{prefix}{changed_marker} {label}", label_width)
        value_text = format_field_value(field_type, value, width - label_width - 6)
        attr = colors["highlight"] if index == state.field_index else tone_attr(colors, section_tone(section_name), curses.A_NORMAL)
        label_attr = attr if index == state.field_index else (colors["changed"] if changed else tone_attr(colors, section_tone(section_name), curses.A_NORMAL))
        safe_addstr(stdscr, row_y + index, left + 2, label_text.ljust(label_width), label_attr)

        value_attr = attr if index == state.field_index else tone_attr(colors, field_value_tone(field_type, key, value, default_value), colors["soft"])
        safe_addstr(stdscr, row_y + index, left + 3 + label_width, value_text, value_attr)


def draw_details(stdscr: curses.window, state: WizardState, top: int, left: int, height: int, width: int, colors: dict[str, int]) -> None:
    draw_box(stdscr, top, left, height, width, "Details", colors["title"])
    parent, key, field_type, label, help_text = current_field(state)
    value = current_value(state)
    default_value = current_default_value(state)
    changed = value != default_value
    state_label = "modified" if changed else "loaded"
    state_tone = "changed" if changed else "soft"

    safe_addstr(stdscr, top + 1, left + 2, f"Field: {label}", colors["accent"])
    safe_addstr(stdscr, top + 2, left + 2, f"Type: {field_type}")
    safe_addstr(stdscr, top + 2, left + max(18, width - 22), f"State: {state_label}", tone_attr(colors, state_tone, colors["soft"]))
    safe_addstr(stdscr, top + 3, left + 2, "Current:")
    safe_addstr(stdscr, top + 3, left + 11, ellipsize(str(value), width - 13), tone_attr(colors, field_value_tone(field_type, key, value, default_value), colors["soft"]))
    safe_addstr(stdscr, top + 4, left + 2, "Loaded:")
    safe_addstr(stdscr, top + 4, left + 11, ellipsize(str(default_value), width - 13), colors["muted"])

    help_lines = wrapped_lines(help_text, width - 4)
    for index, line in enumerate(help_lines[: max(1, height - 8)]):
        safe_addstr(stdscr, top + 6 + index, left + 2, line)

    controls = "Arrows move | Enter edit | Space toggle | d reset | s save | q quit"
    safe_addstr(stdscr, top + height - 2, left + 2, ellipsize(controls, width - 4), colors["muted"])


def render_screen(stdscr: curses.window, state: WizardState, colors: dict[str, int]) -> None:
    stdscr.erase()
    height, width = stdscr.getmaxyx()
    if height < MIN_TUI_HEIGHT or width < MIN_TUI_WIDTH:
        safe_addstr(stdscr, 1, 2, f"Terminal too small for the visual wizard. Need at least {MIN_TUI_WIDTH}x{MIN_TUI_HEIGHT}.", colors["accent"])
        safe_addstr(stdscr, 3, 2, "Resize the terminal or rerun with `config wizard --plain`.", colors["muted"])
        safe_addstr(stdscr, 5, 2, "Press q to abort.", colors["muted"])
        stdscr.refresh()
        return

    header_height = 4
    footer_height = 4
    body_height = height - header_height - footer_height
    sections_width = 20
    details_height = 10
    fields_height = body_height - details_height
    right_width = width - sections_width - 1

    draw_box(stdscr, 0, 0, header_height, width, "Claude Cleaner Config Wizard", colors["title"])
    dirty_label = "UNSAVED" if state.dirty else "SYNCED"
    dirty_attr = colors["accent"] if state.dirty else colors["ok"]
    safe_addstr(stdscr, 1, 2, ellipsize(f"Config file: {state.config_file}", width - 20))
    safe_addstr(stdscr, 1, max(2, width - 14), dirty_label, dirty_attr)
    safe_addstr(stdscr, 2, 2, "Use the keyboard to edit values. Save writes JSON immediately.")
    safe_addstr(stdscr, 2, max(2, width - 26), f"Modified fields: {modified_field_count(state)}", colors["muted"])

    draw_sections(stdscr, state, header_height, 0, body_height, sections_width, colors)
    draw_fields(stdscr, state, header_height, sections_width + 1, fields_height, right_width, colors)
    draw_details(stdscr, state, header_height + fields_height, sections_width + 1, details_height, right_width, colors)

    draw_box(stdscr, height - footer_height, 0, footer_height, width, "Status", colors["title"])
    status_message = state.message or "Ready. Edit fields, then press s to save."
    safe_addstr(stdscr, height - footer_height + 1, 2, ellipsize(status_message, width - 4), tone_attr(colors, wizard_message_tone(status_message), colors["soft"]))
    section_name = SECTIONS[state.section_index][0]
    safe_addstr(stdscr, height - footer_height + 2, 2, f"Section {state.section_index + 1}/{len(SECTIONS)}: {section_name}", tone_attr(colors, section_tone(section_name), colors["muted"]))
    stdscr.refresh()


def edit_current_field(stdscr: curses.window, state: WizardState) -> None:
    parent, key, field_type, label, help_text = current_field(state)
    current = deep_get(state.config, (parent, key))
    if field_type == "bool":
        update_current_value(state, not bool(current), f"{label} set to {'enabled' if not bool(current) else 'disabled'}.")
        return

    prompt = f"{help_text} Current value: {current}"
    new_raw = prompt_popup(stdscr, label, prompt, str(current))
    if new_raw is None:
        state.message = f"{label} unchanged."
        return
    try:
        new_value = validate_value(field_type, new_raw.strip())
    except ValueError as exc:
        state.message = str(exc)
        return
    update_current_value(state, new_value, f"{label} updated.")


def reset_current_field(state: WizardState) -> None:
    _, _, _, label, _ = current_field(state)
    default_value = current_default_value(state)
    update_current_value(state, default_value, f"{label} reset to the loaded value.")


def save_and_exit(state: WizardState) -> int:
    write_config(state.config, state.config_file)
    state.dirty = False
    state.message = f"Config written to {state.config_file}"
    return 0


def run_tui_wizard(base_config: dict[str, Any], config_file: str) -> int:
    initial_config = copy.deepcopy(base_config)
    initial_config.setdefault("paths", {})
    initial_config["paths"]["config_file"] = config_file

    state = WizardState(
        config=copy.deepcopy(initial_config),
        defaults=copy.deepcopy(initial_config),
        config_file=config_file,
    )

    def wrapped(stdscr: curses.window) -> int:
        curses.curs_set(0)
        stdscr.keypad(True)
        colors = init_colors()

        while True:
            render_screen(stdscr, state, colors)
            key = stdscr.getch()
            height, width = stdscr.getmaxyx()
            if height < MIN_TUI_HEIGHT or width < MIN_TUI_WIDTH:
                if key in {ord("q"), ord("Q"), 27}:
                    return 1
                continue

            fields = SECTIONS[state.section_index][2]
            if key in {ord("q"), ord("Q")}:
                if not state.dirty:
                    return 1
                action = confirm_popup(
                    stdscr,
                    "Unsaved changes",
                    "Press s to save and exit, d to discard changes, or c to keep editing.",
                    {
                        ord("s"): "s save and exit",
                        ord("d"): "d discard changes",
                        ord("c"): "c continue editing",
                    },
                )
                if action == "s":
                    return save_and_exit(state)
                if action == "d":
                    return 1
                state.message = "Continue editing."
                continue
            if key in {ord("s"), ord("S")}:
                return save_and_exit(state)
            if key in {curses.KEY_UP, ord("k"), ord("K")}:
                state.field_index = max(0, state.field_index - 1)
                continue
            if key in {curses.KEY_DOWN, ord("j"), ord("J")}:
                state.field_index = min(len(fields) - 1, state.field_index + 1)
                continue
            if key in {curses.KEY_LEFT, ord("h"), ord("H"), curses.KEY_BTAB}:
                state.section_index = max(0, state.section_index - 1)
                state.field_index = min(state.field_index, len(SECTIONS[state.section_index][2]) - 1)
                continue
            if key in {curses.KEY_RIGHT, ord("l"), ord("L"), 9}:
                state.section_index = min(len(SECTIONS) - 1, state.section_index + 1)
                state.field_index = min(state.field_index, len(SECTIONS[state.section_index][2]) - 1)
                continue
            if key in KEY_ENTER or key in {ord("e"), ord("E")}:
                edit_current_field(stdscr, state)
                continue
            if key == ord(" "):
                if current_field(state)[2] == "bool":
                    edit_current_field(stdscr, state)
                else:
                    state.message = "Space only toggles boolean fields."
                continue
            if key in {ord("d"), ord("D"), ord("r"), ord("R")}:
                reset_current_field(state)
                continue
            if key == curses.KEY_RESIZE:
                continue
            state.message = "Use arrows to navigate, Enter to edit, s to save, or q to quit."

    return int(curses.wrapper(wrapped))


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Interactive JSON config wizard for claude-cleaner.")
    parser.add_argument("--config-file", required=True, help="Target config file path.")
    parser.add_argument("--base-config", required=True, help="Path to the base config JSON used as wizard defaults.")
    parser.add_argument("--plain", action="store_true", help="Force the line-based wizard instead of the visual TUI.")
    parser.add_argument("--tui", action="store_true", help="Force the full-screen visual TUI.")
    return parser.parse_args()


def load_base_config(path: str) -> dict[str, Any]:
    try:
        with open(path, "r", encoding="utf-8") as handle:
            base_config = json.load(handle)
    except json.JSONDecodeError as exc:
        raise SystemExit(f"Failed to read base config JSON: {exc}") from exc

    if not isinstance(base_config, dict):
        raise SystemExit("Base config must be a JSON object.")
    return base_config


def main() -> int:
    args = parse_args()
    if args.plain and args.tui:
        raise SystemExit("Use at most one of --plain or --tui.")

    base_config = load_base_config(args.base_config)
    config_file = str(Path(args.config_file).expanduser().resolve(strict=False))

    if args.plain:
        return run_plain_wizard(base_config, config_file)

    if args.tui:
        if not is_interactive_terminal():
            raise SystemExit("The visual config wizard requires an interactive terminal. Use --plain instead.")
        return run_tui_wizard(base_config, config_file)

    if is_interactive_terminal():
        try:
            return run_tui_wizard(base_config, config_file)
        except curses.error as exc:
            wizard_print(f"Falling back to plain wizard because the terminal UI could not start: {exc}")

    return run_plain_wizard(base_config, config_file)


if __name__ == "__main__":
    raise SystemExit(main())
