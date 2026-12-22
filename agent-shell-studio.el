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
;; - a thin line with a number starts each turn, and prompts are in a box
;; - markdown in prompts has the faces it has in replies
;; - errors of the agent are in a box like that, in the color of errors
;; - icons beside the text replace the names
;; - tool calls and thoughts step back, so the replies stand out
;; - color in the activity means something: running or failed
;; - a one-line header with the model, mode, context used and status
;; - code blocks have syntax colors in more languages
;; - previous responses fold to one line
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
(defvar agent-shell-studio--folds)
(defvar agent-shell-studio--subscription)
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
  "Whether to fold a response when you send the next prompt.
This also folds all but the latest response of a session restored with
its history, see `agent-shell-session-restore-verbosity'."
  :type 'boolean)

;;;; Faces

;; Their colors are set from the theme, see `agent-shell-studio--set-faces'.

(defface agent-shell-studio-user '((t :inherit (bold font-lock-keyword-face)))
  "The icon beside your prompts.")

(defface agent-shell-studio-agent
  '((t :inherit (bold font-lock-function-name-face)))
  "The icon beside the agent's responses, and its name in the header.")

(defface agent-shell-studio-muted '((t :inherit shadow))
  "Text that steps back: tool calls, thoughts, details.")

(defface agent-shell-studio-faint '((t :inherit shadow))
  "Lines and table borders.")

