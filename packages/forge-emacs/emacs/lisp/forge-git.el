;;; forge-git.el --- Magit and changes in the margin -*- lexical-binding: t -*-

(setq magit-display-buffer-function #'magit-display-buffer-same-window-except-diff-v1
      magit-diff-refine-hunk t
      magit-save-repository-buffers 'dontask
      magit-no-confirm '(stage-all-changes unstage-all-changes)
      magit-define-global-key-bindings nil
      git-commit-summary-max-length 72)

(require 'diff-hl)
(setq diff-hl-draw-borders nil
      diff-hl-show-staged-changes nil
      diff-hl-update-async t)
(global-diff-hl-mode 1)
(diff-hl-flydiff-mode 1)
(add-hook 'dired-mode-hook #'diff-hl-dired-mode)
(unless (display-graphic-p) (diff-hl-margin-mode 1))
(with-eval-after-load 'magit
  (add-hook 'magit-pre-refresh-hook #'diff-hl-magit-pre-refresh)
  (add-hook 'magit-post-refresh-hook #'diff-hl-magit-post-refresh))
(with-eval-after-load 'evil
  (evil-define-key 'normal 'global "]h" #'diff-hl-next-hunk "[h" #'diff-hl-previous-hunk))

(provide 'forge-git)
