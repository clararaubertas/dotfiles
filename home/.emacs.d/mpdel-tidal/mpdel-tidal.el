;;; mpdel-tidal.el --- Extras for mpdel on Mopidy + TIDAL  -*- lexical-binding: t; -*-

;; Added keys (under mpdel's prefix, C-x Z, and inside mpdel buffers):
;;   >  next track            <  previous track
;;   z  toggle shuffle        i  cover art of the current track
;;   r  replace queue AND start playing (mpdel's own r only loads it)
;; RET on an "Artist: ..." search result lists that artist's albums;
;; RET on an album lists its tracks.  ^ goes back up.
;; The mode line shows "♪ Artist – Title" while something is playing.
;;
;; Covers and artist/album listings come from Mopidy's HTTP JSON-RPC API
;; (port 6680), because Mopidy's MPD front end can't serve them.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'url)
(require 'libmpdel)
(require 'navigel)
(require 'mpdel)
(require 'mpdel-core)
(require 'mpdel-tablist)
(require 'mpdel-song)

(defgroup mpdel-tidal nil
  "Extras for mpdel on Mopidy + TIDAL."
  :group 'mpdel)

(defcustom mpdel-tidal-rpc-url "http://127.0.0.1:6680/mopidy/rpc"
  "Mopidy's JSON-RPC endpoint."
  :type 'string)

(defcustom mpdel-tidal-mode-line-width 50
  "Maximum width of the now-playing text in the mode line."
  :type 'integer)


;;; Mopidy JSON-RPC

(defun mpdel-tidal--http-body ()
  "Return the body of the HTTP response in the current buffer, as bytes."
  (goto-char (point-min))
  (when (re-search-forward "\r?\n\r?\n" nil t)
    (buffer-substring-no-properties (point) (point-max))))

(defun mpdel-tidal--rpc (method params callback)
  "Call Mopidy METHOD with PARAMS (an alist or nil); pass the result to CALLBACK."
  (let ((url-request-method "POST")
        (url-request-extra-headers '(("Content-Type" . "application/json")))
        (url-request-data
         (encode-coding-string
          (json-serialize `((jsonrpc . "2.0") (id . 1) (method . ,method)
                            ,@(when params `((params . ,params)))))
          'utf-8)))
    (url-retrieve
     mpdel-tidal-rpc-url
     (lambda (status)
       (let ((body (unless (plist-get status :error) (mpdel-tidal--http-body))))
         (kill-buffer (current-buffer))
         (if (not body)
             (message "mpdel-tidal: Mopidy request failed: %S" (plist-get status :error))
           (let ((resp (json-parse-string (decode-coding-string body 'utf-8)
                                          :object-type 'alist :array-type 'list
                                          :null-object nil :false-object nil)))
             (if-let ((err (alist-get 'error resp)))
                 (message "mpdel-tidal: Mopidy error: %s" (alist-get 'message err))
               (funcall callback (alist-get 'result resp)))))))
     nil t t)))


;;; TIDAL artists and albums as folders

(cl-defstruct (mpdel-tidal-ref (:constructor mpdel-tidal-ref-create))
  "A Mopidy library item (artist, album, playlist, folder) that has children."
  uri name kind parent)

(cl-defmethod libmpdel-entity-name ((ref mpdel-tidal-ref))
  (mpdel-tidal-ref-name ref))

;; The id is the URI, so mpdel's a / r send "addid <uri>", which Mopidy
;; expands into every track of the artist or album.
(cl-defmethod libmpdel-entity-id ((ref mpdel-tidal-ref))
  (mpdel-tidal-ref-uri ref))

(cl-defmethod libmpdel-entity-parent ((ref mpdel-tidal-ref))
  (mpdel-tidal-ref-parent ref))

(defun mpdel-tidal--song-from-track (track)
  "Make a libmpdel song from a Mopidy TRACK object."
  (let* ((artists (lambda (list)
                    (mapcar (lambda (a) (libmpdel--artist-create :name (alist-get 'name a)))
                            list)))
         (album (alist-get 'album track))
         (num (lambda (n) (and n (number-to-string n)))))
    (libmpdel--song-create
     :name (alist-get 'name track)
     :file (alist-get 'uri track)
     :track (funcall num (alist-get 'track_no track))
     :disc (funcall num (alist-get 'disc_no track))
     :date (alist-get 'date track)
     :artists (funcall artists (alist-get 'artists track))
     :album (libmpdel--album-create
             :name (alist-get 'name album)
             :date (alist-get 'date album)
             :artists (funcall artists (alist-get 'artists album))))))

(defun mpdel-tidal--ref-from-mopidy (ref parent)
  "Make an `mpdel-tidal-ref' from a Mopidy Ref object REF under PARENT."
  (mpdel-tidal-ref-create :uri (alist-get 'uri ref)
                          :name (alist-get 'name ref)
                          :kind (intern (alist-get 'type ref))
                          :parent parent))

(navigel-method mpdel navigel-children ((ref mpdel-tidal-ref) callback)
  (let ((uri (mpdel-tidal-ref-uri ref)))
    (if (eq (mpdel-tidal-ref-kind ref) 'album)
        ;; lookup gives full track details (numbers, artists, dates).
        (mpdel-tidal--rpc "core.library.lookup" `((uris . ,(vector uri)))
                          (lambda (result)
                            (funcall callback
                                     (mapcar #'mpdel-tidal--song-from-track
                                             (cdar result)))))
      (mpdel-tidal--rpc "core.library.browse" `((uri . ,uri))
                        (lambda (refs)
                          (funcall callback
                                   (mapcar (lambda (r) (mpdel-tidal--ref-from-mopidy r ref))
                                           (seq-remove (lambda (r) (equal (alist-get 'type r) "track"))
                                                       refs))))))))

(navigel-method mpdel navigel-entity-tablist-mode ((_ref mpdel-tidal-ref))
  (mpdel-tablist-mode))

(navigel-method mpdel navigel-tablist-format ((ref mpdel-tidal-ref))
  (if (eq (mpdel-tidal-ref-kind ref) 'album)
      (mpdel-tablist--song-format)
    (vector (list "Name" 0 t))))

(navigel-method mpdel navigel-entity-to-columns ((ref mpdel-tidal-ref))
  (vector (propertize (or (mpdel-tidal-ref-name ref) "") 'face 'mpdel-tablist-album-face)))

(defun mpdel-tidal--song-as-ref (song)
  "If SONG is really a TIDAL artist/album/playlist stand-in, return a ref for it."
  (let ((file (libmpdel-song-file song))
        (name (libmpdel-entity-name song)))
    (when (and file (string-match "\\`tidal:\\(artist\\|album\\|playlist\\):" file))
      (mpdel-tidal-ref-create
       :uri file
       :kind (intern (match-string 1 file))
       :name (if (and name (string-match "\\`[A-Za-z]+: " name))
                 (substring name (match-end 0))
               name)))))

;; Replaces mpdel-song's method: RET on a stand-in opens it as a folder;
;; on a real song it still shows the song page.
(navigel-method mpdel navigel-open ((song libmpdel-song) target)
  (if-let ((ref (mpdel-tidal--song-as-ref song)))
      (mpdel-core-open ref target)
    (mpdel-song-open song)))


;;; Playback commands

(defun mpdel-tidal-replace-and-play ()
  "Replace the queue with the selected entities and start playing."
  (interactive)
  (let ((entities (mpdel-core-selected-entities)))
    (unless entities (user-error "Nothing here to play"))
    (libmpdel-current-playlist-replace entities)
    (libmpdel-play)))

(defun mpdel-tidal-toggle-shuffle ()
  "Toggle shuffle (MPD random mode)."
  (interactive)
  (libmpdel-get-state
   'random
   (lambda (random)
     (if random (libmpdel-playback-unset-random) (libmpdel-playback-set-random))
     (message "Shuffle %s" (if random "off" "on")))))

(define-key mpdel-core-map (kbd ">") #'libmpdel-playback-next)
(define-key mpdel-core-map (kbd "<") #'libmpdel-playback-previous)
(define-key mpdel-core-map (kbd "z") #'mpdel-tidal-toggle-shuffle)
(define-key mpdel-core-map (kbd "r") #'mpdel-tidal-replace-and-play)


;;; Now playing in the mode line

(defvar mpdel-tidal-mode-line-string ""
  "Now-playing text shown in the mode line.")
(put 'mpdel-tidal-mode-line-string 'risky-local-variable t)

(defun mpdel-tidal--update-mode-line ()
  "Refresh `mpdel-tidal-mode-line-string'."
  (let ((song (libmpdel-current-song))
        (state (libmpdel-play-state)))
    (setq mpdel-tidal-mode-line-string
          (if (and song (memq state '(play pause)))
              (concat (if (eq state 'pause) "⏸ " "♪ ")
                      (truncate-string-to-width
                       ;; First artist only: features can list five names.
                       (string-join (delq nil (list (car (mapcar #'libmpdel-entity-name
                                                                 (libmpdel-artists song)))
                                                    (libmpdel-entity-name song)))
                                    " – ")
                       mpdel-tidal-mode-line-width nil nil "…")
                      " ")
            ""))
    (force-mode-line-update t)))

(add-hook 'libmpdel-current-song-changed-hook #'mpdel-tidal--update-mode-line)
(add-hook 'libmpdel-player-changed-hook #'mpdel-tidal--update-mode-line)
(add-to-list 'global-mode-string 'mpdel-tidal-mode-line-string t)

;; mpdel only connects when first used; connect shortly after startup so
;; the mode line knows what's playing.  Harmless if Mopidy isn't running.
(run-with-idle-timer 3 nil (lambda () (ignore-errors (libmpdel-ensure-connection))))


;;; Cover art

(defconst mpdel-tidal-cover-buffer "*mpdel cover*")

(defvar mpdel-tidal--image-cache (make-hash-table :test 'equal)
  "Image URL -> image bytes.")

(define-derived-mode mpdel-tidal-cover-mode special-mode "Cover"
  "Shows the current track's cover art.  g refreshes."
  (setq-local revert-buffer-function (lambda (&rest _) (mpdel-tidal--refresh-cover))))

(defun mpdel-tidal-show-cover ()
  "Show the cover of the current track; it follows track changes while visible."
  (interactive)
  (with-current-buffer (get-buffer-create mpdel-tidal-cover-buffer)
    (unless (derived-mode-p 'mpdel-tidal-cover-mode) (mpdel-tidal-cover-mode)))
  (display-buffer mpdel-tidal-cover-buffer)
  (mpdel-tidal--refresh-cover))

(define-key mpdel-core-map (kbd "i") #'mpdel-tidal-show-cover)

(defun mpdel-tidal--render-cover (song data)
  "Draw SONG's details and image DATA (bytes or nil) in the cover buffer."
  (when-let ((buf (get-buffer mpdel-tidal-cover-buffer)))
    (with-current-buffer buf
      (let* ((inhibit-read-only t)
             (win (get-buffer-window buf t))
             (w (if win (window-body-width win t) 400))
             (h (if win (- (window-body-height win t) (* 4 (frame-char-height))) 400)))
        (erase-buffer)
        (if (not song)
            (insert "Nothing playing.")
          (when (and data (display-images-p))
            (insert-image (create-image data nil t :max-width w :max-height (max h 100)))
            (insert "\n\n"))
          (insert (propertize (or (libmpdel-entity-name song) "") 'face 'bold) "\n"
                  (libmpdel-artists-name song) "\n"
                  (or (libmpdel-album-name song) "")))
        (goto-char (point-min))))))

(defun mpdel-tidal--refresh-cover ()
  "Fetch and show the current track's cover."
  (let* ((song (libmpdel-current-song))
         (file (and song (libmpdel-song-file song)))
         (still-current (lambda ()
                          (let ((now (libmpdel-current-song)))
                            (and now (equal (libmpdel-song-file now) file))))))
    (if (not file)
        (mpdel-tidal--render-cover nil nil)
      (mpdel-tidal--render-cover song nil)  ; text at once, image when it arrives
      (mpdel-tidal--rpc
       "core.library.get_images" `((uris . ,(vector file)))
       (lambda (result)
         (let* ((images (sort (copy-sequence (cdar result))
                              (lambda (a b) (> (or (alist-get 'width a) 0)
                                               (or (alist-get 'width b) 0)))))
                (url (alist-get 'uri (car images))))
           (cond
            ((not url))
            ((gethash url mpdel-tidal--image-cache)
             (when (funcall still-current)
               (mpdel-tidal--render-cover song (gethash url mpdel-tidal--image-cache))))
            (t
             (url-retrieve
              url
              (lambda (status)
                (let ((data (unless (plist-get status :error)
                              (set-buffer-multibyte nil)
                              (mpdel-tidal--http-body))))
                  (kill-buffer (current-buffer))
                  (when data
                    (puthash url data mpdel-tidal--image-cache)
                    (when (funcall still-current)
                      (mpdel-tidal--render-cover song data)))))
              nil t t)))))))))

(defun mpdel-tidal--maybe-refresh-cover ()
  "Refresh the cover if its buffer is on screen."
  (when-let ((buf (get-buffer mpdel-tidal-cover-buffer)))
    (when (get-buffer-window buf 'visible)
      (mpdel-tidal--refresh-cover))))

(add-hook 'libmpdel-current-song-changed-hook #'mpdel-tidal--maybe-refresh-cover)

(provide 'mpdel-tidal)
;;; mpdel-tidal.el ends here
