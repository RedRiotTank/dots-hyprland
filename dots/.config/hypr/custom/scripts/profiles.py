#!/usr/bin/env python3
"""Manage illogical-impulse desktop profiles.

Profiles are stored in ~/.config/illogical-impulse/profiles.json. Each profile
has its own wallpaper folder, wallpaper, sticker layout, terminal style,
floating-image setting, weeb policy and sidebar tab visibility.

All user media (wallpapers, stickers, Vesktop/Spotifast backgrounds and
notification art) lives inside the profile folder:

    ~/.local/share/redOpinion_IlogicalImpulse/<profile-id>/
        wallpapers/
        stickers/
        vesktop/
        spotifast/
        notifications/

Older releases stored those files in ~/Pictures. They are migrated once when
the profile file is loaded for the first time after the update.
"""

from __future__ import annotations

import base64
import configparser
import filecmp
import hashlib
import hmac
import json
import mimetypes
import os
import re
import secrets
import shlex
import shutil
import subprocess
import sys
import tempfile
import urllib.parse
from pathlib import Path

HOME = Path.home()
CONFIG_DIR = HOME / ".config" / "illogical-impulse"
PROFILES_FILE = CONFIG_DIR / "profiles.json"
SHELL_CONFIG = CONFIG_DIR / "config.json"
STATE_DIR = Path(os.environ.get("XDG_STATE_HOME", HOME / ".local" / "state")) / "illogical-impulse"
STATES_FILE = Path(os.environ.get("XDG_STATE_HOME", HOME / ".local" / "state")) / "quickshell" / "states.json"
WAYPAPER_CONFIG = HOME / ".config" / "waypaper" / "config.ini"
SWITCHWALL = HOME / ".config" / "quickshell" / "ii" / "scripts" / "colors" / "switchwall.sh"
FALLBACK_WALLPAPER = HOME / ".config" / "quickshell" / "ii" / "assets" / "images" / "default_wallpaper.png"

# Per-profile resources. Keep the folder name stable: users back it up and the
# README documents it. XDG_DATA_HOME is respected for non-standard setups.
DATA_HOME = Path(os.environ.get("XDG_DATA_HOME", HOME / ".local" / "share"))
PROFILE_ROOT = DATA_HOME / "redOpinion_IlogicalImpulse"
RESOURCE_VERSION = 2

# Legacy locations, only used for the one-time migration.
LEGACY_WALLPAPER_DIR = HOME / "Pictures" / "Wallpapers"
LEGACY_VESKTOP_DIR = HOME / "Pictures" / "vesktop"
LEGACY_SPOTIFAST_DIR = HOME / "Pictures" / "spotifast"
LEGACY_NOTIFICATION_ART_DIR = HOME / "Pictures" / "notifications"
LEGACY_STICKERS_DIR = HOME / "Pictures" / "stickers"

VESKTOP_APP_DIR = HOME / ".config" / "vesktop"
VESKTOP_SETTINGS_DIR = VESKTOP_APP_DIR / "settings"
VESKTOP_QUICK_CSS = VESKTOP_SETTINGS_DIR / "quickCss.css"
VESKTOP_SETTINGS_FILE = VESKTOP_SETTINGS_DIR / "settings.json"
VESKTOP_THEMES_DIR = VESKTOP_APP_DIR / "themes"
VESKTOP_THEME_LINK = VESKTOP_THEMES_DIR / "ii-vesktop-backgrounds"
VESKTOP_BLOCK_START = "/* >>> illogical-impulse vesktop background >>> */"
VESKTOP_BLOCK_END = "/* <<< illogical-impulse vesktop background <<< */"
SPOTIFAST_APP_DIR = HOME / ".config" / "spotifast"
SPOTIFAST_BACKGROUND_FILE = SPOTIFAST_APP_DIR / "background-image"
BROWSER_WRAPPER = HOME / ".config" / "hypr" / "custom" / "scripts" / "browser-mode.sh"
VESKTOP_WRAPPER = HOME / ".config" / "hypr" / "custom" / "scripts" / "vesktop-mode.sh"
USER_APPLICATIONS_DIR = HOME / ".local" / "share" / "applications"
SYSTEM_APPLICATION_DIRS = (
    Path("/usr/share/applications"),
    Path("/usr/local/share/applications"),
    Path("/var/lib/flatpak/exports/share/applications"),
)
# (desktop file, isolation id, display name). The isolation id must match the
# slug used by browser-mode.sh so the per-browser target selection works.
BROWSER_DESKTOPS = (
    ("zen.desktop", "zen", "Zen Browser"),
    ("firefox.desktop", "firefox", "Firefox"),
    ("librewolf.desktop", "librewolf", "LibreWolf"),
    ("google-chrome.desktop", "chrome", "Google Chrome"),
    ("chromium.desktop", "chromium", "Chromium"),
    ("brave-browser.desktop", "brave", "Brave"),
    ("microsoft-edge.desktop", "edge", "Microsoft Edge"),
    ("opera.desktop", "opera", "Opera"),
    ("vivaldi-stable.desktop", "vivaldi", "Vivaldi"),
    ("floorp.desktop", "floorp", "Floorp"),
    ("waterfox.desktop", "waterfox", "Waterfox"),
)
BROWSER_DESKTOP_FILES = tuple(item[0] for item in BROWSER_DESKTOPS)
VESKTOP_DESKTOP_FILES = ("vesktop.desktop", "vesktop-bin.desktop", "discord.desktop")
APP_DESKTOP_MARKER = "# Managed by illogical-impulse desktop modes (isolated app sessions)."
LEGACY_BROWSER_DESKTOP_MARKER = "# Managed by illogical-impulse desktop modes (isolated browser sessions)."
DEFAULT_ISOLATED_TARGETS = ["browsers", "vesktop"]

TAB_KEYS = ("ai", "translator", "anime", "social", "lyrics")
DEFAULT_TABS = {key: True for key in TAB_KEYS}
IMAGE_EXTENSIONS = {".jpg", ".jpeg", ".png", ".webp", ".avif", ".bmp", ".gif"}
STICKER_SLOT_KEYS = tuple(f"floatingImage{index}" for index in range(1, 13))
PASSWORD_SCHEME = "pbkdf2_sha256"
PASSWORD_ITERATIONS = 200_000


def load_json(path: Path, fallback):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except Exception:
        return fallback


def save_json(path: Path, data) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent, delete=False) as handle:
        json.dump(data, handle, ensure_ascii=False, indent=2)
        temporary = handle.name
    os.replace(temporary, path)


def profile_paths(profile_id: str) -> dict[str, Path]:
    """Return the canonical resource folders for a profile."""
    base = PROFILE_ROOT / profile_id
    return {
        "profile": base,
        "wallpapers": base / "wallpapers",
        "stickers": base / "stickers",
        "vesktop": base / "vesktop",
        "spotifast": base / "spotifast",
        "notifications": base / "notifications",
    }


