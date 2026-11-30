;;; forge-lang.el --- Per-language settings: C, Rust, Python, Shell, Lua, Dart, SQL, Org -*- lexical-binding: t -*-

;; C and C++: 4 spaces, Linux-ish braces; clang-format files win (apheleia).
(setq c-ts-mode-indent-offset 4
      c-ts-mode-indent-style 'linux)
(add-to-list 'major-mode-remap-alist '(c-mode . c-ts-mode))
(add-to-list 'major-mode-remap-alist '(c++-mode . c++-ts-mode))
(add-to-list 'major-mode-remap-alist '(c-or-c++-mode . c-or-c++-ts-mode))

;; Rust: rust-analyzer runs clippy on save.
(setq rust-ts-mode-indent-offset 4)
(setq-default eglot-workspace-configuration
              '(:rust-analyzer (:check (:command "clippy")
                                :inlayHints (:closureReturnTypeHints (:enable "with_block")))
                :basedpyright (:analysis (:typeCheckingMode "standard" :autoImportCompletions t))))

;; Python
(add-to-list 'major-mode-remap-alist '(python-mode . python-ts-mode))
(setq python-indent-guess-indent-offset-verbose nil
      python-shell-interpreter "python3")

;; Shell
(add-to-list 'major-mode-remap-alist '(sh-mode . bash-ts-mode))
(setq sh-basic-offset 4)

;; Lua
(setq lua-ts-indent-offset 2)

;; Dart and Flutter: dart-mode, the SDK's language server, `dart format`.
(require 'dart-mode)
(add-to-list 'auto-mode-alist '("\\.dart\\'" . dart-mode))
(add-hook 'dart-mode-hook (lambda () (setq-local tab-width 2)))

;; JSON, YAML, TOML
(add-to-list 'major-mode-remap-alist '(js-json-mode . json-ts-mode))

;; SQL: lint and format with sqlfluff (forge-lsp), and a live database in a
;; split: SPC x p/s/m connects, then SPC x x runs the statement at point.
(require 'sql)
(setq sql-product 'postgres
      sql-input-ring-file-name (expand-file-name "sql-history" user-emacs-directory))
(add-to-list 'auto-mode-alist '("\\.\\(sql\\|psql\\|pgsql\\)\\'" . sql-mode))
(add-hook 'sql-interactive-mode-hook (lambda () (toggle-truncate-lines 1)))
(add-hook 'sql-mode-hook
          (lambda ()
            (setq-local tab-width 4)
            ;; The buffer's database follows its first connection.
            (when (fboundp 'sql-set-product) (sql-highlight-product))))

(defun forge-sql-lint ()
  "Format this SQL with sqlfluff and list what's left."
  (interactive)
  (forge-format-buffer)
  (flymake-show-buffer-diagnostics))

;; Saved connections go in user.el, e.g.
;;   (setq sql-connection-alist
;;         '((local-pg (sql-product 'postgres) (sql-server "localhost")
;;                     (sql-user "me") (sql-database "app"))))
;; and SPC x c offers them.

;; Org: notes live in ~/Documents/notes by default.
(defvar forge-notes-dir (expand-file-name "~/Documents/notes/"))
(setq org-directory forge-notes-dir
      org-default-notes-file (expand-file-name "inbox.org" forge-notes-dir)
      org-agenda-files (list forge-notes-dir)
      org-startup-indented t
      org-hide-emphasis-markers t
      org-pretty-entities t
      org-ellipsis " ▾"
      org-src-fontify-natively t
      org-src-preserve-indentation t
      org-confirm-babel-evaluate nil
      org-capture-templates
      '(("t" "Task" entry (file+headline org-default-notes-file "Tasks") "* TODO %?\n%U\n%a")
        ("n" "Note" entry (file+headline org-default-notes-file "Notes") "* %?\n%U")))
(with-eval-after-load 'org
  (org-babel-do-load-languages
   'org-babel-load-languages '((emacs-lisp . t) (shell . t) (python . t) (sql . t) (sqlite . t) (C . t))))
(add-hook 'org-mode-hook #'visual-line-mode)

(defun forge-notes ()
  "Open the notes folder."
  (interactive)
  (make-directory forge-notes-dir t)
  (dired forge-notes-dir))

(provide 'forge-lang)
