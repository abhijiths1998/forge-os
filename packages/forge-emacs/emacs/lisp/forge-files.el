;;; forge-files.el --- File management: Dirvish, projects, finding -*- lexical-binding: t -*-
;; Dirvish turns Dired into a file manager: a side tree (SPC e), full
;; windows with previews (SPC d), icons, sizes, git status, and every Dired
;; command (copy, move, rename many at once with wdired, compress…).
;; Projects are anything git (or a .project file) marks; SPC p.

(require 'dired)
(setq dired-listing-switches "-l --almost-all --human-readable --group-directories-first --no-group"
      dired-dwim-target t                 ; copy/move to the other window's folder
      dired-recursive-copies 'always
      dired-recursive-deletes 'top
      dired-kill-when-opening-new-dired-buffer t
      dired-auto-revert-buffer t
      dired-create-destination-dirs 'ask
      dired-clean-confirm-killing-deleted-buffers nil
      delete-by-moving-to-trash t         ; deletes go to the trash, never gone
      dired-mouse-drag-files t
      wdired-allow-to-change-permissions t)
(add-hook 'dired-mode-hook #'dired-hide-details-mode)

(require 'dirvish)
(setq dirvish-attributes '(nerd-icons subtree-state collapse git-msg file-time file-size)
      dirvish-mode-line-format '(:left (sort symlink) :right (omit yank index))
      dirvish-side-width 34
      dirvish-subtree-state-style 'nerd
      dirvish-preview-dispatchers '(image gif video audio epub archive pdf)
      dirvish-quick-access-entries
      '(("h" "~/" "Home") ("d" "~/Downloads/" "Downloads") ("p" "~/Projects/" "Projects")
        ("D" "~/Documents/" "Documents") ("c" "~/.config/" "Config") ("t" "~/.local/share/Trash/files/" "Trash")))
(dirvish-override-dired-mode 1)
(dirvish-side-follow-mode 1)

(with-eval-after-load 'dirvish
  (evil-define-key 'normal dirvish-mode-map
    (kbd "TAB") #'dirvish-subtree-toggle
    "h" #'dired-up-directory
    "l" #'dired-find-file
    "a" #'dirvish-quick-access
    "f" #'dirvish-fd
    "s" #'dirvish-quicksort
    "y" #'dirvish-yank-menu
    "?" #'dirvish-dispatch
    "q" #'dirvish-quit
    (kbd "M-l") #'dirvish-ls-switches-menu
    (kbd "M-m") #'dirvish-mark-menu
    (kbd "M-e") #'dirvish-emerge-menu))

(defun forge-explorer ()
  "Toggle the side file tree at the project root."
  (interactive)
  (dirvish-side))

(defun forge-explorer-here ()
  "The file manager on this file's folder, with the cursor on it."
  (interactive)
  (dired-jump))

(defun forge-find-file ()
  "Files in this project (fd), or under this folder outside a project."
  (interactive)
  (if (project-current) (project-find-file) (consult-fd default-directory)))

(defun forge-copy-path ()
  "Copy this file's path (relative to the project when inside one)."
  (interactive)
  (let* ((f (or buffer-file-name default-directory))
         (p (project-current))
         (s (if p (file-relative-name f (project-root p)) (abbreviate-file-name f))))
    (kill-new s)
    (message "Copied %s" s)))

(defun forge-delete-this-file ()
  "Move this file to the trash and close it."
  (interactive)
  (let ((f buffer-file-name))
    (unless f (user-error "This buffer has no file"))
    (when (y-or-n-p (format "Move %s to the trash? " (file-name-nondirectory f)))
      (move-file-to-trash f)
      (kill-buffer)
      (message "Trashed %s" (file-name-nondirectory f)))))

;; Projects
(setq project-switch-commands '((project-find-file "file" ?f)
                                (consult-ripgrep "search" ?s)
                                (project-dired "folder" ?d)
                                (magit-project-status "git" ?g)
                                (forge-term-project "terminal" ?t))
      project-vc-extra-root-markers '(".project" "Cargo.toml" "pubspec.yaml" "pyproject.toml"))
(setq consult-fd-args '((if (executable-find "fdfind" 'remote) "fdfind" "fd")
                        "--full-path --color=never --hidden --exclude .git"))

(provide 'forge-files)
