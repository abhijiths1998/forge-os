;;; compile.el --- byte-compile Forge Emacs' vendored packages -*- lexical-binding: t -*-
;; emacs --batch -Q -l compile.el ELPA
;; Writes forge-autoloads.el into every load-path folder and byte-compiles
;; each package (all its .el files but tests and docs). A file that fails to
;; compile still loads from source; failures are listed, not fatal, since
;; some files are integrations with packages Forge Emacs doesn't ship.

(require 'loaddefs-gen)
(require 'bytecomp)

(let* ((elpa (expand-file-name (car command-line-args-left)))
       (rels (with-temp-buffer
               (insert-file-contents (expand-file-name "load-path.txt" elpa))
               (split-string (buffer-string) "\n" t)))
       (dirs (mapcar (lambda (r) (expand-file-name r elpa)) rels))
       (failed nil)
       (count 0))
  (setq load-path (append dirs load-path)
        byte-compile-warnings nil
        load-prefer-newer t)
  (dolist (d dirs)
    (let ((generated-autoload-file (expand-file-name "forge-autoloads.el" d)))
      (loaddefs-generate d generated-autoload-file nil nil nil t)))
  ;; Autoloads first, so packages that use each other's macros find them.
  (dolist (d dirs)
    (load (expand-file-name "forge-autoloads.el" d) nil t))
  (dolist (pkg (delete-dups (mapcar (lambda (r) (car (split-string r "/"))) rels)))
    (dolist (f (directory-files-recursively (expand-file-name pkg elpa) "\\.el\\'"))
      (unless (or (string-match-p "/\\(tests?\\|docs?\\|scripts\\|\\.github\\)/" f)
                  (string-match-p "\\(-autoloads\\|-pkg\\|-tests?\\)\\.el\\'" f)
                  (string-prefix-p "." (file-name-nondirectory f)))
        (setq count (1+ count))
        (unless (ignore-errors (byte-compile-file f))
          (push (file-relative-name f elpa) failed)))))
  (message "forge-emacs: compiled %d files, %d left as source%s"
           (- count (length failed)) (length failed)
           (if failed (concat ":\n  " (string-join (reverse failed) "\n  ")) "")))
