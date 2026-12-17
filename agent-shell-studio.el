;;; agent-shell-studio.el --- A cleaner look for agent-shell -*- lexical-binding: t -*-

;; Copyright (C) 2026  Omar Alhelou

;; Author: Omar Alhelou
;; Package-Requires: ((emacs "29.1") (agent-shell "0.83") (nerd-icons "0.1.0"))
;; Version: 0.1.0
;; Keywords: convenience, faces, tools
;; URL: https://github.com/OmarAlhelo/agent-shell-studio

;; This program is free software: you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
;; General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; agent-shell-studio changes how agent-shell conversations look:
;;
;; - a thin line starts each prompt, and names replace the filled badges
;; - tool calls and thoughts step back, so the replies stand out
;; - color in the activity means something: running or failed
;; - a one-line header with the model, mode, context used and status
;; - code blocks have syntax colors in more languages
;; - previous turns fold to one line
;;
;;   (agent-shell-studio-mode 1)
;;
;; It only changes how things are drawn, never the conversation's text.
;; Colors are derived from the current theme; every face can be
;; customized.

;;; Code:

(require 'agent-shell)
(require 'cl-lib)
(require 'color)
(require 'face-remap)
(require 'map)
(require 'nerd-icons)
(require 'seq)
(require 'subr-x)

(defvar agent-shell-studio-mode)
(defvar global-hl-line-mode)
(defvar treesit-auto-install-grammar)
(defvar warning-suppress-log-types)
(defvar warning-suppress-types)
(declare-function treesit-parser-list "treesit.c"
                  (&optional buffer language tag))

;;;; Options

(defgroup agent-shell-studio nil
  "A cleaner look for agent-shell."
  :group 'agent-shell
  :prefix "agent-shell-studio-")

(defcustom agent-shell-studio-user-name "You"
  "Name shown above your prompts."
  :type 'string)

(defcustom agent-shell-studio-header t
  "Whether to replace the header of agent-shell with a one-line one.
Takes effect when `agent-shell-studio-mode' is turned on."
  :type 'boolean)

(defcustom agent-shell-studio-line-spacing nil
  "Extra space between lines in conversations, as in `line-spacing'.
Tables are drawn with line characters, which this leaves gaps between."
  :type '(choice (const :tag "None" nil) integer float))

(defcustom agent-shell-studio-highlight-line nil
  "Whether `global-hl-line-mode' also applies to conversations."
  :type 'boolean)

(defcustom agent-shell-studio-tool-icons
  '(("read"        . "nf-cod-eye")
    ("edit"        . "nf-cod-edit")
    ("delete"      . "nf-cod-trash")
    ("move"        . "nf-cod-move")
    ("search"      . "nf-cod-search")
    ("execute"     . "nf-cod-terminal")
    ("think"       . "nf-cod-lightbulb")
    ("fetch"       . "nf-cod-globe")
    ("switch_mode" . "nf-cod-arrow_swap")
    ("question"    . "nf-cod-question")
    (t             . "nf-cod-tools"))
  "Codicon of each kind of tool call; t is for any other kind."
  :type '(alist :key-type (choice string (const t)) :value-type string))

(defcustom agent-shell-studio-languages
  '(("bash" . "sh") ("console" . "sh") ("shell" . "sh") ("zsh" . "sh")
    ("cs" . "csharp") ("docker" . "dockerfile") ("ex" . "elixir")
    ("golang" . "go") ("jsonc" . "json") ("jsx" . "js") ("make" . "makefile")
    ("nu" . "nushell") ("py" . "python") ("rb" . "ruby") ("rs" . "rust")
    ("toml" . "conf-toml") ("ts" . "typescript") ("yml" . "yaml"))
  "Languages of code blocks, with the mode that colors each, without \"-mode\".
A language not listed uses the mode named after it.  When there is no
such mode, its tree-sitter mode is used, like `go-ts-mode' for \"go\".
Entries of `agent-shell-markdown-language-mapping' come first."
  :type '(alist :key-type string :value-type string))

(defcustom agent-shell-studio-auto-fold nil
  "Whether to fold a turn when you send the next prompt.
This also folds all but the latest turn of a session restored with its
history, see `agent-shell-session-restore-verbosity'."
  :type 'boolean)

;;;; Faces

;; Their colors are set from the theme, see `agent-shell-studio--set-faces'.

(defface agent-shell-studio-user '((t :inherit (bold font-lock-keyword-face)))
  "Your name, above a prompt.")

(defface agent-shell-studio-agent
  '((t :inherit (bold font-lock-function-name-face)))
  "The agent's name, above a reply.")

(defface agent-shell-studio-muted '((t :inherit shadow))
  "Text that steps back: tool calls, thoughts, details.")

(defface agent-shell-studio-faint '((t :inherit shadow))
  "Lines and table borders.")

(defface agent-shell-studio-arrow
  '((t :inherit agent-shell-studio-muted :family "Symbols Nerd Font Mono"
       :height 0.6))
  "Fold arrows.
Their height makes them about a column wide, as the arrows they replace.")

(defface agent-shell-studio-running '((t :inherit warning))
  "What is running, or waits for you.")

(defface agent-shell-studio-failed '((t :inherit error))
  "What failed.")

(defconst agent-shell-studio--blends
  '((agent-shell-studio-muted . 0.68)
    (agent-shell-studio-faint . 0.35))
  "How much of the theme's text color each face keeps.
The rest is its background color.")

(defconst agent-shell-studio--remaps
  '((agent-shell-section-heading       . agent-shell-studio-muted)
    (agent-shell-section-annotation    . agent-shell-studio-muted)
    (agent-shell-thought-body          . agent-shell-studio-muted)
    (agent-shell-secondary             . agent-shell-studio-muted)
    (agent-shell-pending               . agent-shell-studio-muted)
    (agent-shell-markdown-list-marker  . agent-shell-studio-muted)
    (agent-shell-markdown-table-border . agent-shell-studio-faint))
  "Faces of agent-shell, with the face drawn on top of each.")

(defun agent-shell-studio--blend (amount)
  "Return the theme's text color, AMOUNT of it, over its background.
Return nil when the colors are not known, as in some terminals."
  (let ((fg (color-name-to-rgb (or (face-foreground 'default nil t) "")))
        (bg (color-name-to-rgb (or (face-background 'default nil t) ""))))
    (when (and fg bg)
      (apply #'color-rgb-to-hex
             (append (seq-mapn (lambda (f b) (+ (* amount f) (* (- 1 amount) b)))
                               fg bg)
                     '(2))))))

(defun agent-shell-studio--set-faces (&rest _)
  "Derive the colors of the muted faces from the current theme.
Faces you customized, or that the theme sets, keep their own."
  (pcase-dolist (`(,face . ,amount) agent-shell-studio--blends)
    (when-let* ((color (agent-shell-studio--blend amount)))
      (face-spec-set face `((t :foreground ,color)) 'face-defface-spec))))

;;;; Icons

(defun agent-shell-studio--icon (name face)
  "Return the codicon NAME drawn in FACE."
  ;; The last attribute wins, so FACE cannot replace the icon font.
  (let ((face (list :inherit face :family nerd-icons-font-family :height 0.85)))
    (propertize (substring-no-properties (nerd-icons-codicon name))
                'face face 'font-lock-face face)))

(defvar agent-shell-studio--gaps nil
  "Alist of fonts and the gap after an icon with each.")

(defun agent-shell-studio--gap ()
  "Return the space that makes an icon two columns wide, in columns.
Icons are wider than a column, by how much depends on the font."
  (if (not (display-graphic-p))
      1
    (let ((font (frame-parameter nil 'font)))
      (or (cdr (assoc font agent-shell-studio--gaps))
          (let* ((icon (agent-shell-studio--icon "nf-cod-account" 'default))
                 (width (/ (float (string-pixel-width icon)) (frame-char-width)))
                 (gap (max 0.2 (- 2 width))))
            (push (cons font gap) agent-shell-studio--gaps)
            gap)))))

(defun agent-shell-studio--icon-column (name face)
  "Return the codicon NAME drawn in FACE, filling two columns.
What follows is then in line with the text around it."
  (concat (agent-shell-studio--icon name face)
          (propertize " " 'display `(space :width ,(agent-shell-studio--gap)))))

;;;; Names

(defun agent-shell-studio--label (label)
  "Draw LABEL, for `agent-shell-chat-label-function'.
A line to the right edge follows your name, starting a new turn."
  (if-let* ((start (map-elt label :prompt-start))
            (fold (agent-shell-studio--fold-of start)))
      (agent-shell-studio--fold-button (overlay-get fold 'agent-shell-studio-line))
    (let ((name (agent-shell-studio--name label)))
      ;; Only a prompt that starts a turn can be folded.
      (if (and start (not (map-elt label :steered)))
          (agent-shell-studio--fold-button name)
        name))))

(defun agent-shell-studio--name (label)
  "Return the name LABEL stands for, with its icon."
  (let* ((user (eq (map-elt label :role) 'user))
         (face (if user 'agent-shell-studio-user 'agent-shell-studio-agent)))
    (concat
     (agent-shell-studio--icon-column (if user "nf-cod-account" "nf-cod-sparkle") face)
     (propertize (if user agent-shell-studio-user-name (map-elt label :text))
                 'face face)
     (when (map-elt label :steered)
       (propertize " added while working" 'face 'agent-shell-studio-muted))
     (when user
       (concat
        (propertize " " 'face 'default)
        (propertize " " 'display '(space :align-to right)
                    'face '(:inherit agent-shell-studio-faint
                                     :strike-through t)))))))

;;;; Tool calls

(defun agent-shell-studio--status-icon (status)
  "Return the icon of STATUS, for what has no kind, like a step of a plan."
  (pcase status
    ("completed" (agent-shell-studio--icon "nf-cod-check" 'agent-shell-studio-muted))
    ("in_progress" (agent-shell-studio--icon "nf-cod-loading" 'agent-shell-studio-running))
    ("failed" (agent-shell-studio--icon "nf-cod-error" 'agent-shell-studio-failed))
    (_ (agent-shell-studio--icon "nf-cod-circle_large" 'agent-shell-studio-muted))))

(defun agent-shell-studio--tool-label (status kind)
  "Draw a tool call of KIND in STATUS.
For `agent-shell-status-kind-label-function'.  Only a call that runs or
failed has a color, and one that failed also says so."
  (if (not kind)
      (and status (agent-shell-studio--status-icon status))
    (let ((face (pcase status
                  ("in_progress" 'agent-shell-studio-running)
                  ("failed" 'agent-shell-studio-failed)
                  (_ 'agent-shell-studio-muted)))
          (icon (or (cdr (assoc kind agent-shell-studio-tool-icons))
                    (cdr (assq t agent-shell-studio-tool-icons))
                    "nf-cod-tools"))
          (name (pcase kind
                  ("execute" "Command")
                  (_ (capitalize (string-replace "_" " " kind))))))
      ;; The property is for counting the tool calls of a turn.
      (propertize
       (concat (agent-shell-studio--icon-column icon face)
               (propertize (concat name
                                   (when (equal status "failed") " failed"))
                           'font-lock-face face))
       'agent-shell-studio-tool (or status "pending")))))

;;;; Folding

;; A turn is a prompt and all that follows it, up to the next prompt.  The
;; latest one cannot be folded: it is where everything new is drawn, also
;; after the agent has finished.
;;
;; A folded turn keeps its text.  An overlay hides all but the name above
;; the prompt, and that name is drawn as a line about the turn instead, by
;; `agent-shell-studio--label'.

(defvar-local agent-shell-studio--folds nil
  "Overlays hiding the folded turns of this buffer.")

(defvar-local agent-shell-studio--search-opened nil
  "Markers at the prompts of the turns the current search unfolded.")

(defvar-local agent-shell-studio--auto-folded nil
  "Marker at the latest prompt when turns were last folded automatically.")

(defvar-local agent-shell-studio--subscription nil
  "Subscription to the events of this session.")

(defvar-keymap agent-shell-studio-fold-line-map
  :doc "Keymap on the line of a folded turn."
  "RET" #'agent-shell-studio-toggle-turn)

(defvar-keymap agent-shell-studio--fold-mouse-map
  "<mouse-1>" #'agent-shell-studio-toggle-turn-at-mouse)

(defun agent-shell-studio--fold-button (text)
  "Return TEXT, folding or unfolding its turn when clicked."
  (propertize text 'keymap agent-shell-studio--fold-mouse-map
              'mouse-face 'highlight
              'help-echo "mouse-1: fold or unfold this turn"))

(defun agent-shell-studio--fold-of (start)
  "Return the overlay folding the turn whose prompt is at START, or nil."
  (seq-find (lambda (fold)
              (and (overlay-buffer fold)
                   (= start (overlay-get fold 'agent-shell-studio-turn))))
            agent-shell-studio--folds))

(defun agent-shell-studio--turns ()
  "Return the turns of the current buffer, the latest last.
Each is an alist with where it starts and ends, and its :prompt."
  (let* ((ranges (agent-shell-prompt-ranges))
         (live (car (last ranges)))
         turns)
    ;; The last prompt is the one to type at, unless it was just sent.
    (when (and live (not (get-text-property
                          (min (map-elt live :input-end) (1- (point-max)))
                          'shell-maker--marker)))
      (setq ranges (butlast ranges)))
    (dolist (range ranges)
      (let ((prompt (string-trim (buffer-substring-no-properties
                                  (map-elt range :input-start)
                                  (map-elt range :input-end)))))
        ;; A prompt added to a running turn does not start another one.
        (unless (or (string-empty-p prompt)
                    (get-text-property (map-elt range :input-start)
                                       'agent-shell-steer-prefix))
          (when turns
            (setf (map-elt (car turns) :end) (map-elt range :prompt-start)))
          (push (list (cons :start (map-elt range :prompt-start))
                      (cons :prompt prompt)
                      (cons :end (point-max)))
                turns))))
    (nreverse turns)))

(defun agent-shell-studio--turn-at (position turns)
  "Return which of TURNS is at POSITION, or nil."
  (seq-find (lambda (turn)
              (and (<= (map-elt turn :start) position)
                   (or (< position (map-elt turn :end))
                       (= position (point-max)))))
            (reverse turns)))

(defun agent-shell-studio--tool-counts (start end)
  "Return how many tool calls are between START and END, and how many failed."
  (let ((position start) (seen (make-hash-table :test #'equal)))
    (while (< position end)
      (when-let* ((status (get-text-property position 'agent-shell-studio-tool))
                  (id (map-elt (get-text-property position 'agent-shell-ui-state)
                               :qualified-id)))
        (puthash id status seen))
      (setq position (next-single-property-change
                      position 'agent-shell-studio-tool nil end)))
    (cons (hash-table-count seen)
          (seq-count (lambda (status) (equal status "failed"))
                     (hash-table-values seen)))))

(defun agent-shell-studio--fold-line (turn)
  "Return the line shown for TURN when folded."
  (pcase-let* ((`(,tools . ,failed) (agent-shell-studio--tool-counts
                                     (map-elt turn :start) (map-elt turn :end)))
               (summary
                (concat
                 (when (> tools 0)
                   (propertize (format "  %d tool call%s" tools (if (= tools 1) "" "s"))
                               'face 'agent-shell-studio-muted))
                 (when (> failed 0)
                   (concat (propertize ", " 'face 'agent-shell-studio-muted)
                           (propertize (format "%d failed" failed)
                                       'face 'agent-shell-studio-failed)))))
               (window (get-buffer-window nil t))
               (width (- (if window (window-width window) 80)
                         (string-width summary) 4))
               (prompt (car (split-string (map-elt turn :prompt) "\n"))))
    (concat (propertize (agent-shell-studio--icon-column
                         "nf-cod-chevron_right" 'agent-shell-studio-muted)
                        'cursor t)
            (propertize (truncate-string-to-width prompt (max 10 width) nil nil "…")
                        'face 'default)
            summary)))

(defun agent-shell-studio--name-overlay (start)
  "Return the overlay drawing the name above the prompt at START, or nil."
  (seq-find (lambda (overlay)
              (let ((name (overlay-get overlay 'before-string)))
                (and (eq (overlay-get overlay 'agent-shell-chat--tag) 'me-label)
                     name (not (string-blank-p name)))))
            (overlays-in (max (point-min) (1- start))
                         (1+ (next-single-property-change
                              start 'field nil (point-max))))))

(defun agent-shell-studio--redraw-folds (turns)
  "Draw the names of TURNS again, and hide the text of those folded."
  (setq agent-shell-studio--folds
        (seq-filter #'overlay-buffer agent-shell-studio--folds))
  (agent-shell-chat--relabel)
  (seq-mapn
   (lambda (turn next)
     (when-let* ((fold (agent-shell-studio--fold-of (map-elt turn :start)))
                 (name (agent-shell-studio--name-overlay (map-elt turn :start)))
                 (next-name (agent-shell-studio--name-overlay (map-elt next :start))))
       (let ((start (overlay-end name))
             (end (overlay-start next-name)))
         ;; Keep a blank line, except between folded turns.
         (unless (or (agent-shell-studio--fold-of (map-elt next :start))
                     (< end (map-elt next :start)))
           (setq end (1- end)))
         (move-overlay fold start (max start end))
         (move-overlay (overlay-get fold 'agent-shell-studio-head)
                       (map-elt turn :start) start))))
   turns (cdr turns)))

(defun agent-shell-studio--hide (fold hide)
  "Hide the text under the overlay FOLD if HIDE is non-nil, else show it."
  (overlay-put fold 'invisible hide)
  ;; What chat mode draws there has a `display' too, which would show.
  (overlay-put fold 'display (and hide "")))

(defun agent-shell-studio--fold (turns fold)
  "Fold TURNS, or unfold them if FOLD is nil.
The latest turn is left as it is."
  (let ((all (agent-shell-studio--turns)))
    (dolist (turn turns)
      (let* ((start (map-elt turn :start))
             (overlay (agent-shell-studio--fold-of start)))
        (cond
         ((and overlay (not fold))
          (delete-overlay (overlay-get overlay 'agent-shell-studio-head))
          (delete-overlay overlay))
         ((and fold (not overlay)
               (not (= start (map-elt (car (last all)) :start))))
          (let ((overlay (make-overlay start (map-elt turn :end) nil t))
                (head (make-overlay start (1+ start) nil t)))
            (overlay-put head 'keymap agent-shell-studio-fold-line-map)
            (overlay-put head 'evaporate t)
            (overlay-put overlay 'agent-shell-studio-head head)
            (overlay-put overlay 'agent-shell-studio-turn (copy-marker start t))
            (overlay-put overlay 'agent-shell-studio-line
                         (agent-shell-studio--fold-line turn))
            (overlay-put overlay 'priority 1000)
            (overlay-put overlay 'evaporate t)
            (overlay-put overlay 'isearch-open-invisible
                         #'agent-shell-studio--open-fold)
            (overlay-put overlay 'isearch-open-invisible-temporary
                         (lambda (overlay hide)
                           (agent-shell-studio--hide overlay (and hide t))))
            (agent-shell-studio--hide overlay t)
            (push overlay agent-shell-studio--folds))))))
    (agent-shell-studio--redraw-folds all)
    (agent-shell-studio--leave-folds)))

(defun agent-shell-studio--leave-folds ()
  "Move point out of folded text, to the line of its turn.
Do so in every window showing the buffer."
  (dolist (fold agent-shell-studio--folds)
    (when (overlay-buffer fold)
      (let ((line (marker-position (overlay-get fold 'agent-shell-studio-turn)))
            (inside (lambda (position)
                      (and (<= (overlay-start fold) position)
                           (< position (overlay-end fold))))))
        (when (funcall inside (point))
          (goto-char line))
        (dolist (window (get-buffer-window-list nil nil t))
          (when (funcall inside (window-point window))
            (set-window-point window line)))))))

(defvar-local agent-shell-studio--last-point nil
  "Where point was after the last command.")

(defun agent-shell-studio--skip-fold ()
  "Move point out of the folded text a command moved it into.
For `post-command-hook'.  Coming from the line of the turn, go past it."
  (when-let* ((fold (seq-find (lambda (fold)
                                (and (overlay-buffer fold)
                                     (overlay-get fold 'invisible)
                                     (< (overlay-start fold) (point)
                                        (overlay-end fold))))
                              agent-shell-studio--folds))
              (line (marker-position (overlay-get fold 'agent-shell-studio-turn))))
    (goto-char (if (and agent-shell-studio--last-point
                        (<= line agent-shell-studio--last-point
                            (overlay-start fold)))
                   (overlay-end fold)
                 line)))
  (setq agent-shell-studio--last-point (point)))

(defun agent-shell-studio--open-fold (fold)
  "Unfold the turn the overlay FOLD hides."
  (agent-shell-studio--fold
   `(((:start . ,(marker-position (overlay-get fold 'agent-shell-studio-turn)))))
   nil))

(defun agent-shell-studio--unfold-all ()
  "Unfold every turn of the current buffer."
  (dolist (fold agent-shell-studio--folds)
    (when-let* ((head (overlay-get fold 'agent-shell-studio-head)))
      (delete-overlay head))
    (delete-overlay fold))
  (setq agent-shell-studio--folds nil))

;; agent-shell has its own way of opening what a search finds, which only
;; knows about its own folds.

(defun agent-shell-studio--search-filter (filter beg end)
  "Unfold the turn with the match from BEG to END, then call FILTER.
Around advice of `isearch-filter-predicate'."
  (when-let* (((eq search-invisible 'open))
              (fold (seq-find (lambda (fold)
                                (and (overlay-buffer fold)
                                     (< (overlay-start fold) end)
                                     (< beg (overlay-end fold))))
                              agent-shell-studio--folds)))
    (save-match-data
      (save-excursion
        (push (copy-marker (overlay-get fold 'agent-shell-studio-turn))
              agent-shell-studio--search-opened)
        (agent-shell-studio--open-fold fold))))
  (funcall filter beg end))

(defun agent-shell-studio--search-end ()
  "Fold what the search unfolded again, but the turn where it ended."
  (when agent-shell-studio--search-opened
    (let* ((turns (agent-shell-studio--turns))
           (here (agent-shell-studio--turn-at (point) turns)))
      (agent-shell-studio--fold
       (seq-filter (lambda (turn)
                     (and (not (eq turn here))
                          (seq-some (lambda (marker) (= marker (map-elt turn :start)))
                                    agent-shell-studio--search-opened)))
                   turns)
       t)
      (setq agent-shell-studio--search-opened nil))))

(defun agent-shell-studio--auto-fold (buffer)
  "Fold the previous turns of BUFFER, for `agent-shell-studio-auto-fold'.
Only those before a new latest turn, so that one you unfold stays so."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when-let* (((and agent-shell-studio-auto-fold agent-shell-chat-mode))
                  (turns (agent-shell-studio--turns))
                  (latest (map-elt (car (last turns)) :start))
                  (seen (or agent-shell-studio--auto-folded (point-min-marker)))
                  ((< seen latest)))
        (setq agent-shell-studio--auto-folded (copy-marker latest t))
        (agent-shell-studio--fold
         (seq-filter (lambda (turn) (<= seen (map-elt turn :start))) (butlast turns))
         t)))))

(defun agent-shell-studio--on-event (event)
  "Fold previous turns after EVENT, if it can start a new one."
  (when (memq (map-elt event :event) '(input-submitted session-restored))
    ;; Let agent-shell draw the prompt first.
    (run-at-time 0 nil #'agent-shell-studio--auto-fold (current-buffer))))

(defun agent-shell-studio--setup-folding ()
  "Let turns be folded in the current conversation, if it shows names.
For `agent-shell-chat-mode-hook'."
  (agent-shell-studio--teardown-folding)
  (when agent-shell-chat-mode
    (setq agent-shell-studio--subscription
          (agent-shell-subscribe-to :shell-buffer (current-buffer)
                                    :on-event #'agent-shell-studio--on-event))
    (add-function :around (local 'isearch-filter-predicate)
                  #'agent-shell-studio--search-filter)
    (add-hook 'isearch-mode-end-hook #'agent-shell-studio--search-end nil t)
    (add-hook 'post-command-hook #'agent-shell-studio--skip-fold nil t)))

(defun agent-shell-studio--teardown-folding ()
  "Undo `agent-shell-studio--setup-folding', unfolding every turn."
  (agent-shell-studio--unfold-all)
  (when agent-shell-studio--subscription
    (agent-shell-unsubscribe :subscription agent-shell-studio--subscription)
    (setq agent-shell-studio--subscription nil))
  (remove-function (local 'isearch-filter-predicate)
                   #'agent-shell-studio--search-filter)
  (remove-hook 'isearch-mode-end-hook #'agent-shell-studio--search-end t)
  (remove-hook 'post-command-hook #'agent-shell-studio--skip-fold t))

(defun agent-shell-studio--check-folding ()
  "Signal an error if turns cannot be folded in the current buffer."
  (unless (derived-mode-p 'agent-shell-mode)
    (user-error "Not in an agent-shell conversation"))
  (unless (and agent-shell-studio-mode agent-shell-chat-mode)
    (user-error "Folding needs `agent-shell-studio-mode' and `agent-shell-chat-mode'")))

(defun agent-shell-studio-toggle-turn ()
  "Fold the turn at point to one line, or unfold it.
The latest turn always stays open."
  (declare (modes agent-shell-mode))
  (interactive)
  (agent-shell-studio--check-folding)
  (let* ((turns (agent-shell-studio--turns))
         (turn (agent-shell-studio--turn-at (point) turns)))
    (cond
     ((not turn) (user-error "No turn here"))
     ((eq turn (car (last turns))) (user-error "The latest turn stays open"))
     (t (let ((fold (not (agent-shell-studio--fold-of (map-elt turn :start)))))
          (agent-shell-studio--fold (list turn) fold)
          (when fold
            (goto-char (map-elt turn :start))))))))

(defun agent-shell-studio-toggle-turn-at-mouse (event)
  "Fold or unfold the turn clicked in EVENT."
  (interactive "e")
  (let ((end (event-end event)))
    (with-selected-window (posn-window end)
      (goto-char (posn-point end))
      (agent-shell-studio-toggle-turn))))

(defun agent-shell-studio-toggle-all-turns ()
  "Fold every turn but the latest, or unfold them if all are folded."
  (declare (modes agent-shell-mode))
  (interactive)
  (agent-shell-studio--check-folding)
  (let ((turns (or (butlast (agent-shell-studio--turns))
                   (user-error "No previous turns"))))
    (agent-shell-studio--fold
     turns (not (seq-every-p (lambda (turn)
                               (agent-shell-studio--fold-of (map-elt turn :start)))
                             turns)))))

;;;; Code blocks

;; agent-shell colors a block with the mode named after its language, so it
;; misses languages that only have a tree-sitter mode.  This adds what it
;; misses to its list of languages, when a block first needs it.

(defvar agent-shell-studio--languages-added nil
  "Entries added to `agent-shell-markdown-language-mapping'.")

(defun agent-shell-studio--tree-sitter-mode-p (mode)
  "Return non-nil if the tree-sitter mode MODE works here.
That is, if all the grammars it wants are installed.  Otherwise it would
ask to install them in the middle of a reply."
  (and (fboundp mode)
       (let ((treesit-auto-install-grammar 'ask)
             (warning-suppress-types '((treesit)))
             (warning-suppress-log-types '((treesit)))
             (inhibit-message t))
         (catch 'missing
           (cl-letf (((symbol-function 'y-or-n-p)
                      (lambda (&rest _) (throw 'missing nil))))
             (with-temp-buffer
               (ignore-errors
                 (delay-mode-hooks (funcall mode))
                 (treesit-parser-list))))))))

(defun agent-shell-studio--language-mode (language)
  "Return the mode that colors LANGUAGE, without \"-mode\"."
  (let ((name (or (cdr (assoc language agent-shell-studio-languages)) language)))
    (if (and (not (fboundp (intern (concat name "-mode"))))
             (agent-shell-studio--tree-sitter-mode-p
              (intern (concat name "-ts-mode"))))
        (concat name "-ts")
      name)))

(defun agent-shell-studio--add-languages (context)
  "Tell agent-shell how to color the code blocks of CONTEXT.
For `agent-shell-markdown-render-functions', which run before that."
  (dolist (block (map-elt context :source-blocks))
    (let ((language (downcase (string-trim (or (map-elt block :language) "")))))
      (unless (or (string-empty-p language)
                  (not (map-elt block :complete))
                  (assoc language agent-shell-markdown-language-mapping))
        (let ((entry (cons language (agent-shell-studio--language-mode language))))
          (push entry agent-shell-studio--languages-added)
          (push entry agent-shell-markdown-language-mapping)))))
  nil)

(defun agent-shell-studio--remove-languages ()
  "Undo `agent-shell-studio--add-languages'."
  (setq agent-shell-markdown-language-mapping
        (seq-remove (lambda (entry)
                      (memq entry agent-shell-studio--languages-added))
                    agent-shell-markdown-language-mapping)
        agent-shell-studio--languages-added nil))

;;;; Header

(defun agent-shell-studio--button (text command help shell)
  "Return TEXT, running COMMAND in the buffer SHELL when clicked.
HELP says what it does."
  (let ((map (make-sparse-keymap)))
    (define-key map [header-line down-mouse-1] #'ignore)
    (define-key map [header-line mouse-1]
                (lambda ()
                  (interactive)
                  (with-current-buffer shell
                    (call-interactively command))))
    (propertize text 'local-map map 'mouse-face 'mode-line-highlight
                'help-echo help)))

(defun agent-shell-studio--status ()
  "Return the status of the current session, as shown in the header."
  (pcase (agent-shell-status)
    ('busy (propertize "● Working" 'face 'agent-shell-studio-running))
    ('blocked (propertize "● Needs you" 'face '(bold agent-shell-studio-running)))
    ('failed (propertize "● Failed" 'face 'agent-shell-studio-failed))
    (_ (propertize "○ Ready" 'face 'agent-shell-studio-muted))))

(defun agent-shell-studio--context (usage)
  "Return the share of the context window taken, from USAGE, or nil."
  (let ((used (or (map-elt usage :context-used) 0))
        (size (or (map-elt usage :context-size) 0)))
    (when (and (> size 0) (> used 0))
      (let ((percent (round (* 100.0 used) size)))
        (propertize (format "%d%% context" percent)
                    'face (cond ((>= percent 85) 'agent-shell-studio-failed)
                                ((>= percent 60) 'agent-shell-studio-running)
                                (t 'agent-shell-studio-muted))
                    'help-echo (format "%d of %d tokens" used size))))))

(defun agent-shell-studio--join (parts)
  "Join the non-nil PARTS with dots."
  (string-join (delq nil parts)
               (propertize "  ·  " 'face 'agent-shell-studio-faint)))

;; agent-shell redraws its header on every tick of its busy animation, and
;; keeps what it drew by its inputs.  So the header is a form that is only
;; drawn on display: it then knows the window's width and the latest status.

(defun agent-shell-studio--header-left (model shell)
  "Return the parts on the left for MODEL and the buffer SHELL.
The most important is first."
  (let ((setting (lambda (key command help)
                   (when-let* ((text (map-elt model key)))
                     (agent-shell-studio--button
                      (propertize text 'face 'agent-shell-studio-muted)
                      command help shell)))))
    (list (concat (agent-shell-studio--icon-column "nf-cod-sparkle"
                                                   'agent-shell-studio-agent)
                  (propertize (map-elt model :buffer-name)
                              'face 'agent-shell-studio-agent))
          (funcall setting :model-name #'agent-shell-set-session-model
                   "Change the model")
          (funcall setting :mode-name #'agent-shell-set-session-mode
                   "Change the mode")
          (funcall setting :thought-level-name
                   #'agent-shell-set-session-thought-level
                   "Change the thought level"))))

(defun agent-shell-studio--header-right (model shell)
  "Return the parts on the right for MODEL and the buffer SHELL.
The most important is first."
  (with-current-buffer shell
    (list (agent-shell-studio--status)
          ;; A viewport says which page it shows and what it is for.
          (map-elt model :position)
          (map-elt model :status)
          (when agent-shell-show-context-usage-indicator
            (agent-shell-studio--context (map-elt agent-shell--state :usage)))
          (map-elt model :cost-indicator)
          (when-let* ((help (seq-find (lambda (hint)
                                        (equal (map-elt hint :description) "Help"))
                                      (map-elt model :key-hints))))
            (propertize (format "%s Help" (map-elt help :key))
                        'face 'agent-shell-studio-muted))
          (when-let* ((name (map-elt model :project-name)))
            (propertize name 'face 'agent-shell-studio-muted)))))

(defun agent-shell-studio--draw-header (model shell width)
  "Draw the header for MODEL and the buffer SHELL in WIDTH columns.
What does not fit is left out, the least important first."
  (if (not (buffer-live-p shell))
      ""
    (let* ((left (delq nil (agent-shell-studio--header-left model shell)))
           (right (delq nil (agent-shell-studio--header-right model shell)))
           (draw-right (lambda () (agent-shell-studio--join (reverse right))))
           (too-wide (lambda ()
                       (> (+ 4 (string-width (agent-shell-studio--join left))
                             (string-width (funcall draw-right)))
                          width))))
      (while (and (funcall too-wide) (or (cdr left) (cdr right)))
        (if (>= (length left) (length right))
            (setq left (butlast left))
          (setq right (butlast right))))
      (let ((end (funcall draw-right)))
        ;; `%' has a meaning in a header.
        (replace-regexp-in-string
         "%" (lambda (percent) (concat percent percent))
         (concat " " (agent-shell-studio--join left)
                 (propertize " " 'display
                             `(space :align-to (- right ,(1+ (string-width end)))))
                 end " "))))))

(defun agent-shell-studio--render-header (render model)
  "Return the header for MODEL; around advice of RENDER, agent-shell's own."
  (if agent-shell-studio-header
      (let ((shell (current-buffer)))
        `(:eval (agent-shell-studio--draw-header
                 ',model ,shell (window-width))))
    (funcall render model)))

;;;; Mode

;; Some things used here are not part of agent-shell's public interface, so
;; an update of it may break them: the function that draws the header (below),
;; `agent-shell--state' (for the usage),
;; `agent-shell--update-header-and-mode-line' (to redraw the header) and, for
;; folding, `agent-shell-chat--relabel', the overlays tagged `me-label' that it
;; makes, and the properties `agent-shell-ui-state', `agent-shell-steer-prefix'
;; and `shell-maker--marker'.
;; Everything else uses documented functions, options and faces.

(defconst agent-shell-studio--header-function
  'agent-shell--render-header-model-uncached
  "The function of agent-shell that draws the header.")

(defconst agent-shell-studio--options
  '((agent-shell-chat-label-function        . agent-shell-studio--label)
    (agent-shell-status-kind-label-function . agent-shell-studio--tool-label)
    (agent-shell-header-style               . text))
  "Options of agent-shell set while the mode is on, with their values.")

(defconst agent-shell-studio--hooks
  '(agent-shell-mode-hook
    agent-shell-viewport-view-mode-hook
    agent-shell-viewport-edit-mode-hook)
  "Hooks of the buffers to change.")

(defvar agent-shell-studio--saved nil
  "Values the options had before the mode was turned on.")

(defvar-local agent-shell-studio--cookies nil
  "Face remappings made in this buffer.")

(defun agent-shell-studio--display-table ()
  "Return a display table drawing fold arrows as thin chevrons."
  (let ((table (copy-sequence (or buffer-display-table standard-display-table
                                  (make-display-table)))))
    (pcase-dolist (`(,arrow . ,icon) '((?▶ . "nf-cod-chevron_right")
                                       (?▼ . "nf-cod-chevron_down")))
      (aset table arrow
            (vector (make-glyph-code (aref (nerd-icons-codicon icon) 0)
                                     'agent-shell-studio-arrow))))
    table))

(defun agent-shell-studio--setup ()
  "Change how the current buffer is drawn."
  (agent-shell-studio--teardown)
  (setq agent-shell-studio--cookies
        (seq-map (lambda (remap) (face-remap-add-relative (car remap) (cdr remap)))
                 agent-shell-studio--remaps))
  (setq buffer-display-table (agent-shell-studio--display-table))
  (when agent-shell-studio-line-spacing
    (setq-local line-spacing agent-shell-studio-line-spacing))
  (unless agent-shell-studio-highlight-line
    (setq-local global-hl-line-mode nil)))

(defun agent-shell-studio--teardown ()
  "Draw the current buffer as agent-shell does."
  (when agent-shell-studio--cookies
    (seq-do #'face-remap-remove-relative agent-shell-studio--cookies)
    (setq agent-shell-studio--cookies nil)
    (setq buffer-display-table nil)
    (kill-local-variable 'line-spacing)
    (kill-local-variable 'global-hl-line-mode)))

(defun agent-shell-studio--refresh (setup)
  "Call SETUP in each open conversation, and redraw its names and header."
  (dolist (buffer (buffer-list))
    (with-current-buffer buffer
      (when (derived-mode-p 'agent-shell-mode 'agent-shell-viewport-view-mode
                            'agent-shell-viewport-edit-mode)
        (funcall setup)
        (when (derived-mode-p 'agent-shell-mode)
          ;; Turning the labels off and on draws them again.
          (when (bound-and-true-p agent-shell-chat-mode)
            (agent-shell-chat-mode -1)
            (agent-shell-chat-mode 1))
          (agent-shell--update-header-and-mode-line))))))

(defun agent-shell-studio--enable ()
  "Turn on `agent-shell-studio-mode'."
  (agent-shell-studio--set-faces)
  (add-hook 'enable-theme-functions #'agent-shell-studio--set-faces)
  (unless agent-shell-studio--saved
    (pcase-dolist (`(,option . ,value) agent-shell-studio--options)
      ;; Keep the header off for those who turned it off.
      (unless (and (eq option 'agent-shell-header-style)
                   (or (not agent-shell-studio-header)
                       (memq agent-shell-header-style '(nil none))))
        (push (cons option (default-value option)) agent-shell-studio--saved)
        (set-default option value))))
  (advice-add agent-shell-studio--header-function
              :around #'agent-shell-studio--render-header)
  (add-hook 'agent-shell-markdown-render-functions
            #'agent-shell-studio--add-languages)
  (dolist (hook agent-shell-studio--hooks)
    (add-hook hook #'agent-shell-studio--setup))
  (add-hook 'agent-shell-chat-mode-hook #'agent-shell-studio--setup-folding)
  (agent-shell-studio--refresh #'agent-shell-studio--setup))

(defun agent-shell-studio--disable ()
  "Turn off `agent-shell-studio-mode'."
  (remove-hook 'enable-theme-functions #'agent-shell-studio--set-faces)
  (pcase-dolist (`(,option . ,value) agent-shell-studio--saved)
    (set-default option value))
  (setq agent-shell-studio--saved nil)
  (advice-remove agent-shell-studio--header-function
                 #'agent-shell-studio--render-header)
  (remove-hook 'agent-shell-markdown-render-functions
               #'agent-shell-studio--add-languages)
  (agent-shell-studio--remove-languages)
  (dolist (hook agent-shell-studio--hooks)
    (remove-hook hook #'agent-shell-studio--setup))
  (remove-hook 'agent-shell-chat-mode-hook #'agent-shell-studio--setup-folding)
  (agent-shell-studio--refresh (lambda ()
                                 (agent-shell-studio--teardown)
                                 (agent-shell-studio--teardown-folding))))

;;;###autoload
(define-minor-mode agent-shell-studio-mode
  "Give agent-shell conversations a cleaner look.
Tool calls already in a conversation keep the look they were drawn with."
  :global t
  (if agent-shell-studio-mode
      (agent-shell-studio--enable)
    (agent-shell-studio--disable)))

(provide 'agent-shell-studio)

;;; agent-shell-studio.el ends here
