#!/usr/bin/env python3

from __future__ import annotations

import argparse
import curses
import functools
import json
import re
import subprocess
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any


TAB_PROJECTS = "Projects"
TAB_RECOMMENDED = "Recommended"
TAB_SESSIONS = "Sessions"
TAB_ARCHIVES = "Archives"
TABS = [TAB_PROJECTS, TAB_RECOMMENDED, TAB_SESSIONS, TAB_ARCHIVES]
THEME_PALETTE_PATH = Path.home() / ".local/share/Trash/files/fer-glass-oasis.yaml"

MIN_WIDTH = 80
MIN_HEIGHT = 22
KEY_ENTER = {10, 13, curses.KEY_ENTER}
KEY_BACKSPACE = {8, 127, curses.KEY_BACKSPACE}


@dataclass
class AppState:
    script_path: str
    inventory_path: str
    root: str
    cache_base: str
    state_file: str
    config_file: str
    use_config: bool
    force: bool
    rescan_after_actions: bool
    inventory: dict[str, Any]
    tab_index: int = 0
    cursor_by_tab: dict[str, int] = field(default_factory=lambda: {tab: 0 for tab in TABS})
    marks: dict[str, set[str]] = field(default_factory=lambda: {tab: set() for tab in TABS})
    preview_cache: dict[tuple[str, str, str], str] = field(default_factory=dict)
    message: str = "Ready. Use arrows to navigate, space to mark, and a/x/u/p/r for actions."


def safe_addstr(window: curses.window, y: int, x: int, text: str, attr: int = 0) -> None:
    height, width = window.getmaxyx()
    if y < 0 or y >= height or x >= width:
        return
    max_len = max(0, width - x - 1)
    if max_len == 0:
        return
    try:
        window.addstr(y, x, text[:max_len], attr)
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


def ellipsize(text: str, width: int) -> str:
    if width <= 3 or len(text) <= width:
        return text[:width]
    return text[: width - 3] + "..."


def human_bytes(value: int) -> str:
    units = ["B", "KiB", "MiB", "GiB", "TiB"]
    size = float(max(0, value))
    for unit in units:
        if size < 1024.0 or unit == units[-1]:
            if unit == "B":
                return f"{int(size)}{unit}"
            return f"{size:.1f}{unit}"
        size /= 1024.0
    return f"{int(value)}B"


@functools.lru_cache(maxsize=1)
def load_theme_palette() -> dict[str, str]:
    palette: dict[str, str] = {}
    try:
        for line in THEME_PALETTE_PATH.read_text(encoding="utf-8").splitlines():
            match = re.match(r'^\s*(base[0-9A-Fa-f]{2}):\s*"?(?P<hex>[0-9A-Fa-f]{6})"?', line)
            if match:
                palette[match.group(1)] = match.group("hex")
    except OSError:
        return {}
    return palette


def hex_to_rgb(hex_value: str) -> tuple[int, int, int]:
    return tuple(int(hex_value[index : index + 2], 16) for index in (0, 2, 4))


def nearest_xterm_color(hex_value: str) -> int:
    target = hex_to_rgb(hex_value)
    cube = [0, 95, 135, 175, 215, 255]
    best_index = curses.COLOR_GREEN
    best_distance = float("inf")

    for red_index, red in enumerate(cube):
        for green_index, green in enumerate(cube):
            for blue_index, blue in enumerate(cube):
                color_index = 16 + (36 * red_index) + (6 * green_index) + blue_index
                distance = (
                    (target[0] - red) ** 2
                    + (target[1] - green) ** 2
                    + (target[2] - blue) ** 2
                )
                if distance < best_distance:
                    best_distance = distance
                    best_index = color_index

    for gray_step in range(24):
        level = 8 + (gray_step * 10)
        color_index = 232 + gray_step
        distance = (
            (target[0] - level) ** 2
            + (target[1] - level) ** 2
            + (target[2] - level) ** 2
        )
        if distance < best_distance:
            best_distance = distance
            best_index = color_index

    return best_index


def theme_color_number(base_key: str, fallback: int) -> int:
    hex_value = load_theme_palette().get(base_key)
    if not hex_value:
        return fallback
    if getattr(curses, "COLORS", 0) >= 256:
        return nearest_xterm_color(hex_value)
    return fallback


