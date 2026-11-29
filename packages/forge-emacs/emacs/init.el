;;; init.el --- Forge Emacs -*- lexical-binding: t -*-
;; Forge OS's Emacs: Evil, LSP, linting, completion, file management, git
;; and the local model, ready to use and offline. Each part is a module in
;; lisp/; your own settings go in ~/.config/forge/emacs/user.el (loaded
;; last, so it wins). The modules are listed in the README.

(defconst forge-emacs-root
  (file-name-directory (or load-file-name buffer-file-name))
  "Where Forge Emacs is installed (FORGE_EMACS_ROOT).")

(add-to-list 'load-path (expand-file-name "lisp" forge-emacs-root))

(defconst forge-emacs-user-file
  (expand-file-name "forge/emacs/user.el" (or (getenv "XDG_CONFIG_HOME") "~/.config"))
  "Your own settings, loaded after Forge Emacs.")

;; Customize writes here, not into init.el (which is read-only anyway).
(setq custom-file (expand-file-name "custom.el" user-emacs-directory))

(defvar forge-emacs-modules
  '(forge-packages forge-core forge-theme forge-ui forge-evil forge-keys
    forge-completion forge-lsp forge-lang forge-files forge-git forge-term
    forge-ai forge-dashboard forge-tutorial)
  "Modules Forge Emacs loads, in order.")

(dolist (m forge-emacs-modules)
  (condition-case err
      (require m)
    (error (display-warning 'forge-emacs (format "%s failed to load: %s" m (error-message-string err)) :error))))

(when (file-exists-p custom-file)
  (load custom-file nil t))
(when (file-exists-p forge-emacs-user-file)
  (load forge-emacs-user-file nil t))