def ensure_profile_dirs(profile_id: str) -> dict[str, Path]:
    paths = profile_paths(profile_id)
    for key, folder in paths.items():
        if key != "profile":
            folder.mkdir(parents=True, exist_ok=True)
    return paths


def image_files(folder: Path) -> list[Path]:
    """Return the image files contained in a folder, sorted."""
    try:
        return sorted(
            entry for entry in folder.iterdir()
            if entry.is_file() and entry.suffix.lower() in IMAGE_EXTENSIONS
        )
    except OSError:
        return []


def same_file_content(left: Path, right: Path) -> bool:
    """Return True when both paths contain the same data."""
    try:
        if left.stat().st_size != right.stat().st_size:
            return False
        return filecmp.cmp(left, right, shallow=False)
    except OSError:
        return False


def import_image(source: Path, folder: Path, move: bool = False) -> Path:
    """Put an image inside ``folder`` without losing existing files.

    If the source is already inside the folder it is returned untouched.
    Identical files reuse the existing target; different files with the same
    name get a numeric suffix. ``move`` is used by the one-time migration so
    the old ~/Pictures folders are actually emptied.
    """
    source = source.expanduser()
    try:
        candidate = source.resolve()
    except OSError:
        candidate = source

    folder.mkdir(parents=True, exist_ok=True)
    try:
        folder_resolved = folder.resolve()
    except OSError:
        folder_resolved = folder

    # A migrated file may already be in place even when the path stored in
    # profiles.json or states.json still points to ~/Pictures.
    if not candidate.is_file():
        fallback = folder / source.name
        if fallback.is_file():
            return fallback
        return candidate

    try:
        if candidate.parent == folder_resolved or folder_resolved in candidate.parents:
            return candidate
    except OSError:
        pass

    target = folder / candidate.name
    index = 2
    while target.exists() and not same_file_content(candidate, target):
        target = folder / f"{candidate.stem}-{index}{candidate.suffix}"
        index += 1

    try:
        if not target.exists():
            if move:
                shutil.move(str(candidate), str(target))
            else:
                shutil.copy2(candidate, target)
        elif move:
            # The same file is already in the destination; remove the source
            # so the legacy folder can disappear cleanly.
            candidate.unlink()
    except OSError:
        return candidate
    return target


def copy_single_image(source: Path, folder: Path) -> Path:
    """Replace the one managed image of a folder with ``source``."""
    folder.mkdir(parents=True, exist_ok=True)
    suffix = source.suffix.lower()
    if suffix not in IMAGE_EXTENSIONS:
        suffix = ".png"
    target = folder / f"background{suffix}"
    try:
        if source.resolve() != target.resolve():
            shutil.copy2(source, target)
    except OSError:
        return source
    try:
        for entry in folder.iterdir():
            if entry.is_file() and entry != target and entry.suffix.lower() in IMAGE_EXTENSIONS:
                entry.unlink()
    except OSError:
        pass
    return target


def migrate_directory(source: Path, target: Path) -> None:
    """Move every item from ``source`` into ``target`` (recursive merge)."""
    if not source.is_dir():
        return
    try:
        if source.resolve() == target.resolve():
            return
    except OSError:
        pass
    target.mkdir(parents=True, exist_ok=True)
    try:
        entries = list(source.iterdir())
    except OSError:
        return
    for entry in entries:
        try:
            if entry.is_dir():
                child_target = target / entry.name
                if child_target.exists() and child_target.is_dir():
                    migrate_directory(entry, child_target)
                elif not child_target.exists():
                    shutil.move(str(entry), str(child_target))
            elif entry.is_file():
                import_image(entry, target, move=True)
        except OSError:
            continue
    try:
        source.rmdir()
    except OSError:
        pass


def migrate_named_profile_media(profile_id: str, profile_name: str, legacy_root: Path, target: Path) -> None:
    """Move ``<profile>.*`` files and ``<profile>/`` folders from a legacy dir.

    Profile names are checked too: an old profile called "miku" may have kept
    its id as ``new-mode-2`` while its stickers lived in ``stickers/miku``.
    """
    names = {profile_id, profile_name, slugify(profile_name or profile_id)}
    for name in names:
        if not name:
            continue
        try:
            for entry in legacy_root.glob(f"{name}.*"):
                if entry.is_file():
                    import_image(entry, target, move=True)
        except OSError:
            pass
        migrate_directory(legacy_root / name, target)


def migrate_resources(data: dict) -> None:
    """Move resources from the old ~/Pictures layout into profile folders."""
    profiles = data.get("profiles", {})
    if not isinstance(profiles, dict):
        return

    for profile_id, profile in profiles.items():
        if not isinstance(profile, dict):
            continue
        paths = ensure_profile_dirs(profile_id)
        profile_name = str(profile.get("name") or profile_id)

        # Wallpaper: move the selected image before the whole folder so the
        # exact wallpaper is preserved instead of relying on sort order.
        old_wallpaper = str(profile.get("wallpaper") or "")
        if old_wallpaper:
            wallpaper_path = Path(old_wallpaper).expanduser()
            if wallpaper_path.is_file():
                profile["wallpaper"] = str(import_image(wallpaper_path, paths["wallpapers"], move=True))
            else:
                fallback = paths["wallpapers"] / wallpaper_path.name
                if fallback.is_file():
                    profile["wallpaper"] = str(fallback)

        old_folder = str(profile.get("wallpaperFolder") or "")
        if old_folder:
            migrate_directory(Path(old_folder).expanduser(), paths["wallpapers"])
        profile["wallpaperFolder"] = str(paths["wallpapers"])

        for key, legacy_root in (
            ("vesktop", LEGACY_VESKTOP_DIR),
            ("spotifast", LEGACY_SPOTIFAST_DIR),
            ("notifications", LEGACY_NOTIFICATION_ART_DIR),
            ("stickers", LEGACY_STICKERS_DIR),
        ):
            current = str(profile.get(f"{key}Background") or "") if key != "notifications" else str(profile.get("notificationImage") or "")
            if current:
                current_path = Path(current).expanduser()
                if current_path.is_file():
                    import_image(current_path, paths[key], move=True)
            migrate_named_profile_media(profile_id, profile_name, legacy_root, paths[key])

        # normalize_profile() discovers the moved files again.
        profile["vesktopBackground"] = ""
        profile["spotifastBackground"] = ""
        profile["notificationImage"] = ""


def resolve_media(folder: Path, current: str, import_external: bool = False) -> str:
    """Return an image inside ``folder``, repairing stale paths when possible."""
    folder = folder.expanduser()
    if current:
        candidate = Path(current).expanduser()
        try:
            resolved = candidate.resolve()
            if resolved.is_file():
                try:
                    folder_resolved = folder.resolve()
                    if resolved.parent == folder_resolved or folder_resolved in resolved.parents:
                        return str(resolved)
                    if import_external:
                        return str(import_image(resolved, folder))
                except OSError:
                    pass
        except OSError:
            pass
        fallback = folder / candidate.name
        if fallback.is_file():
            return str(fallback)

    files = image_files(folder)
    return str(files[0]) if files else ""