def init_colors() -> dict[str, int]:
    colors = {
        "title": curses.A_BOLD,
        "highlight": curses.A_REVERSE,
        "muted": curses.A_DIM,
        "ok": curses.A_BOLD,
        "warn": curses.A_BOLD,
        "accent": curses.A_BOLD,
        "selected": curses.A_BOLD,
        "danger": curses.A_BOLD,
        "info": curses.A_BOLD,
        "soft": curses.A_DIM,
        "label": curses.A_BOLD,
        "path": curses.A_UNDERLINE,
        "tab_projects": curses.A_BOLD,
        "tab_recommended": curses.A_BOLD,
        "tab_sessions": curses.A_BOLD,
        "tab_archives": curses.A_BOLD,
        "status_keep": curses.A_BOLD,
        "status_rec": curses.A_BOLD,
        "status_pin": curses.A_BOLD,
        "status_archive": curses.A_BOLD,
        "status_delete": curses.A_BOLD,
        "status_restore": curses.A_BOLD,
    }
    if curses.has_colors():
        curses.start_color()
        curses.use_default_colors()
        success_green = theme_color_number("base0F", curses.COLOR_GREEN)
        curses.init_pair(1, curses.COLOR_CYAN, -1)
        curses.init_pair(2, curses.COLOR_BLACK, curses.COLOR_CYAN)
        curses.init_pair(3, curses.COLOR_BLUE, -1)
        curses.init_pair(4, success_green, -1)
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
                "soft": curses.color_pair(8),
                "label": curses.color_pair(1) | curses.A_BOLD,
                "path": curses.color_pair(3) | curses.A_UNDERLINE,
                "selected": curses.color_pair(7) | curses.A_BOLD,
                "tab_projects": curses.color_pair(1) | curses.A_BOLD,
                "tab_recommended": curses.color_pair(5) | curses.A_BOLD,
                "tab_sessions": curses.color_pair(7) | curses.A_BOLD,
                "tab_archives": curses.color_pair(4) | curses.A_BOLD,
                "status_keep": curses.color_pair(4) | curses.A_BOLD,
                "status_rec": curses.color_pair(6) | curses.A_BOLD,
                "status_pin": curses.color_pair(5) | curses.A_BOLD,
                "status_archive": curses.color_pair(1) | curses.A_BOLD,
                "status_delete": curses.color_pair(6) | curses.A_BOLD,
                "status_restore": curses.color_pair(4) | curses.A_BOLD,
            }
        )
    return colors


def tone_attr(colors: dict[str, int], tone: str, fallback: int = curses.A_NORMAL) -> int:
    return colors.get(tone, fallback)


def status_tone(status: str) -> str:
    return {
        "KEEP": "status_keep",
        "REC": "status_rec",
        "PIN": "status_pin",
        "PROJ": "warn",
        "SESS": "danger",
        "ART": "info",
        "ARCHIVE": "status_archive",
        "DELETE": "status_delete",
        "RESTORE": "status_restore",
    }.get(status, "soft")


def tab_tone(tab: str) -> str:
    return {
        TAB_PROJECTS: "tab_projects",
        TAB_RECOMMENDED: "tab_recommended",
        TAB_SESSIONS: "tab_sessions",
        TAB_ARCHIVES: "tab_archives",
    }[tab]


def message_tone(message: str) -> str:
    lowered = message.lower()
    if any(token in lowered for token in ("failed", "error", "refusing", "requires --force", "delete")):
        return "danger"
    if any(token in lowered for token in ("rescanned", "completed", "restored", "pinned", "unpinned", "loaded")):
        return "ok"
    if any(token in lowered for token in ("marked", "jumped", "config wizard", "continue editing")):
        return "info"
    return "soft"


def size_tone(size_bytes: int) -> str:
    if size_bytes >= 1024 * 1024 * 1024:
        return "danger"
    if size_bytes >= 128 * 1024 * 1024:
        return "warn"
    if size_bytes >= 10 * 1024 * 1024:
        return "accent"
    return "soft"


def age_tone(age_days: int) -> str:
    if age_days >= 90:
        return "danger"
    if age_days >= 30:
        return "warn"
    if age_days >= 7:
        return "accent"
    return "soft"


def preview_value_tone(label: str, value: str) -> str:
    if label in {"Status", "Recommended"}:
        lowered = value.lower()
        if "pinned" in lowered:
            return "status_pin"
        if "recommended" in lowered or lowered == "true":
            return "status_rec"
        if "active" in lowered or "kept" in lowered or lowered == "false":
            return "status_keep"
    if label == "Action":
        lowered = value.lower()
        if "delete" in lowered:
            return "status_delete"
        if "archive" in lowered:
            return "status_archive"
        if "restore" in lowered:
            return "status_restore"
    if label in {
        "Footprint",
        "Project dir",
        "External",
        "Reclaimable",
        "Bundle size",
        "JSONL",
        "Session dir",
        "Subagents",
        "Tool results",
        "Debug",
        "File history",
        "Session env",
        "Size",
        "Total",
    }:
        return "accent"
    if label == "Age":
        digits = "".join(character for character in value if character.isdigit())
        return age_tone(int(digits or "0"))
    if label in {"Workspace", "Source", "Archive dir"}:
        return "path"
    if label in {"Project", "Target", "Session", "Label", "Type", "Run ID", "Internal ID"}:
        return "accent"
    return "soft"


