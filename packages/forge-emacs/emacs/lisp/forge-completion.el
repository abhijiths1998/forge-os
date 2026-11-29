;;; forge-completion.el --- Finding things, and word prediction -*- lexical-binding: t -*-
;; The minibuffer: Vertico (a vertical list), Orderless (type words in any
;; order), Marginalia (notes beside each item), Consult (search and
;; preview), Embark (actions on whatever is under the cursor or selected).
;; In buffers: Corfu pops up suggestions from the language server, the
;; words in your open buffers, file paths and a dictionary (Cape), and
;; completion-preview shows the likeliest one inline in grey: Tab takes it.

;; --- Minibuffer -------------------------------------------------------------
(require 'vertico)
(setq vertico-cycle t vertico-count 14 vertico-resize nil)
(vertico-mode 1)
(require 'vertico-directory)
(keymap-set vertico-map "DEL" #'vertico-directory-delete-char)
(keymap-set vertico-map "M-DEL" #'vertico-directory-delete-word)
(keymap-set vertico-map "C-j" #'vertico-next)
(keymap-set vertico-map "C-k" #'vertico-previous)
(add-hook 'rfn-eshadow-update-overlay-hook #'vertico-directory-tidy)

(require 'orderless)
(setq completion-styles '(orderless basic)
      completion-category-defaults nil
      completion-category-overrides '((file (styles partial-completion orderless))
                                      (eglot (styles orderless))
                                      (eglot-capf (styles orderless)))
      orderless-matching-styles '(orderless-literal orderless-regexp orderless-initialism orderless-flex)
      completion-ignore-case t
      read-file-name-completion-ignore-case t
      read-buffer-completion-ignore-case t)

(require 'marginalia)
(marginalia-mode 1)
(require 'nerd-icons-completion)
(nerd-icons-completion-mode 1)
(add-hook 'marginalia-mode-hook #'nerd-icons-completion-marginalia-setup)

(require 'consult)
(setq consult-narrow-key "<"
      consult-preview-key '(:debounce 0.2 any)
      consult-ripgrep-args
      "rg --null --line-buffered --color=never --max-columns=1000 --path-separator / --smart-case --no-heading --with-filename --line-number --search-zip --hidden --glob !.git/"
      xref-show-xrefs-function #'consult-xref
      xref-show-definitions-function #'consult-xref
      register-preview-function #'consult-register-format)
(setq completion-in-region-function #'consult-completion-in-region)
(global-set-key [remap switch-to-buffer] #'consult-buffer)
(global-set-key [remap goto-line] #'consult-goto-line)
(global-set-key [remap yank-pop] #'consult-yank-pop)
(global-set-key [remap imenu] #'consult-imenu)

(require 'embark)
(require 'embark-consult)
(setq prefix-help-command #'embark-prefix-help-command
      embark-indicators '(embark-minimal-indicator embark-highlight-indicator embark-isearch-highlight-indicator))
(global-set-key (kbd "C-.") #'embark-act)
(global-set-key (kbd "M-.") #'embark-dwim)
(keymap-set minibuffer-local-map "C-." #'embark-act)
(keymap-set minibuffer-local-map "C-c C-e" #'embark-export)  ; edit search results in place
(add-hook 'embark-collect-mode-hook #'consult-preview-at-point-mode)

;; --- In-buffer completion: Corfu + Cape -------------------------------------
(require 'corfu)
(setq corfu-auto t
      corfu-auto-delay 0.12
      corfu-auto-prefix 2
      corfu-cycle t
      corfu-preselect 'prompt
      corfu-quit-no-match 'separator
      corfu-on-exact-match 'show
      corfu-scroll-margin 4
      corfu-max-width 90
      corfu-popupinfo-delay '(0.4 . 0.2)
      tab-always-indent 'complete
      text-mode-ispell-word-completion nil)
(global-corfu-mode 1)
(require 'corfu-popupinfo)
(corfu-popupinfo-mode 1)
(require 'corfu-history)
(corfu-history-mode 1)
(add-to-list 'savehist-additional-variables 'corfu-history)
(keymap-set corfu-map "C-j" #'corfu-next)
(keymap-set corfu-map "C-k" #'corfu-previous)
(keymap-set corfu-map "RET" #'corfu-insert)
;; Corfu in the minibuffer too (M-: and friends), unless Vertico is there.
(add-hook 'minibuffer-setup-hook
          (lambda () (unless (bound-and-true-p vertico--input) (setq-local corfu-auto nil) (corfu-mode 1))))
(require 'nerd-icons-corfu)
(add-to-list 'corfu-margin-formatters #'nerd-icons-corfu-formatter)

(require 'cape)
(defconst forge-dictionary
  (seq-find #'file-exists-p '("/usr/share/dict/words" "/usr/share/hunspell/en_US.dic"))
  "A word list for word prediction in prose.")
(setq cape-dict-file forge-dictionary
      cape-dabbrev-min-length 3
      dabbrev-case-fold-search t
      dabbrev-ignored-buffer-regexps '("\\` " "\\*Messages\\*"))

(defun forge-completion--prose ()
  "Prose: words from open buffers, then the dictionary, then file paths."
  (setq-local completion-at-point-functions
              (list (cape-capf-super #'cape-dabbrev #'cape-dict) #'cape-file)))

(defun forge-completion--code ()
  "Code: the mode's own (or the language server's) completions merged with
words from open buffers, so names the server can't see still come up."
  (add-hook 'completion-at-point-functions #'cape-file 20 t)
  (add-hook 'completion-at-point-functions #'cape-dabbrev 30 t)
  (add-hook 'completion-at-point-functions #'cape-keyword 40 t))

(add-hook 'text-mode-hook #'forge-completion--prose)
(add-hook 'prog-mode-hook #'forge-completion--code)
(add-hook 'conf-mode-hook #'forge-completion--code)

;; --- Inline word prediction ------------------------------------------------
;; completion-preview (Emacs 31) shows the top candidate in grey after the
;; cursor as you type; Tab accepts it, M-n/M-p cycle the others, and Corfu's
;; popup still opens when there's a real choice to make.
(require 'completion-preview)
(setq completion-preview-minimum-symbol-length 2
      completion-preview-idle-delay 0.08
      completion-preview-exact-match-only nil)
(keymap-set completion-preview-active-mode-map "TAB" #'completion-preview-insert)
(keymap-set completion-preview-active-mode-map "M-n" #'completion-preview-next-candidate)
(keymap-set completion-preview-active-mode-map "M-p" #'completion-preview-prev-candidate)
(global-completion-preview-mode 1)

(provide 'forge-completion)
