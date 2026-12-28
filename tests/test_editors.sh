#!/usr/bin/env bash
# Starts Smithy and Drophammer from their built packages, unpacked: headless,
# with no network and a throwaway home. Needs the build
# (utils/build-forge-2.sh --with-editors) and nvim and emacs on PATH; touches
# nothing outside de/target/tmp-editor-test.
#   tests/test_editors.sh
set -euo pipefail
shopt -s nullglob

REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${FORGE_2_OUT:-$REPO/de/target/forge-2}"
T="$REPO/de/target/tmp-editor-test"
rm -rf "$T"
mkdir -p "$T"

fails=0
ok() { echo "  ok: $1"; }
bad() { echo "  FAIL: $1"; fails=$((fails + 1)); }

for p in smithy drophammer; do
    f=("$OUT"/pkgs/$p-*.pkg.tar.zst)
    ((${#f[@]} == 1)) || { echo "$p is not built: utils/build-forge-2.sh --with-editors"; exit 1; }
    mkdir -p "$T/$p"
    bsdtar -xf "${f[0]}" -C "$T/$p" --exclude '.*'
    # A link into the build folder works here and nowhere else.
    broken=$(find "$T/$p" -xtype l -o -type l -lname "$REPO/*")
    if [[ -z $broken ]]; then ok "$p: every link leads somewhere in the package"; else bad "$p: $broken"; fi
done
for c in nvim emacs emacsclient unshare; do
    command -v "$c" >/dev/null || { echo "$c is not on PATH"; exit 1; }
done

# A home of its own and a network with nothing in it.
alone() { # home, command...
    local h=$1
    shift
    mkdir -p "$h"/{.config/forge,run}
    chmod 700 "$h/run"
    env -i PATH="$PATH" TERM=xterm-256color LANG=C.UTF-8 HOME="$h" XDG_CONFIG_HOME="$h/.config" \
        XDG_DATA_HOME="$h/.local/share" XDG_STATE_HOME="$h/.local/state" XDG_CACHE_HOME="$h/.cache" \
        XDG_RUNTIME_DIR="$h/run" unshare -rn "$@"
}
theme() { mkdir -p "$1/.config/forge"; printf '{"dark": true, "accent": "%s"}\n' "$2" >"$1/.config/forge/theme.json"; }

# ------------------------------------------------------------------ Smithy ---
cat >"$T/check.lua" <<'LUA'
local bad = {}
local function check(what, v) if not v then bad[#bad + 1] = what end end
local ok, err = xpcall(function()
  local root = vim.env.FORGE_CODE_ROOT
  local messages = vim.api.nvim_exec2("messages", { output = true }).output
  check("messages at start: " .. messages, vim.v.errmsg == "" and not messages:find("rror"))

  local lazy, names = require("lazy"), {}
  for _, p in ipairs(lazy.plugins()) do
    names[#names + 1] = p.name
    check(p.name .. " is not the packaged one: " .. p.dir, vim.startswith(p.dir, root .. "/lazy/"))
  end
  check("15 plugins, not " .. #names, #names == 15)
  lazy.load({ plugins = names })
  for _, p in ipairs(lazy.plugins()) do check(p.name .. " did not load", p._.loaded) end
  check("telescope's compiled fzf", pcall(require("telescope").load_extension, "fzf"))

  -- Every parser, and highlighting in a real buffer.
  local parsers = vim.fn.globpath(root .. "/parsers/parser", "*.so", false, true)
  check("18 parsers, not " .. #parsers, #parsers == 18)
  for _, so in ipairs(parsers) do
    local lang = vim.fn.fnamemodify(so, ":t:r")
    check("parser " .. lang, vim.treesitter.language.add(lang))
    check("parse " .. lang, pcall(function() vim.treesitter.get_string_parser("x", lang):parse() end))
  end
  for ft, text in pairs({ python = "x = 1", lua = "local x = 1", rust = "fn main() {}", c = "int x;",
                          qml = "Item {}", sql = "select 1;", toml = "a = 1" }) do
    vim.cmd("enew!")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
    vim.bo.filetype = ft
    check("no highlighting for " .. ft, vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()] ~= nil)
  end

  local function accent() return string.format("#%06x", vim.api.nvim_get_hl(0, { name = "FloatBorder" }).fg or 0) end
  check("colourscheme " .. tostring(vim.g.colors_name), vim.g.colors_name == "forge")
  check("accent " .. accent(), accent() == "#e5484d")
  local f = assert(io.open(vim.env.XDG_CONFIG_HOME .. "/forge/theme.json", "w"))
  f:write('{"dark": true, "accent": "#30A46C"}')
  f:close()
  check("the theme is not followed live", vim.wait(5000, function() return accent() == "#30a46c" end, 50))

  for _, kind in ipairs({ "data", "state", "cache" }) do
    local dir = vim.fn.stdpath(kind)
    check(kind .. " is " .. dir, vim.fn.fnamemodify(dir, ":t") == vim.env.EXPECT_NAME)
  end
  check("~/.config/nvim made", vim.fn.isdirectory(vim.env.HOME .. "/.config/nvim") == 0)
  local after = vim.api.nvim_exec2("messages", { output = true }).output
  check("messages: " .. after, not after:find("rror") and not after:find("E%d+:"))
end, debug.traceback)
if not ok then bad[#bad + 1] = err end
local result = assert(io.open(vim.env.RESULT, "w"))
result:write(#bad == 0 and "PASS" or table.concat(bad, "\n"))
result:close()
vim.cmd("qa!")
LUA

smithy() { # home, expected folder name
    theme "$1" "#E5484D"
    alone "$1" env EXPECT_NAME="$2" RESULT="$1/result" FORGE_CODE_ROOT="$T/smithy/usr/share/forge/nvim" \
        timeout 120 "$T/smithy/usr/bin/smithy" --headless -c "luafile $T/check.lua" >"$1/nvim.log" 2>&1 || true
    cat "$1/result" 2>/dev/null || cat "$1/nvim.log"
}
echo "== Smithy, a new home"
out=$(smithy "$T/h-new" smithy)
if [[ $out == PASS ]]; then ok "starts, plugins, parsers, colours"; else bad "$out"; fi
echo "== Smithy, with Forge Code's data"
mkdir -p "$T/h-old/.local/share/forge-code" "$T/h-old/.local/state/forge-code"
echo kept >"$T/h-old/.local/share/forge-code/mine"
out=$(smithy "$T/h-old" forge-code)
if [[ $out == PASS ]]; then ok "found under the old name"; else bad "$out"; fi
[[ $(cat "$T/h-old/.local/share/forge-code/mine") == kept && ! -e $T/h-old/.local/share/smithy ]] &&
    ok "nothing moved" || bad "the old data was touched"

# -------------------------------------------------------------- Drophammer ---
E="$T/drophammer/usr/share/forge/emacs"
cat >"$T/check.el" <<'EL'
;;; -*- lexical-binding: t -*-
(require 'cl-lib)
(defvar check-bad nil)
(defmacro check (what form)
  `(condition-case err
       (unless ,form (push ,what check-bad))
     (error (push (format "%s: %s" ,what (error-message-string err)) check-bad))))
(dolist (name '("*Warnings*" "*Messages*"))
  (when (get-buffer name)
    (with-current-buffer name
      (goto-char (point-min))
      (check (format "%s: %s" name (buffer-string))
             (not (re-search-forward "failed to load\\|^Error\\|error:\\|Symbol's .* is void\\|Cannot open load file" nil t))))))
(dolist (m forge-emacs-modules)
  (check (format "module %s" m) (featurep m)))
(dolist (f '(evil goto-chg evil-collection evil-nerd-commenter avy vundo compat vertico orderless marginalia
             consult embark corfu cape jinx nerd-icons nerd-icons-corfu nerd-icons-completion dirvish dash
             with-editor llama cond-let transient magit diff-hl apheleia dart-mode eat gptel minuet plz))
  (check (format "package %s" f) (require f))
  (check (format "package %s is not the packaged one" f)
         (string-prefix-p forge-emacs-root (locate-library (symbol-name f)))))
(let ((grammars (directory-files (expand-file-name "tree-sitter" forge-emacs-root) nil "\\.so\\'")))
  (check "grammars" (>= (length grammars) 14))
  (dolist (so grammars)
    (let ((lang (intern (string-remove-suffix ".so" (string-remove-prefix "libtree-sitter-" so)))))
      (check (format "grammar %s: %s" lang (treesit-language-available-p lang t))
             (treesit-language-available-p lang))
      (check (format "parse %s" lang) (with-temp-buffer (insert "x") (treesit-parser-create lang) t)))))
(check "jinx's module" (with-temp-buffer (insert "speling") (jinx-mode 1) jinx-mode))
(defun check-accent () (downcase (or (face-attribute 'cursor :background nil t) "")))
(check (format "theme %s" custom-enabled-themes) (memq 'forge custom-enabled-themes))
(check (format "accent %s" (check-accent)) (equal (check-accent) "#e5484d"))
(with-temp-file (expand-file-name "forge/theme.json" (getenv "XDG_CONFIG_HOME"))
  (insert "{\"dark\": true, \"accent\": \"#30A46C\"}"))
(let ((end (+ (float-time) 8)))
  (while (and (< (float-time) end) (not (equal (check-accent) "#30a46c")))
    (sit-for 0.1)
    (read-event nil nil 0.1)))
(check (format "the theme is not followed live: %s" (check-accent)) (equal (check-accent) "#30a46c"))
(check (format "state is in %s" user-emacs-directory)
       (equal (file-name-nondirectory (directory-file-name user-emacs-directory)) (getenv "EXPECT_NAME")))
(check "~/.emacs.d made" (not (file-exists-p "~/.emacs.d")))
(with-temp-file (getenv "RESULT")
  (insert (if check-bad (string-join (reverse check-bad) "\n") "PASS")))
EL

drophammer() { # home, expected folder name
    theme "$1" "#E5484D"
    # The daemon reads the same init files a window does.
    alone "$1" env EXPECT_NAME="$2" RESULT="$1/result" FORGE_EMACS_ROOT="$E" sh -c '
        "$1" --fg-daemon=test >"$HOME/daemon.log" 2>&1 &
        for i in $(seq 600); do
            [ -S "$XDG_RUNTIME_DIR/emacs/test" ] && break
            kill -0 $! 2>/dev/null || break
            sleep 0.2
        done
        timeout 120 emacsclient -s test --eval "(load \"$2\")" >/dev/null
        emacsclient -s test --eval "(kill-emacs)" >/dev/null 2>&1
        wait
    ' _ "$T/drophammer/usr/bin/drophammer" "$T/check.el" || true
    cat "$1/result" 2>/dev/null || cat "$1/daemon.log"
}
echo "== Drophammer, a new home"
out=$(drophammer "$T/e-new" drophammer)
[[ $out == PASS ]] && ok "starts, packages, grammars, colours" || bad "$out"
echo "== Drophammer, with Forge Emacs's data"
mkdir -p "$T/e-old/.local/share/forge-emacs"
echo kept >"$T/e-old/.local/share/forge-emacs/mine"
out=$(drophammer "$T/e-old" forge-emacs)
[[ $out == PASS ]] && ok "found under the old name" || bad "$out"
[[ $(cat "$T/e-old/.local/share/forge-emacs/mine") == kept && ! -e $T/e-old/.local/share/drophammer ]] &&
    ok "nothing moved" || bad "the old data was touched"

echo "== Drophammer's own integration tests, on the packaged files"
h="$T/e-int"
mkdir -p "$h"
if alone "$h" env FORGE_EMACS_ROOT="$E" timeout 600 emacs --batch --init-directory="$h/init" \
    -l "$E/early-init.el" -l "$E/init.el" -l "$REPO/packages/drophammer/tests/forge-integration-test.el" \
    -f ert-run-tests-batch-and-exit >"$T/integration.log" 2>&1; then
    ok "$(grep -E '^Ran ' "$T/integration.log")"
else
    bad "integration: $(grep -E '^Ran |FAILED|unexpected' "$T/integration.log")"
fi
grep -E '^ +SKIPPED' "$T/integration.log" || true

echo
((fails == 0)) && echo "all passed" || { echo "$fails failed"; exit 1; }
