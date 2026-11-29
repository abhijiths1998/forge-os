;;; forge-term.el --- A terminal inside Emacs (eat) -*- lexical-binding: t -*-
;; Eat is a full terminal in pure Emacs Lisp: colours, mouse, full-screen
;; programs (htop, nvim) and the Forge prompt. SPC t t toggles one at the
;; bottom; the shell's own `eat` integration makes cd and the prompt known.

(setq eat-kill-buffer-on-exit t
      eat-enable-yank-to-terminal t
      eat-term-scrollback-size (* 2 1024 1024)
      eat-shell (or (getenv "SHELL") "/bin/bash"))
(add-hook 'eat-mode-hook (lambda ()
                           (setq-local evil-insert-state-cursor 'bar)
                           (display-line-numbers-mode -1)
                           (hl-line-mode -1)))
;; Eshell gets the same terminal for full-screen programs.
(with-eval-after-load 'eshell (eat-eshell-mode 1))
(with-eval-after-load 'evil
  (evil-set-initial-state 'eat-mode 'insert))

(add-to-list 'display-buffer-alist
             '("\\*forge-term\\*" (display-buffer-in-side-window)
               (side . bottom) (slot . 0) (window-height . 0.3)))

(defun forge-term-toggle ()
  "Show or hide the terminal at the bottom."
  (interactive)
  (let* ((name "*forge-term*")
         (win (get-buffer-window name)))
    (if win
        (delete-window win)
      (if (get-buffer name)
          (pop-to-buffer name)
        (let ((default-directory (or (and (project-current) (project-root (project-current))) default-directory)))
          (let ((eat-buffer-name name)) (eat)))))))

(defun forge-term--in (split)
  (let ((default-directory default-directory))
    (select-window (funcall split))
    (let ((eat-buffer-name (generate-new-buffer-name "*eat*"))) (eat))))

(defun forge-term-below () "A terminal under this window." (interactive) (forge-term--in #'split-window-below))
(defun forge-term-beside () "A terminal beside this window." (interactive) (forge-term--in #'split-window-right))

(defun forge-term-project ()
  "A terminal at the project root."
  (interactive)
  (let ((default-directory (project-root (project-current t))))
    (eat)))

(provide 'forge-term)
