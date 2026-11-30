;;; forge-tutorial.el --- SPC h t, and SPC h h (health) -*- lexical-binding: t -*-

(defconst forge-tutorial-text "\
#+title: Forge Emacs in ten minutes

Space opens the menu; wait a moment and it lists every key. Escape backs
out of anything. Keys are Vim's (Evil): =i= to type, =Esc= to stop, =:w= saves.

* Find things
- =SPC f f= files in this project · =SPC f r= recent · =SPC ,= open buffers
- =SPC /= search text in the project (=C-c C-e= there edits every match at once)
- =SPC s s= search this file · =s= + two letters jumps anywhere on screen
- Type words in any order: =init forge= finds =forge/init.el=.
- =C-.= on anything (a file, a search hit, a symbol) shows what you can do with it.

* Files
- =SPC e= the file tree · =SPC d= the full file manager · =SPC E= this file in it
- In it: =l=/=h= in and out, =TAB= expands, =a= quick places, =?= every command
- Mark with =m=, then =C= copy, =R= move, =D= delete (to the trash), =i= edit names
  as text (wdired), =Z= compress.

* Code
- Problems show under the code and at the line's end; =]d=/=[d= jump between
  them, =SPC l d= lists them, =SPC a d= asks the local model what's wrong.
- =SPC l a= fixes and refactors · =SPC l r= rename · =gd= definition · =K= docs
- Files format when saved (ruff, rustfmt, clang-format, shfmt, stylua,
  dart format, sqlfluff).
- Typing suggests: a grey guess appears after the cursor (=TAB= takes it), and a
  list pops up with more (=C-j=/=C-k=, =RET=).
- =gc= comments a selection or motion (=gcc= this line).
- Misspelled words in comments and text get a purple underline: =z== fixes one.

* SQL
- Open a =.sql= file: sqlfluff lints and formats it (dialect from =.sqlfluff=,
  else Postgres).
- =SPC x p= connects to Postgres (=x s= SQLite, =x m= MySQL), then =SPC x x= runs
  the statement under the cursor, =SPC x r= the selection.

* Git
- =SPC g g= Magit: =s= stage, =c c= commit (=SPC a c= drafts the message),
  =P p= push, =F p= pull. Changed lines are marked in the margin; =]h=/=[h=
  jump, =SPC g s= stages just that hunk.

* The local model
- =SPC a a= chat · =SPC a r= rewrite the selection · =SPC a e= explain it
- Runs on this computer (Ollama); nothing is sent anywhere.
- =SPC a p= grey code suggestions as you type, after
  =ollama pull qwen2.5-coder:1.5b=.

* Make it yours
=~/.config/forge/emacs/user.el= loads last: put your settings there. The
theme follows Forge Themes; =SPC T t= toggles see-through.
")

(defun forge-tutorial ()
  "Open the Forge Emacs tutorial."
  (interactive)
  (with-current-buffer (get-buffer-create "*Forge tutorial*")
    (let ((inhibit-read-only t)) (erase-buffer) (insert forge-tutorial-text))
    (org-mode)
    (read-only-mode 1)
    (goto-char (point-min))
    (switch-to-buffer (current-buffer))))

(defconst forge-health-tools
  '(("Rust" "rust-analyzer" "rust-analyzer")
    ("C/C++" "clangd" "clang")
    ("Python types" "basedpyright-langserver" "basedpyright")
    ("Python lint/format" "ruff" "ruff")
    ("Shell" "bash-language-server" "bash-language-server")
    ("Shell lint" "shellcheck" "shellcheck")
    ("Shell format" "shfmt" "shfmt")
    ("Lua" "lua-language-server" "lua-language-server")
    ("Lua format" "stylua" "stylua")
    ("Dart/Flutter" "dart" "flutter (or dart)")
    ("SQL lint/format" "sqlfluff" "sqlfluff")
    ("Search" "rg" "ripgrep")
    ("Find files" "fd" "fd")
    ("Local model" "ollama" "ollama"))
  "Tools Forge Emacs uses: (what program arch-package).")

(defun forge-health ()
  "Which tools are installed, and how to get the missing ones."
  (interactive)
  (with-current-buffer (get-buffer-create "*Forge health*")
    (let ((inhibit-read-only t) (missing nil))
      (erase-buffer)
      (insert (propertize "Forge Emacs health\n\n" 'face 'bold))
      (dolist (tool forge-health-tools)
        (let ((ok (forge-have (nth 1 tool))))
          (unless ok (push (nth 2 tool) missing))
          (insert (if ok (propertize "  ok   " 'face 'success) (propertize "  --   " 'face 'warning))
                  (format "%-20s %s\n" (car tool) (nth 1 tool)))))
      (insert "\n"
              (if (locate-library "jinx-mod.so") "  ok   spell check (enchant)\n"
                (propertize "  --   spell check: jinx-mod.so missing (rebuild the package)\n" 'face 'warning))
              (if (treesit-language-available-p 'rust) "  ok   tree-sitter grammars\n"
                (propertize "  --   tree-sitter grammars missing\n" 'face 'warning))
              (let ((models (forge-ai--models)))
                (format "  %s   local model: %s\n" (if models "ok" "--")
                        (if models (mapconcat #'symbol-name models ", ") "Ollama not running"))))
      (when missing
        (insert "\nInstall the rest with:\n  sudo pacman -S --needed "
                (string-join (delete-dups (nreverse missing)) " ") "\n")))
    (special-mode)
    (switch-to-buffer (current-buffer))))

(provide 'forge-tutorial)
