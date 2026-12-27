;;; forge-ui.el --- Looks: mode line, icons, numbers, which-key -*- lexical-binding: t -*-

(require 'nerd-icons)
(setq nerd-icons-font-family "JetBrainsMono Nerd Font")

(set-face-attribute 'default nil :family "JetBrainsMono Nerd Font" :height 120)
(set-face-attribute 'fixed-pitch nil :family "JetBrainsMono Nerd Font")
(set-face-attribute 'variable-pitch nil :family "Inter" :height 1.0)

(setq-default line-spacing 0.12)
(setq display-line-numbers-type 'relative
      display-line-numbers-width-start t
      window-divider-default-right-width 1
      window-divider-default-bottom-width 1
      window-divider-default-places t
      x-underline-at-descent-line t
      blink-cursor-mode nil)
(window-divider-mode 1)
(blink-cursor-mode -1)
(dolist (hook '(prog-mode-hook conf-mode-hook text-mode-hook))
  (add-hook hook #'display-line-numbers-mode)
  (add-hook hook #'hl-line-mode))
(add-hook 'prog-mode-hook (lambda () (setq-local show-trailing-whitespace t)))

;; Which-key (built into Emacs 31): every prefix explains itself.
(setq which-key-idle-delay 0.35
      which-key-idle-secondary-delay 0.05
      which-key-sort-order 'which-key-key-order-alpha
      which-key-add-column-padding 2
      which-key-max-description-length 36
      which-key-separator "  ")
(which-key-mode 1)

;; --- The mode line ---------------------------------------------------------
;; One line, drawn from the palette: Evil state | file (+ modified) | git
;; branch · problems · LSP | position | major mode.

(defun forge-ml--state ()
  (if (not (bound-and-true-p evil-local-mode)) ""
    (let ((name (pcase evil-state ('normal "NORMAL") ('insert "INSERT") ('visual "VISUAL")
                       ('replace "REPLACE") ('operator "OP") ('emacs "EMACS") ('motion "MOTION")
                       (_ (upcase (symbol-name evil-state)))))
          (col (pcase evil-state ('insert :green) ('visual :magenta) ('replace :red) ('emacs :magenta)
                      (_ :accent))))
      (propertize (format " %s " name)
                  'face `(:background ,(plist-get forge-theme-palette col)
                          :foreground ,(plist-get forge-theme-palette :bg) :weight bold)))))

(defun forge-ml--file ()
  (concat (when-let* ((f (buffer-file-name)))
            (concat (nerd-icons-icon-for-file f) " "))
          (propertize (buffer-name) 'face 'mode-line-buffer-id)
          (cond (buffer-read-only (propertize "  " 'face 'warning))
                ((and (buffer-file-name) (buffer-modified-p)) (propertize " ●" 'face 'mode-line-emphasis)))))

(defun forge-ml--git ()
  (when (and vc-mode (buffer-file-name))
    (let ((branch (replace-regexp-in-string "\\`[^:-]*[:-]" "" (substring-no-properties vc-mode))))
      (propertize (concat "  " branch) 'face 'mode-line-highlight))))

(defun forge-ml--problems ()
  (when (bound-and-true-p flymake-mode)
    (let ((e 0) (w 0))
      (dolist (d (flymake-diagnostics))
        (pcase (flymake-diagnostic-type d)
          ((or :error 'eglot-error) (cl-incf e))
          ((or :warning 'eglot-warning) (cl-incf w))))
      (concat (unless (zerop e) (propertize (format "  %d" e) 'face 'error))
              (unless (zerop w) (propertize (format "  %d" w) 'face 'warning))))))

(defun forge-ml--lsp ()
  (when (and (fboundp 'eglot-current-server) (eglot-current-server))
    (propertize "  LSP" 'face 'mode-line-emphasis)))

(defun forge-ml--ai ()
  (when (bound-and-true-p gptel-mode) (propertize "  AI" 'face 'mode-line-emphasis)))

(setq-default
 mode-line-format
 '((:eval (forge-ml--state))
   " "
   (:eval (forge-ml--file))
   (:eval (forge-ml--git))
   (:eval (forge-ml--problems))
   mode-line-format-right-align
   (:eval (forge-ml--ai))
   (:eval (forge-ml--lsp))
   "  %l:%c  "
   (:eval (propertize (format-mode-line mode-name) 'face 'shadow))
   "  "))

(provide 'forge-ui)