def resolve_wallpaper(folder: str, wallpaper: str) -> str:
    """Keep the configured wallpaper if it still exists, otherwise fall back
    to the first image in the profile folder. This prevents a deleted image
    (or a stale profile entry) from leaving the desktop without a wallpaper."""
    result = resolve_media(Path(folder).expanduser(), wallpaper, import_external=True)
    if result:
        return result
    if FALLBACK_WALLPAPER.is_file():
        return str(FALLBACK_WALLPAPER)
    return ""


def resolve_vesktop_background(profile_id: str, current: str) -> str:
    return resolve_media(profile_paths(profile_id)["vesktop"], current)


def ensure_vesktop_theme_link_at(themes_dir: Path, link: Path) -> bool:
    """Expose the profile root to Vencord's vencord:// theme protocol."""
    try:
        themes_dir.mkdir(parents=True, exist_ok=True)
        target = PROFILE_ROOT.resolve()
        PROFILE_ROOT.mkdir(parents=True, exist_ok=True)
        if link.is_symlink():
            if link.resolve() == target:
                return True
            link.unlink()
        elif link.exists():
            return False
        link.symlink_to(target, target_is_directory=True)
        return True
    except OSError:
        return False


def ensure_vesktop_theme_link() -> bool:
    return ensure_vesktop_theme_link_at(VESKTOP_THEMES_DIR, VESKTOP_THEME_LINK)


def vesktop_image_url(image: str, themes_dir: Path | None = None, theme_link: Path | None = None) -> str:
    """Build a URL that Vencord can load from its theme protocol.

    Electron blocks plain file:// images from the Discord origin. Vencord
    serves files under <app-dir>/themes through vencord://, so the profile
    root is exposed with a symlink. Data URLs are a fallback for filesystems
    where symlinks are unavailable.
    """
    path = Path(image)
    try:
        relative = path.resolve().relative_to(PROFILE_ROOT.resolve()).as_posix()
    except (OSError, ValueError):
        relative = path.name

    linked = (
        ensure_vesktop_theme_link_at(themes_dir, theme_link)
        if themes_dir is not None and theme_link is not None
        else ensure_vesktop_theme_link()
    )
    if linked:
        return "vencord:///themes/ii-vesktop-backgrounds/" + urllib.parse.quote(relative)

    mime = mimetypes.guess_type(path.name)[0] or "image/png"
    encoded = base64.b64encode(path.read_bytes()).decode("ascii")
    return f"data:{mime};base64,{encoded}"


def strip_vesktop_block(content: str) -> str:
    pattern = re.compile(
        re.escape(VESKTOP_BLOCK_START) + r".*?" + re.escape(VESKTOP_BLOCK_END) + r"\n?",
        re.DOTALL,
    )
    return pattern.sub("", content)


