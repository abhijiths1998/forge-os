# Tools to check Forge OS without an Arch host: linters (shellcheck, ruff), the
# Python tests with what they run (Neovim's Lua, a private bus with the desktop
# portal), and what building Smithy takes. Used by build/check.sh.
FROM archlinux:latest
RUN pacman -Syu --noconfirm --needed \
        shellcheck ruff python python-pytest \
        neovim dbus xdg-desktop-portal git base-devel \
    && rm -rf /var/cache/pacman/pkg/*
