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
        ;; The names are there for what copies them, drawn as icons.
        (should (string-search "Me" names))
        (should (string-search "Mock" names))
        (should-not (string-search " Me " names))
        (let ((icon (cadr (get-text-property (string-search "Mock" names)
                                             'display names))))
          (should (equal (substring-no-properties icon)
                         (concat " " (substring-no-properties
                                      (nerd-icons-codicon "nf-cod-sparkle")))))
          ;; A click in the margin is looked up in the icon.
          (should (eq (lookup-key (get-text-property 0 'keymap icon)
                                  [left-margin mouse-1])
                      'agent-shell-studio-toggle-response-at-mouse))))
      (should (= left-margin-width agent-shell-studio--margin))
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
        (should-not (string-search " Me " (agent-shell-studio-test--names)))
        (should agent-shell-studio--boxes)
        (should agent-shell-studio--cookies)
        (should (equal text (buffer-substring-no-properties (point-min) (point-max)))))
      (should (string-search " Me " (agent-shell-studio-test--names)))
      (should-not buffer-display-table)
      (should-not agent-shell-studio--cookies)
      (should-not agent-shell-studio--boxes)
      (should (= left-margin-width 0))
      (should (equal text (buffer-substring-no-properties (point-min) (point-max)))))))

;;;; Folding

(defun agent-shell-studio-test--visible ()
  "Return the text of the current buffer that is not hidden."
  (let ((position (point-min)) (text ""))
    (while (< position (point-max))
      (let ((next (next-single-char-property-change position 'invisible)))
        (unless (invisible-p position)
          (setq text (concat text (buffer-substring-no-properties position next))))
        (setq position next)))
    text))

(defun agent-shell-studio-test--send (prompt status)
  "Send PROMPT in the current session and wait until its status is STATUS."
  (let ((count (length (agent-shell-studio--responses))))
    (agent-shell-insert :text prompt :submit t :shell-buffer (current-buffer))
    (agent-shell-studio-test--wait
     (lambda () (and (> (length (agent-shell-studio--responses)) count)
                     (eq (agent-shell-status) status))))
    ;; Let what is drawn after the turn be drawn.
    (accept-process-output nil 0.2)))

(defun agent-shell-studio-test--folded ()
  "Return the prompts of the folded responses."
  (seq-keep (lambda (response)
              (and (agent-shell-studio--fold-of (map-elt response :start))
                   (map-elt response :prompt)))
            (agent-shell-studio--responses)))

(defun agent-shell-studio-test--go-to (prompt)
  "Move to PROMPT."
  (goto-char (map-elt (seq-find (lambda (response) (equal prompt (map-elt response :prompt)))
                                (agent-shell-studio--responses))
                      :start)))

(ert-deftest agent-shell-studio-folds-previous-responses ()
  (agent-shell-studio-test--with-mode
    (agent-shell-studio-test--with-session "First" 'ready
      (agent-shell-studio-test--go-to "First")
      (should-error (agent-shell-studio-toggle-response) :type 'user-error)
      (agent-shell-studio-test--send "Second" 'ready)
      (let ((text (buffer-string))
            (visible (agent-shell-studio-test--visible))
            (names (agent-shell-studio-test--names)))
        (agent-shell-studio-test--go-to "First")
        (search-forward "never reaches")
        (agent-shell-studio-toggle-response)
        (should (equal (agent-shell-studio-test--folded) '("First")))
        (should (string-search "First" (agent-shell-studio-test--visible)))
        (should-not (invisible-p (point)))
        (should (eq (key-binding (kbd "RET")) #'agent-shell-studio-toggle-response))
        (should (string-search "never reaches"
                               (filter-buffer-substring (point-min) (point-max))))
        (should (string-match-p "The cookie is saved.*  3 tool calls, 1 failed"
                               (agent-shell-studio-test--names)))
        (should (= 1 (cl-count-if
                      (lambda (line) (string-search "never reaches" line))
                      (split-string (agent-shell-studio-test--visible) "\n"))))
        (should (equal-including-properties text (buffer-string)))
        ;; Streaming more leaves it folded.
        (agent-shell-studio-test--send "Third" 'ready)
        (should (equal (agent-shell-studio-test--folded) '("First")))
        (should (string-prefix-p (substring-no-properties text 0 -20)
                                 (buffer-substring-no-properties
                                  (point-min) (point-max))))
        (agent-shell-studio-toggle-all-responses)
        (should (equal (agent-shell-studio-test--folded) '("First" "Second")))
        (agent-shell-studio-toggle-all-responses)
        (should-not (agent-shell-studio-test--folded))
        (should (string-prefix-p (substring visible 0 -20)
                                 (agent-shell-studio-test--visible)))
        ;; Without the prompt to type at, which has moved.
        (should (string-prefix-p (substring names 0 -12)
                                 (agent-shell-studio-test--names)))))))

(ert-deftest agent-shell-studio-turning-off-unfolds ()
  (agent-shell-studio-test--with-session "First" 'ready
    (agent-shell-studio-test--with-mode
      (agent-shell-studio-test--send "Second" 'ready)
      (agent-shell-studio-toggle-all-responses)
      (should (agent-shell-studio-test--folded)))
    (should-not agent-shell-studio--folds)
    (should (= 2 (cl-count-if
                  (lambda (line) (string-search "never reaches" line))
                  (split-string (agent-shell-studio-test--visible) "\n"))))
    (should-not (seq-some (lambda (overlay)
                            (overlay-get overlay 'agent-shell-studio-head))
                          (overlays-in (point-min) (point-max))))))

(ert-deftest agent-shell-studio-folds-automatically ()
  (let ((agent-shell-studio-auto-fold t))
    (agent-shell-studio-test--with-mode
      (agent-shell-studio-test--with-session "First" 'ready
        (agent-shell-studio-test--send "Second" 'ready)
        (should (equal (agent-shell-studio-test--folded) '("First")))
        ;; One you unfold stays so.
        (agent-shell-studio-test--go-to "First")
        (agent-shell-studio-toggle-response)
        (agent-shell-studio-test--send "Third" 'ready)
        (should (equal (agent-shell-studio-test--folded) '("Second")))))))

(ert-deftest agent-shell-studio-added-prompt-is-in-the-latest-turn ()
  (let ((agent-shell-studio-auto-fold t))
    (agent-shell-studio-test--with-mode
      (agent-shell-studio-test--with-session "First" 'ready
        (agent-shell-studio-test--send "please wait" 'busy)
        (agent-shell-prompt-steer "Also this")
        (agent-shell-studio-test--wait
         (lambda () (eq (agent-shell-status) 'ready)))
        (accept-process-output nil 0.2)
        (should (string-search "added while working"
                               (agent-shell-studio-test--names)))
        (should (equal (agent-shell-studio-test--folded) '("First")))
        (agent-shell-studio-test--send "Third" 'ready)
        (should (equal (agent-shell-studio-test--folded)
                       '("First" "please wait" "[steer] Also this")))
        (should (string-match-p "No message  4 tool calls, 1 failed"
                                (agent-shell-studio-test--names)))
        (should (string-match-p "Done\\.  1 tool call$"
                                (agent-shell-studio-test--names)))
        (should (string-search "Also this" (agent-shell-studio-test--visible)))))))

;; With too little hidden text to draw each row apart, chat mode draws the
;; label of a response in one piece.

(defun agent-shell-studio-test--whole-labels ()
  "Return the labels of responses that are drawn in one piece."
  (seq-keep (lambda (overlay)
              (let ((text (overlay-get overlay 'before-string)))
                (and (eq (overlay-get overlay 'agent-shell-chat--tag) 'agent)
                     text
                     (string-prefix-p "\n" text)
                     (substring-no-properties text))))
            (overlays-in (point-min) (point-max))))

(ert-deftest agent-shell-studio-added-prompt-has-no-blank-lines ()
  (agent-shell-studio-test--with-mode
    (dolist (case '(("Also this" . "\nMock") ("just answer" . "\nMock  ")))
      (agent-shell-studio-test--with-session "please wait" 'busy
        (agent-shell-prompt-steer (car case))
        (agent-shell-studio-test--wait
         (lambda () (eq (agent-shell-status) 'ready)))
        (accept-process-output nil 0.2)
        (should (equal (agent-shell-studio-test--whole-labels) (list (cdr case))))
        (agent-shell-studio-test--send "Next" 'ready)
        (agent-shell-studio-toggle-all-responses)
        (let ((labels (agent-shell-studio-test--whole-labels)))
          (should (= (length labels) 1))
          (should (string-match-p "\\`\nMock[^\n]*Done\\.[^\n]*\n\\'"
                                  (car labels))))))))

(ert-deftest agent-shell-studio-folds-restored-responses ()
  (let ((agent-shell-studio-auto-fold t)
        (agent-shell-session-restore-verbosity 'full))
    (agent-shell-studio-test--with-mode
      (let* ((directory (file-name-as-directory (make-temp-file "studio" t)))
             (default-directory directory)
             (agent-shell-mock-agent-acp-command
              (list "python3" agent-shell-studio-test--agent))
             (shell (agent-shell-start
                     :config (agent-shell-mock-agent-make-agent-config)
                     :session-id "fake-1")))
        (unwind-protect
            (with-current-buffer shell
              (agent-shell-studio-test--wait #'agent-shell-studio-test--folded)
              (should (equal (agent-shell-studio-test--folded) '("Old one" "Old two")))
              (should (string-match-p "The cookie is saved.*  3 tool calls, 1 failed"
                                     (agent-shell-studio-test--names)))
              (let ((labels (agent-shell-studio-test--whole-labels)))
                (should labels)
                (should-not (seq-some (lambda (label) (string-suffix-p "\n\n" label))
                                      labels)))
              (agent-shell-studio-test--send "New" 'ready)
              (should (equal (agent-shell-studio-test--folded)
                             '("Old one" "Old two" "Old three"))))
          (let ((kill-buffer-query-functions nil))
            (kill-buffer shell))
          (delete-directory directory t))))))

(ert-deftest agent-shell-studio-search-opens-folds ()
  (agent-shell-studio-test--with-mode
    (agent-shell-studio-test--with-session "First" 'ready
      (agent-shell-studio-test--send "Second" 'ready)
      (agent-shell-studio-test--send "Third" 'ready)
      (save-window-excursion
        (switch-to-buffer (current-buffer))
        (agent-shell-studio-toggle-all-responses)
        (goto-char (point-min))
        (let ((search-invisible 'open))
          (isearch-mode t)
          (isearch-yank-string "never reaches")
          (should isearch-success)
          (should (equal (agent-shell-studio-test--folded) '("Second")))
          (isearch-repeat-forward)
          (should-not (agent-shell-studio-test--folded))
          ;; Only the turn the search ends in stays open.
          (isearch-exit)
          (should (equal (agent-shell-studio-test--folded) '("First")))
          (should-not (invisible-p (point))))
        (agent-shell-studio-toggle-all-responses)
        (goto-char (point-min))
        (let ((search-invisible nil))
          (isearch-mode t)
          (isearch-yank-string "never reaches")
          (isearch-exit)
          (should (equal (agent-shell-studio-test--folded) '("First" "Second"))))))))

(ert-deftest agent-shell-studio-moving-skips-folded-text ()
  (agent-shell-studio-test--with-mode
    (agent-shell-studio-test--with-session "First" 'ready
      (agent-shell-studio-test--send "Second" 'ready)
      (agent-shell-studio-test--send "Third" 'ready)
      (agent-shell-studio-toggle-all-responses)
      (dolist (move '(agent-shell-next-item agent-shell-previous-item))
        (goto-char (if (eq move 'agent-shell-next-item) (point-min) (point-max)))
        (let ((inputs (mapcar (lambda (response) (map-elt response :input-start))
                              (agent-shell-studio--responses)))
              last stops)
          (while (not (eql (point) last))
            (setq last (point))
            (funcall move)
            (agent-shell-studio--skip-fold)
            (push (point) stops))
          (ert-info ((format "%s stopped at %S, prompts at %S" move stops inputs))
            (should-not (seq-difference inputs stops))
            (should-not (seq-some (lambda (stop)
                                    (seq-some (lambda (fold)
                                                (< (overlay-start fold) stop
                                                   (overlay-end fold)))
                                              agent-shell-studio--folds))
                                  stops))))))))

(ert-deftest agent-shell-studio-boxes-only-the-prompts ()
  (agent-shell-studio-test--with-mode
    (agent-shell-studio-test--with-session "First" 'ready
      (agent-shell-studio-test--send "Second\nand more" 'ready)
      (should (equal (mapcar (lambda (box)
                               (buffer-substring-no-properties
                                (overlay-start box) (overlay-end box)))
                             agent-shell-studio--boxes)
                     '("First\n" "Second\nand more\n")))
      ;; Wrapped lines have the bar too, in the margin.
      (dolist (box agent-shell-studio--boxes)
        (dolist (property '(line-prefix wrap-prefix))
          (let ((start (overlay-get box property)))
            (should (string-search "agent-shell-studio-prompt-bar"
                                   (format "%S" (get-text-property 1 'display start))))
            (dotimes (index (length start))
              (should (equal (car (get-text-property index 'display start))
                             '(margin left-margin)))))))
      ;; Both were drawn without a box before, while being written.
      (dolist (response (agent-shell-studio--responses))
        (should (seq-some (lambda (overlay)
                            (equal-including-properties
                             (concat (overlay-get overlay 'before-string)
                                     (overlay-get overlay 'display))
                             (agent-shell-studio--prompt-edge)))
                          (overlays-in (map-elt response :start)
                                       (map-elt response :input-start)))))
      ;; One above each, and one above the prompt to type at.
      (should (= 3 (seq-count (lambda (overlay)
                                (string-suffix-p
                                 (agent-shell-studio--turn-line)
                                 (or (overlay-get overlay 'before-string) "")))
                              (seq-filter (lambda (overlay)
                                            (string-prefix-p
                                             "Me#" (or (overlay-get overlay 'before-string)
                                                       "")))
                                          (overlays-in (point-min) (point-max)))))))))

(defun agent-shell-studio-test--face-of (string)
  "Return the faces drawn on the first STRING in the buffer, as a list."
  (save-excursion
    (goto-char (point-min))
    (search-forward string)
    (ensure-list (get-char-property (match-beginning 0) 'face))))

(ert-deftest agent-shell-studio-markdown-faces-cover-what-was-typed ()
  (agent-shell-studio-test--with-mode
    (let* ((text "## Title\n`x` **b** \\*e*\n- [x] *i*\n```python\nreturn 1\n```")
           (faces (agent-shell-studio--markdown-faces text))
           (face-of (lambda (string)
                      (let ((at (string-search string text)))
                        (ensure-list
                         (nth 2 (seq-find (lambda (span)
                                            (and (<= (car span) at) (< at (cadr span))))
                                          faces)))))))
      (pcase-dolist (`(,string . ,face)
                     '(("##" . agent-shell-studio-muted)
                       ("Title" . agent-shell-markdown-header-2)
                       ("`x" . agent-shell-studio-muted)
                       ("x`" . agent-shell-markdown-inline-code)
                       ("**b" . agent-shell-studio-muted)
                       ("b*" . agent-shell-markdown-bold)
                       ("- [" . agent-shell-studio-muted)
                       ("i*" . agent-shell-markdown-italic)
                       ("```" . agent-shell-studio-muted)
                       ("return" . font-lock-keyword-face)
                       ("1\n" . agent-shell-markdown-source-block)))
        (should (memq face (funcall face-of string))))
      (should-not (car (funcall face-of "e*"))))
    (should-not (agent-shell-studio--markdown-faces "plain a_b_c"))
    (should-not (agent-shell-studio--markdown-faces ""))))

(defun agent-shell-studio-test--turn-labels ()
  "Return what is on the line above each prompt, after its icon."
  (seq-keep (lambda (overlay)
              (let ((text (or (overlay-get overlay 'before-string) "")))
                (and (eq (overlay-get overlay 'agent-shell-chat--tag) 'me-label)
                     (string-prefix-p "Me" text)
                     (string-trim (substring-no-properties text 2)))))
            (sort (overlays-in (point-min) (point-max))
                  (lambda (a b) (< (overlay-start a) (overlay-start b))))))

(ert-deftest agent-shell-studio-numbers-prompts ()
  (agent-shell-studio-test--with-mode
    (agent-shell-studio-test--with-session "First" 'ready
      (should (equal (agent-shell-studio-test--turn-labels) '("#1" "#2")))
      (agent-shell-studio-test--send "please wait" 'busy)
      (agent-shell-prompt-steer "Also this")
      (agent-shell-studio-test--wait (lambda () (eq (agent-shell-status) 'ready)))
      (accept-process-output nil 0.2)
      ;; A prompt added to a turn is not one of its own.
      (should (equal (agent-shell-studio-test--turn-labels)
                     '("#1" "#2" "added while working" "#3"))))))

(ert-deftest agent-shell-studio-leaves-space-above-prompts ()
  (agent-shell-studio-test--with-mode
    (agent-shell-studio-test--with-session "First" 'ready
      (let ((labels (seq-filter (lambda (text) (string-prefix-p "Me" (or text "")))
                                (mapcar (lambda (overlay)
                                          (overlay-get overlay 'before-string))
                                        (overlays-in (point-min) (point-max))))))
        ;; The one sent, and the one to type at.
        (should (= (length labels) 2))
        (dolist (label labels)
          (should (get-text-property (1- (length label)) 'line-spacing label)))))))

(ert-deftest agent-shell-studio-marks-the-prompt-being-written ()
  (let* ((indent agent-shell-chat--body-indent)
         (idle (concat indent agent-shell-chat--prompt))
         (busy (concat "* " agent-shell-chat--prompt)))
    (should (equal (agent-shell-studio--live-marker idle) agent-shell-chat--prompt))
    (should (equal (agent-shell-studio--live-marker busy) "* "))
    (should (= (string-width agent-shell-chat--prompt)
               (string-width (agent-shell-studio--draft-indent
                              (agent-shell-chat--draft-indent)))))))

(ert-deftest agent-shell-studio-draws-markdown-in-prompts ()
  (agent-shell-studio-test--with-mode
    (agent-shell-studio-test--with-session "# Heading\nuse `code`" 'ready
      (should (string-search "# Heading\nuse `code`" (buffer-string)))
      (should (memq 'agent-shell-markdown-header-1
                    (agent-shell-studio-test--face-of "Heading")))
      (should (memq 'agent-shell-markdown-inline-code
                    (agent-shell-studio-test--face-of "code`")))
      (let ((drawn (lambda ()
                     (map-elt (overlay-get (car agent-shell-studio--boxes)
                                           'agent-shell-studio-markdown)
                              :overlays))))
        ;; What did not change is not drawn again.
        (let ((before (funcall drawn)))
          (agent-shell-studio-test--send "please wait" 'busy)
          (agent-shell-prompt-steer "# Added `just answer`")
          (agent-shell-studio-test--wait
           (lambda () (eq (agent-shell-status) 'ready)))
          (should before)
          (should (eq before (funcall drawn))))
        (should (memq 'agent-shell-markdown-header-1
                      (agent-shell-studio-test--face-of "Added")))
        (agent-shell-studio-mode -1)
        (should-not (memq 'agent-shell-markdown-header-1
                          (agent-shell-studio-test--face-of "Heading")))))))

(defun agent-shell-studio-test--shown (start end)
  "Return the text from START to END as drawn by the boxes around errors."
  (let ((position start) (text ""))
    (while (< position end)
      (let ((overlay (seq-find (lambda (overlay)
                                 (and (memq overlay agent-shell-studio--errors)
                                      (overlay-get overlay 'display)))
                               (overlays-at position))))
        (setq text (concat text
                           (if overlay
                               (overlay-get overlay 'display)
                             (char-to-string (char-after position))))
              position (if overlay (overlay-end overlay) (1+ position)))))
    (substring-no-properties text)))

(defun agent-shell-studio-test--errors ()
  "Return the text shown in each box around an error."
  (mapcar (lambda (box)
            (agent-shell-studio-test--shown (overlay-start box) (overlay-end box)))
          (sort (seq-filter (lambda (overlay)
                              (eq (overlay-get overlay 'face) 'agent-shell-studio-error))
                            agent-shell-studio--errors)
                (lambda (a b) (< (overlay-start a) (overlay-start b))))))

(ert-deftest agent-shell-studio-draws-errors-in-a-box ()
  (agent-shell-studio-test--with-mode
    (agent-shell-studio-test--with-session "First" 'ready
      (should-not agent-shell-studio--errors)
      (let ((text "API Error: Can't reach the API server \u2014 check your \
internet or DNS (ENOTFOUND)")
            (code (if (display-graphic-p) "\nError -32603   Details "
                    "\nError -32603  [ Details ]")))
        (dolist (prompt '("fail" "fail at once" "fail quietly" "fail softly"))
          (agent-shell-studio-test--send prompt 'ready))
        ;; Said twice, it is shown once.
        (should (equal (agent-shell-studio-test--errors)
                       (list (concat text code) (concat text code)
                             (concat "Internal error: " text code) text)))
        ;; Beside an icon, the bar and the edge above are drawn with it.
        (goto-char (point-min))
        (search-forward "fail at once")
        (search-forward "API Error")
        (let ((label (overlay-get (agent-shell-studio--icon-overlay
                                   'agent (- (match-beginning 0) 60) (match-beginning 0))
                                  'before-string)))
          (should (string-search (agent-shell-studio--error-edge) label))
          (should (string-suffix-p (agent-shell-studio--error-start) label)))
        ;; Folded, its text is on the line.
        (agent-shell-studio-toggle-all-responses)
        (should (string-search "Internal error: API"
                               (agent-shell-studio-test--names))))
      (agent-shell-studio-mode -1)
      (should-not agent-shell-studio--errors)
      (should (string-search "╭─" (buffer-string))))))

(ert-deftest agent-shell-studio-mentions-of-errors-are-not-errors ()
  (with-temp-buffer
    (insert "It prints API Error: 500.\n\nAPI Error: 500\n\nI fixed that.")
    (should-not (agent-shell-studio--error-in
                 (list "1-agent_message_chunk" (point-min) (point-max))))))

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