def ensure_vesktop_quickcss_enabled(settings_file: Path = VESKTOP_SETTINGS_FILE) -> None:
    """Vencord must have QuickCSS enabled for the managed block to load."""
    if not settings_file.is_file():
        return
    try:
        data = json.loads(settings_file.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return
    if not isinstance(data, dict) or data.get("useQuickCss") is True:
        return
    data["useQuickCss"] = True
    save_json(settings_file, data)


def update_vesktop_dir(app_dir: Path, profile: dict) -> None:
    """Write or remove the managed QuickCSS block for one Vesktop data dir."""
    settings_dir = app_dir / "settings"
    quick_css = settings_dir / "quickCss.css"
    settings_file = settings_dir / "settings.json"
    themes_dir = app_dir / "themes"
    theme_link = themes_dir / "ii-vesktop-backgrounds"

    image = ""
    if profile.get("vesktopBackgroundEnabled", True):
        image = resolve_vesktop_background(profile.get("id", ""), profile.get("vesktopBackground") or "")
    if not image and not quick_css.exists():
        return

    content = ""
    if quick_css.is_file():
        try:
            content = quick_css.read_text(encoding="utf-8")
        except OSError:
            content = ""
    content = strip_vesktop_block(content)

    if image:
        url = vesktop_image_url(image, themes_dir, theme_link)
        block = "\n".join([
            VESKTOP_BLOCK_START,
            "/* Managed by illogical-impulse desktop modes. Do not edit inside the markers. */",
            ":root {",
            f'    --ii-vesktop-background: url("{url}");',
            "}",
            "#app-mount {",
            "    background:",
            "        linear-gradient(rgba(15, 16, 20, 0.45), rgba(15, 16, 20, 0.45)),",
            "        var(--ii-vesktop-background) center / cover no-repeat fixed !important;",
            "}",
            "#app-mount * {",
            "    background-color: transparent !important;",
            "}",
            '#app-mount [role="menu"],',
            '#app-mount [role="dialog"],',
            '#app-mount [role="listbox"] {',
            "    background-color: rgba(20, 21, 24, 0.92) !important;",
            "}",
            VESKTOP_BLOCK_END,
        ])
        content = content.rstrip() + ("\n\n" if content.strip() else "") + block + "\n"
    else:
        content = content.rstrip() + ("\n" if content.strip() else "")

    ensure_vesktop_quickcss_enabled(settings_file)
    try:
        settings_dir.mkdir(parents=True, exist_ok=True)
        quick_css.write_text(content, encoding="utf-8")
    except OSError:
        pass


def update_vesktop(profile: dict) -> None:
    """Apply the managed Vesktop background to the normal and isolated data dirs."""
    if not VESKTOP_APP_DIR.is_dir() and not profile_isolates(profile, "vesktop"):
        return
    update_vesktop_dir(VESKTOP_APP_DIR, profile)
    if profile_isolates(profile, "vesktop"):
        profile_id = profile.get("id", "")
        if profile_id:
            isolated_dir = profile_paths(profile_id)["profile"] / "isolated" / "vesktop"
            update_vesktop_dir(isolated_dir, profile)


def resolve_spotifast_background(profile_id: str, current: str) -> str:
    return resolve_media(profile_paths(profile_id)["spotifast"], current)


def update_spotifast(profile: dict) -> None:
    """Point the patched Spotifast window at this profile's image.

    Spotifast watches this marker file, so writing or removing it updates an
    already open window without restarting the app.
    """
    image = ""
    if profile.get("spotifastBackgroundEnabled", True):
        image = resolve_spotifast_background(
            profile.get("id", ""), profile.get("spotifastBackground") or ""
        )
    try:
        if image:
            SPOTIFAST_APP_DIR.mkdir(parents=True, exist_ok=True)
            SPOTIFAST_BACKGROUND_FILE.write_text(image + "\n", encoding="utf-8")
        elif SPOTIFAST_BACKGROUND_FILE.exists():
            SPOTIFAST_BACKGROUND_FILE.unlink()
    except OSError:
        pass


def resolve_notification_image(profile_id: str, current: str) -> str:
    """Return the notification-panel art for a profile.

    The panel respects transparency, so GIFs and PNGs work with or without a
    background.
    """
    return resolve_media(profile_paths(profile_id)["notifications"], current)


def slugify(name: str) -> str:
    value = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")
    return value or "mode"


def unique_id(base: str, profiles: dict) -> str:
    candidate = base
    index = 2
    while candidate in profiles:
        candidate = f"{base}-{index}"
        index += 1
    return candidate


def normalize_tabs(tabs) -> dict:
    result = dict(DEFAULT_TABS)
    if isinstance(tabs, dict):
        for key in TAB_KEYS:
            if key in tabs:
                result[key] = bool(tabs[key])
    return result


def normalize_number(value, fallback: float) -> float:
    try:
        return float(value)
    except (TypeError, ValueError):
        return fallback


def normalize_isolated_targets(value) -> list[str]:
    if value is None:
        return list(DEFAULT_ISOLATED_TARGETS)
    if not isinstance(value, list):
        return list(DEFAULT_ISOLATED_TARGETS)
    result = []
    for item in value:
        if isinstance(item, str):
            cleaned = item.strip()
            if cleaned and cleaned not in result:
                result.append(cleaned)
    return result


def profile_isolates(profile: dict, target: str) -> bool:
    if not profile.get("isolated", False):
        return False
    if profile.get("isolateAll", True):
        return True
    targets = normalize_isolated_targets(profile.get("isolatedTargets"))
    if "all" in targets or target in targets:
        return True
    if target.startswith("browser:") and "browsers" in targets:
        return True
    return False


def hash_password(password: str) -> str:
    """Return a salted PBKDF2 hash; the plain password is never stored."""
    salt = secrets.token_bytes(16)
    digest = hashlib.pbkdf2_hmac(
        "sha256",
        password.encode("utf-8"),
        salt,
        PASSWORD_ITERATIONS,
    )
    return f"{PASSWORD_SCHEME}${PASSWORD_ITERATIONS}${salt.hex()}${digest.hex()}"


def verify_password(password: str, stored: str) -> bool:
    try:
        scheme, iterations_text, salt_hex, digest_hex = stored.split("$", 3)
        if scheme != PASSWORD_SCHEME:
            return False
        iterations = int(iterations_text)
        salt = bytes.fromhex(salt_hex)
        expected = bytes.fromhex(digest_hex)
    except (AttributeError, TypeError, ValueError):
        return False
    actual = hashlib.pbkdf2_hmac(
        "sha256",
        password.encode("utf-8"),
        salt,
        iterations,
    )
    return hmac.compare_digest(actual, expected)


def read_secret() -> str:
    """Read a password from stdin, keeping it out of the process arguments."""
    value = sys.stdin.read()
    if value.endswith("\n"):
        value = value[:-1]
    if value.endswith("\r"):
        value = value[:-1]
    return value


def profile_payload(profile: dict) -> dict:
    """Return the public profile shape used by Quickshell.

    The password hash stays in profiles.json and is only exposed as a boolean.
    """
    public = {key: value for key, value in profile.items() if key != "passwordHash"}
    public["hasPassword"] = bool(profile.get("passwordHash"))
    return public


def _desktop_exec_quote(arg: str) -> str:
    field_codes = {"%u", "%U", "%f", "%F", "%i", "%c", "%k", "%d", "%D", "%n", "%N", "%v", "%m"}
    if arg in field_codes:
        return arg
    if re.fullmatch(r"[A-Za-z0-9_./:@%+=,~-]+", arg):
        return arg
    return '"' + arg.replace("\\", "\\\\").replace('"', '\\"') + '"'


def _rewrite_desktop_exec(content: str, wrapper_path: Path) -> str:
    """Point an application desktop file at an isolation wrapper, keeping actions."""
    wrapper = str(wrapper_path)
    output = []
    for line in content.splitlines():
        if line.startswith("Exec="):
            value = line[len("Exec="):].strip()
            try:
                tokens = shlex.split(value)
            except ValueError:
                tokens = []
            if tokens:
                index = 0
                while index < len(tokens) and tokens[index] == "env":
                    index += 1
                while index < len(tokens) and "=" in tokens[index]:
                    index += 1
                if index < len(tokens):
                    binary = tokens[index]
                    rest = tokens[:index] + tokens[index + 1:]
                    if binary.startswith("/") or re.fullmatch(r"[A-Za-z0-9_.+-]+", binary):
                        new_tokens = [wrapper, "--exec", binary] + rest
                        output.append("Exec=" + " ".join(_desktop_exec_quote(token) for token in new_tokens))
                        continue
        output.append(line)
    return "\n".join(output) + ("\n" if content.endswith("\n") else "")


def ensure_app_launchers() -> list[str]:
    """Install per-user desktop overrides so xdg-open/launchers use isolation.

    Browsers and Vesktop are only actually isolated when the active desktop
    mode enables isolation for them; otherwise the wrappers launch them
    normally. Existing user-owned desktop files are never overwritten.
    """
    wrappers = {
        "browsers": BROWSER_WRAPPER,
        "vesktop": VESKTOP_WRAPPER,
    }
    desktop_groups = {
        "browsers": BROWSER_DESKTOP_FILES,
        "vesktop": VESKTOP_DESKTOP_FILES,
    }
    written = []
    try:
        USER_APPLICATIONS_DIR.mkdir(parents=True, exist_ok=True)
    except OSError:
        return []

    for group, desktop_names in desktop_groups.items():
        wrapper = wrappers[group]
        if not wrapper.is_file():
            continue
        for desktop_name in desktop_names:
            target = USER_APPLICATIONS_DIR / desktop_name
            existing = ""
            if target.exists():
                try:
                    existing = target.read_text(encoding="utf-8")
                except OSError:
                    continue
                if APP_DESKTOP_MARKER not in existing and LEGACY_BROWSER_DESKTOP_MARKER not in existing:
                    continue

            source = None
            for folder in SYSTEM_APPLICATION_DIRS:
                candidate = folder / desktop_name
                if candidate.is_file():
                    source = candidate
                    break
            if source is None:
                continue
            try:
                source_text = source.read_text(encoding="utf-8")
            except OSError:
                continue
            if "\nExec=" not in "\n" + source_text:
                continue
            rewritten = _rewrite_desktop_exec(source_text, wrapper)
            if rewritten == source_text:
                continue
            new_content = APP_DESKTOP_MARKER + "\n" + rewritten
            if existing == new_content:
                continue
            try:
                target.write_text(new_content, encoding="utf-8")
                written.append(str(target))
            except OSError:
                continue

    if written and shutil.which("update-desktop-database"):
        subprocess.run(
            ["update-desktop-database", str(USER_APPLICATIONS_DIR)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
    return written


def available_apps() -> dict:
    """Describe installed isolation targets for the mode selector UI."""
    browsers = []
    seen_ids = set()
    for desktop_name, browser_id, display_name in BROWSER_DESKTOPS:
        if browser_id in seen_ids:
            continue
        if any((folder / desktop_name).is_file() for folder in SYSTEM_APPLICATION_DIRS):
            seen_ids.add(browser_id)
            browsers.append({
                "id": browser_id,
                "name": display_name,
                "desktop": desktop_name,
            })
    vesktop = bool(
        shutil.which("vesktop")
        or any((folder / name).is_file() for folder in SYSTEM_APPLICATION_DIRS for name in VESKTOP_DESKTOP_FILES)
    )
    return {"browsers": browsers, "vesktop": vesktop}


def normalize_stickers(stickers) -> dict:
    """Normalize the per-profile floating-image layout."""
    result = {"open": [], "entries": {}}
    if not isinstance(stickers, dict):
        return result

    entries = stickers.get("entries")
    if not isinstance(entries, dict):
        entries = stickers
    open_identifiers = stickers.get("open")
    if not isinstance(open_identifiers, list):
        open_identifiers = []

    for identifier in STICKER_SLOT_KEYS:
        entry = entries.get(identifier)
        if not isinstance(entry, dict):
            continue
        source = str(entry.get("imageSource") or "")
        if not source:
            continue
        result["entries"][identifier] = {
            "imageSource": source,
            "x": normalize_number(entry.get("x"), 0),
            "y": normalize_number(entry.get("y"), 0),
            "scale": normalize_number(entry.get("scale"), 0.5),
            "screenName": str(entry.get("screenName") or ""),
            "pinned": bool(entry.get("pinned", False)),
            "clickthrough": bool(entry.get("clickthrough", False)),
        }
        if identifier in open_identifiers:
            result["open"].append(identifier)

    return result


def capture_stickers(data: dict, profile_id: str) -> None:
    """Save the live floating-image layout of the current profile."""
    profile = data.get("profiles", {}).get(profile_id)
    if not isinstance(profile, dict):
        return
    states = load_json(STATES_FILE, {})
    overlay = states.get("overlay") if isinstance(states, dict) else None
    if not isinstance(overlay, dict):
        return

    stickers_dir = ensure_profile_dirs(profile_id)["stickers"]
    entries = {}
    open_identifiers = []

    for identifier in STICKER_SLOT_KEYS:
        entry = overlay.get(identifier)
        if not isinstance(entry, dict):
            continue
        source = str(entry.get("imageSource") or "")
        if not source:
            continue
        # Keep every sticker inside the profile folder. import_image() is
        # idempotent, so this is cheap when the file is already there.
        imported = import_image(Path(source).expanduser(), stickers_dir)
        entries[identifier] = {
            "imageSource": str(imported),
            "x": normalize_number(entry.get("x"), 0),
            "y": normalize_number(entry.get("y"), 0),
            "scale": normalize_number(entry.get("scale"), 0.5),
            "screenName": str(entry.get("screenName") or ""),
            "pinned": bool(entry.get("pinned", False)),
            "clickthrough": bool(entry.get("clickthrough", False)),
        }
        if identifier in (overlay.get("open") or []):
            open_identifiers.append(identifier)

    profile["stickers"] = {"open": open_identifiers, "entries": entries}


def write_stickers_to_states(profile: dict) -> None:
    """Replace the live floating-image slots with a profile's saved layout."""
    states = load_json(STATES_FILE, {})
    if not isinstance(states, dict):
        states = {}
    overlay = states.get("overlay")
    if not isinstance(overlay, dict):
        overlay = {}
        states["overlay"] = overlay

    old_open = overlay.get("open")
    if not isinstance(old_open, list):
        old_open = []
    new_open = [
        identifier for identifier in old_open
        if not re.match(r"^floatingImage\d+$", str(identifier))
    ]

    stickers = normalize_stickers(profile.get("stickers"))
    for identifier in STICKER_SLOT_KEYS:
        state = overlay.get(identifier)
        if not isinstance(state, dict):
            state = {}
            overlay[identifier] = state
        saved = stickers["entries"].get(identifier)
        if saved:
            state.update({
                "imageSource": saved["imageSource"],
                "x": saved["x"],
                "y": saved["y"],
                "scale": saved["scale"],
                "screenName": saved["screenName"],
                "pinned": saved["pinned"],
                "clickthrough": saved["clickthrough"],
                "width": 0,
                "height": 0,
            })
            if identifier in stickers["open"]:
                new_open.append(identifier)
        else:
            state["imageSource"] = ""
            state["pinned"] = False
            state["clickthrough"] = False
            state["width"] = 0
            state["height"] = 0

    overlay["open"] = new_open
    save_json(STATES_FILE, states)


def normalize_profile(profile_id: str, profile: dict) -> dict:
    paths = ensure_profile_dirs(profile_id)
    folder = str(paths["wallpapers"])
    wallpaper = resolve_wallpaper(folder, profile.get("wallpaper") or "")
    try:
        wallpaper_interval = max(0, int(profile.get("wallpaperInterval", 0) or 0))
    except (TypeError, ValueError):
        wallpaper_interval = 0
    vesktop_enabled = bool(profile.get("vesktopBackgroundEnabled", True))
    spotifast_enabled = bool(profile.get("spotifastBackgroundEnabled", True))
    notification_enabled = bool(profile.get("notificationImageEnabled", True))
    privacy = bool(profile.get("privacy", False))
    return {
        "id": profile_id,
        "name": profile.get("name") or profile_id,
        "passwordHash": str(profile.get("passwordHash") or ""),
        "privacy": privacy,
        "privacyHideName": privacy and bool(profile.get("privacyHideName", False)),
        "isolated": bool(profile.get("isolated", False)),
        "isolateAll": bool(profile.get("isolateAll", True)),
        "isolatedTargets": normalize_isolated_targets(profile.get("isolatedTargets")),
        "wallpaperFolder": folder,
        "wallpaper": wallpaper,
        "preview": wallpaper,
        "wallpaperInterval": wallpaper_interval,
        "floatingImages": bool(profile.get("floatingImages", False)),
        "weebPolicy": bool(profile.get("weebPolicy", False)),
        "coloredIcons": bool(profile.get("coloredIcons", profile_id != "sober")),
        "terminal": profile.get("terminal", "cachyos"),
        "vesktopBackgroundEnabled": vesktop_enabled,
        "vesktopBackground": resolve_vesktop_background(
            profile_id, profile.get("vesktopBackground") or ""
        ) if vesktop_enabled else "",
        "spotifastBackgroundEnabled": spotifast_enabled,
        "spotifastBackground": resolve_spotifast_background(
            profile_id, profile.get("spotifastBackground") or ""
        ) if spotifast_enabled else "",
        "notificationImageEnabled": notification_enabled,
        "notificationImage": resolve_notification_image(
            profile_id, profile.get("notificationImage") or ""
        ) if notification_enabled else "",
        "stickers": normalize_stickers(profile.get("stickers")),
        "tabs": normalize_tabs(profile.get("tabs")),
        # Derived paths used by the QML panel and sticker picker.
        "profileFolder": str(paths["profile"]),
        "stickersFolder": str(paths["stickers"]),
        "vesktopFolder": str(paths["vesktop"]),
        "spotifastFolder": str(paths["spotifast"]),
        "notificationsFolder": str(paths["notifications"]),
    }


def current_state_tabs() -> dict:
    states = load_json(STATES_FILE, {})
    return normalize_tabs(states.get("sidebar", {}).get("leftPanel", {}))


def default_profiles() -> dict:
    mode_file = STATE_DIR / "mode"
    active = mode_file.read_text().strip() if mode_file.exists() else "weeb"
    config = load_json(SHELL_CONFIG, {})
    current_wallpaper = config.get("background", {}).get("wallpaperPath", "")
    current_floating = config.get("policies", {}).get("floatingImages", True)
    tabs = current_state_tabs()

    weeb_folder = str(ensure_profile_dirs("weeb")["wallpapers"])
    sober_folder = str(ensure_profile_dirs("sober")["wallpapers"])
    if active not in ("weeb", "sober"):
        active = "weeb"

    weeb_wallpaper = resolve_media(Path(weeb_folder), "")
    sober_wallpaper = resolve_media(Path(sober_folder), "")
    # On a fresh install, keep the wallpaper already configured by upstream
    # illogical-impulse and import it into the active profile.
    if current_wallpaper and Path(current_wallpaper).expanduser().is_file():
        if active == "weeb" and not weeb_wallpaper:
            weeb_wallpaper = str(import_image(Path(current_wallpaper).expanduser(), Path(weeb_folder)))
        elif active == "sober" and not sober_wallpaper:
            sober_wallpaper = str(import_image(Path(current_wallpaper).expanduser(), Path(sober_folder)))

    profiles = {
        "weeb": normalize_profile("weeb", {
            "name": "Weeb",
            "wallpaperFolder": weeb_folder,
            "wallpaper": weeb_wallpaper,
            "wallpaperInterval": 0,
            "floatingImages": bool(current_floating),
            "weebPolicy": True,
            "coloredIcons": True,
            "terminal": "pokemon",
            "tabs": tabs,
        }),
        "sober": normalize_profile("sober", {
            "name": "Sober",
            "wallpaperFolder": sober_folder,
            "wallpaper": sober_wallpaper,
            "wallpaperInterval": 0,
            "floatingImages": False,
            "weebPolicy": False,
            "coloredIcons": False,
            "terminal": "cachyos",
            "tabs": tabs,
        }),
    }
    return {"active": active, "profiles": profiles, "resourcesVersion": RESOURCE_VERSION}


def load_profiles() -> dict:
    if not PROFILES_FILE.exists():
        data = default_profiles()
        save_json(PROFILES_FILE, data)
        return data

    data = load_json(PROFILES_FILE, {})
    if not isinstance(data, dict):
        return default_profiles()

    if data.get("resourcesVersion", 1) < RESOURCE_VERSION:
        migrate_resources(data)
        data["resourcesVersion"] = RESOURCE_VERSION
        save_json(PROFILES_FILE, data)

    profiles = data.get("profiles", {})
    normalized = {}
    for profile_id, profile in profiles.items():
        if isinstance(profile, dict):
            normalized[profile_id] = normalize_profile(profile_id, profile)
    if not normalized:
        result = default_profiles()
        save_json(PROFILES_FILE, result)
        return result
    active = data.get("active", next(iter(normalized)))
    if active not in normalized:
        active = next(iter(normalized))
    result = {
        "active": active,
        "profiles": normalized,
        "resourcesVersion": RESOURCE_VERSION,
    }
    # Persist self-healing changes such as a wallpaper that no longer exists.
    if result != data:
        save_json(PROFILES_FILE, result)
    return result


def list_payload(data: dict) -> dict:
    return {
        "active": data["active"],
        "profiles": [
            profile_payload(data["profiles"][profile_id])
            for profile_id in sorted(data["profiles"])
        ],
        "available": available_apps(),
    }


def update_config(profile: dict) -> None:
    config = load_json(SHELL_CONFIG, {})
    policies = config.setdefault("policies", {})
    policies["weeb"] = 1 if profile.get("weebPolicy") else 0
    policies["floatingImages"] = bool(profile.get("floatingImages", False))
    wallpaper = profile.get("wallpaper", "")
    if wallpaper:
        background = config.setdefault("background", {})
        background["wallpaperPath"] = wallpaper
        background["thumbnailPath"] = wallpaper
    save_json(SHELL_CONFIG, config)


def update_waypaper(profile: dict) -> None:
    WAYPAPER_CONFIG.parent.mkdir(parents=True, exist_ok=True)
    parser = configparser.ConfigParser()
    parser.optionxform = str
    parser.read(WAYPAPER_CONFIG)
    if not parser.has_section("Settings"):
        parser.add_section("Settings")
    section = parser["Settings"]
    section["folder"] = profile.get("wallpaperFolder", "")
    section["wallpaper"] = profile.get("wallpaper", "")
    section["backend"] = "none"
    section["post_command"] = f'{SWITCHWALL} --image "$wallpaper"'
    with open(WAYPAPER_CONFIG, "w", encoding="utf-8") as handle:
        parser.write(handle, space_around_delimiters=True)


def write_runtime_state(profile: dict) -> None:
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    (STATE_DIR / "mode").write_text(profile["id"] + "\n", encoding="utf-8")
    (STATE_DIR / "terminal").write_text(profile.get("terminal", "cachyos") + "\n", encoding="utf-8")
    if profile.get("wallpaper"):
        (STATE_DIR / f"wallpaper-{profile['id']}").write_text(profile["wallpaper"] + "\n", encoding="utf-8")


def apply_profile(data: dict, profile_id: str, run_switchwall: bool = True) -> dict:
    if profile_id not in data["profiles"]:
        raise ValueError(f"Unknown profile: {profile_id}")

    # Save the layout that is currently on screen under the profile that owns
    # it before loading the layout of the target profile.
    previous_id = data.get("active")
    if previous_id in data["profiles"]:
        capture_stickers(data, previous_id)

    data["active"] = profile_id
    profile = normalize_profile(profile_id, data["profiles"][profile_id])
    data["profiles"][profile_id] = profile
    save_json(PROFILES_FILE, data)
    update_config(profile)
    update_waypaper(profile)
    write_runtime_state(profile)
    update_vesktop(profile)
    update_spotifast(profile)
    write_stickers_to_states(profile)
    ensure_app_launchers()
    wallpaper = profile.get("wallpaper", "")
    if run_switchwall and wallpaper and Path(wallpaper).is_file() and SWITCHWALL.is_file():
        subprocess.run(
            [str(SWITCHWALL), "--image", wallpaper, "--mode", "dark"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
    return profile


def create_profile(data: dict, name: str) -> dict:
    active = data["profiles"].get(data["active"], {})
    profile_id = unique_id(slugify(name or "new-mode"), data["profiles"])
    folder = ensure_profile_dirs(profile_id)["wallpapers"]

    wallpaper = ""
    source_wallpaper = active.get("wallpaper", "")
    if source_wallpaper and Path(source_wallpaper).is_file():
        try:
            wallpaper = str(import_image(Path(source_wallpaper), folder))
        except OSError:
            wallpaper = ""

    profile = normalize_profile(profile_id, {
        "name": name or "New mode",
        "wallpaperFolder": str(folder),
        "wallpaper": wallpaper,
        "wallpaperInterval": 0,
        "floatingImages": bool(active.get("floatingImages", False)),
        "weebPolicy": bool(active.get("weebPolicy", False)),
        "coloredIcons": bool(active.get("coloredIcons", True)),
        "terminal": active.get("terminal", "cachyos"),
        "stickers": {"open": [], "entries": {}},
        "tabs": active.get("tabs", DEFAULT_TABS),
    })
    data["profiles"][profile_id] = profile
    save_json(PROFILES_FILE, data)
    return profile


def update_profile(data: dict, profile_id: str, patch: dict) -> dict:
    if profile_id not in data["profiles"]:
        raise ValueError(f"Unknown profile: {profile_id}")
    profile = data["profiles"][profile_id]
    for key in ("name", "terminal"):
        if key in patch and isinstance(patch[key], str):
            profile[key] = patch[key]
    if isinstance(patch.get("wallpaper"), str):
        profile["wallpaper"] = patch["wallpaper"]
    for key in ("floatingImages", "weebPolicy", "coloredIcons", "privacy", "privacyHideName", "isolated", "isolateAll"):
        if key in patch:
            profile[key] = bool(patch[key])
    if "isolatedTargets" in patch:
        profile["isolatedTargets"] = normalize_isolated_targets(patch["isolatedTargets"])
    if "wallpaperInterval" in patch:
        try:
            profile["wallpaperInterval"] = max(0, int(patch["wallpaperInterval"]))
        except (TypeError, ValueError):
            profile["wallpaperInterval"] = 0
    if "tabs" in patch:
        profile["tabs"] = normalize_tabs({**profile.get("tabs", {}), **patch["tabs"]})

    # The folder layout is managed by the helper. Repair deleted/renamed
    # wallpapers and import a manually typed wallpaper into the profile.
    profile = normalize_profile(profile_id, profile)
    data["profiles"][profile_id] = profile
    save_json(PROFILES_FILE, data)
    if data.get("active") == profile_id:
        update_vesktop(profile)
        update_spotifast(profile)
    ensure_app_launchers()
    return profile


def set_password(data: dict, profile_id: str, password: str) -> dict:
    if profile_id not in data["profiles"]:
        raise ValueError(f"Unknown profile: {profile_id}")
    if not password:
        raise ValueError("Password cannot be empty")
    profile = data["profiles"][profile_id]
    profile["passwordHash"] = hash_password(password)
    data["profiles"][profile_id] = profile
    save_json(PROFILES_FILE, data)
    return profile


def clear_password(data: dict, profile_id: str) -> dict:
    if profile_id not in data["profiles"]:
        raise ValueError(f"Unknown profile: {profile_id}")
    profile = data["profiles"][profile_id]
    profile["passwordHash"] = ""
    data["profiles"][profile_id] = profile
    save_json(PROFILES_FILE, data)
    return profile


def check_password(data: dict, profile_id: str, password: str) -> bool:
    profile = data["profiles"].get(profile_id)
    if not profile:
        return False
    stored = str(profile.get("passwordHash") or "")
    if not stored:
        return True
    return verify_password(password, stored)


def delete_profile(data: dict, profile_id: str) -> dict:
    if profile_id not in data["profiles"]:
        raise ValueError(f"Unknown profile: {profile_id}")
    if len(data["profiles"]) <= 1:
        raise ValueError("At least one profile is required")

    paths = profile_paths(profile_id)
    del data["profiles"][profile_id]
    if data["active"] == profile_id:
        data["active"] = next(iter(data["profiles"]))
        profile = normalize_profile(data["active"], data["profiles"][data["active"]])
        data["profiles"][data["active"]] = profile
        update_config(profile)
        update_waypaper(profile)
        write_runtime_state(profile)
        update_vesktop(profile)
        update_spotifast(profile)
        write_stickers_to_states(profile)
    save_json(PROFILES_FILE, data)

    # A deleted profile owns its complete resource folder.
    try:
        if paths["profile"].is_dir():
            shutil.rmtree(paths["profile"])
    except OSError:
        pass
    return data["profiles"][data["active"]]


def set_wallpaper(data: dict, image_path: str) -> dict:
    profile = data["profiles"].get(data["active"])
    if not profile:
        raise ValueError("No active profile")
    source = Path(image_path).expanduser().resolve()
    if not source.is_file():
        raise ValueError(f"Wallpaper not found: {image_path}")

    folder = ensure_profile_dirs(profile["id"])["wallpapers"]
    target = import_image(source, folder)
    profile["wallpaper"] = str(target)
    profile["preview"] = str(target)
    profile["wallpaperFolder"] = str(folder)
    data["profiles"][data["active"]] = profile
    save_json(PROFILES_FILE, data)
    update_waypaper(profile)
    (STATE_DIR / f"wallpaper-{profile['id']}").write_text(str(target) + "\n", encoding="utf-8")
    return profile


def set_vesktop_background(data: dict, profile_id: str, image_path: str) -> dict:
    """Copy an image into <profile>/vesktop and assign it to a profile."""
    if profile_id not in data["profiles"]:
        raise ValueError(f"Unknown profile: {profile_id}")
    source = Path(image_path).expanduser().resolve()
    if not source.is_file():
        raise ValueError(f"Image not found: {image_path}")
    if source.suffix.lower() not in IMAGE_EXTENSIONS:
        raise ValueError(f"Unsupported image format: {source.suffix}")

    target = copy_single_image(source, ensure_profile_dirs(profile_id)["vesktop"])
    profile = data["profiles"][profile_id]
    profile["vesktopBackgroundEnabled"] = True
    profile["vesktopBackground"] = str(target)
    data["profiles"][profile_id] = profile
    save_json(PROFILES_FILE, data)
    if data.get("active") == profile_id:
        update_vesktop(profile)
    return profile


def clear_vesktop_background(data: dict, profile_id: str) -> dict:
    """Disable the Vesktop background for a profile without deleting its image."""
    if profile_id not in data["profiles"]:
        raise ValueError(f"Unknown profile: {profile_id}")
    profile = data["profiles"][profile_id]
    profile["vesktopBackgroundEnabled"] = False
    profile["vesktopBackground"] = ""
    data["profiles"][profile_id] = profile
    save_json(PROFILES_FILE, data)
    if data.get("active") == profile_id:
        update_vesktop(profile)
    return profile


def set_spotifast_background(data: dict, profile_id: str, image_path: str) -> dict:
    """Copy an image into <profile>/spotifast and assign it to a profile."""
    if profile_id not in data["profiles"]:
        raise ValueError(f"Unknown profile: {profile_id}")
    source = Path(image_path).expanduser().resolve()
    if not source.is_file():
        raise ValueError(f"Image not found: {image_path}")
    if source.suffix.lower() not in IMAGE_EXTENSIONS:
        raise ValueError(f"Unsupported image format: {source.suffix}")

    target = copy_single_image(source, ensure_profile_dirs(profile_id)["spotifast"])
    profile = data["profiles"][profile_id]
    profile["spotifastBackgroundEnabled"] = True
    profile["spotifastBackground"] = str(target)
    data["profiles"][profile_id] = profile
    save_json(PROFILES_FILE, data)
    if data.get("active") == profile_id:
        update_spotifast(profile)
    return profile


def clear_spotifast_background(data: dict, profile_id: str) -> dict:
    """Disable the Spotifast background for a profile."""
    if profile_id not in data["profiles"]:
        raise ValueError(f"Unknown profile: {profile_id}")
    profile = data["profiles"][profile_id]
    profile["spotifastBackgroundEnabled"] = False
    profile["spotifastBackground"] = ""
    data["profiles"][profile_id] = profile
    save_json(PROFILES_FILE, data)
    if data.get("active") == profile_id:
        update_spotifast(profile)
    return profile


def set_notification_image(data: dict, profile_id: str, image_path: str) -> dict:
    """Copy an image/GIF into <profile>/notifications for a profile."""
    if profile_id not in data["profiles"]:
        raise ValueError(f"Unknown profile: {profile_id}")
    source = Path(image_path).expanduser().resolve()
    if not source.is_file():
        raise ValueError(f"Image not found: {image_path}")
    if source.suffix.lower() not in IMAGE_EXTENSIONS:
        raise ValueError(f"Unsupported image format: {source.suffix}")

    target = copy_single_image(source, ensure_profile_dirs(profile_id)["notifications"])
    profile = data["profiles"][profile_id]
    profile["notificationImageEnabled"] = True
    profile["notificationImage"] = str(target)
    data["profiles"][profile_id] = profile
    save_json(PROFILES_FILE, data)
    return profile


def clear_notification_image(data: dict, profile_id: str) -> dict:
    """Hide the notification-panel art for a profile."""
    if profile_id not in data["profiles"]:
        raise ValueError(f"Unknown profile: {profile_id}")
    profile = data["profiles"][profile_id]
    profile["notificationImageEnabled"] = False
    profile["notificationImage"] = ""
    data["profiles"][profile_id] = profile
    save_json(PROFILES_FILE, data)
    return profile


def import_sticker(data: dict, profile_id: str, image_path: str) -> dict:
    """Copy a chosen sticker into the profile's stickers folder."""
    if profile_id not in data["profiles"]:
        raise ValueError(f"Unknown profile: {profile_id}")
    source = Path(image_path).expanduser().resolve()
    if not source.is_file():
        raise ValueError(f"Image not found: {image_path}")
    if source.suffix.lower() not in IMAGE_EXTENSIONS:
        raise ValueError(f"Unsupported image format: {source.suffix}")

    target = import_image(source, ensure_profile_dirs(profile_id)["stickers"])
    return {"path": str(target)}


def rotate_wallpaper(data: dict, profile_id: str | None = None) -> dict:
    """Switch the active profile to the next wallpaper in its folder.

    This intentionally only updates the wallpaper path and the state files,
    not the full color scheme, so periodic rotation stays lightweight."""
    profile = data["profiles"].get(profile_id or data["active"])
    if not profile:
        raise ValueError("No active profile")
    folder = ensure_profile_dirs(profile["id"])["wallpapers"]
    files = image_files(folder)
    if not files:
        return profile

    current = Path(profile.get("wallpaper", "")).expanduser()
    try:
        index = files.index(current)
    except ValueError:
        index = -1
    target = files[(index + 1) % len(files)]

    if str(target) != profile.get("wallpaper"):
        profile["wallpaper"] = str(target)
        profile["preview"] = str(target)
        profile["wallpaperFolder"] = str(folder)
        data["profiles"][profile["id"]] = profile
        save_json(PROFILES_FILE, data)
        update_config(profile)
        update_waypaper(profile)
        write_runtime_state(profile)
    return profile


def main() -> None:
    command = sys.argv[1] if len(sys.argv) > 1 else "list"
    data = load_profiles()

    try:
        if command == "list":
            print(json.dumps(list_payload(data), ensure_ascii=False))
        elif command == "apply":
            profile = apply_profile(data, sys.argv[2])
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "restore":
            # Used on session startup: restore the last active profile without
            # regenerating the whole color scheme.
            profile = apply_profile(data, data["active"], run_switchwall=False)
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "create":
            profile = create_profile(data, sys.argv[2] if len(sys.argv) > 2 else "New mode")
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "update":
            profile = update_profile(data, sys.argv[2], json.loads(sys.argv[3]))
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "delete":
            profile = delete_profile(data, sys.argv[2])
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "set-password":
            profile = set_password(data, sys.argv[2], read_secret())
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "clear-password":
            profile = clear_password(data, sys.argv[2])
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "verify-password":
            valid = check_password(data, sys.argv[2], read_secret())
            print(json.dumps({"valid": valid}, ensure_ascii=False))
        elif command == "set-wallpaper":
            profile = set_wallpaper(data, sys.argv[2])
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "set-vesktop-background":
            profile = set_vesktop_background(data, sys.argv[2], sys.argv[3])
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "clear-vesktop-background":
            profile = clear_vesktop_background(data, sys.argv[2])
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "set-spotifast-background":
            profile = set_spotifast_background(data, sys.argv[2], sys.argv[3])
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "clear-spotifast-background":
            profile = clear_spotifast_background(data, sys.argv[2])
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "set-notification-image":
            profile = set_notification_image(data, sys.argv[2], sys.argv[3])
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "clear-notification-image":
            profile = clear_notification_image(data, sys.argv[2])
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command == "import-sticker":
            result = import_sticker(data, sys.argv[2], sys.argv[3])
            print(json.dumps(result, ensure_ascii=False))
        elif command == "rotate-wallpaper":
            profile = rotate_wallpaper(data, sys.argv[2] if len(sys.argv) > 2 else None)
            print(json.dumps(profile_payload(profile), ensure_ascii=False))
        elif command in ("sync-browser-launchers", "sync-app-launchers"):
            launchers = ensure_app_launchers()
            print(json.dumps({"ok": True, "launchers": launchers}, ensure_ascii=False))
        else:
            raise ValueError(f"Unknown command: {command}")
    except Exception as error:
        print(json.dumps({"error": str(error)}, ensure_ascii=False))
        sys.exit(1)


if __name__ == "__main__":
    main()
