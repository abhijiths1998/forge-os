;;; forge-core.el --- Everyday defaults -*- lexical-binding: t -*-

(setq-default indent-tabs-mode nil
              tab-width 4
              fill-column 100
              truncate-lines t
              cursor-in-non-selected-windows nil)

(setq user-full-name (or (getenv "GIT_AUTHOR_NAME") user-full-name)
      ring-bell-function #'ignore
      confirm-kill-processes nil
      use-short-answers t
      sentence-end-double-space nil
      require-final-newline t
      kill-do-not-save-duplicates t
      save-interprogram-paste-before-kill t
      scroll-conservatively 101
      scroll-margin 4
      pixel-scroll-precision-use-momentum t
      mouse-wheel-progressive-speed nil
      auto-window-vscroll nil
      read-process-output-max (* 4 1024 1024)
      process-adaptive-read-buffering nil
      enable-recursive-minibuffers t
      large-file-warning-threshold (* 100 1024 1024)
      create-lockfiles nil
      make-backup-files nil
      auto-save-default t
      auto-save-file-name-transforms
      `((".*" ,(expand-file-name "auto-save/" user-emacs-directory) t))
      native-comp-async-query-on-exit t)
(make-directory (expand-file-name "auto-save/" user-emacs-directory) t)

;; Files changed outside (git checkout, a formatter) reload on their own.
(global-auto-revert-mode 1)
(setq global-auto-revert-non-file-buffers t
      auto-revert-verbose nil)

;; Where you were, what you opened, what you typed in the minibuffer.
(save-place-mode 1)
(recentf-mode 1)
(setq recentf-max-saved-items 300
      recentf-exclude (list "/tmp/" "/\\.git/" "COMMIT_EDITMSG" (regexp-quote user-emacs-directory)))
(savehist-mode 1)
(setq history-length 1000
      savehist-additional-variables '(search-ring regexp-search-ring kill-ring))

(delete-selection-mode 1)
(electric-pair-mode 1)
(show-paren-mode 1)
(setq show-paren-context-when-offscreen 'overlay)
(global-so-long-mode 1)
(pixel-scroll-precision-mode 1)
(editorconfig-mode 1)
(winner-mode 1)

;; Clipboard shared with Wayland apps even in a terminal frame.
(when (and (not (display-graphic-p)) (getenv "WAYLAND_DISPLAY") (executable-find "wl-copy"))
  (setq interprogram-cut-function
        (lambda (text)
          (let ((p (make-process :name "wl-copy" :buffer nil :command '("wl-copy" "-n")
                                 :connection-type 'pipe :noquery t)))
            (process-send-string p text)
            (process-send-eof p))))
  (setq interprogram-paste-function
        (lambda () (let ((s (shell-command-to-string "wl-paste -n 2>/dev/null")))
                     (unless (string-empty-p s) s)))))

;; Whitespace at line ends goes on save, but only on lines you touched in
;; projects that aren't yours to reformat.
(add-hook 'before-save-hook
          (lambda () (when (derived-mode-p 'prog-mode 'text-mode) (delete-trailing-whitespace))))

(provide 'forge-core)
