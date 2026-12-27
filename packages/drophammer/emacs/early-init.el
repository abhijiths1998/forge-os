;;; early-init.el --- Drophammer, before the first frame -*- lexical-binding: t -*-
;; loaded by the stub drophammer writes into its state folder.
;; Keeps startup quick and the first frame plain, so it never flashes white.

(setq gc-cons-threshold most-positive-fixnum
      gc-cons-percentage 0.6)
(add-hook 'emacs-startup-hook
          (lambda () (setq gc-cons-threshold (* 64 1024 1024) gc-cons-percentage 0.1)))

;; Every package is vendored and loaded by forge-packages.el; package.el
;; never runs and never reaches the network.
(setq package-enable-at-startup nil
      package-quickstart nil)

;; Native compilation of the vendored packages happens in the background,
;; once, into the user's own cache.
(setq native-comp-async-report-warnings-errors 'silent
      native-comp-jit-compilation t)
(when (fboundp 'startup-redirect-eln-cache)
  (startup-redirect-eln-cache
   (expand-file-name
    ;; Named like the state folder: forge-emacs where it predates Drophammer.
    (concat (file-name-nondirectory (directory-file-name user-emacs-directory)) "/eln/")
    (or (getenv "XDG_CACHE_HOME") "~/.cache/"))))

(setq frame-inhibit-implied-resize t
      frame-resize-pixelwise t
      inhibit-startup-screen t
      inhibit-startup-echo-area-message user-login-name
      initial-scratch-message nil
      use-dialog-box nil
      use-file-dialog nil)

(push '(menu-bar-lines . 0) default-frame-alist)
(push '(tool-bar-lines . 0) default-frame-alist)
(push '(vertical-scroll-bars) default-frame-alist)
(push '(internal-border-width . 12) default-frame-alist)
;; Dark until the Forge theme paints itself (forge-theme.el).
(push '(background-color . "#1b1d2b") default-frame-alist)
(push '(foreground-color . "#e8e9f3") default-frame-alist)
;; The Nerd Font Forge OS ships, so icons and powerline glyphs line up.
(push '(font . "JetBrainsMono Nerd Font-12") default-frame-alist)
