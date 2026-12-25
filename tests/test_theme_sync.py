"""forge-theme-sync's writers: GTK and Qt colours from theme.json, without
touching the user's own settings, and nothing rewritten when nothing changed."""
import importlib.machinery
import importlib.util
import json
from pathlib import Path

import pytest

SYNC = Path(__file__).resolve().parent.parent / "profile/airootfs/usr/local/bin/forge-theme-sync"


@pytest.fixture
def sync(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("XDG_CONFIG_HOME", str(tmp_path))
    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path / "data"))
    monkeypatch.setenv("XDG_DATA_DIRS", str(tmp_path / "system"))
    monkeypatch.setenv("XDG_RUNTIME_DIR", str(tmp_path / "run"))
    monkeypatch.delenv("XDG_CURRENT_DESKTOP", raising=False)
    monkeypatch.setenv("PATH", "/nonexistent")  # no gsettings, hyprctl or flatpak
    loader = importlib.machinery.SourceFileLoader("forge_theme_sync", str(SYNC))
    spec = importlib.util.spec_from_loader("forge_theme_sync", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def set_theme(sync, **values):
    sync.THEME.parent.mkdir(parents=True, exist_ok=True)
    sync.THEME.write_text(json.dumps(values))


def test_theme_defaults_and_bad_values(sync):
    assert sync.theme() == {"dark": True, "accent": "#7F8EF5"}
    set_theme(sync, dark=False, accent="ff8800")
    assert sync.theme() == {"dark": False, "accent": "#FF8800"}
    set_theme(sync, dark="yes", accent="#123")
    assert sync.theme() == {"dark": True, "accent": "#7F8EF5"}


def test_gtk_writes_colours_and_keeps_user_css(sync, tmp_path):
    user_css = tmp_path / "gtk-4.0/gtk.css"
    user_css.parent.mkdir(parents=True)
    user_css.write_text("label { color: red; }\n")
    set_theme(sync, dark=False, accent="#FF8800")
    sync.gtk(sync.theme())
    forge_css = (tmp_path / "gtk-4.0/forge.css").read_text()
    assert "@define-color accent_bg_color #FF8800;" in forge_css
    assert "@define-color window_bg_color #F4F5FB;" in forge_css
    text = user_css.read_text()
    assert text.startswith(sync.IMPORT) and "label { color: red; }" in text
    settings = (tmp_path / "gtk-3.0/settings.ini").read_text()
    assert "gtk-theme-name=Forge-FF8800-light" in settings and "gtk-application-prefer-dark-theme=false" in settings
    # Running again changes nothing and doesn't import twice.
    assert sync.gtk(sync.theme()) == "already in step"
    assert user_css.read_text().count(sync.IMPORT) == 1


def test_qt_palette_has_every_role(sync, tmp_path):
    sync.qt(sync.theme())
    scheme = (tmp_path / "qt6ct/colors/ForgeGlass.conf").read_text()
    active = scheme.split("active_colors=")[1].splitlines()[0].split(", ")
    assert len(active) == len(sync.QT_ROLES) == 22
    assert active[sync.QT_ROLES.index("Highlight")] == "#ff7f8ef5"
    conf = (tmp_path / "qt6ct/qt6ct.conf").read_text()
    assert "custom_palette=true" in conf and "ForgeGlass.conf" in conf
    assert sync.qt(sync.theme()).endswith("already in step")


def test_text_on_accent_is_readable(sync):
    assert sync.text_on("#FFEE88") == "#16182E"
    assert sync.text_on("#3344AA") == "#FFFFFF"


def theme_css(tmp_path, name):
    return (tmp_path / "data/themes" / name / "gtk-3.0/gtk.css").read_text()


def test_gtk_theme_only_names_what_exists(sync, tmp_path):
    # Without adw-gtk3: GTK's built-in Adwaita, never a missing theme.
    sync.gtk(sync.theme())
    css = theme_css(tmp_path, "Forge-7F8EF5-dark")
    assert "resource:///org/gtk/libgtk/theme/Adwaita/gtk-contained-dark.css" in css
    adw = tmp_path / "system/themes/adw-gtk3/gtk-3.0"
    adw.mkdir(parents=True)
    (adw / "gtk.css").write_text("")
    set_theme(sync, dark=False, accent="#FF8800")
    sync.gtk(sync.theme())
    assert adw.as_uri() + "/gtk.css" in theme_css(tmp_path, "Forge-FF8800-light")


def test_old_generated_themes_are_pruned(sync, tmp_path):
    mine = tmp_path / "data/themes/Forge-mine/gtk-3.0"
    mine.mkdir(parents=True)
    (mine / "gtk.css").write_text("/* hand made */")
    for accent in ("#111111", "#222222", "#333333"):
        set_theme(sync, dark=True, accent=accent)
        sync.gtk(sync.theme())
    names = sorted(p.name for p in (tmp_path / "data/themes").iterdir())
    assert names == ["Forge-222222-dark", "Forge-333333-dark", "Forge-mine"]


def test_kde_colours_only_in_a_forge_session(sync, tmp_path, monkeypatch):
    globals_ = tmp_path / "kdeglobals"
    globals_.write_text("[General]\nColorScheme=BreezeDark\n[Icons]\nTheme=x\n")
    sync.kde(sync.theme())
    assert "BreezeDark" in globals_.read_text()
    monkeypatch.setenv("XDG_CURRENT_DESKTOP", "Forge")
    sync.kde(sync.theme())
    text = globals_.read_text()
    assert "ColorScheme=Forge" in text and "Theme=x" in text and "BackgroundNormal=127,142,245" in text
    assert "BreezeDark" in (tmp_path / "kdeglobals.before-forge").read_text()
    assert "127,142,245" in (tmp_path / "forge/kwin/kdeglobals").read_text()


def test_check_reads_back_and_catches_wrong(sync, tmp_path, monkeypatch, capsys):
    monkeypatch.setenv("XDG_CURRENT_DESKTOP", "Forge")
    assert sync.main(["--no-login"])
    capsys.readouterr()
    assert sync.main(["--check"]), capsys.readouterr().out
    set_theme(sync, dark=False, accent="#FF8800")
    assert not sync.main(["--check"])
    assert "WRONG  prompt colours" in capsys.readouterr().out


@pytest.mark.parametrize("installed, loaded, ok", [
    (True, "org.forgeos.decoration", True),
    (True, "org.kde.breeze", False),  # configured, but KWin fell back
    (True, None, True),  # KWin not running: what is configured
    (False, None, False),
])
def test_check_wants_forge_title_bars(sync, tmp_path, monkeypatch, capsys, installed, loaded, ok):
    monkeypatch.setenv("XDG_CURRENT_DESKTOP", "Forge")
    plugins = tmp_path / "plugins"
    if installed:
        (plugins / "org.kde.kdecoration3").mkdir(parents=True)
        (plugins / "org.kde.kdecoration3/org.forgeos.decoration.so").write_text("")
    monkeypatch.setenv("FORGE_QT_PLUGIN_DIRS", str(plugins))
    monkeypatch.setattr(sync, "decoration_installed", lambda: installed)
    (tmp_path / "forge/kwin").mkdir(parents=True)
    library = "org.forgeos.decoration" if installed else "org.kde.breeze"
    (tmp_path / "forge/kwin/kwinrc").write_text(f"[org.kde.kdecoration2]\nlibrary={library}\n")

    def run(*cmd):
        if loaded and "supportInformation" in cmd:
            report = f's "x\\nDecoration\\n==========\\nPlugin: {loaded}\\nTheme: Breeze"'
            return type("Result", (), {"returncode": 0, "stdout": report})()
        return None

    monkeypatch.setattr(sync, "run", run)
    sync.check(sync.theme())
    out = capsys.readouterr().out
    assert ("OK     kwin decoration plugin" in out) == ok, out
    assert ("WRONG  kwin decoration plugin" in out) != ok, out
