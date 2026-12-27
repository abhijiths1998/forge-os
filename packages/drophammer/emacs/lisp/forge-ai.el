;;; forge-ai.el --- The local model (Ollama) in the editor -*- lexical-binding: t -*-
;; Everything runs on this computer through Ollama (the same one Forge Mind
;; uses); nothing leaves the machine. Under SPC a:
;;   a  chat              r  rewrite the selection (shows a diff first)
;;   e  explain selection d  explain the problem under the cursor
;;   c  commit message    M  pick a model
;;   p  inline code suggestions: needs a fill-in-the-middle code model
;;      (ollama pull qwen2.5-coder:1.5b); off until you turn it on.
;; Models come from Ollama itself, so a newly pulled one just shows up.

(require 'gptel)
(require 'url)

(defvar forge-ai-host "localhost:11434" "Where Ollama listens.")

(defun forge-ai--models ()
  "Ollama's installed models, newest first; nil if it isn't running."
  (condition-case nil
      (let ((url-request-method "GET")
            (url-show-status nil))
        (with-current-buffer (url-retrieve-synchronously (format "http://%s/api/tags" forge-ai-host) t t 1.5)
          (goto-char url-http-end-of-headers)
          (prog1 (mapcar (lambda (m) (intern (gethash "name" m)))
                         (gethash "models" (json-parse-buffer)))
            (kill-buffer))))
    (error nil)))

(defvar forge-ai-backend nil)

(defun forge-ai-ready ()
  "Set gptel up for Ollama; return non-nil when there is a model to use."
  (let ((models (forge-ai--models)))
    (if (null models)
        (progn (message "The local model isn't running: systemctl start ollama (and ollama pull qwen3:4b)") nil)
      (setq forge-ai-backend
            (gptel-make-ollama "Ollama"
              :host forge-ai-host :stream t :models models
              ;; qwen3 thinks out loud by default; editor tasks want the answer.
              :request-params '(:think :json-false :options (:num_ctx 8192))))
      (setq gptel-backend forge-ai-backend)
      (unless (memq gptel-model models)
        (setq gptel-model (or (seq-find (lambda (m) (string-match-p "coder" (symbol-name m))) models)
                              (car models))))
      t)))

(setq gptel-default-mode 'org-mode
      gptel-include-reasoning nil
      gptel-use-tools nil
      gptel-expert-commands t
      gptel-display-buffer-action '(pop-to-buffer-same-window)
      gptel-directives
      '((default . "You are a concise programming assistant inside Emacs on Forge OS (Arch Linux). Answer directly. Use code blocks for code.")
        (rewrite . "Rewrite the code as asked. Output only the new code, no fences, no explanation.")
        (explain . "Explain what this code does, briefly, for a programmer. Point out bugs if you see any.")))

(defun forge-ai-chat ()
  "Open the chat with the local model."
  (interactive)
  (when (forge-ai-ready)
    (switch-to-buffer (gptel "*Forge AI*"))
    (evil-insert-state)))

(defun forge-ai-pick-model ()
  "Choose which installed model to use."
  (interactive)
  (when (forge-ai-ready)
    (setq gptel-model
          (intern (completing-read "Model: " (mapcar #'symbol-name (gptel-backend-models forge-ai-backend))
                                   nil t nil nil (symbol-name gptel-model))))
    (message "Using %s" gptel-model)))

(defun forge-ai-rewrite ()
  "Rewrite the selection as you describe; you see a diff before it lands."
  (interactive)
  (unless (use-region-p) (user-error "Select the code first"))
  (when (forge-ai-ready) (call-interactively #'gptel-rewrite)))

(defun forge-ai--ask (prompt directive title)
  "Send PROMPT with DIRECTIVE; stream the answer into a side window."
  (when (forge-ai-ready)
    (let ((buf (get-buffer-create "*Forge AI: answer*")))
      (with-current-buffer buf
        (let ((inhibit-read-only t)) (erase-buffer) (insert "* " title "\n\n"))
        (org-mode) (visual-line-mode 1))
      (display-buffer buf '((display-buffer-in-side-window) (side . right) (window-width . 0.4)))
      (gptel-request prompt
        :system (alist-get directive gptel-directives)
        :stream t
        :buffer buf
        :position (with-current-buffer buf (point-max-marker))))))

(defun forge-ai-explain ()
  "Explain the selection (or this function)."
  (interactive)
  (let ((code (if (use-region-p)
                  (buffer-substring-no-properties (region-beginning) (region-end))
                (save-excursion (mark-defun) (buffer-substring-no-properties (region-beginning) (region-end))))))
    (forge-ai--ask (format "Language: %s\n\n%s" (string-remove-suffix "-ts-mode" (symbol-name major-mode)) code)
                   'explain "Explanation")))

(defun forge-ai-explain-problem ()
  "Explain the lint/compiler problem under the cursor and suggest a fix."
  (interactive)
  (let ((diags (flymake-diagnostics (line-beginning-position) (line-end-position))))
    (unless diags (user-error "No problem on this line"))
    (let* ((beg (save-excursion (forward-line -8) (point)))
           (end (save-excursion (forward-line 8) (point)))
           (code (buffer-substring-no-properties beg end)))
      (forge-ai--ask
       (format "File: %s (%s)\nProblem(s) on the marked line:\n%s\n\nCode around it:\n%s\n\nExplain the problem and show the fix."
               (buffer-name) major-mode
               (mapconcat #'flymake-diagnostic-text diags "\n")
               code)
       'default "The problem"))))

(defun forge-ai-commit-message ()
  "Write a commit message for the staged changes into this commit buffer."
  (interactive)
  (let ((diff (shell-command-to-string "git diff --cached --stat; git diff --cached --no-color | head -c 12000")))
    (when (string-blank-p diff) (user-error "Nothing is staged"))
    (when (forge-ai-ready)
      (let ((buf (current-buffer)))
        (message "Writing a commit message…")
        (gptel-request
            (concat "Write a git commit message for this diff: a summary line under 72 characters, "
                    "a blank line, then a short body of what changed and why. Plain text, no markdown fences.\n\n" diff)
          :system "You write clear, factual git commit messages."
          :callback (lambda (resp info)
                      (if (stringp resp)
                          (with-current-buffer buf
                            (save-excursion (goto-char (point-min)) (insert (string-trim resp) "\n")))
                        (message "No answer: %s" (plist-get info :status)))))))))

;; --- Inline suggestions (Minuet) -------------------------------------------
(defun forge-ai--fim-model ()
  (seq-find (lambda (m) (string-match-p "coder\\|starcoder\\|codellama\\|codegemma\\|deepseek-coder" (symbol-name m)))
            (forge-ai--models)))

(defun forge-ai-toggle-inline ()
  "Turn grey AI code suggestions on or off in code buffers (Tab-free:
M-a accepts, M-] / M-[ cycle). Needs a code model in Ollama."
  (interactive)
  (require 'minuet)
  (if (bound-and-true-p minuet-auto-suggestion-mode)
      (progn (minuet-auto-suggestion-mode -1)
             (remove-hook 'prog-mode-hook #'minuet-auto-suggestion-mode)
             (message "AI suggestions off"))
    (let ((model (forge-ai--fim-model)))
      (if (not model)
          (message "No code model in Ollama: run `ollama pull qwen2.5-coder:1.5b`, then try again")
        (setq minuet-provider 'openai-fim-compatible
              minuet-n-completions 1
              minuet-context-window 2048
              minuet-auto-suggestion-debounce-delay 0.35)
        (plist-put minuet-openai-fim-compatible-options :end-point (format "http://%s/v1/completions" forge-ai-host))
        (plist-put minuet-openai-fim-compatible-options :name "Ollama")
        (plist-put minuet-openai-fim-compatible-options :api-key "TERM")
        (plist-put minuet-openai-fim-compatible-options :model (symbol-name model))
        (minuet-set-optional-options minuet-openai-fim-compatible-options :max_tokens 64)
        (keymap-set minuet-active-mode-map "M-a" #'minuet-accept-suggestion)
        (keymap-set minuet-active-mode-map "M-]" #'minuet-next-suggestion)
        (keymap-set minuet-active-mode-map "M-[" #'minuet-previous-suggestion)
        (add-hook 'prog-mode-hook #'minuet-auto-suggestion-mode)
        (minuet-auto-suggestion-mode 1)
        (message "AI suggestions on with %s" model)))))

;; In a commit buffer, SPC a c is one keystroke away; mention it.
(with-eval-after-load 'git-commit
  (add-hook 'git-commit-setup-hook
            (lambda () (message "SPC a c drafts the message with the local model"))))

(provide 'forge-ai)