def legend_items(tab: str) -> list[tuple[str, str, str]]:
    if tab in {TAB_PROJECTS, TAB_SESSIONS}:
        return [
            ("KEEP", "status_keep", "kept by policy"),
            ("REC", "status_rec", "recommended cleanup"),
            ("PIN", "status_pin", "pinned project"),
        ]
    if tab == TAB_RECOMMENDED:
        return [
            ("PROJ", "warn", "whole project"),
            ("SESS", "danger", "session bundle"),
            ("ART", "info", "orphan artifact"),
        ]
    return [
        ("ARCHIVE", "status_archive", "archive run"),
        ("DELETE", "status_delete", "destructive run"),
        ("RESTORE", "status_restore", "undo action"),
    ]


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Visual interactive TUI for claude-cleaner.")
    parser.add_argument("--script-path", required=True)
    parser.add_argument("--inventory", required=True)
    parser.add_argument("--root", required=True)
    parser.add_argument("--cache-base", required=True)
    parser.add_argument("--state-file", required=True)
    parser.add_argument("--config", dest="config_file", default="")
    parser.add_argument("--no-config", action="store_true")
    parser.add_argument("--force", action="store_true")
    parser.add_argument("--rescan-after-actions", required=True, choices=["0", "1"])
    return parser.parse_args()


def load_json(path: str) -> dict[str, Any]:
    with open(path, "r", encoding="utf-8") as handle:
        data = json.load(handle)
    if not isinstance(data, dict):
        raise SystemExit(f"Expected JSON object in {path}")
    return data


def base_command(state: AppState) -> list[str]:
    command = [
        "bash",
        state.script_path,
        "--root",
        state.root,
        "--cache-base",
        state.cache_base,
        "--state-file",
        state.state_file,
    ]
    if state.use_config:
        command.extend(["--config", state.config_file])
    else:
        command.append("--no-config")
        if state.config_file:
            command.extend(["--config", state.config_file])
    if state.force:
        command.append("--force")
    return command


def run_cli(state: AppState, args: list[str], interactive: bool = False) -> subprocess.CompletedProcess[str]:
    command = base_command(state) + args
    if interactive:
        return subprocess.run(command, check=False, text=True)
    return subprocess.run(command, check=False, capture_output=True, text=True)


def rescan_inventory(state: AppState) -> None:
    result = run_cli(state, ["__scan-path"])
    if result.returncode != 0:
        state.message = (result.stderr or result.stdout or "Scan failed.").strip()
        return
    inventory_path = (result.stdout or "").strip().splitlines()[-1]
    if not inventory_path:
        state.message = "Scan failed to return a new inventory path."
        return
    state.inventory_path = inventory_path
    state.inventory = load_json(inventory_path)
    state.preview_cache.clear()
    state.marks = {tab: set() for tab in TABS}
    state.message = f"Rescanned Claude state: {state.inventory.get('run_id', '-')}"


def current_tab(state: AppState) -> str:
    return TABS[state.tab_index]


def reclaimable_bytes(inventory: dict[str, Any], project_id: str) -> int:
    total = 0
    for candidate in inventory.get("candidates", []):
        if candidate.get("recommended") and candidate.get("project_id") == project_id:
            total += int(candidate.get("size_bytes", 0))
    return total


def project_name_lookup(inventory: dict[str, Any]) -> dict[str, dict[str, Any]]:
    return {project["id"]: project for project in inventory.get("projects", [])}


def build_projects(state: AppState) -> list[dict[str, Any]]:
    inventory = state.inventory
    items = []
    for project in inventory.get("projects", []):
        reclaimable = reclaimable_bytes(inventory, project["id"])
        status = "PIN" if project.get("pinned") else ("REC" if reclaimable > 0 else "KEEP")
        items.append(
            {
                "key": project["id"],
                "title": project.get("name") or project["id"],
                "badge": status,
                "badge_tone": status_tone(status),
                "title_tone": status_tone(status),
                "size_text": human_bytes(int(project.get("footprint_bytes", 0))),
                "size_tone": size_tone(int(project.get("footprint_bytes", 0))),
                "secondary_text": f"rec {human_bytes(reclaimable)}",
                "secondary_tone": "warn" if reclaimable > 0 else "soft",
                "meta_text": project.get("workspace_group") or "-",
                "meta_tone": "muted",
                "sort": (
                    project.get("workspace_group") or "-",
                    -reclaimable,
                    -int(project.get("footprint_bytes", 0)),
                    project.get("name") or project["id"],
                ),
            }
        )
    items.sort(key=lambda item: item["sort"])
    return items


