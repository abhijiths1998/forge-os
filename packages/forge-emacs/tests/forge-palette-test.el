;;; forge-palette-test.el --- the palette matches the shared vectors -*- lexical-binding: t -*-
;; emacs --batch -L emacs/lisp -l tests/forge-palette-test.el -f ert-run-tests-batch-and-exit
;; The vectors are the ones Forge Terminal, Forge Code and forge-theme-sync
;; are tested against: apps/forge-terminal/tests/palette-vectors.json.

(require 'ert)
(require 'json)
(require 'forge-palette)

(defconst forge-palette-test-vectors
  (or (getenv "FORGE_PALETTE_VECTORS")
      (expand-file-name "../../../apps/forge-terminal/tests/palette-vectors.json"
                        (file-name-directory (or load-file-name buffer-file-name)))))

(ert-deftest forge-palette-matches-shared-vectors ()
  (let* ((json-object-type 'plist) (json-array-type 'list) (json-false nil)
         (vectors (json-read-file forge-palette-test-vectors)))
    (should (> (length vectors) 4))
    (dolist (v vectors)
      (let ((got (forge-palette-ansi (plist-get v :accent) (plist-get v :dark))))
        (should (equal (list (plist-get v :accent) (plist-get v :dark) (plist-get got :background))
                       (list (plist-get v :accent) (plist-get v :dark) (plist-get v :background))))
        (should (equal (plist-get got :foreground) (plist-get v :foreground)))
        (should (equal (plist-get got :ansi) (plist-get v :ansi)))))))

(ert-deftest forge-palette-missing-theme-is-forge-glass-dark ()
  (let ((p (forge-palette-get '((nothing . 1)))))
    (should (plist-get p :dark))
    (should (equal (plist-get p :accent) "#7f8ef5"))
    (should (equal (plist-get p :bg) "#1b1d2b"))))

(ert-deftest forge-palette-light-and-classic ()
  (let ((p (forge-palette-get '((dark . :false) (accent . "#8839EF") (terminalPalette . "classic")))))
    (should-not (plist-get p :dark))
    (should-not (plist-get p :ansi))
    (should (string-prefix-p "#" (plist-get p :sel)))))