(defface agent-shell-studio-prompt '((t :weight normal :extend t))
  "The box around your prompts.
Its background is the theme's, with a little of the color of your icon.
Code blocks have a neutral one, so that the two look different.  Its
weight is normal, for what is bold in a prompt to stand out.")

(defface agent-shell-studio-prompt-bar '((t :inherit agent-shell-studio-prompt))
  "The bar at the left of the box around your prompts.
Its background is the color of your icon.")

(defface agent-shell-studio-error '((t :weight normal :extend t))
  "The box around errors of the agent, such as one of its API.
Its background is the theme's, with a little of the color of
`agent-shell-studio-failed'.")

(defface agent-shell-studio-error-bar '((t :inherit agent-shell-studio-error))
  "The bar at the left of the box around errors.
Its background is the color of `agent-shell-studio-failed'.")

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

(defun agent-shell-studio--blend (amount &optional face)
  "Return the text color of FACE, AMOUNT of it, over the theme's background.
FACE is `default' if nil.  Return nil when the colors are not known, as in
some terminals."
  (let ((fg (color-name-to-rgb (or (face-foreground (or face 'default) nil t) "")))
        (bg (color-name-to-rgb (or (face-background 'default nil t) ""))))
    (when (and fg bg)
      (apply #'color-rgb-to-hex
             (append (seq-mapn (lambda (f b) (+ (* amount f) (* (- 1 amount) b)))
                               fg bg)
                     '(2))))))

(defun agent-shell-studio--set-faces (&rest _)
  "Derive the colors of the muted faces from the current theme.
Faces you customized, or that the theme sets, keep their own."
  (pcase-dolist (`(,box ,bar ,source)
                 '((agent-shell-studio-prompt agent-shell-studio-prompt-bar
                                              agent-shell-studio-user)
                   (agent-shell-studio-error agent-shell-studio-error-bar
                                             agent-shell-studio-failed)))
    (when-let* ((tint (agent-shell-studio--blend 0.14 source))
                (color (agent-shell-studio--blend 1 source)))
      (face-spec-set box `((t :background ,tint :weight normal :extend t))
                     'face-defface-spec)
      (face-spec-set bar `((t :background ,color)) 'face-defface-spec)))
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
  "Alist of (FONT . TEXT) and the gap after TEXT with that font.")

(defun agent-shell-studio--gap (text)
  "Return the space that makes TEXT two columns wide, in columns.
TEXT is an icon or a bar, which are not exactly a column wide: by how much
depends on the font."
  (if (not (display-graphic-p))
      1
    (let ((key (cons (frame-parameter nil 'font) (substring-no-properties text))))
      (or (cdr (assoc key agent-shell-studio--gaps))
          (let* ((width (/ (float (string-pixel-width text)) (frame-char-width)))
                 (gap (max 0.2 (- 2 width))))
            (push (cons key gap) agent-shell-studio--gaps)
            gap)))))

(defun agent-shell-studio--icon-column (name face)
  "Return the codicon NAME drawn in FACE, filling two columns.
What follows is then in line with the text around it."
  (let ((icon (agent-shell-studio--icon name face)))
    (concat icon
            (propertize " " 'display
                        `(space :width ,(agent-shell-studio--gap icon))))))

;;;; Prompts and responses

;; Chat mode draws a name above each prompt and response, between blank
;; lines.  The names become icons in the left margin, on the first line of
;; the text: `agent-shell-studio--label' draws them, and
;; `agent-shell-studio--rows' takes out the lines that would follow.

(defconst agent-shell-studio--margin 3
  "Width of the left margin, where the icons are.
That is a column for the icon, and an empty one on each side.  The box
around a prompt starts under the icon.")

(defconst agent-shell-studio--prompt-spacing 0.5
  "Space between the line with your icon and the prompt, in lines.")

(defvar-local agent-shell-studio--boxes nil
  "Overlays drawing the boxes around prompts.")

(defvar-keymap agent-shell-studio--fold-mouse-map
  "<mouse-1>" #'agent-shell-studio-toggle-response-at-mouse
  "<left-margin> <mouse-1>" #'agent-shell-studio-toggle-response-at-mouse)

(defvar-local agent-shell-studio--numbers nil
  "The numbers of the prompts, as (TICK . STARTS).
STARTS is where they start, and TICK the state of the buffer that is for.")

(defun agent-shell-studio--number (start)
  "Return the number of the prompt at START, or of the next one if nil.
Those added to a running turn are not counted."
  (let ((tick (buffer-chars-modified-tick)))
    ;; Asked for each prompt whenever they are all drawn again.
    (unless (eql tick (car agent-shell-studio--numbers))
      (setq agent-shell-studio--numbers
            (cons tick
                  (seq-keep (lambda (response)
                              (unless (get-text-property
                                       (map-elt response :input-start)
                                       'agent-shell-steer-prefix)
                                (map-elt response :start)))
                            (agent-shell-studio--responses)))))
    (let ((starts (cdr agent-shell-studio--numbers)))
      (if start
          (seq-count (lambda (other) (<= other start)) starts)
        (1+ (length starts))))))

(defun agent-shell-studio--label (label)
  "Draw LABEL as an icon, for `agent-shell-chat-label-function'.
The icon of a folded response is followed by a line about it."
  (let* ((role (map-elt label :role))
         (start (map-elt label :prompt-start))
         (icon (if (eq role 'user)
                   (agent-shell-studio--icon "nf-cod-account" 'agent-shell-studio-user)
                 (agent-shell-studio--icon "nf-cod-sparkle" 'agent-shell-studio-agent))))
    (if (not (derived-mode-p 'agent-shell-mode))
        ;; The minibuffer has no margin.
        icon
      (let* ((button (lambda (text)
                       (if (and start (eq role 'agent))
                           (propertize
                            text 'keymap agent-shell-studio--fold-mouse-map
                            'help-echo "mouse-1: fold or unfold this response")
                         text)))
             (fold (and start (eq role 'agent) (agent-shell-studio--fold-of start)))
             ;; The name is still there for what reads or copies it.
             (text (propertize (map-elt label :text)
                               'display `((margin left-margin)
                                          ,(funcall button (concat (agent-shell-studio--margin-space)
                                                                   icon)))
                               'agent-shell-studio-role
                               (cond ((not start) 'live)
                                     ((map-elt label :steered) 'steered)
                                     (t role)))))
        (concat text
                (cond ((map-elt label :steered)
                       (propertize "added while working"
                                   'face 'agent-shell-studio-muted))
                      ((eq role 'user)
                       (propertize (format "#%d " (agent-shell-studio--number start))
                                   'face 'agent-shell-studio-muted)))
                (when fold
                  (funcall button (overlay-get fold 'agent-shell-studio-line))))))))

(defun agent-shell-studio--turn-line ()
  "Return the line between two turns."
  ;; A pixel short of the edge: Emacs ignores the spacing of a full line.
  (concat (propertize " " 'display '(space :align-to (- right (1)))
                      'face '(:inherit agent-shell-studio-faint :strike-through t))
          "\n"))

(defun agent-shell-studio--margin-space ()
  "Return the space in the margin before an icon."
  (if (display-graphic-p)
      (propertize "  " 'face '(:inherit default :height 0.4))
    " "))

(defun agent-shell-studio--prompt-bar ()
  "Return a piece of the bar at the left of a prompt.
In a small font, a space is narrow."
  (propertize " " 'face `(:inherit agent-shell-studio-prompt-bar
                                   ,@(when (display-graphic-p) '(:height 0.4)))))

(defvar agent-shell-studio--bar-spaces nil
  "Alist of fonts and the space before the bar of a prompt with each.")

(defun agent-shell-studio--bar-space ()
  "Return the space in the margin that centers the bar under your icon.
It is made of spaces in small fonts, which fit in a thin line too."
  (let ((font (frame-parameter nil 'font)))
    (cond
     ((not (display-graphic-p)) " ")
     ((cdr (assoc font agent-shell-studio--bar-spaces)))
     (t
      (let* ((icon (agent-shell-studio--icon "nf-cod-account"
                                             'agent-shell-studio-user))
             (left (+ (string-pixel-width (agent-shell-studio--margin-space))
                      (round (- (string-pixel-width icon)
                                (string-pixel-width (agent-shell-studio--prompt-bar)))
                             2)))
             (space ""))
        (dolist (height '(0.4 0.3 0.2 0.1))
          (let* ((piece (propertize " " 'face `(:inherit default :height ,height)))
                 (width (string-pixel-width piece)))
            (while (and (> width 0) (<= width left))
              (setq space (concat space piece)
                    left (- left width)))))
        (push (cons font space) agent-shell-studio--bar-spaces)
        space)))))

(defun agent-shell-studio--margin-start (&optional thin)
  "Return the start of a line of the box around a prompt.
It is all in the margin: some space, the bar, and the space up to the text.
With THIN, it does not make the line higher than a thin one."
  ;; The margin only shows characters, so these are spaces.  Small ones are
  ;; narrow too, and those that do not fit in the margin are cut off.
  (let ((part (lambda (text)
                (propertize " " 'display `((margin left-margin) ,text))))
        (small (when (display-graphic-p) '(:height 0.4))))
    (concat (funcall part (agent-shell-studio--bar-space))
            (funcall part (agent-shell-studio--prompt-bar))
            (funcall part (propertize
                           (make-string (cond ((not small) 1) (thin 6) (t 2)) ?\s)
                           'face `(:inherit agent-shell-studio-prompt
                                            ,@(when thin small)))))))

(defun agent-shell-studio--prompt-edge ()
  "Return a thin line in the color of the box around a prompt."
  (concat (agent-shell-studio--margin-start t)
          ;; The space makes it differ from a blank line: chat mode only draws
          ;; a line again when its text changes.
          (propertize " \n" 'face '(:inherit agent-shell-studio-prompt :height 0.4))))

(defun agent-shell-studio--error-bar ()
  "Return a piece of the bar at the left of an error.
It is a space in a small font, which makes it narrow; its background still
fills the height of the line."
  (propertize " " 'face '(:inherit agent-shell-studio-error-bar :height 0.4)))

(defun agent-shell-studio--error-start ()
  "Return the bar, and the space between it and the text of an error."
  (let ((bar (agent-shell-studio--error-bar)))
    (concat bar
            ;; Not `:align-to', which does nothing on wrapped lines.
            (propertize " " 'face 'agent-shell-studio-error
                        'display `(space :width ,(agent-shell-studio--gap bar))))))

(defun agent-shell-studio--error-edge ()
  "Return a thin line in the color of the box around an error."
  (concat (agent-shell-studio--error-bar)
          (propertize "\n" 'face '(:inherit agent-shell-studio-error :height 0.4))))

(defun agent-shell-studio--rows (split text)
  "Return the rows that draw TEXT, a label with blank lines around it.
Around advice of SPLIT, `agent-shell-chat--label-rows'.  What follows the
label of a response is put on its line, instead of below it.  A prompt is
below the line with its label."
  (let ((start (text-property-not-all 0 (length text)
                                      'agent-shell-studio-role nil text)))
    (if (not start)
        (funcall split text)
      (let ((role (get-text-property start 'agent-shell-studio-role text))
            (label (string-remove-suffix "\n\n" (substring text start))))
        (append (funcall split (substring text 0 start))
                (pcase role
                  ('agent (funcall split label))
                  ;; A prompt added to a running turn does not start another one.
                  ('steered (list (concat label "\n")))
                  (_ (list (concat label (agent-shell-studio--turn-line)))))
                ;; Not for the prompt being written, which has no box.
                (when (memq role '(user steered))
                  (list (agent-shell-studio--prompt-edge))))))))

(defun agent-shell-studio--overlay-args (args)
  "Change how chat mode draws the start of prompts and responses.
ARGS are those of `agent-shell-chat--ensure-overlay', which this is
`:filter-args' advice of."
  (pcase (plist-get args :tag)
    ('agent (agent-shell-studio--response-label args))
    ;; The first line of a prompt that was sent starts in this overlay.
    ((and 'me (guard (equal (map-elt (plist-get args :props) 'line-prefix)
                            agent-shell-chat--body-indent)))
     (plist-put (copy-sequence args) :props
                (cons (cons 'line-prefix (agent-shell-studio--margin-start))
                      (map-delete (copy-alist (plist-get args :props))
                                  'line-prefix))))
    ;; Chat mode ends a row with something in the margin in a plain newline,
    ;; which has the face of what the row covers.  As it only draws what has
    ;; another text again, each kind of row ends in another text here.
    ('me-label
     (let* ((props (plist-get args :props))
            (before (or (map-elt props 'before-string) ""))
            (start (agent-shell-studio--margin-start t))
            (new (cond
                  ((not (equal (map-elt props 'display) "\n")) nil)
                  ((string-empty-p before)
                   `((display . ,(propertize "\n" 'face 'default))))
                  ((string-prefix-p "    " before)
                   `((before-string . ,start)
                     (display . ,(substring (agent-shell-studio--prompt-edge)
                                            (length start)))))
                  (t
                   `((before-string
                      . ,(concat before
                                 (propertize "\n" 'face 'default 'line-spacing
                                             agent-shell-studio--prompt-spacing)))
                     (display . ""))))))
       (if (not new)
           args
         (plist-put (copy-sequence args) :props
                    (append new (seq-remove (lambda (prop) (assq (car prop) new))
                                            props))))))
    (_ args)))

(defun agent-shell-studio--draft-indent (indent)
  "Return INDENT, of the lines of the prompt being written, without its start.
For `agent-shell-chat--draft-indent'.  Prompts are not indented as
responses are."
  (string-remove-prefix agent-shell-chat--body-indent indent))

(defun agent-shell-studio--live-marker (marker)
  "Return MARKER, drawn before the prompt being written, without its indent.
For `agent-shell-chat--live-marker'.  While the agent works there is a
spinner in place of the indent, which then replaces what follows it."
  (if (string-prefix-p agent-shell-chat--body-indent marker)
      (substring marker (length agent-shell-chat--body-indent))
    (string-remove-suffix agent-shell-chat--prompt marker)))

(defun agent-shell-studio--response-label (args)
  "Put what follows the label of a response on its line.
ARGS are those of `agent-shell-chat--ensure-overlay' for it.

With too few characters to cover for a row each, as after a prompt added
while the agent works or in a restored session, chat mode draws the label
whole and does not use `agent-shell-chat--label-rows'.  An error that starts
the response needs its bar on that line, and the edge of its box above."
  (let* ((props (plist-get args :props))
         (text (or (map-elt props 'before-string) ""))
         (end (plist-get args :end))
         (icon (text-property-any 0 (length text)
                                  'agent-shell-studio-role 'agent text))
         (whole (and icon (string-suffix-p "\n\n" text)))
         (label (if whole (string-remove-suffix "\n\n" text) text))
         ;; The line of a folded response is complete.
         (folded (and icon (or (string-suffix-p "\n" label)
                               (equal (map-elt props 'display) "\n"))))
         (error (and icon
                     (not folded)
                     (agent-shell-studio--error-follows-p end)))
         (indent (if error
                     (agent-shell-studio--error-start)
                   (get-text-property end 'line-prefix))))
    (if (not (or whole error))
        args
      (plist-put (copy-sequence args) :props
                 (cons (cons 'before-string
                             (concat (substring label 0 icon)
                                     (when error (agent-shell-studio--error-edge))
                                     (substring label icon)
                                     (when (and (stringp indent) (not folded))
                                       indent)))
                       (map-delete (copy-alist props) 'before-string))))))

(defun agent-shell-studio--markdown-faces (text)
  "Return the faces for the markdown in TEXT, as a list of (START END FACE).
The positions are those in TEXT, from 0.  They are found by letting
agent-shell render a copy, in which each character knows its position.
What is not there afterwards is markup."
  (let* ((size (length text))
         (text (substring-no-properties text))
         (faces (make-vector size 'agent-shell-studio-muted))
         (from 0)
         spans)
    (dotimes (index size)
      (put-text-property index (1+ index) 'agent-shell-studio-index index text))
    (with-temp-buffer
      (insert text)
      (let ((agent-shell-markdown-prettify-tables nil)
            (agent-shell-markdown-render-functions
             (list #'agent-shell-studio--add-languages)))
        (agent-shell-markdown-replace-markup :force t :render-images nil))
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((index (get-text-property (point) 'agent-shell-studio-index))
                    ;; What agent-shell adds around a code block has the
                    ;; properties of the first character in it.
                    ((eq (char-after) (aref text index))))
          (let ((face (get-text-property (point) 'face)))
            (aset faces index
                  ;; This one has the background of `default', not the box's.
                  (if (memq 'agent-shell-markdown-list-marker (ensure-list face))
                      'agent-shell-studio-muted
                    face))))
        (forward-char)))
    (while (< from size)
      (let ((face (aref faces from))
            (to (1+ from)))
        (while (and (< to size) (equal face (aref faces to)))
          (setq to (1+ to)))
        (when face
          (push (list from to face) spans))
        (setq from to)))
    (nreverse spans)))

(defun agent-shell-studio--draw-markdown (box start end)
  "Draw the markdown of the prompt in BOX, which is from START to END.
All that was typed stays visible."
  (let ((text (buffer-substring-no-properties start end))
        (drawn (overlay-get box 'agent-shell-studio-markdown)))
    ;; This is called often, and prompts rarely change once sent.
    (unless (and drawn
                 (eql start (marker-position (map-elt drawn :start)))
                 (equal text (map-elt drawn :text)))
      (agent-shell-studio--clear-markdown box)
      (overlay-put
       box 'agent-shell-studio-markdown
       (list (cons :start (copy-marker start))
             (cons :text text)
             (cons :overlays
                   (seq-map
                    (pcase-lambda (`(,from ,to ,face))
                      (let ((overlay (make-overlay (+ start from) (+ start to))))
                        (overlay-put overlay 'face face)
                        (overlay-put overlay 'priority 60)
                        (overlay-put overlay 'evaporate t)
                        overlay))
                    (agent-shell-studio--markdown-faces text))))))))

(defun agent-shell-studio--clear-markdown (box)
  "Undo `agent-shell-studio--draw-markdown' for BOX."
  (when-let* ((drawn (overlay-get box 'agent-shell-studio-markdown)))
    (mapc #'delete-overlay (map-elt drawn :overlays))
    (set-marker (map-elt drawn :start) nil)
    (overlay-put box 'agent-shell-studio-markdown nil)))

(defun agent-shell-studio--delete-boxes (boxes)
  "Delete BOXES, and what is drawn in them."
  (mapc #'agent-shell-studio--clear-markdown boxes)
  (mapc #'delete-overlay boxes))

(defun agent-shell-studio--draw-boxes ()
  "Draw a box around each prompt that was sent."
  (let ((old agent-shell-studio--boxes) boxes)
    (dolist (response (agent-shell-studio--responses))
      (let* ((start (map-elt response :input-start))
             (text-start (save-excursion
                           (goto-char start)
                           (skip-chars-forward " \t\n")
                           (point)))
             (text-end (+ text-start (length (map-elt response :prompt))))
             (end (save-excursion
                    (goto-char text-end)
                    ;; In a restored session, a hidden marker comes before
                    ;; the end of the line.
                    (when (get-text-property (point) 'shell-maker--marker)
                      (goto-char (next-single-property-change
                                  (point) 'shell-maker--marker nil (point-max))))
                    (skip-chars-forward " \t")
                    (if (eq (char-after) ?\n) (1+ (point)) (point))))
             (box (or (pop old) (make-overlay start end nil t)))
             (indent (agent-shell-studio--margin-start)))
        (move-overlay box start end)
        (pcase-dolist (`(,property . ,value)
                       `((face . agent-shell-studio-prompt)
                         (line-prefix . ,indent)
                         (wrap-prefix . ,indent)
                         (priority . 50)
                         (evaporate . t)
                         (after-string . ,(when (eq (char-before end) ?\n)
                                            (agent-shell-studio--prompt-edge)))))
          (unless (equal-including-properties (overlay-get box property) value)
            (overlay-put box property value)))
        ;; Not for the hidden "[steer] " before a prompt that was added.
        (when (get-text-property start 'agent-shell-steer-prefix)
          (setq text-start (min text-end
                                (next-single-property-change
                                 start 'agent-shell-steer-prefix nil text-end))))
        (agent-shell-studio--draw-markdown box text-start text-end)
        (push box boxes)))
    (agent-shell-studio--delete-boxes old)
    (setq agent-shell-studio--boxes (nreverse boxes))))

;; The agent may say what went wrong as a message, "API Error: ...".  When the
;; turn fails, agent-shell adds a block with that text, a code and a button,
;; in a frame of line characters.  Both are drawn as one box.

(defvar-local agent-shell-studio--errors nil
  "Overlays drawing the errors.")

(defconst agent-shell-studio--error-head
  (rx bos "╭─" (+ space) "⚠ Error (" (group (*? nonl)) ") ⚠" (+ space))
  "What agent-shell writes before the text of an error.")

(defun agent-shell-studio--block-at (position)
  "Return the (ID START END) of agent-shell's block at POSITION, or nil."
  (let ((id-at (lambda (position)
                 (map-elt (get-text-property position 'agent-shell-ui-state)
                          :qualified-id))))
    (when-let* ((id (funcall id-at position)))
      (let ((start position) (end position))
        (while (and (> start (point-min)) (equal id (funcall id-at (1- start))))
          (setq start (previous-single-property-change
                       start 'agent-shell-ui-state nil (point-min))))
        (while (and (< end (point-max)) (equal id (funcall id-at end)))
          (setq end (next-single-property-change
                     end 'agent-shell-ui-state nil (point-max))))
        (list id start end)))))

(defun agent-shell-studio--error-in (block)
  "Return the error in BLOCK, an (ID START END), or nil.
It is an alist with its :start and :end and, if it is one of agent-shell and
not a message, its :code and where its text and :button are."
  (pcase-let ((`(,id ,start ,end) block))
    (save-excursion
      (save-match-data
        (goto-char end)
        (skip-chars-backward " \t\n" start)
        (let ((text-end (point)))
          (cond
           ((not id) nil)
           ((string-suffix-p "agent_message_chunk" id)
            (goto-char (if (search-backward "\n\n" start t) (match-end 0) start))
            (skip-chars-forward " \t\n" text-end)
            (when (looking-at-p (rx "API Error" (or ":" " (")))
              `((:start . ,(point)) (:end . ,text-end))))
           ((string-match-p (rx "-failed-" (* nonl) "-code:") id)
            (when-let* ((button (text-property-any start end 'button 'error))
                        (text (buffer-substring-no-properties start button))
                        ((string-match agent-shell-studio--error-head text)))
              (goto-char button)
              (skip-chars-backward " \t\n" start)
              `((:start . ,start) (:end . ,text-end)
                (:code . ,(match-string 1 text))
                (:text-start . ,(+ start (match-end 0)))
                (:text-end . ,(point))
                (:button . ,button)
                (:button-end . ,(next-single-property-change
                                 button 'button nil end)))))))))))

(defun agent-shell-studio--error-follows-p (position)
  "Return non-nil if the text after POSITION starts with an error.
Hidden markers and blank lines before it do not count."
  (save-excursion
    (goto-char position)
    (while (and (not (eobp))
                (or (get-text-property (point) 'shell-maker--marker)
                    (memq (char-after) '(?\s ?\t ?\n))))
      (forward-char))
    (when-let* (((not (eobp)))
                (block (agent-shell-studio--block-at (point)))
                (error (agent-shell-studio--error-in block)))
      (= (point) (map-elt error :start)))))

(defun agent-shell-studio--draw-error (error message)
  "Draw a box around ERROR.
MESSAGE is the message of the agent just above it that says the same, if
any; the box is then around both, and has the text once."
  (let* ((start (map-elt (or message error) :start))
         (end (map-elt error :end))
         (indent (agent-shell-studio--error-start))
         (draw (lambda (start end &rest properties)
                 (let ((overlay (make-overlay start end nil t)))
                   (while properties
                     (overlay-put overlay (pop properties) (pop properties)))
                   (overlay-put overlay 'evaporate t)
                   (push overlay agent-shell-studio--errors))))
         (line-end (save-excursion (goto-char end)
                                   (skip-chars-forward " \t")
                                   (point)))
         (edge (agent-shell-studio--error-edge)))
    (when-let* ((button (map-elt error :button)))
      (unless message
        (funcall draw start (map-elt error :text-start) 'display "" 'priority 60))
      ;; The end of the line of the text stays, for the next one to be a line.
      (let ((text-end (map-elt (or message error)
                               (if message :end :text-end))))
        (funcall draw (save-excursion (goto-char text-end)
                                      (search-forward "\n" button)
                                      (point))
                 button
                 'display (propertize (format "Error %s  " (map-elt error :code))
                                      'face '(agent-shell-studio-muted
                                              agent-shell-studio-error))
                 'priority 60))
      (funcall draw (map-elt error :button-end) end 'display "" 'priority 60))
    (funcall draw start line-end
             'face 'agent-shell-studio-error
             'line-prefix indent 'wrap-prefix indent 'priority 50)
    ;; The edges are drawn on the ends of lines around the box, and not as
    ;; strings before and after it: those would have a bar of their own, and
    ;; show when the response is folded.
    (when (and (eq (char-before start) ?\n)
               ;; Beside the icon, the edge is drawn with it.
               (not (seq-some (lambda (overlay)
                                (eq (overlay-get overlay 'agent-shell-chat--tag)
                                    'agent))
                              (overlays-at (1- start)))))
      (funcall draw (1- start) start 'display (concat "\n" edge) 'priority 60))
    (when (eq (char-after line-end) ?\n)
      (funcall draw line-end (1+ line-end) 'priority 60
               'display (concat (propertize "\n" 'face 'agent-shell-studio-error)
                                edge)))))

(defun agent-shell-studio--clear-errors ()
  "Undo `agent-shell-studio--draw-errors'."
  (mapc #'delete-overlay agent-shell-studio--errors)
  (setq agent-shell-studio--errors nil))

(defun agent-shell-studio--draw-errors ()
  "Draw a box around each error in the current buffer."
  (agent-shell-studio--clear-errors)
  (let ((position (point-min)) message)
    (while (< position (point-max))
      (let* ((block (agent-shell-studio--block-at position))
             (error (and block (agent-shell-studio--error-in block))))
        (when block
          (if (and error (not (map-elt error :button)))
              (progn
                (when message (agent-shell-studio--draw-error message nil))
                (setq message error))
            (let ((same (and error message
                             (string-search
                              (buffer-substring-no-properties
                               (map-elt message :start) (map-elt message :end))
                              (buffer-substring-no-properties
                               (map-elt error :text-start)
                               (map-elt error :text-end))))))
              (when (and message (not same))
                (agent-shell-studio--draw-error message nil))
              (when error
                (agent-shell-studio--draw-error error (and same message)))
              (setq message nil))))
        (setq position (if block
                           (nth 2 block)
                         (next-single-property-change
                          position 'agent-shell-ui-state nil (point-max))))))
    (when message
      (agent-shell-studio--draw-error message nil))))

(defun agent-shell-studio--draw (&optional from)
  "Finish drawing prompts and responses, after `agent-shell-chat--relabel'.
That is only for the latest response when FROM is non-nil, which needs
nothing more."
  (when (and agent-shell-studio--subscription (not from))
    (save-excursion
      (agent-shell-studio--draw-boxes)
      (agent-shell-studio--draw-errors)
      (agent-shell-studio--place-folds))))

(defun agent-shell-studio--set-margin (width)
  "Make the left margin of the current buffer WIDTH columns wide.
With the default width, also put the fringes back where they were."
  (setq left-margin-width width)
  ;; Between the margin and the text, a fringe would split the boxes.
  (if (eql width (default-value 'left-margin-width))
      (kill-local-variable 'fringes-outside-margins)
    (setq fringes-outside-margins t))
  (dolist (window (get-buffer-window-list nil nil t))
    (set-window-margins window width (cdr (window-margins window)))
    (pcase-let ((`(,left ,right . ,_) (window-fringes window)))
      (set-window-fringes window left right fringes-outside-margins))))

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

;; A response is all that follows a prompt, up to the next one.  Those of the
;; latest turn cannot be folded: that is where everything new is drawn, also
;; after the agent has finished.
;;
;; A folded response keeps its text.  An overlay hides it, and
;; `agent-shell-studio--label' draws a line about it after the icon.

(defvar-local agent-shell-studio--folds nil
  "Overlays hiding the folded responses of this buffer.")

(defvar-local agent-shell-studio--search-opened nil
  "Markers at the prompts of the responses the current search unfolded.")

(defvar-local agent-shell-studio--auto-folded nil
  "Marker at the latest prompt when responses were last folded automatically.")

(defvar-local agent-shell-studio--last-point nil
  "Where point was after the last command.")

(defvar-keymap agent-shell-studio-fold-line-map
  :doc "Keymap on the line of a folded response."
  "RET" #'agent-shell-studio-toggle-response)

(defun agent-shell-studio--fold-of (start)
  "Return the overlay folding the response to the prompt at START, or nil."
  (seq-find (lambda (fold)
              (and (overlay-buffer fold)
                   (= start (overlay-get fold 'agent-shell-studio-prompt))))
            agent-shell-studio--folds))

(defun agent-shell-studio--responses ()
  "Return the prompts sent in the current buffer, with their responses.
Each is an alist with the :start, :input-start and text of the :prompt,
the :end of the response, and whether it is :foldable."
  (let* ((ranges (agent-shell-prompt-ranges))
         (live (car (last ranges)))
         (latest t)
         responses)
    ;; The last prompt is the one to type at, unless it was just sent.
    (when (and live (not (get-text-property
                          (min (map-elt live :input-end) (1- (point-max)))
                          'shell-maker--marker)))
      (setq ranges (butlast ranges)))
    (dolist (range ranges)
      (let ((prompt (string-trim (buffer-substring-no-properties
                                  (map-elt range :input-start)
                                  (map-elt range :input-end)))))
        (unless (string-empty-p prompt)
          (when responses
            (setf (map-elt (car responses) :end) (map-elt range :prompt-start)))
          (push (list (cons :start (map-elt range :prompt-start))
                      (cons :input-start (map-elt range :input-start))
                      (cons :prompt prompt)
                      (cons :end (point-max))
                      (cons :foldable nil))
                responses))))
    ;; A prompt added to a running turn does not start another one.
    (dolist (response responses)
      (if latest
          (unless (get-text-property (map-elt response :input-start)
                                     'agent-shell-steer-prefix)
            (setq latest nil))
        (setf (map-elt response :foldable) t)))
    (nreverse responses)))

(defun agent-shell-studio--foldable ()
  "Return the responses that can be folded."
  (seq-filter (lambda (response) (map-elt response :foldable))
              (agent-shell-studio--responses)))

(defun agent-shell-studio--response-at (position responses)
  "Return which of RESPONSES, or their prompts, is at POSITION, or nil."
  (seq-find (lambda (response)
              (and (<= (map-elt response :start) position)
                   (or (< position (map-elt response :end))
                       (= position (point-max)))))
            (reverse responses)))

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

(defun agent-shell-studio--last-message (start end)
  "Return the first line of the last message between START and END, or nil.
That may be the text of an error."
  (let ((position end) message)
    (while (and (not message) (> position start))
      (let ((next (previous-single-property-change
                   position 'agent-shell-ui-state nil start)))
        (when-let* ((id (map-elt (get-text-property next 'agent-shell-ui-state)
                                 :qualified-id))
                    (error (list (agent-shell-studio--error-in
                                  (list id next position))))
                    ((or (map-elt (car error) :button)
                         (string-suffix-p "agent_message_chunk" id))))
          (setq message (car (split-string
                              (buffer-substring-no-properties
                               (or (map-elt (car error) :text-start) next)
                               (or (map-elt (car error) :text-end) position))
                              "\n" t "[ \t]+"))))
        (setq position next)))
    message))

(defun agent-shell-studio--fold-line (response)
  "Return the line shown for RESPONSE when folded."
  (pcase-let* ((start (map-elt response :start))
               (end (map-elt response :end))
               (`(,tools . ,failed) (agent-shell-studio--tool-counts start end))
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
               (message (or (agent-shell-studio--last-message start end) "No message")))
    (concat (propertize (agent-shell-studio--icon-column
                         "nf-cod-chevron_right" 'agent-shell-studio-muted)
                        'cursor t)
            (propertize (truncate-string-to-width message (max 10 width) nil nil "…")
                        'face 'agent-shell-studio-muted)
            summary "\n")))

(defun agent-shell-studio--icon-overlay (role start end)
  "Return the overlay with the icon of ROLE between START and END, or nil."
  (seq-find (lambda (overlay)
              (when-let* ((text (overlay-get overlay 'before-string)))
                (and (overlay-get overlay 'agent-shell-chat--tag)
                     (text-property-any 0 (length text)
                                        'agent-shell-studio-role role text))))
            (overlays-in start end)))

(defun agent-shell-studio--place-folds ()
  "Make the folds hide what is after the icon of their response."
  (setq agent-shell-studio--folds
        (seq-filter #'overlay-buffer agent-shell-studio--folds))
  (when agent-shell-studio--folds
    (dolist (response (agent-shell-studio--responses))
      (when-let* ((fold (agent-shell-studio--fold-of (map-elt response :start)))
                  (end (map-elt response :end))
                  (icon (agent-shell-studio--icon-overlay
                         'agent (map-elt response :input-start) end)))
        (move-overlay (overlay-get fold 'agent-shell-studio-head)
                      (overlay-start icon) (overlay-end icon))
        ;; Keep one blank line.  It is the end of the line before the prompt,
        ;; unless the prompt starts with a blank line of its own.
        (move-overlay
         fold (overlay-end icon)
         (max (overlay-end icon)
              (if (seq-some (lambda (overlay)
                              (and (= (overlay-start overlay) end)
                                   (eq (overlay-get overlay 'agent-shell-chat--tag)
                                       'me-label)
                                   (not (equal (concat
                                                (overlay-get overlay 'before-string)
                                                (overlay-get overlay 'display))
                                               "\n"))))
                            (overlays-in end (1+ end)))
                  (1- end)
                end)))))))

(defun agent-shell-studio--hide (fold hide)
  "Hide the text under the overlay FOLD if HIDE is non-nil, else show it."
  (overlay-put fold 'invisible hide)
  ;; What chat mode draws there has a `display' too, which would show.
  (overlay-put fold 'display (and hide "")))

(defun agent-shell-studio--fold (responses fold)
  "Fold RESPONSES, or unfold them if FOLD is nil."
  (dolist (response responses)
    (let* ((start (map-elt response :start))
           (end (map-elt response :end))
           (overlay (agent-shell-studio--fold-of start)))
      (cond
       ((and overlay (not fold))
        (delete-overlay (overlay-get overlay 'agent-shell-studio-head))
        (delete-overlay overlay))
       ;; A response with no icon is empty.
       ((and fold (not overlay) (map-elt response :foldable)
             (agent-shell-studio--icon-overlay
              'agent (map-elt response :input-start) end))
        (let ((overlay (make-overlay (1- end) end nil t))
              (head (make-overlay (1- end) end nil t)))
          (overlay-put head 'keymap agent-shell-studio-fold-line-map)
          (overlay-put head 'evaporate t)
          ;; The line is drawn on text agent-shell hides.  Any value that is
          ;; not in `buffer-invisibility-spec' lets point rest there.
          (overlay-put head 'invisible 'agent-shell-studio-shown)
          (overlay-put overlay 'agent-shell-studio-head head)
          (overlay-put overlay 'agent-shell-studio-prompt (copy-marker start t))
          (overlay-put overlay 'agent-shell-studio-line
                       (agent-shell-studio--fold-line response))
          (overlay-put overlay 'priority 1000)
          (overlay-put overlay 'evaporate t)
          (overlay-put overlay 'isearch-open-invisible #'agent-shell-studio--open-fold)
          (overlay-put overlay 'isearch-open-invisible-temporary
                       (lambda (overlay hide)
                         (agent-shell-studio--hide overlay (and hide t))))
          (agent-shell-studio--hide overlay t)
          (push overlay agent-shell-studio--folds))))))
  (agent-shell-chat--relabel)
  (agent-shell-studio--leave-folds))

(defun agent-shell-studio--fold-start (fold)
  "Return where the line of the overlay FOLD is."
  (or (overlay-start (overlay-get fold 'agent-shell-studio-head))
      (overlay-start fold)))

(defun agent-shell-studio--leave-folds ()
  "Move point out of folded text, to the line of its response.
Do so in every window showing the buffer."
  (dolist (fold agent-shell-studio--folds)
    (when (overlay-buffer fold)
      (let ((line (agent-shell-studio--fold-start fold))
            (inside (lambda (position)
                      (and (<= (overlay-start fold) position)
                           (< position (overlay-end fold))))))
        (when (funcall inside (point))
          (goto-char line))
        (dolist (window (get-buffer-window-list nil nil t))
          (when (funcall inside (window-point window))
            (set-window-point window line)))))))

(defun agent-shell-studio--skip-fold ()
  "Move point out of the folded text a command moved it into.
For `post-command-hook'.  Coming from the line of the response, go past it."
  (when-let* ((fold (seq-find (lambda (fold)
                                (and (overlay-buffer fold)
                                     (overlay-get fold 'invisible)
                                     (< (overlay-start fold) (point)
                                        (overlay-end fold))))
                              agent-shell-studio--folds))
              (line (agent-shell-studio--fold-start fold)))
    (goto-char (if (and agent-shell-studio--last-point
                        (<= line agent-shell-studio--last-point
                            (overlay-start fold)))
                   (overlay-end fold)
                 line)))
  (setq agent-shell-studio--last-point (point)))

(defun agent-shell-studio--open-fold (fold)
  "Unfold the response the overlay FOLD hides."
  (agent-shell-studio--fold
   `(((:start . ,(marker-position (overlay-get fold 'agent-shell-studio-prompt)))))
   nil))

;; agent-shell has its own way of opening what a search finds, which only
;; knows about its own folds.

(defun agent-shell-studio--search-filter (filter beg end)
  "Unfold the response with the match from BEG to END, then call FILTER.
Around advice of `isearch-filter-predicate'."
  (when-let* (((eq search-invisible 'open))
              (fold (seq-find (lambda (fold)
                                (and (overlay-buffer fold)
                                     (< (overlay-start fold) end)
                                     (< beg (overlay-end fold))))
                              agent-shell-studio--folds)))
    (save-match-data
      (save-excursion
        (push (copy-marker (overlay-get fold 'agent-shell-studio-prompt))
              agent-shell-studio--search-opened)
        (agent-shell-studio--open-fold fold))))
  (funcall filter beg end))

(defun agent-shell-studio--search-end ()
  "Fold what the search unfolded again, but the response where it ended."
  (when agent-shell-studio--search-opened
    (let* ((responses (agent-shell-studio--responses))
           (here (agent-shell-studio--response-at (point) responses)))
      (agent-shell-studio--fold
       (seq-filter (lambda (response)
                     (and (not (eq response here))
                          (seq-some (lambda (marker)
                                      (= marker (map-elt response :start)))
                                    agent-shell-studio--search-opened)))
                   responses)
       t)
      (setq agent-shell-studio--search-opened nil))))

(defun agent-shell-studio--auto-fold (buffer)
  "Fold the previous responses of BUFFER, for `agent-shell-studio-auto-fold'.
Only those since the last time, so that one you unfold stays so."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when-let* (((and agent-shell-studio-auto-fold agent-shell-chat-mode))
                  (responses (agent-shell-studio--foldable))
                  (latest (map-elt (car (last responses)) :end))
                  (seen (or agent-shell-studio--auto-folded (point-min-marker)))
                  ((< seen latest)))
        (setq agent-shell-studio--auto-folded (copy-marker latest t))
        (agent-shell-studio--fold
         (seq-filter (lambda (response) (<= seen (map-elt response :start)))
                     responses)
         t)))))

(defun agent-shell-studio--on-event (event)
  "Fold previous responses after EVENT, if it can start a new turn."
  (when (memq (map-elt event :event) '(input-submitted session-restored))
    ;; Let agent-shell draw the prompt first.
    (run-at-time 0 nil #'agent-shell-studio--auto-fold (current-buffer))))

(defun agent-shell-studio--check-folding ()
  "Signal an error if responses cannot be folded in the current buffer."
  (unless (derived-mode-p 'agent-shell-mode)
    (user-error "Not in an agent-shell conversation"))
  (unless (and agent-shell-studio-mode agent-shell-chat-mode)
    (user-error "Folding needs `agent-shell-studio-mode' and `agent-shell-chat-mode'")))

(defun agent-shell-studio-toggle-response ()
  "Fold the response at point to one line, or unfold it.
On a prompt, do so for the response to it.  The latest response always
stays open."
  (declare (modes agent-shell-mode))
  (interactive)
  (agent-shell-studio--check-folding)
  (let ((response (or (agent-shell-studio--response-at
                       (point) (agent-shell-studio--responses))
                      (user-error "No response here"))))
    (unless (map-elt response :foldable)
      (user-error "The latest response stays open"))
    (agent-shell-studio--fold
     (list response)
     (not (agent-shell-studio--fold-of (map-elt response :start))))))

(defun agent-shell-studio-toggle-response-at-mouse (event)
  "Fold or unfold the response whose icon is clicked in EVENT."
  (interactive "e")
  (let ((end (event-end event)))
    (with-selected-window (posn-window end)
      (goto-char (posn-point end))
      (agent-shell-studio-toggle-response))))

(defun agent-shell-studio-toggle-all-responses ()
  "Fold every response but the latest, or unfold them if all are folded."
  (declare (modes agent-shell-mode))
  (interactive)
  (agent-shell-studio--check-folding)
  (let ((responses (or (agent-shell-studio--foldable)
                       (user-error "No previous responses"))))
    (agent-shell-studio--fold
     responses
     (not (seq-every-p (lambda (response)
                         (agent-shell-studio--fold-of (map-elt response :start)))
                       responses)))))

;;;; Conversations

(defvar-local agent-shell-studio--subscription nil
  "Subscription to the events of this session, while it is drawn our way.")

(defun agent-shell-studio--setup-chat ()
  "Draw prompts and responses in the current conversation.
For `agent-shell-chat-mode-hook'."
  (agent-shell-studio--teardown-chat)
  (when agent-shell-chat-mode
    (setq agent-shell-studio--subscription
          (agent-shell-subscribe-to :shell-buffer (current-buffer)
                                    :on-event #'agent-shell-studio--on-event))
    (agent-shell-studio--set-margin agent-shell-studio--margin)
    ;; By default, text is hidden by any value of `invisible'.
    (when (eq buffer-invisibility-spec t)
      (setq buffer-invisibility-spec '(t)))
    (add-function :around (local 'isearch-filter-predicate)
                  #'agent-shell-studio--search-filter)
    (add-hook 'isearch-mode-end-hook #'agent-shell-studio--search-end nil t)
    (add-hook 'post-command-hook #'agent-shell-studio--skip-fold nil t)
    (agent-shell-studio--draw)))

(defun agent-shell-studio--teardown-chat ()
  "Undo `agent-shell-studio--setup-chat', unfolding every response."
  (when agent-shell-studio--subscription
    (agent-shell-unsubscribe :subscription agent-shell-studio--subscription)
    (setq agent-shell-studio--subscription nil)
    (dolist (fold agent-shell-studio--folds)
      (delete-overlay (overlay-get fold 'agent-shell-studio-head))
      (delete-overlay fold))
    (agent-shell-studio--delete-boxes agent-shell-studio--boxes)
    (agent-shell-studio--clear-errors)
    (setq agent-shell-studio--folds nil
          agent-shell-studio--boxes nil)
    (agent-shell-studio--set-margin (default-value 'left-margin-width))
    (remove-function (local 'isearch-filter-predicate)
                     #'agent-shell-studio--search-filter)
    (remove-hook 'isearch-mode-end-hook #'agent-shell-studio--search-end t)
    (remove-hook 'post-command-hook #'agent-shell-studio--skip-fold t)))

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
;; prompts and responses, `agent-shell-chat--relabel',
;; `agent-shell-chat--label-rows', `agent-shell-chat--ensure-overlay',
;; `agent-shell-chat--draft-indent', `agent-shell-chat--live-marker',
;; `agent-shell-chat--body-indent', `agent-shell-chat--prompt', the
;; overlays they make, and the properties `agent-shell-ui-state',
;; `agent-shell-steer-prefix' and `shell-maker--marker'.  An error is known by
;; the name of its block and the text agent-shell puts around it; if that
;; changes, it is drawn as agent-shell does.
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
  (advice-add 'agent-shell-chat--label-rows
              :around #'agent-shell-studio--rows)
  (advice-add 'agent-shell-chat--ensure-overlay
              :filter-args #'agent-shell-studio--overlay-args)
  (advice-add 'agent-shell-chat--draft-indent
              :filter-return #'agent-shell-studio--draft-indent)
  (advice-add 'agent-shell-chat--live-marker
              :filter-return #'agent-shell-studio--live-marker)
  (advice-add 'agent-shell-chat--relabel :after #'agent-shell-studio--draw)
  (add-hook 'agent-shell-markdown-render-functions
            #'agent-shell-studio--add-languages)
  (dolist (hook agent-shell-studio--hooks)
    (add-hook hook #'agent-shell-studio--setup))
  (add-hook 'agent-shell-chat-mode-hook #'agent-shell-studio--setup-chat)
  (agent-shell-studio--refresh #'agent-shell-studio--setup))

(defun agent-shell-studio--disable ()
  "Turn off `agent-shell-studio-mode'."
  (remove-hook 'enable-theme-functions #'agent-shell-studio--set-faces)
  (pcase-dolist (`(,option . ,value) agent-shell-studio--saved)
    (set-default option value))
  (setq agent-shell-studio--saved nil)
  (advice-remove agent-shell-studio--header-function
                 #'agent-shell-studio--render-header)
  (advice-remove 'agent-shell-chat--label-rows #'agent-shell-studio--rows)
  (advice-remove 'agent-shell-chat--ensure-overlay #'agent-shell-studio--overlay-args)
  (advice-remove 'agent-shell-chat--draft-indent #'agent-shell-studio--draft-indent)
  (advice-remove 'agent-shell-chat--live-marker #'agent-shell-studio--live-marker)
  (advice-remove 'agent-shell-chat--relabel #'agent-shell-studio--draw)
  (remove-hook 'agent-shell-markdown-render-functions
               #'agent-shell-studio--add-languages)
  (agent-shell-studio--remove-languages)
  (dolist (hook agent-shell-studio--hooks)
    (remove-hook hook #'agent-shell-studio--setup))
  (remove-hook 'agent-shell-chat-mode-hook #'agent-shell-studio--setup-chat)
  (agent-shell-studio--refresh (lambda ()
                                 (agent-shell-studio--teardown)
                                 (agent-shell-studio--teardown-chat))))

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