def build_recommended(state: AppState) -> list[dict[str, Any]]:
    inventory = state.inventory
    projects = project_name_lookup(inventory)
    items = []
    for candidate in inventory.get("candidates", []):
        if not candidate.get("recommended"):
            continue
        candidate_type = candidate.get("type", "item")
        if candidate_type == "project":
            project = projects.get(candidate.get("project_id", ""), {})
            label = project.get("name") or candidate.get("label") or candidate.get("project_id") or candidate.get("id")
            hint = project.get("workspace_group") or "-"
            badge = "PROJ"
        elif candidate_type == "session":
            project = projects.get(candidate.get("project_id", ""), {})
            session_id = candidate.get("session_id", "")[:8]
            label = f"{project.get('name') or candidate.get('project_id')} / {session_id}"
            hint = project.get("workspace_group") or "-"
            badge = "SESS"
        else:
            label = candidate.get("label") or candidate.get("id")
            paths = candidate.get("paths") or []
            hint = paths[0] if paths else "-"
            badge = "ART"
        items.append(
            {
                "key": candidate["id"],
                "title": label,
                "badge": badge,
                "badge_tone": status_tone(badge),
                "title_tone": status_tone(badge),
                "size_text": human_bytes(int(candidate.get("size_bytes", 0))),
                "size_tone": size_tone(int(candidate.get("size_bytes", 0))),
                "secondary_text": f"{candidate.get('age_days', 0)}d",
                "secondary_tone": age_tone(int(candidate.get("age_days", 0))),
                "meta_text": ellipsize(hint, 26),
                "meta_tone": "muted",
                "sort": (
                    0 if candidate_type == "project" else 1 if candidate_type == "session" else 2,
                    hint,
                    -int(candidate.get("size_bytes", 0)),
                    label,
                ),
            }
        )
    items.sort(key=lambda item: item["sort"])
    return items


def build_sessions(state: AppState) -> list[dict[str, Any]]:
    inventory = state.inventory
    projects = project_name_lookup(inventory)
    recommended_pairs = {
        (candidate.get("project_id"), candidate.get("session_id"))
        for candidate in inventory.get("candidates", [])
        if candidate.get("recommended") and candidate.get("type") == "session"
    }
    items = []
    for session in inventory.get("sessions", []):
        project = projects.get(session["project_id"], {})
        status = "PIN" if project.get("pinned") else ("REC" if (session["project_id"], session["id"]) in recommended_pairs else "KEEP")
        session_name = session.get("display_name") or session["id"][:8]
        items.append(
            {
                "key": f"{session['project_id']}/{session['id']}",
                "title": f"{project.get('name') or session['project_id']} / {session_name}",
                "badge": status,
                "badge_tone": status_tone(status),
                "title_tone": status_tone(status),
                "size_text": human_bytes(int(session.get("size_bytes", 0))),
                "size_tone": size_tone(int(session.get("size_bytes", 0))),
                "secondary_text": f"{session.get('age_days', 0)}d",
                "secondary_tone": age_tone(int(session.get("age_days", 0))),
                "meta_text": session.get("workspace_group") or project.get("workspace_group") or "-",
                "meta_tone": "muted",
                "sort": (
                    session.get("workspace_group") or project.get("workspace_group") or "-",
                    project.get("name") or session["project_id"],
                    -1 if (session["project_id"], session["id"]) in recommended_pairs else 0,
                    -int(session.get("last_used_epoch", 0)),
                ),
            }
        )
    items.sort(key=lambda item: item["sort"])
    return items


def load_archives(state: AppState) -> list[dict[str, Any]]:
    archive_root = Path(state.cache_base) / "archives"
    items: list[dict[str, Any]] = []
    if not archive_root.exists():
        return items
    for manifest in sorted(archive_root.glob("*/manifest.json"), reverse=True):
        try:
            data = load_json(str(manifest))
        except Exception:
            continue
        run_id = data.get("run_id") or manifest.parent.name
        items.append(
            {
                "key": run_id,
                "title": run_id,
                "badge": str(data.get("action", "-")).upper()[:7],
                "badge_tone": status_tone(str(data.get("action", "-")).upper()),
                "title_tone": "info",
                "size_text": human_bytes(int(data.get("total_bytes", 0))),
                "size_tone": size_tone(int(data.get("total_bytes", 0))),
                "secondary_text": str(data.get("selection_kind", "-")),
                "secondary_tone": "accent",
                "meta_text": str(data.get("created_at", "-")),
                "meta_tone": "muted",
                "sort": run_id,
            }
        )
    items.sort(key=lambda item: item["sort"], reverse=True)
    return items


def current_items(state: AppState) -> list[dict[str, Any]]:
    tab = current_tab(state)
    if tab == TAB_PROJECTS:
        return build_projects(state)
    if tab == TAB_RECOMMENDED:
        return build_recommended(state)
    if tab == TAB_SESSIONS:
        return build_sessions(state)
    return load_archives(state)


def current_cursor(state: AppState) -> int:
    return state.cursor_by_tab[current_tab(state)]


def set_cursor(state: AppState, value: int) -> None:
    items = current_items(state)
    if not items:
        state.cursor_by_tab[current_tab(state)] = 0
        return
    state.cursor_by_tab[current_tab(state)] = max(0, min(value, len(items) - 1))


def current_item(state: AppState) -> dict[str, Any] | None:
    items = current_items(state)
    if not items:
        return None
    set_cursor(state, current_cursor(state))
    return items[current_cursor(state)]


