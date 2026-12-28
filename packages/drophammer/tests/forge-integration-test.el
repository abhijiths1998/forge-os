;;; forge-integration-test.el --- the whole config, against real tools -*- lexical-binding: t -*-
;; FORGE_EMACS_ROOT=$PWD/emacs emacs --batch -l emacs/early-init.el -l emacs/init.el \
;;   -l tests/forge-integration-test.el -f ert-run-tests-batch-and-exit
;; Skips a check whose tool isn't installed.

(require 'ert)

(defun forge-test--file (name text)
  (let ((dir (make-temp-file "forge-test" t)))
    (with-temp-file (expand-file-name name dir) (insert text))
    (find-file-noselect (expand-file-name name dir))))

(defun forge-test--wait-diags (buf pred &optional secs)
  (with-current-buffer buf
    (let ((end (+ (float-time) (or secs 40))) found)
      ;; Batch has no command loop: start what eglot-ensure would defer.
      (when (and (memq #'forge-lsp-maybe-start (symbol-value (intern (format "%s-hook" major-mode))))
                 (not (eglot-current-server)))
        (ignore-errors (apply #'eglot (eglot--guess-contact))))
      (flymake-start)
      (while (and (not found) (< (float-time) end))
        (accept-process-output nil 0.2)
        (when (zerop (random 15)) (flymake-start))
        (setq found (seq-find pred (flymake-diagnostics))))
      found)))

(ert-deftest forge-modes-are-tree-sitter ()
  (dolist (pair '(("a.py" . python-ts-mode) ("a.rs" . rust-ts-mode) ("a.c" . c-ts-mode)
                  ("a.sh" . bash-ts-mode) ("a.lua" . lua-ts-mode) ("a.sql" . sql-mode)
                  ("a.dart" . dart-mode) ("a.toml" . toml-ts-mode) ("a.yaml" . yaml-ts-mode)))
    (with-current-buffer (forge-test--file (car pair) "")
      (should (eq major-mode (cdr pair))))))

(ert-deftest forge-ruff-lints-python ()
  (skip-unless (executable-find "ruff"))
  (let ((buf (forge-test--file "bad.py" "import os\n\nx = undefined_name\n")))
    (should (forge-test--wait-diags buf (lambda (d) (string-match-p "F401.*\\[ruff\\]" (flymake-diagnostic-text d)))))))

(ert-deftest forge-basedpyright-starts-for-python ()
  (skip-unless (executable-find "basedpyright-langserver"))
  (let ((buf (forge-test--file "types.py" "def f(a: int) -> int:\n    return a\n\nf(\"no\")\n")))
    (with-current-buffer buf
      (should (forge-test--wait-diags buf (lambda (d) (string-match-p "str\\|int" (flymake-diagnostic-text d))) 60))
      (should (eglot-current-server)))))

(ert-deftest forge-sqlfluff-lints-sql ()
  (skip-unless (executable-find "sqlfluff"))
  (let ((buf (forge-test--file "q.sql" "SELECT a,b from t\n")))
    (should (forge-test--wait-diags buf (lambda (d) (string-match-p "\\[sqlfluff\\]" (flymake-diagnostic-text d))) 60))))

(ert-deftest forge-shell-has-a-server ()
  (skip-unless (executable-find "bash-language-server"))
  (with-current-buffer (forge-test--file "s.sh" "#!/bin/bash\necho $1\n")
    (should (forge-test--wait-diags (current-buffer) (lambda (d) (string-match-p "SC2086\\|[Qq]uote" (flymake-diagnostic-text d))) 60))))

(ert-deftest forge-word-prediction-in-prose ()
  (with-current-buffer (forge-test--file "notes.txt" "")
    (insert "The developer wrote documentation. docu")
    (let ((res (run-hook-wrapped 'completion-at-point-functions
                                 (lambda (f) (let ((r (funcall f))) (and (consp r) r))))))
      (should res)
      (should (member "documentation" (all-completions "docu" (nth 2 res)))))))

(ert-deftest forge-format-python-on-demand ()
  (skip-unless (executable-find "ruff"))
  (with-current-buffer (forge-test--file "fmt.py" "x=[1,2 ,3]\n")
    (forge-format-buffer)
    (let ((end (+ (float-time) 15)))
      (while (and (< (float-time) end) (not (string-match-p "\\[1, 2, 3\\]" (buffer-string))))
        (accept-process-output nil 0.2)))
    (should (string-match-p "x = \\[1, 2, 3\\]" (buffer-string)))))

(ert-deftest forge-leader-map-is-complete ()
  ;; Every bound command exists (autoloaded or defined).
  (map-keymap-internal
   (lambda (_ def) nil) forge-leader-map)
  (let (missing)
    (cl-labels ((walk (map) (map-keymap (lambda (_ d) (cond ((keymapp d) (walk d))
                                                            ((and (symbolp d) d (not (fboundp d))) (push d missing))))
                                        map)))
      (walk forge-leader-map))
    (should-not missing)))

(ert-deftest forge-spellcheck-module-loads ()
  (should (locate-library "jinx-mod.so"))
  (with-current-buffer (forge-test--file "s.txt" "speling")
    (jinx-mode 1)
    (should jinx-mode)))

(ert-deftest forge-clangd-for-c ()
  (skip-unless (executable-find "clangd"))
  (let ((buf (forge-test--file "a.c" "int main(void) { return undeclared; }\n")))
    (should (forge-test--wait-diags buf (lambda (d) (string-match-p "undeclared" (flymake-diagnostic-text d))) 60))))

(ert-deftest forge-rust-analyzer-in-a-crate ()
  (skip-unless (and (executable-find "rust-analyzer") (executable-find "cargo")))
  (let* ((dir (make-temp-file "forge-crate" t))
         (default-directory dir))
    (with-temp-file (expand-file-name "Cargo.toml" dir)
      (insert "[package]\nname = \"t\"\nversion = \"0.1.0\"\nedition = \"2021\"\n"))
    (make-directory (expand-file-name "src" dir))
    (with-temp-file (expand-file-name "src/main.rs" dir)
      (insert "fn main() {\n    let x: i32 = \"no\";\n}\n"))
    (let ((buf (find-file-noselect (expand-file-name "src/main.rs" dir))))
      (should (forge-test--wait-diags buf (lambda (d) (string-match-p "mismatched\\|expected" (flymake-diagnostic-text d))) 120)))))

(ert-deftest forge-lua-server ()
  (skip-unless (executable-find "lua-language-server"))
  (let ((buf (forge-test--file "a.lua" "local unused = 1\nprint(undefined_global)\n")))
    (should (forge-test--wait-diags buf (lambda (d) (string-match-p "unused\\|global" (flymake-diagnostic-text d))) 60))))

(ert-deftest forge-dart-server ()
  ;; The AUR's dart is a wrapper that cannot start in a throwaway home.
  (skip-unless (and (executable-find "dart")
                    (with-temp-buffer (call-process "dart" nil t nil "--version")
                                      (goto-char (point-min))
                                      (search-forward "Dart SDK version" nil t))))
  (let ((buf (forge-test--file "a.dart" "void main() { int x = 'no'; }\n")))
    (should (forge-test--wait-diags buf (lambda (d) (string-match-p "String\\|int" (flymake-diagnostic-text d))) 90))))

(ert-deftest forge-local-model-answers ()
  (skip-unless (forge-ai--models))
  (should (forge-ai-ready))
  (let (answer)
    (gptel-request "Reply with just the word: pong"
      :stream nil
      :callback (lambda (resp _) (setq answer (or resp 'failed))))
    (let ((end (+ (float-time) 120)))
      (while (and (not answer) (< (float-time) end)) (accept-process-output nil 0.3)))
    (should (stringp answer))
    (should (string-match-p "pong" (downcase answer)))))
