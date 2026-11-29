;;; forge-packages.el --- The vendored packages and grammars -*- lexical-binding: t -*-
;; tools/build.sh put every package under elpa/ (byte-compiled, with a
;; forge-autoloads.el per folder) and the tree-sitter grammars under
;; tree-sitter/. Here they go on load-path, ahead of Emacs' own copies.

(require 'cl-lib)

(defconst forge-elpa-dir (expand-file-name "elpa" forge-emacs-root))

(let ((list (expand-file-name "load-path.txt" forge-elpa-dir)))
  (if (not (file-exists-p list))
      (display-warning 'forge-emacs "No elpa/ next to init.el: run tools/build.sh (packages missing)" :error)
    (dolist (rel (reverse (with-temp-buffer
                            (insert-file-contents list)
                            (split-string (buffer-string) "\n" t))))
      (let ((dir (expand-file-name rel forge-elpa-dir)))
        (push dir load-path)
        (let ((autoloads (expand-file-name "forge-autoloads.el" dir)))
          (when (file-exists-p autoloads)
            (load autoloads nil t)))))))

;; Our grammars first; anything the user installs with
;; treesit-install-language-grammar still lands in their own folder.
(with-eval-after-load 'treesit
  (add-to-list 'treesit-extra-load-path (expand-file-name "tree-sitter" forge-emacs-root)))
(setq treesit-extra-load-path (list (expand-file-name "tree-sitter" forge-emacs-root)))

(defun forge-have (program)
  "Non-nil when PROGRAM is installed: a language server or tool is used
only when present, so a missing one never breaks a buffer."
  (and (executable-find program) t))

(provide 'forge-packages)