def selected_keys(state: AppState) -> list[str]:
    tab = current_tab(state)
    if state.marks[tab]:
        return list(state.marks[tab])
    item = current_item(state)
    return [item["key"]] if item else []


def toggle_mark(state: AppState) -> None:
    item = current_item(state)
    if item is None:
        state.message = "Nothing to mark in this view."
        return
    marks = state.marks[current_tab(state)]
    if item["key"] in marks:
        marks.remove(item["key"])
        state.message = f"Unmarked {item['title']}."
    else:
        marks.add(item["key"])
        state.message = f"Marked {item['title']}."


def preview_command_for_item(state: AppState, item: dict[str, Any] | None) -> list[str] | None:
    if item is None:
        return None
    tab = current_tab(state)
    if tab == TAB_PROJECTS:
        return ["__project-preview", "--inventory", state.inventory_path, "--project-id", item["key"]]
    if tab == TAB_RECOMMENDED:
        return ["__candidate-preview", "--inventory", state.inventory_path, "--candidate-id", item["key"]]
    if tab == TAB_SESSIONS:
        return ["__session-preview", "--inventory", state.inventory_path, "--pair", item["key"]]
    if tab == TAB_ARCHIVES:
        return ["__archive-preview", "--run-id", item["key"]]
    return None


def current_preview(state: AppState) -> str:
    item = current_item(state)
    if item is None:
        stats = state.inventory.get("stats", {})
        return (
            "No items in this view.\n\n"
            f"Projects: {stats.get('projects', 0)}\n"
            f"Sessions: {stats.get('sessions', 0)}\n"
            f"Recommended: {stats.get('recommended_candidates', 0)}\n"
            f"Recoverable: {human_bytes(int(stats.get('recommended_bytes', 0)))}"
        )

    cache_key = (state.inventory_path, current_tab(state), item["key"])
    if cache_key in state.preview_cache:
        return state.preview_cache[cache_key]

    command = preview_command_for_item(state, item)
    if command is None:
        return ""
    result = run_cli(state, command)
    preview = (result.stdout or result.stderr or "").strip()
    if not preview:
        preview = "No preview available."
    state.preview_cache[cache_key] = preview
    return preview


def run_action(state: AppState, args: list[str], success_message: str) -> None:
    result = run_cli(state, args)
    output = (result.stderr or result.stdout or "").strip()
    if result.returncode != 0:
        state.message = output or "Action failed."
        return
    state.message = success_message if not output else output.splitlines()[-1]
    state.preview_cache.clear()
    if state.rescan_after_actions:
        rescan_inventory(state)


def archive_or_delete(state: AppState, action: str) -> None:
    if action == "delete" and not state.force:
        state.message = "Delete actions require --force."
        return
    keys = selected_keys(state)
    if not keys:
        state.message = "Nothing selected."
        return

    tab = current_tab(state)
    if tab == TAB_PROJECTS:
        run_action(state, ["__project-action", "--inventory", state.inventory_path, "--action", action, *keys], f"Completed {action} for {len(keys)} project(s).")
    elif tab == TAB_RECOMMENDED:
        run_action(state, ["__candidate-action", "--inventory", state.inventory_path, "--action", action, *keys], f"Completed {action} for {len(keys)} candidate(s).")
    elif tab == TAB_SESSIONS:
        run_action(state, ["__session-action", "--inventory", state.inventory_path, "--action", action, *keys], f"Completed {action} for {len(keys)} session bundle(s).")
    else:
        state.message = "Archive/Delete is not available in the Archives view."


def toggle_pin(state: AppState) -> None:
    if current_tab(state) != TAB_PROJECTS:
        state.message = "Pin/Unpin is only available in the Projects view."
        return
    keys = selected_keys(state)
    if not keys:
        state.message = "Nothing selected."
        return
    projects = project_name_lookup(state.inventory)
    all_pinned = all(bool(projects.get(key, {}).get("pinned")) for key in keys)
    command = ["unpin" if all_pinned else "pin", *keys]
    run_action(state, command, f"{'Unpinned' if all_pinned else 'Pinned'} {len(keys)} project(s).")


def restore_archives(state: AppState) -> None:
    if current_tab(state) != TAB_ARCHIVES:
        state.message = "Restore is only available in the Archives view."
        return
    keys = selected_keys(state)
    if not keys:
        state.message = "Nothing selected."
        return
    for run_id in keys:
        result = run_cli(state, ["undo", run_id])
        output = (result.stderr or result.stdout or "").strip()
        if result.returncode != 0:
            state.message = output or f"Undo failed for {run_id}."
            return
    state.message = f"Restored {len(keys)} archive run(s)."
    state.preview_cache.clear()
    if state.rescan_after_actions:
        rescan_inventory(state)


