;;; forge-dashboard.el --- The start screen -*- lexical-binding: t -*-
;; Recent projects and files, and the keys that matter on day one. Opens
;; when Forge Emacs starts with no file; SPC b s still gives *scratch*.

(defface forge-dashboard-title '((t :weight bold :height 1.6)) "The start screen's title.")
(defface forge-dashboard-key '((t :weight bold)) "Keys and headings on the start screen.")
(defface forge-dashboard-dim '((t :inherit shadow)) "Quiet text on the start screen.")

(define-derived-mode forge-dashboard-mode special-mode "Forge"
  "Forge Emacs' start screen."
  (setq-local cursor-type nil)
  (display-line-numbers-mode -1)
  (hl-line-mode 1))

(defun forge-dashboard--button (label action &optional key)
  (insert-text-button (concat (if key (format "%-4s" key) "    ") label)
                      'action (lambda (_) (funcall action)) 'follow-link t 'face 'default)
  (insert "\n"))

(defun forge-dashboard--center (s)
  (let ((pad (max 0 (/ (- (window-width) (string-width s)) 2))))
    (insert (make-string pad ?\s) s "\n")))

(defun forge-dashboard-render ()
  (let ((inhibit-read-only t)
        (indent (lambda () (insert (make-string (max 0 (/ (- (window-width) 56) 2)) ?\s)))))
    (erase-buffer)
    (insert "\n\n")
    (forge-dashboard--center (propertize "Forge Emacs" 'face 'forge-dashboard-title))
    (forge-dashboard--center (propertize (format "Emacs %s · %d packages · local model %s"
                                                 emacs-version
                                                 (seq-count #'file-directory-p (directory-files forge-elpa-dir t "\\`[^.]" t))
                                                 (if (ignore-errors (forge-ai--models)) "ready" "off"))
                                         'face 'forge-dashboard-dim))
    (insert "\n")
    (dolist (row '(("SPC f f" "find a file" forge-find-file)
                   ("SPC p p" "open a project" project-switch-project)
                   ("SPC e  " "file tree" forge-explorer)
                   ("SPC g g" "git" magit-status)
                   ("SPC a a" "ask the local model" forge-ai-chat)
                   ("SPC h t" "tutorial" forge-tutorial)))
      (funcall indent)
      (insert (propertize (car row) 'face 'forge-dashboard-key) "   ")
      (forge-dashboard--button (nth 1 row) (nth 2 row)))
    (insert "\n")
    (let ((projects (seq-take (project-known-project-roots) 6)))
      (when projects
        (funcall indent) (insert (propertize "Projects" 'face 'forge-dashboard-key) "\n")
        (dolist (p projects)
          (funcall indent)
          (forge-dashboard--button (abbreviate-file-name p)
                                   (let ((p p)) (lambda () (project-switch-project p)))))
        (insert "\n")))
    (funcall indent) (insert (propertize "Recent files" 'face 'forge-dashboard-key) "\n")
    (dolist (f (seq-take recentf-list 8))
      (funcall indent)
      (insert (nerd-icons-icon-for-file f) " ")
      (forge-dashboard--button (abbreviate-file-name f) (let ((f f)) (lambda () (find-file f)))))
    (goto-char (point-min))
    (forward-line 6)))

(defun forge-dashboard ()
  "Show the start screen."
  (interactive)
  (let ((buf (get-buffer-create "*forge*")))
    (with-current-buffer buf
      (forge-dashboard-mode)
      (forge-dashboard-render))
    (switch-to-buffer buf)))

(with-eval-after-load 'evil
  (evil-set-initial-state 'forge-dashboard-mode 'motion)
  (evil-define-key 'motion forge-dashboard-mode-map
    (kbd "RET") #'push-button "j" #'forward-button "k" #'backward-button
    "g" (lambda () (interactive) (forge-dashboard-render)) "q" #'quit-window))

;; Only when started without files (options like --init-directory don't count).
(unless (seq-some (lambda (a) (not (string-prefix-p "-" a))) (cdr command-line-args))
  (setq initial-buffer-choice (lambda () (forge-dashboard) (get-buffer "*forge*"))))
(add-hook 'forge-theme-changed-hook
          (lambda () (when (get-buffer "*forge*") (with-current-buffer "*forge*" (forge-dashboard-render)))))

(provide 'forge-dashboard)
