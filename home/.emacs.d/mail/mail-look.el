;;; mail-look.el --- Gmail-ish three-line rows for notmuch search lists  -*- lexical-binding: t; -*-

;; Each thread in a notmuch search list (Primary, Promotions, ...) becomes:
;;
;;   ● yesterday  Subject of the thread                 <- bold, bright
;;                Sender One, Sender Two                <- senders
;;                First words of the newest message...  <- dim preview
;;
;; Dates are short: a time today, "yesterday", "3 days ago" this week, "Nov 3" this
;; year, then the full date. Unread threads get a pink ● and a pink subject.
;;
;; notmuch's search results contain no message text, so previews are fetched in the
;; background: each row starts with a "…" placeholder, a small queue asks notmuch
;; for the newest message of each thread (top rows first) and fills the row in, and
;; previews are cached so refreshing (g) is instant.
;;
;; Loaded from ~/.emacs (use-package notmuch :config).

;;; Code:

(require 'notmuch)
(require 'cl-lib)
(require 'dom)

(defgroup mail-look nil "Three-line notmuch search rows." :group 'notmuch)

;; Solarized: yellow, blue, base00, base01, magenta.
(defface mail-look-subject '((t :foreground "#b58900" :weight bold))
  "Thread subject.")
(defface mail-look-authors '((t :foreground "#268bd2" :weight normal))
  "Senders.")
(defface mail-look-date '((t :foreground "#657b83" :weight normal))
  "Date.")
(defface mail-look-preview '((t :foreground "#586e75" :weight normal :slant normal))
  "Preview text.")
(defface mail-look-unread '((t :foreground "#d33682" :weight bold))
  "Unread marker (Solarized magenta).")
(defface mail-look-subject-unread '((t :foreground "#d33682" :weight bold))
  "Subject of a thread with unread mail (Solarized magenta).")

(defface mail-look-archived '((t :foreground "#586e75" :weight normal :strike-through nil))
  "Whole row of a thread archived since the list was drawn (base01).")

(defun mail-look--archived-p (result)
  "Non-nil if RESULT was in the inbox when the list was drawn but isn't now."
  (and (member "inbox" (plist-get result :orig-tags))
       (not (member "inbox" (plist-get result :tags)))))

(defun mail-look--face (result face)
  (if (mail-look--archived-p result) 'mail-look-archived face))

(defconst mail-look--indent "              "
  "Lines 2 and 3 start under the subject: 2 for the marker, 12 for the date.")

(defun mail-look--wrap (string)
  "STRING, with long lines wrapping onto lines indented under the subject."
  (propertize string 'wrap-prefix mail-look--indent))

;;;; Line 1: unread marker, short date, subject

(defun mail-look--short-date (timestamp)
  (let* ((time (seconds-to-time timestamp))
         (days (- (time-to-days nil) (time-to-days time))))
    (cond ((= days 0)
           (downcase (string-trim-left (format-time-string "%l:%M%p" time))))
          ((= days 1) "yesterday")
          ((< days 7) (format "%d days ago" days))
          ((equal (format-time-string "%Y" time) (format-time-string "%Y"))
           (string-trim (format-time-string "%b %e" time)))
          (t (format-time-string "%Y-%m-%d" time)))))

(defun mail-look-line1 (_format result)
  (mail-look--wrap
   (concat
   (if (member "unread" (plist-get result :tags))
       (propertize "● " 'face (mail-look--face result 'mail-look-unread))
     "  ")
   (propertize (format "%-12s" (mail-look--short-date (plist-get result :timestamp)))
               'face (mail-look--face result 'mail-look-date))
   (propertize (notmuch-sanitize (or (plist-get result :subject) "(no subject)"))
               'face (mail-look--face result
                                      (if (member "unread" (plist-get result :tags))
                                          'mail-look-subject-unread
                                        'mail-look-subject)))
   "\n")))

;;;; Line 2: senders

(defun mail-look-line2 (_format result)
  ;; notmuch separates senders of matching and non-matching messages with "|".
  ;; You show as "me", as in Gmail.
  (let ((authors (replace-regexp-in-string
                  (concat "\\_<" (regexp-quote user-full-name) "\\_>") "me"
                  (replace-regexp-in-string
                   " *| *" ", " (notmuch-sanitize (or (plist-get result :authors) "")))
                  t)))  ; t: keep "me" lowercase
    (mail-look--wrap
     (concat mail-look--indent (propertize authors 'face (mail-look--face result 'mail-look-authors)) "\n"))))

;;;; Line 3: preview (filled in later)

(defvar mail-look--cache (make-hash-table :test #'equal)
  "\"thread-id timestamp\" -> preview text.")

(defvar mail-look--queue nil
  "Pending (BUFFER KEY MESSAGE-ID) jobs, in order.")

(defvar mail-look--running 0)

(defcustom mail-look-parallel 3
  "How many notmuch processes fetch previews at once."
  :type 'integer)

(defun mail-look--key (result)
  (format "%s %s" (plist-get result :thread) (plist-get result :timestamp)))

(defun mail-look--newest-id (result)
  ;; :query is ("id:a or id:b ..." for matching messages, ...); notmuch lists them
  ;; in thread order, so the last one is the newest.
  (let ((matched (car (plist-get result :query))))
    (when (and matched (string-match ".*\\(id:[^ ]+\\)" matched))
      (match-string 1 matched))))

(defun mail-look--width ()
  (let ((win (get-buffer-window (current-buffer) t)))
    (max 20 (- (if win (window-body-width win) 100) (length mail-look--indent) 1))))

(defun mail-look--fit (text)
  (truncate-string-to-width text (mail-look--width) nil nil "…"))

(defun mail-look-line3 (_format result)
  (let* ((key (mail-look--key result))
         (cached (gethash key mail-look--cache)))
    (mail-look--wrap
     (concat mail-look--indent
            (if cached
                (propertize (mail-look--fit cached) 'face 'mail-look-preview)
              (when-let ((id (mail-look--newest-id result)))
                (setq mail-look--queue
                      (append mail-look--queue (list (list (current-buffer) key id))))
                (run-at-time 0 nil #'mail-look--work))
              (propertize "…" 'face 'mail-look-preview 'mail-look-pending key))))))

;;;; Fetching previews

(defun mail-look--part (part want)
  "First content of type WANT in PART (a notmuch sexp body part), or nil."
  (let ((type (downcase (or (plist-get part :content-type) "")))
        (content (plist-get part :content)))
    (cond ((and (equal type want) (stringp content)) content)
          ((listp content) (seq-some (lambda (p) (mail-look--part p want)) content)))))

(defun mail-look--html-text (html)
  "The visible text of HTML: no tags, styles or scripts."
  (with-temp-buffer
    (insert html)
    (let ((dom (libxml-parse-html-region (point-min) (point-max))))
      ;; Comments too: Outlook-made mail hides whole tables in <!--[if mso]> ones.
      (dolist (tag '(style script head title comment))
        (dolist (node (dom-by-tag dom tag))
          (dom-remove-node dom node)))
      (dom-texts dom " "))))

(defun mail-look--text-part (part)
  "The message's plain text, or the text of its HTML if it has no plain part."
  (or (mail-look--part part "text/plain")
      (when-let ((html (mail-look--part part "text/html")))
        (mail-look--html-text html))))

(defun mail-look--message (thread)
  "The first message plist inside notmuch show's nested THREAD structure."
  (cond ((and (consp thread) (keywordp (car thread))) thread)
        ((consp thread) (seq-some #'mail-look--message thread))))

(defun mail-look--clean (text)
  ;; Drop quoted replies and the "On ... wrote:" line, then squash whitespace.
  (let* ((lines (split-string text "\n"))
         (kept (seq-remove (lambda (l) (or (string-prefix-p ">" (string-trim-left l))
                                           (string-match-p "^On .*wrote:\\s-*$" l)))
                           lines)))
    (string-trim (replace-regexp-in-string "[ \t\n\r ]+" " "
                                           (string-join kept " ")))))

(defun mail-look--fill (buffer key preview)
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (let ((inhibit-read-only t)
            (pos (point-min)))
        (save-excursion
          (while (setq pos (text-property-any pos (point-max) 'mail-look-pending key))
            (let* ((end (or (next-single-property-change pos 'mail-look-pending) (point-max)))
                   (props (text-properties-at pos)))
              (goto-char pos)
              (delete-region pos end)
              ;; Keep the row's own properties (notmuch's result data), but the
              ;; later ones win, so the face and cleared marker go last.
              (insert (apply #'propertize (mail-look--fit preview)
                             (append props
                                     (list 'face 'mail-look-preview
                                           'wrap-prefix mail-look--indent
                                           'mail-look-pending nil))))
              (setq pos (point)))))))))

(defun mail-look--work ()
  (while (and mail-look--queue (< mail-look--running mail-look-parallel))
    (pcase-let ((`(,buffer ,key ,id) (pop mail-look--queue)))
      (if (or (not (buffer-live-p buffer)) (gethash key mail-look--cache))
          (when (gethash key mail-look--cache)
            (mail-look--fill buffer key (gethash key mail-look--cache)))
        (cl-incf mail-look--running)
        (let ((out (generate-new-buffer " *mail-look*")))
          (make-process
           :name "mail-look" :buffer out :noquery t
           :command (list notmuch-command "show" "--format=sexp" "--body=true"
                          "--include-html=true" "--entire-thread=false" id)
           :sentinel
           (lambda (proc _event)
             (unless (process-live-p proc)
               (cl-decf mail-look--running)
               (let ((preview
                      (with-demoted-errors "mail-look: %S"
                        (with-current-buffer out
                          (goto-char (point-min))
                          (let* ((msg (mail-look--message (read out)))
                                 (text (mail-look--text-part (car (plist-get msg :body)))))
                            (if text (mail-look--clean text) ""))))))
                 (kill-buffer out)
                 (puthash key (or preview "") mail-look--cache)
                 (mail-look--fill buffer key (or preview "")))
               (mail-look--work)))))))))

;;;; Buffer (and window) titles, like Gmail's browser tab

;; The window title is the buffer name, so name mail buffers the way Gmail titles
;; its tab:
;;   Primary (3) - clara.raubertas@gmail.com - Gmail      a tab; (3) = unread threads
;;   Christmas dates - clara.raubertas@gmail.com - Gmail  reading a thread
;;   Search results - clara.raubertas@gmail.com - Gmail   any other search
;; Counts update whenever tags change (reading, archiving, ...).

(defun mail-look--account (query)
  "The address whose mail QUERY searches."
  (if (string-match-p "path:work/" (or query "")) "clara@clararaubertas.net"
    "clara.raubertas@gmail.com"))

(defun mail-look--search-title ()
  (let* ((query notmuch-search-query-string)
         (saved (seq-find (lambda (s) (equal (plist-get s :query) query))
                          notmuch-saved-searches))
         (unread (and saved
                      (string-to-number
                       (car (process-lines notmuch-command "count" "--output=threads"
                                           (format "(%s) and tag:unread" query)))))))
    (format "%s%s - %s - Gmail"
            (if saved (plist-get saved :name) "Search results")
            (if (and unread (> unread 0)) (format " (%d)" unread) "")
            (mail-look--account query))))

(defun mail-look--rename (title)
  (unless (equal (buffer-name) title)
    (rename-buffer title t)))

(defun mail-look--title-search ()
  (when (derived-mode-p 'notmuch-search-mode)
    (with-demoted-errors "mail-look title: %S"
      (mail-look--rename (mail-look--search-title)))))

(defun mail-look--title-show ()
  (with-demoted-errors "mail-look title: %S"
    (mail-look--rename
     (format "%s - %s - Gmail"
             (notmuch-sanitize (or (notmuch-show-get-subject) "(no subject)"))
             (mail-look--account
              (car (plist-get (notmuch-show-get-message-properties) :filename)))))))

(defun mail-look--retitle-all (&rest _)
  "Update the titles of all mail lists (unread counts may have changed)."
  (dolist (buf (buffer-list))
    (with-current-buffer buf (mail-look--title-search))))

(defun mail-look--reuse-search (orig &optional query &rest args)
  "Switch to an open list for QUERY (refreshed) instead of opening another.
notmuch finds an open list by its own buffer name, which the renaming above
changes, so without this every `j i' would open one more copy."
  ;; A refresh (g) calls notmuch-search again with NO-DISPLAY (the 5th of ARGS) set;
  ;; let that through, or reusing the buffer would refresh it again, forever.
  (let ((existing (and query
                       (not (nth 4 args))
                       (seq-find (lambda (b)
                                   (with-current-buffer b
                                     (and (not (eq b (current-buffer)))
                                          (derived-mode-p 'notmuch-search-mode)
                                          (equal notmuch-search-query-string query))))
                                 (buffer-list)))))
    (if (not existing)
        (apply orig query args)
      (pop-to-buffer-same-window existing)
      (notmuch-refresh-this-buffer))))

(advice-add 'notmuch-search :around #'mail-look--reuse-search)

(defun mail-look--keep-buffer-name (orig query &rest args)
  "When refreshing (g), name the list as it's named now.
notmuch finds the buffer to refill by the name it first gave it; after
the renaming above that name no longer exists, so without this each `g'
filled a new, hidden buffer and left the one on screen unchanged."
  (if (and (derived-mode-p 'notmuch-search-mode)
           (equal query notmuch-search-query-string))
      (buffer-name)
    (apply orig query args)))

(advice-add 'notmuch-search-buffer-title :around #'mail-look--keep-buffer-name)
(add-hook 'notmuch-search-hook #'mail-look--title-search)

(defun mail-look--mark-thread-read ()
  "Mark every message in the opened thread read, as Gmail does on opening.
notmuch otherwise only marks a message read once you move through it, so
opening a thread and closing it again left it unread."
  (with-demoted-errors "mail-look mark read: %S"
    (notmuch-show-mapc #'notmuch-show-mark-read)))

(add-hook 'notmuch-show-hook #'mail-look--mark-thread-read)
(add-hook 'notmuch-show-hook #'mail-look--title-show)

;; Message headers in a thread: the theme (ef-themes) paints them as full-width
;; bars in nearly the mode-line colour, so a thread looked like stacked buffers.
;; Instead: bold blue text on a faint Solarized base02 background (text only),
;; with a thin whitish full-width rule above every message after the first.
(defface mail-look-rule '((t :underline (:color "#eee8d5") :height 0.4 :extend t))
  "Thin full-width rule drawn between messages in a thread.")

(defun mail-look--style-headers ()
  (set-face-attribute 'notmuch-message-summary-face nil
                      :inherit nil :extend nil :weight 'bold
                      :foreground "#268bd2" :background "#073642"))
(with-eval-after-load 'notmuch-show (mail-look--style-headers))

(defconst mail-look--rule-string
  (concat (propertize " " 'display '(space :align-to right) 'face 'mail-look-rule)
          (propertize "\n" 'face 'mail-look-rule))
  "A short line whose bottom edge is a full-width rule.")

(defun mail-look--draw-rules ()
  "Put a rule above each message's header line, except the first message."
  (with-demoted-errors "mail-look rules: %S"
    (remove-overlays (point-min) (point-max) 'mail-look-rule t)
    (let ((first t))
      (notmuch-show-mapc
       (lambda ()
         (if first
             (setq first nil)
           (let ((ov (make-overlay (line-beginning-position) (line-beginning-position))))
             (overlay-put ov 'mail-look-rule t)
             (overlay-put ov 'before-string mail-look--rule-string))))))))

(add-hook 'notmuch-show-hook #'mail-look--draw-rules)
;; Every tag change (reading marks read, archiving, +/-) goes through notmuch-tag.
(advice-add 'notmuch-tag :after #'mail-look--retitle-all)

;;;; Counts on the hello screen: conversations, with unread

;; notmuch's hello screen counts messages, so a tab with 23 conversations showed
;; 43. Show conversations instead, with the unread ones: "23 (3)".

(defun mail-look--thread-counts (queries)
  "Thread counts for QUERIES, in one `notmuch count --batch' run."
  (with-temp-buffer
    (dolist (q queries) (insert (replace-regexp-in-string "\n" " " q) "\n"))
    (call-process-region (point-min) (point-max) notmuch-command t t nil
                         "count" "--batch" "--output=threads" "--exclude=true")
    (goto-char (point-min))
    (mapcar (lambda (_) (prog1 (read (current-buffer)) (forward-line 1))) queries)))

(defun mail-look--hello-counts (orig query-list &rest options)
  (let* ((results (apply orig query-list options))
         (queries (mapcar (lambda (r) (plist-get r :query)) results))
         (totals (mail-look--thread-counts queries))
         (unread (mail-look--thread-counts
                  (mapcar (lambda (q) (format "(%s) and tag:unread" q)) queries))))
    (cl-mapcar (lambda (r total new)
                 (plist-put r :count
                            (concat (number-to-string total)
                                    (if (> new 0)
                                        (propertize (format " (%d)" new)
                                                    'face 'mail-look-unread)
                                      "    "))))
               results totals unread)))

(defun mail-look--nice-count (orig n)
  "Let the hello screen print the \"23 (3)\" strings made above."
  (if (stringp n) n (funcall orig n)))

(with-eval-after-load 'notmuch-hello
  (advice-add 'notmuch-hello-query-counts :around #'mail-look--hello-counts)
  (advice-add 'notmuch-hello-nice-number :around #'mail-look--nice-count))

;;;; Replying from the list

;; notmuch's `r'/`R' in a list reply to the whole thread, which `notmuch reply'
;; refuses for threads of more than one message ("did not match precisely one
;; message"). Reply to the thread's newest message instead, as Gmail does.

(defun mail-look--newest-message (thread-id)
  (car (process-lines notmuch-command "search" "--output=messages"
                      "--sort=newest-first" "--limit=1" thread-id)))

(defun mail-look-reply-sender (&optional prompt-for-sender)
  "Reply to the sender of the newest message in the thread at point."
  (interactive "P")
  (notmuch-mua-new-reply (mail-look--newest-message (notmuch-search-find-thread-id))
                         prompt-for-sender nil))

(defun mail-look-reply-all (&optional prompt-for-sender)
  "Reply to everyone on the newest message in the thread at point."
  (interactive "P")
  (notmuch-mua-new-reply (mail-look--newest-message (notmuch-search-find-thread-id))
                         prompt-for-sender t))

(with-eval-after-load 'notmuch
  (define-key notmuch-search-mode-map (kbd "r") #'mail-look-reply-sender)
  (define-key notmuch-search-mode-map (kbd "R") #'mail-look-reply-all))

;;;; Opening attachments

;; `o' on an attachment (or any part) in the message view opens it in your default
;; app via xdg-open, like double-clicking it. The file is saved first to
;; ~/.cache/mail-parts/ (not /tmp, which lives in RAM here).

(defvar mail-look-parts-dir (expand-file-name "~/.cache/mail-parts/"))

(defun mail-look-open-part ()
  "Open the attachment under the cursor in its default application."
  (interactive)
  (notmuch-show-apply-to-current-part-handle
   (lambda (handle)
     (let* ((type (mm-handle-media-type handle))
            (name (or (mm-handle-filename handle)
                      (concat "part" (or (mailcap-mime-type-to-extension type) ".bin"))))
            (file (expand-file-name (file-name-nondirectory name) mail-look-parts-dir)))
       (make-directory mail-look-parts-dir t)
       (mm-save-part-to-file handle file)
       ;; 0: don't wait, so the app keeps running after Emacs moves on.
       (call-process "xdg-open" nil 0 nil file)
       (message "Opening %s" (file-name-nondirectory file))))))

(with-eval-after-load 'notmuch-show
  (define-key notmuch-show-mode-map (kbd "o") #'mail-look-open-part))

;;;; Turn it on

(setq notmuch-search-result-format
      '((mail-look-line1 . "") (mail-look-line2 . "") (mail-look-line3 . "")))

;; Newest first, like Gmail (notmuch's default is oldest first). Each search buffer
;; keeps its own copy of this, so set the default: a plain setq run while a search
;; buffer is current would only change that buffer.
(setq-default notmuch-search-oldest-first nil)

(provide 'mail-look)
;;; mail-look.el ends here