def prompt_confirm(stdscr: curses.window, title: str, message: str, options: dict[int, str]) -> str:
    height, width = stdscr.getmaxyx()
    wrapped = []
    words = message.split()
    current = ""
    max_width = min(width - 10, 66)
    for word in words:
        candidate = f"{current} {word}".strip()
        if len(candidate) > max_width and current:
            wrapped.append(current)
            current = word
        else:
            current = candidate
    if current:
        wrapped.append(current)
    box_height = max(8, len(wrapped) + 5)
    box_width = min(max(54, max((len(line) for line in wrapped), default=0) + 6), width - 4)
    start_y = max(0, (height - box_height) // 2)
    start_x = max(0, (width - box_width) // 2)
    window = curses.newwin(box_height, box_width, start_y, start_x)
    window.keypad(True)
    colors = init_colors()

    while True:
        window.erase()
        draw_box(window, 0, 0, box_height, box_width, title, colors["title"])
        for index, line in enumerate(wrapped):
            safe_addstr(window, 2 + index, 2, line, colors["soft"])
        safe_addstr(window, box_height - 2, 2, " | ".join(options.values()), colors["warn"])
        window.refresh()
        key = window.getch()
        if 0 <= key <= 255:
            lowered = ord(chr(key).lower())
            if lowered in options:
                return chr(lowered)
        if key == 27 and ord("c") in options:
            return "c"


def prompt_edit_string(stdscr: curses.window, title: str, prompt: str, initial: str) -> str | None:
    curses.curs_set(1)
    height, width = stdscr.getmaxyx()
    box_height = 9
    box_width = min(max(68, len(initial) + 12), max(72, width - 4))
    start_y = max(0, (height - box_height) // 2)
    start_x = max(0, (width - box_width) // 2)
    window = curses.newwin(box_height, box_width, start_y, start_x)
    window.keypad(True)
    colors = init_colors()
    text = initial
    cursor = len(text)

    while True:
        window.erase()
        draw_box(window, 0, 0, box_height, box_width, title, colors["title"])
        safe_addstr(window, 1, 2, ellipsize(prompt, box_width - 4), colors["soft"])
        safe_addstr(window, box_height - 2, 2, "Enter confirm | Esc cancel | Ctrl-U clear", colors["muted"])
        safe_addstr(window, 4, 2, ellipsize(text, box_width - 4), colors["info"])
        window.move(4, min(box_width - 3, 2 + cursor))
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


def launch_config_wizard(stdscr: curses.window, state: AppState) -> None:
    if not state.config_file:
        state.message = "No config file path is available for the config wizard."
        return
    curses.def_prog_mode()
    curses.endwin()
    result = run_cli(state, ["config", "wizard"], interactive=True)
    curses.reset_prog_mode()
    curses.curs_set(0)
    stdscr.clear()
    stdscr.refresh()
    if result.returncode == 0:
        state.message = "Config wizard completed."
    else:
        state.message = "Config wizard exited without saving."
    state.preview_cache.clear()


def filter_current_view(stdscr: curses.window, state: AppState) -> None:
    current = current_item(state)
    initial = current["title"] if current else ""
    query = prompt_edit_string(stdscr, "Quick Jump", "Type part of a title to jump to the first match.", initial[:24])
    if query is None:
        state.message = "Quick jump cancelled."
        return
    needle = query.lower().strip()
    if not needle:
        state.message = "Quick jump cleared."
        return
    items = current_items(state)
    for index, item in enumerate(items):
        if needle in item["title"].lower():
            state.cursor_by_tab[current_tab(state)] = index
            state.message = f"Jumped to {item['title']}."
            return
    state.message = f"No match for '{needle}'."


def draw_tabs(stdscr: curses.window, state: AppState, top: int, width: int, colors: dict[str, int]) -> None:
    x = 2
    for index, tab in enumerate(TABS):
        label = f" {tab} "
        attr = colors["highlight"] if index == state.tab_index else tone_attr(colors, tab_tone(tab), colors["muted"])
        safe_addstr(stdscr, top, x, label, attr)
        x += len(label) + 1
    safe_addstr(stdscr, top, max(2, width - 28), f"Inventory: {state.inventory.get('run_id', '-')}", colors["muted"])


def draw_legend(stdscr: curses.window, state: AppState, y: int, width: int, colors: dict[str, int]) -> None:
    x = 2
    safe_addstr(stdscr, y, x, "Legend ", colors["label"])
    x += 7
    for tag, tone, description in legend_items(current_tab(state)):
        badge = f"[{tag}]"
        safe_addstr(stdscr, y, x, badge, tone_attr(colors, tone, colors["soft"]))
        x += len(badge)
        segment = f" {description}  "
        safe_addstr(stdscr, y, x, ellipsize(segment, max(0, width - x - 2)), colors["muted"])
        x += len(segment)
        if x >= width - 4:
            break


def draw_list(stdscr: curses.window, state: AppState, top: int, left: int, height: int, width: int, colors: dict[str, int]) -> None:
    title = f"{current_tab(state)} ({len(current_items(state))})"
    draw_box(stdscr, top, left, height, width, title, colors["title"])
    items = current_items(state)
    set_cursor(state, current_cursor(state))
    cursor = current_cursor(state)
    visible_height = max(1, height - 2)
    start = 0
    if cursor >= visible_height:
        start = cursor - visible_height + 1
    for offset, item in enumerate(items[start : start + visible_height]):
        index = start + offset
        is_marked = item["key"] in state.marks[current_tab(state)]
        is_selected = index == cursor
        row_y = top + 1 + offset

        pointer = ">" if is_selected else " "
        marker = "*" if is_marked else " "
        safe_addstr(stdscr, row_y, left + 1, pointer, colors["selected"] if is_selected else colors["muted"])
        safe_addstr(stdscr, row_y, left + 2, marker, colors["accent"] if is_marked else colors["muted"])

        badge = f"[{item['badge']}]"
        title_width = max(10, width // 2 - 10)
        title_text = ellipsize(item["title"], title_width)
        title_attr = tone_attr(colors, item.get("title_tone", "soft"), curses.A_NORMAL)
        if is_selected:
            title_attr |= curses.A_BOLD | curses.A_UNDERLINE

        safe_addstr(stdscr, row_y, left + 4, badge, tone_attr(colors, item.get("badge_tone", "soft"), curses.A_BOLD))
        safe_addstr(stdscr, row_y, left + 10, title_text, title_attr)

        summary_x = left + min(width // 2, width - 30)
        safe_addstr(stdscr, row_y, summary_x, item["size_text"].rjust(9), tone_attr(colors, item.get("size_tone", "soft"), colors["soft"]))
        safe_addstr(stdscr, row_y, summary_x + 10, ellipsize(item["secondary_text"], 12), tone_attr(colors, item.get("secondary_tone", "soft"), colors["soft"]))
        safe_addstr(stdscr, row_y, summary_x + 23, ellipsize(item["meta_text"], max(6, width - (summary_x + 24) - left)), tone_attr(colors, item.get("meta_tone", "muted"), colors["muted"]))


def draw_preview(stdscr: curses.window, state: AppState, top: int, left: int, height: int, width: int, colors: dict[str, int]) -> None:
    draw_box(stdscr, top, left, height, width, "Details", colors["title"])
    preview_lines = current_preview(state).splitlines() or ["No details available."]
    section_headers = {"Memory Files:", "Top Sessions:", "Recommended Candidates:", "Breakdown:", "Paths:", "Restores:"}
    value_headers = {"Run ID:", "Project:", "Session:", "Target:", "Type:", "Label:", "Status:", "Action:", "Workspace:", "Source:", "Age:", "Size:", "Total:", "Footprint:", "Project dir:", "External:", "Reclaimable:", "Bundle size:", "Archive dir:", "Internal ID:"}
    for index, line in enumerate(preview_lines[: max(1, height - 2)]):
        row_y = top + 1 + index
        stripped = line.strip()
        if not stripped:
            continue
        if stripped in section_headers:
            safe_addstr(stdscr, row_y, left + 1, ellipsize(stripped, width - 3), colors["title"])
            continue
        if ":" in line and any(stripped.startswith(header[:-1]) for header in value_headers):
            label, value = line.split(":", 1)
            label_text = f"{label.strip()}:"
            value_text = value.strip()
            safe_addstr(stdscr, row_y, left + 1, label_text, colors["label"])
            safe_addstr(stdscr, row_y, left + 1 + len(label_text) + 1, ellipsize(value_text, width - len(label_text) - 4), tone_attr(colors, preview_value_tone(label.strip(), value_text), colors["soft"]))
            continue
        attr = colors["path"] if stripped.startswith("/") or stripped.startswith("~") else colors["soft"]
        safe_addstr(stdscr, row_y, left + 1, ellipsize(line, width - 3), attr)


def draw_footer(stdscr: curses.window, state: AppState, top: int, width: int, colors: dict[str, int]) -> None:
    draw_box(stdscr, top, 0, 5, width, "Actions", colors["title"])
    controls = "Arrows move | Space mark | a archive | x delete | p pin | u restore | r rescan | g config | / jump | q quit"
    safe_addstr(stdscr, top + 1, 2, ellipsize(controls, width - 4), colors["muted"])
    draw_legend(stdscr, state, top + 2, width, colors)
    safe_addstr(stdscr, top + 3, 2, ellipsize(state.message, width - 4), tone_attr(colors, message_tone(state.message), colors["soft"]))


def draw_inventory_stats(stdscr: curses.window, top: int, width: int, stats: dict[str, Any], colors: dict[str, int]) -> None:
    x = 2
    metrics = [
        ("Projects", str(stats.get("projects", 0)), "info"),
        ("Sessions", str(stats.get("sessions", 0)), "accent"),
        ("Recommended", str(stats.get("recommended_candidates", 0)), "warn" if int(stats.get("recommended_candidates", 0) or 0) > 0 else "soft"),
        ("Recoverable", human_bytes(int(stats.get("recommended_bytes", 0))), "danger" if int(stats.get("recommended_bytes", 0) or 0) > 0 else "soft"),
    ]
    for label, value, tone in metrics:
        segment = f"{label} "
        safe_addstr(stdscr, top, x, segment, colors["muted"])
        x += len(segment)
        value_text = f"{value}  "
        safe_addstr(stdscr, top, x, value_text, tone_attr(colors, tone, colors["soft"]))
        x += len(value_text)


def render(stdscr: curses.window, state: AppState, colors: dict[str, int]) -> None:
    stdscr.erase()
    height, width = stdscr.getmaxyx()
    if width < MIN_WIDTH or height < MIN_HEIGHT:
        safe_addstr(stdscr, 1, 2, f"Terminal too small for the interactive TUI. Need at least {MIN_WIDTH}x{MIN_HEIGHT}.", colors["accent"])
        safe_addstr(stdscr, 3, 2, "Use a larger terminal or run `interactive --legacy`.", colors["muted"])
        safe_addstr(stdscr, 5, 2, "Press q to exit.", colors["muted"])
        stdscr.refresh()
        return

    header_height = 4
    footer_height = 5
    body_height = height - header_height - footer_height
    list_width = max(34, width // 2)

    draw_box(stdscr, 0, 0, header_height, width, "Claude Cleaner Interactive TUI", colors["title"])
    safe_addstr(stdscr, 1, 2, "Root ", colors["muted"])
    safe_addstr(stdscr, 1, 7, ellipsize(str(state.inventory.get("root", state.root)), width - 10), colors["path"])
    stats = state.inventory.get("stats", {})
    draw_inventory_stats(stdscr, 2, width, stats, colors)
    draw_tabs(stdscr, state, 3, width, colors)

    draw_list(stdscr, state, header_height, 0, body_height, list_width, colors)
    draw_preview(stdscr, state, header_height, list_width, body_height, width - list_width, colors)
    draw_footer(stdscr, state, height - footer_height, width, colors)
    stdscr.refresh()


def run_app(stdscr: curses.window, state: AppState) -> int:
    curses.curs_set(0)
    stdscr.keypad(True)
    colors = init_colors()

    while True:
        render(stdscr, state, colors)
        key = stdscr.getch()
        height, width = stdscr.getmaxyx()
        if width < MIN_WIDTH or height < MIN_HEIGHT:
            if key in {ord("q"), ord("Q"), 27}:
                return 0
            continue

        items = current_items(state)
        if key in {ord("q"), ord("Q"), 27}:
            if any(state.marks.values()):
                response = prompt_confirm(stdscr, "Quit", "Discard current marked selections and exit the interactive TUI?", {
                    ord("q"): "q quit",
                    ord("c"): "c continue",
                })
                if response == "q":
                    return 0
                state.message = "Continue editing."
            else:
                return 0
        elif key in {curses.KEY_LEFT, ord("h"), ord("H")}:
            state.tab_index = max(0, state.tab_index - 1)
        elif key in {curses.KEY_RIGHT, ord("l"), ord("L"), 9}:
            state.tab_index = min(len(TABS) - 1, state.tab_index + 1)
        elif key in {curses.KEY_UP, ord("k"), ord("K")}:
            set_cursor(state, current_cursor(state) - 1)
        elif key in {curses.KEY_DOWN, ord("j"), ord("J")}:
            set_cursor(state, current_cursor(state) + 1)
        elif key == ord(" "):
            toggle_mark(state)
        elif key in {ord("a"), ord("A")}:
            archive_or_delete(state, "archive")
        elif key in {ord("x"), ord("X")}:
            archive_or_delete(state, "delete")
        elif key in {ord("p"), ord("P")}:
            toggle_pin(state)
        elif key in {ord("u"), ord("U")}:
            restore_archives(state)
        elif key in {ord("r"), ord("R")}:
            rescan_inventory(state)
        elif key in {ord("g"), ord("G")}:
            launch_config_wizard(stdscr, state)
        elif key == ord("/"):
            filter_current_view(stdscr, state)
        elif key == curses.KEY_RESIZE:
            continue
        elif key in KEY_ENTER and items:
            toggle_mark(state)
        else:
            state.message = "Use arrows, space, a/x/u/p/r/g, or q."

    return 0


def main() -> int:
    args = parse_args()
    inventory = load_json(args.inventory)
    state = AppState(
        script_path=args.script_path,
        inventory_path=args.inventory,
        root=args.root,
        cache_base=args.cache_base,
        state_file=args.state_file,
        config_file=args.config_file,
        use_config=not args.no_config,
        force=args.force,
        rescan_after_actions=args.rescan_after_actions == "1",
        inventory=inventory,
        message=f"Loaded inventory {inventory.get('run_id', '-')}. Press g for config wizard or r to rescan.",
    )
    return int(curses.wrapper(lambda stdscr: run_app(stdscr, state)))


if __name__ == "__main__":
    raise SystemExit(main())
