;;; forge-lsp.el --- Language servers, lint, format, spelling -*- lexical-binding: t -*-
;; Eglot talks to the language servers Arch installs (none are downloaded);
;; a server starts only if its program is there. Flymake shows problems
;; under the code and at the end of the line, from the server and from
;; ruff (Python) and sqlfluff (SQL). Apheleia formats on save without
;; moving the cursor. Jinx checks spelling in prose, comments and strings.

(require 'eglot)
(require 'flymake)

;; --- Tree-sitter modes for everything with a grammar ------------------------
(setq treesit-enabled-modes t
      treesit-font-lock-level 4)
(dolist (pair '(("\\.rs\\'" . rust-ts-mode)
                ("\\.lua\\'" . lua-ts-mode)
                ("\\.ya?ml\\'" . yaml-ts-mode)
                ("\\.toml\\'" . toml-ts-mode)
                ("\\.md\\'" . markdown-ts-mode)
                ("CMakeLists\\.txt\\'" . cmake-ts-mode)
                ("\\(?:Docker\\|Container\\)file\\'" . dockerfile-ts-mode)))
  (add-to-list 'auto-mode-alist pair))

;; --- Eglot ------------------------------------------------------------------
(setq eglot-autoshutdown t
      eglot-sync-connect nil
      eglot-events-buffer-config '(:size 0 :format full)  ; no log: faster
      eglot-extend-to-xref t
      eglot-report-progress t
      eglot-confirm-server-edits nil
      eldoc-echo-area-use-multiline-p nil
      eldoc-idle-delay 0.25)
(setf (alist-get '(python-mode python-ts-mode) eglot-server-programs nil nil #'equal)
      (if (forge-have "basedpyright-langserver")
          '("basedpyright-langserver" "--stdio")
        '("pyright-langserver" "--stdio")))
(setf (alist-get '(lua-mode lua-ts-mode) eglot-server-programs nil nil #'equal)
      '("lua-language-server"))

(defconst forge-lsp-servers
  '((rust-ts-mode . "rust-analyzer")
    (c-ts-mode . "clangd") (c++-ts-mode . "clangd") (c-or-c++-ts-mode . "clangd")
    (python-ts-mode . ("basedpyright-langserver" "pyright-langserver"))
    (bash-ts-mode . "bash-language-server")
    (lua-ts-mode . "lua-language-server")
    (dart-mode . "dart")
    (yaml-ts-mode . "yaml-language-server")
    (json-ts-mode . "vscode-json-languageserver")
    (toml-ts-mode . "taplo")
    (markdown-ts-mode . "marksman")
    (cmake-ts-mode . "cmake-language-server"))
  "Modes that get a language server, and the program it needs.")

(defun forge-lsp-maybe-start ()
  "Start Eglot if this mode's server is installed and the file is real."
  (let ((want (alist-get major-mode forge-lsp-servers)))
    (when (and want buffer-file-name
               (seq-some #'forge-have (ensure-list want)))
      (eglot-ensure))))
(dolist (m (mapcar #'car forge-lsp-servers))
  (add-hook (intern (format "%s-hook" m)) #'forge-lsp-maybe-start))

;; Inlay hints (types, parameter names) where the server has them.
(add-hook 'eglot-managed-mode-hook (lambda () (eglot-inlay-hints-mode 1)))

;; --- Flymake ----------------------------------------------------------------
(setq flymake-no-changes-timeout 0.4
      flymake-show-diagnostics-at-end-of-line 'short
      flymake-fringe-indicator-position 'right-fringe
      flymake-margin-indicators-string '((error "" compilation-error)
                                         (warning "" compilation-warning)
                                         (note "" compilation-info)))
(add-hook 'prog-mode-hook #'flymake-mode)
(add-hook 'sql-mode-hook #'flymake-mode)
(with-eval-after-load 'evil
  (evil-define-key 'normal 'global "]d" #'flymake-goto-next-error "[d" #'flymake-goto-prev-error))

(defmacro forge-flymake-define (name doc program args parse)
  "Define NAME, an async Flymake backend that pipes the buffer into
PROGRAM with ARGS (a form) and turns its output into diagnostics with
PARSE, a function of (SOURCE OUTPUT) returning a list of
\(BEG END TYPE TEXT)."
  (let ((proc (intern (format "%s--proc" name))))
    `(progn
       (defvar-local ,proc nil)
       (defun ,name (report &rest _)
         ,doc
         (if (not (forge-have ,program))
             (funcall report nil)
           (when (process-live-p ,proc) (kill-process ,proc))
           (let ((source (current-buffer)))
             (save-restriction
               (widen)
               (setq ,proc
                     (make-process
                      :name ,(symbol-name name) :noquery t :connection-type 'pipe
                      :buffer (generate-new-buffer ,(format " *%s*" name))
                      :command (cons ,program ,args)
                      :sentinel
                      (lambda (p _)
                        (when (memq (process-status p) '(exit signal))
                          (unwind-protect
                              (if (with-current-buffer source (eq p ,proc))
                                  (let ((out (with-current-buffer (process-buffer p) (buffer-string))))
                                    (funcall report
                                             (mapcar (lambda (d)
                                                       (flymake-make-diagnostic source (nth 0 d) (nth 1 d) (nth 2 d) (nth 3 d)))
                                                     (condition-case err
                                                         (funcall ,parse source out)
                                                       (error (flymake-log :warning "%s: %s" ',name err) nil)))))
                                (flymake-log :debug "outdated %s run" ',name))
                            (kill-buffer (process-buffer p)))))))
               (process-send-region ,proc (point-min) (point-max))
               (process-send-eof ,proc))))))))

(defun forge-flymake--region (source line col &optional end-line end-col)
  "Buffer positions for 1-based LINE and COL (and the end, if known)."
  (with-current-buffer source
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (forward-line (1- line))
        (let ((beg (min (point-max) (+ (point) (max 0 (1- col))))))
          (if end-line
              (progn (goto-char (point-min)) (forward-line (1- end-line))
                     (let ((end (min (point-max) (+ (point) (max 0 (1- end-col))))))
                       (cons beg (if (> end beg) end (min (point-max) (1+ beg))))))
            (let ((r (flymake-diag-region source line col)))
              (or r (cons beg (min (point-max) (1+ beg)))))))))))

;; ruff: fast Python lint, beside the language server's type checks.
(forge-flymake-define
 forge-flymake-ruff "Python problems from ruff." "ruff"
 (list "check" "--output-format=json" "--quiet" "--exit-zero"
       "--stdin-filename" (or buffer-file-name "stdin.py") "-")
 (lambda (source out)
   (mapcar (lambda (d)
             (let* ((loc (gethash "location" d)) (end (gethash "end_location" d))
                    (r (forge-flymake--region source (gethash "row" loc) (gethash "column" loc)
                                              (gethash "row" end) (gethash "column" end)))
                    (code (gethash "code" d)))
               (list (car r) (cdr r)
                     (if (and (stringp code) (string-match-p "\\`\\(E9\\|F8[2-3]\\)" code)) :error :warning)
                     (format "%s %s [ruff]" (or code "") (gethash "message" d)))))
           (json-parse-string out :null-object nil :false-object nil))))
(add-hook 'python-ts-mode-hook
          (lambda ()
            ;; ruff replaces python.el's own checker (which wants pyflakes).
            (remove-hook 'flymake-diagnostic-functions #'python-flymake t)
            (add-hook 'flymake-diagnostic-functions #'forge-flymake-ruff nil t)))

;; sqlfluff: SQL lint. A .sqlfluff in the project sets the dialect;
;; otherwise `forge-sql-dialect'.
(defvar forge-sql-dialect "postgres"
  "sqlfluff's dialect when the project has no .sqlfluff (ansi, postgres,
sqlite, mysql, bigquery, tsql…).")

(defun forge-sql--dialect-args ()
  (unless (and buffer-file-name (locate-dominating-file buffer-file-name ".sqlfluff"))
    (list "--dialect" forge-sql-dialect)))

(forge-flymake-define
 forge-flymake-sqlfluff "SQL problems from sqlfluff." "sqlfluff"
 (append (list "lint" "--format" "json" "--disable-progress-bar" "--nofail")
         (forge-sql--dialect-args) (list "-"))
 (lambda (source out)
   (let ((json (json-parse-string (substring out (or (string-match "\\[" out) 0)) :null-object nil :false-object nil)))
     (apply #'append
            (mapcar (lambda (file)
                      (mapcar (lambda (v)
                                (let ((r (forge-flymake--region source (gethash "start_line_no" v) (gethash "start_line_pos" v)
                                                                (gethash "end_line_no" v) (gethash "end_line_pos" v))))
                                  (list (car r) (cdr r) (if (gethash "warning" v) :note :warning)
                                        (format "%s %s [sqlfluff]" (gethash "code" v) (gethash "description" v)))))
                              (gethash "violations" file)))
                    json)))))
(add-hook 'sql-mode-hook
          (lambda () (add-hook 'flymake-diagnostic-functions #'forge-flymake-sqlfluff nil t)))
;; lua-language-server lints Lua; lua-ts-mode's own luacheck backend would
;; only complain that luacheck is missing.
(add-hook 'lua-ts-mode-hook
          (lambda () (remove-hook 'flymake-diagnostic-functions #'lua-ts-flymake-luacheck t)))

;; --- Format on save ---------------------------------------------------------
(require 'apheleia)
(setf (alist-get 'sqlfluff apheleia-formatters)
      '("sqlfluff" "fix" "--disable-progress-bar" "--nofail" "-f" "-q"
        (forge-sql--dialect-args) "-"))
(setf (alist-get 'sql-mode apheleia-mode-alist) 'sqlfluff)
(setf (alist-get 'python-ts-mode apheleia-mode-alist) '(ruff-isort ruff))
(setf (alist-get 'lua-ts-mode apheleia-mode-alist) 'stylua)
(setf (alist-get 'bash-ts-mode apheleia-mode-alist) 'shfmt)
(setf (alist-get 'dart-mode apheleia-mode-alist) 'dart-format)

(defvar forge-format-on-save t
  "Format files as they are saved. Set to nil in user.el, or per project
with a .dir-locals.el: ((nil . ((apheleia-inhibit . t)))).")
(when forge-format-on-save (apheleia-global-mode 1))

(defun forge-format-buffer ()
  "Format this buffer: its formatter (apheleia), else the language server."
  (interactive)
  (cond ((apheleia--get-formatters) (call-interactively #'apheleia-format-buffer))
        ((and (fboundp 'eglot-managed-p) (eglot-managed-p)) (eglot-format-buffer))
        (t (indent-region (point-min) (point-max)) (message "No formatter here: re-indented"))))

;; --- Spelling ---------------------------------------------------------------
;; Jinx checks only what's visible, so it costs nothing on big files. On
;; for prose (text, Org, Markdown, commit messages); in code it would flag
;; every identifier-ish word in comments, so there SPC T s turns it on.
;; z= on a word fixes it.
(setq jinx-languages "en_US")
(when (locate-library "jinx-mod.so")
  (add-hook 'text-mode-hook #'jinx-mode)
  (add-hook 'git-commit-mode-hook #'jinx-mode)
  (with-eval-after-load 'evil
    (evil-define-key 'normal 'global "z=" #'jinx-correct)))

(provide 'forge-lsp)
