;;; agent-shell-studio-test.el --- Tests for agent-shell-studio -*- lexical-binding: t -*-

;;; Commentary:

;; The sessions here are real ones of agent-shell, with fake-agent.py in
;; place of an agent.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'agent-shell-studio)
(require 'agent-shell-mock-agent)

(defconst agent-shell-studio-test--agent
  (expand-file-name "fake-agent.py" (file-name-directory
                                     (or load-file-name buffer-file-name))))

(defun agent-shell-studio-test--wait (predicate)
  "Wait until PREDICATE returns non-nil, and return that; fail after 20 s."
  (let ((end (+ (float-time) 20)) value)
    (while (not (or (setq value (funcall predicate)) (> (float-time) end)))
      (accept-process-output nil 0.05))
    (or value (ert-fail "Timed out"))))

(defmacro agent-shell-studio-test--with-session (prompt status &rest body)
  "Run BODY in a session sent PROMPT, once its status is STATUS."
  (declare (indent 2))
  `(let* ((directory (file-name-as-directory (make-temp-file "studio" t)))
          (default-directory directory)
          (agent-shell-mock-agent-acp-command
           (list "python3" agent-shell-studio-test--agent))
          (agent-shell-session-strategy 'new)
          (shell (agent-shell-start
                  :config (agent-shell-mock-agent-make-agent-config))))
     (unwind-protect
         (with-current-buffer shell
           (agent-shell-studio-test--wait
            (lambda () (and (agent-shell-initialized-p)
                            (eq (agent-shell-status) 'ready))))
           (agent-shell-insert :text ,prompt :submit t :shell-buffer shell)
           (agent-shell-studio-test--wait
            (lambda () (and (string-search "Command" (buffer-string))
                            (eq (agent-shell-status) ,status))))
           ,@body)
       (let ((kill-buffer-query-functions nil))
         (kill-buffer shell))
       (delete-directory directory t))))

(defmacro agent-shell-studio-test--with-mode (&rest body)
  "Run BODY with `agent-shell-studio-mode' on."
  (declare (indent 0))
  `(unwind-protect (progn (agent-shell-studio-mode 1) ,@body)
     (agent-shell-studio-mode -1)))

(defun agent-shell-studio-test--names ()
  "Return the text of the overlays drawing names in the current buffer."
  (mapconcat (lambda (overlay)
               (concat (overlay-get overlay 'before-string)
                       (let ((display (overlay-get overlay 'display)))
                         (and (stringp display) display))))
             (sort (overlays-in (point-min) (point-max))
                   (lambda (a b) (< (overlay-start a) (overlay-start b))))
             ""))

(defun agent-shell-studio-test--header (width)
  "Return the text of the current session's header, WIDTH columns wide."
  (cl-letf (((symbol-function 'window-width) (lambda (&rest _) width)))
    (substring-no-properties (eval (cadr header-line-format) t))))

(ert-deftest agent-shell-studio-mode-restores-everything ()
  (let ((before (mapcar (lambda (option) (default-value (car option)))
                        agent-shell-studio--options)))
    (agent-shell-studio-test--with-mode
      (agent-shell-studio-mode 1)
      (should (eq (default-value 'agent-shell-chat-label-function)
                  'agent-shell-studio--label)))
    (should (equal before (mapcar (lambda (option) (default-value (car option)))
                                  agent-shell-studio--options)))
    (should-not (advice-member-p #'agent-shell-studio--render-header
                                 agent-shell-studio--header-function))
    (should-not (memq 'agent-shell-studio--setup
                      (default-value 'agent-shell-mode-hook)))))

(ert-deftest agent-shell-studio-header-function-exists ()
  "Fail when an update of agent-shell renames the function advised."
  (should (fboundp agent-shell-studio--header-function)))

(ert-deftest agent-shell-studio-tool-label-says-what-failed ()
  (should (string-suffix-p "Read" (agent-shell-studio--tool-label "completed" "read")))
  (should (string-suffix-p "Edit failed"
                           (agent-shell-studio--tool-label "failed" "edit")))
  (should (agent-shell-studio--tool-label "completed" "something_new"))
  (should (agent-shell-studio--tool-label "pending" nil))
  (should-not (agent-shell-studio--tool-label nil nil)))

(ert-deftest agent-shell-studio-draws-a-conversation ()
  (agent-shell-studio-test--with-mode
    (agent-shell-studio-test--with-session "Why?" 'ready
      (let ((names (agent-shell-studio-test--names)))
        (should (string-search "You" names))
        (should (string-search "Mock" names))
        (should-not (string-search " Me " names)))
      (should (string-search "Command failed" (buffer-string)))
      (should (string-match-p "Big 100%%.*29%% context.*Ready"
                              (agent-shell-studio-test--header 120))))))

(ert-deftest agent-shell-studio-header-drops-what-does-not-fit ()
  (agent-shell-studio-test--with-mode
    (agent-shell-studio-test--with-session "Why?" 'ready
      (let ((header (agent-shell-studio-test--header 30)))
        (should (<= (string-width header) 30))
        (should (string-search "Mock" header))
        (should (string-search "Ready" header))
        (should-not (string-search "Default" header))))))

(ert-deftest agent-shell-studio-header-says-when-you-are-needed ()
  (agent-shell-studio-test--with-mode
    (agent-shell-studio-test--with-session "please ask" 'blocked
      (should (string-search "Needs you" (agent-shell-studio-test--header 120))))))

(ert-deftest agent-shell-studio-changes-open-conversations ()
  (agent-shell-studio-test--with-session "Why?" 'ready
    (should (string-search " Me " (agent-shell-studio-test--names)))
    (let ((text (buffer-substring-no-properties (point-min) (point-max))))
      (agent-shell-studio-test--with-mode
        (should (string-search "You" (agent-shell-studio-test--names)))
        (should agent-shell-studio--cookies)
        (should (equal text (buffer-substring-no-properties (point-min) (point-max)))))
      (should (string-search " Me " (agent-shell-studio-test--names)))
      (should-not buffer-display-table)
      (should-not agent-shell-studio--cookies)
      (should (equal text (buffer-substring-no-properties (point-min) (point-max)))))))

;;;; Code blocks

(defun agent-shell-studio-test--colored-p (markdown string)
  "Return non-nil if STRING in MARKDOWN has a syntax color once converted."
  (let ((text (agent-shell-markdown-convert markdown)))
    (seq-some (lambda (face) (string-prefix-p "font-lock-" (format "%s" face)))
              (ensure-list (get-text-property (string-search string text)
                                              'face text)))))

(ert-deftest agent-shell-studio-colors-more-languages ()
  (let ((bash "```bash\nif true; then ls; fi\n```\n")
        (before agent-shell-markdown-language-mapping))
    (should-not (agent-shell-studio-test--colored-p bash "then"))
    (agent-shell-studio-test--with-mode
      (should (agent-shell-studio-test--colored-p bash "then"))
      (should (agent-shell-studio-test--colored-p
               "```python\nreturn 1\n```\n" "return"))
      (should-not (agent-shell-studio-test--colored-p
                   "```nosuch\nreturn 1\n```\n" "return")))
    (should (equal before agent-shell-markdown-language-mapping))))

(ert-deftest agent-shell-studio-keeps-your-languages ()
  (let ((agent-shell-markdown-language-mapping '(("bash" . "text"))))
    (agent-shell-studio-test--with-mode
      (should-not (agent-shell-studio-test--colored-p
                   "```bash\nif true; then ls; fi\n```\n" "then")))
    (should (equal agent-shell-markdown-language-mapping '(("bash" . "text"))))))

(ert-deftest agent-shell-studio-never-asks-for-a-grammar ()
  "A mode that wants to install a grammar is not used."
  (cl-letf (((symbol-function 'fake-ts-mode)
             (lambda () (y-or-n-p "Install it?"))))
    (should-not (agent-shell-studio--tree-sitter-mode-p 'fake-ts-mode))
    (should (equal "fake" (agent-shell-studio--language-mode "fake"))))
  (should-not (agent-shell-studio--tree-sitter-mode-p 'nosuch-ts-mode)))

(provide 'agent-shell-studio-test)

;;; agent-shell-studio-test.el ends here
