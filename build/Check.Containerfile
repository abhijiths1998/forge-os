# Tools to check Forge OS without an Arch host: linters (shellcheck, ruff), the
# Python tests with what they run (D-Bus's module, Neovim's Lua), and what
# building Smithy takes. Used by build/check.sh.
FROM archlinux:latest
RUN pacman -Syu --noconfirm --needed \
        shellcheck ruff python python-dbus python-pytest \
        neovim git base-devel \
    && rm -rf /var/cache/pacman/pkg/*
