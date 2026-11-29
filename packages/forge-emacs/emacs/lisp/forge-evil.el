;;; forge-evil.el --- Vim keys everywhere -*- lexical-binding: t -*-

(setq evil-want-keybinding nil          ; evil-collection does the modes
      evil-want-integration t
      evil-want-C-u-scroll t
      evil-want-C-d-scroll t
      evil-want-Y-yank-to-eol t
      evil-undo-system 'undo-redo
      evil-split-window-below t
      evil-vsplit-window-right t
      evil-respect-visual-line-mode t
      evil-symbol-word-search t
      evil-search-module 'evil-search
      evil-ex-search-vim-style-regexp t
      evil-shift-width 4
      evil-echo-state nil)

(require 'evil)
(evil-mode 1)

(require 'evil-collection)
(setq evil-collection-setup-minibuffer nil
      evil-collection-want-unimpaired-p t)
(evil-collection-init)

;; gc / gcc comment, like vim-commentary.
(require 'evil-nerd-commenter)
(evil-define-key '(normal visual) 'global "gc" #'evilnc-comment-operator)

;; Jump anywhere on screen: s + two characters.
(require 'avy)
(setq avy-background t avy-style 'at-full)
(evil-define-key '(normal visual operator) 'global "s" #'avy-goto-char-2)

;; Window moves on C-h/j/k/l, as in Forge Code.
(evil-define-key 'normal 'global
  (kbd "C-h") #'evil-window-left (kbd "C-j") #'evil-window-down
  (kbd "C-k") #'evil-window-up (kbd "C-l") #'evil-window-right
  (kbd "<escape>") (lambda () (interactive) (evil-ex-nohighlight)))

;; Escape quits minibuffers and popups everywhere.
(define-key minibuffer-local-map (kbd "<escape>") #'abort-minibuffers)

(provide 'forge-evil)
