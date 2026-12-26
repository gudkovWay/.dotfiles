;;; lisp/my-diagrams.el --- Unified Async Org/Markdown Diagrams, Smart SVG Matte & Mtime Live Reload -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'filenotify)
(require 'subr-x)

;; --- 0. Configuration ---
(defvar my/diagram-enabled t
  "Render inline d2/mermaid source blocks asynchronously in Org & Markdown buffers.")

(defvar my/diagram-cache-dir (expand-file-name "~/.cache/doc-diagram")
  "Content-addressed cache directory passed to `doc-diagram --cache-dir'.")

(defconst my/diagram-supported-langs '("d2" "mermaid")
  "Source block languages rendered inline via `doc-diagram'.")

(defconst my/diagram-dark-bg "#1D2127"
  "Locked Ember x Nibelung opaque diagram canvas.")

(defconst my/diagram-light-matte "#E9ECEF"
  "Display-only matte for external transparent SVGs with dark ink (never mutates source).")

(defvar-local my/diagram--overlays nil
  "Active diagram/error overlays in current buffer.")

(defvar-local my/diagram--in-flight nil
  "Hash table of active render processes (key -> process).")

(defvar-local my/diagram--results nil
  "Hash table of completed render results (key -> plist :file :width :height :aspect-warn :error).")

(defvar-local my/diagram--file-mtimes nil
  "Hash table mapping expanded linked image paths to last-seen modification time.")

(defvar-local my/diagram--dir-watches nil
  "Alist of (DIR . WATCH-DESCRIPTOR) for live-reloading overwritten linked images.")

(defvar-local my/diagram--tty-initial-refresh-done nil
  "Non-nil once the one-shot Tern initial relayout retry has run for this buffer.")

(defvar my/diagram--last-log nil
  "Recent error/diagnostic messages for `doc-diagram-show-log'.")

;; --- 1. Smart Async SVG Rasterization with Pixel-Luminance Dark/Light Matte ---
(defconst my/svg-smart-raster-script
  (concat
   "set -eu; "
   "src=\"$1\"; out=\"$2\"; dark_bg=\"$3\"; light_bg=\"$4\"; "
   "raw=\"${out}.raw.png\"; "
   "trap 'rm -f \"$raw\"' EXIT; "
   "rsvg-convert -z 1.5 -o \"$raw\" \"$src\"; "
   "if command -v magick >/dev/null 2>&1; then "
   "  alpha_mean=$(magick \"$raw\" -alpha extract -format \"%[fx:mean]\" info: 2>/dev/null || echo 1); "
   "  premul_luma=$(magick \"$raw\" -background black -alpha remove -colorspace Gray -format \"%[fx:mean]\" info: 2>/dev/null || echo 0.5); "
   "  bg=$(awk -v a=\"$alpha_mean\" -v pl=\"$premul_luma\" -v dk=\"$dark_bg\" -v lt=\"$light_bg\" "
   "    'BEGIN { if (a >= 0.85) print dk; else if (a > 0.001 && (pl / a) <= 0.45) print lt; else print dk }'); "
   "  if [ \"$bg\" = \"$light_bg\" ]; then "
   "    magick \"$raw\" -background \"$light_bg\" -flatten -bordercolor \"$light_bg\" -border 14 \"$out\"; "
   "  else "
   "    magick \"$raw\" -background \"$dark_bg\" -flatten \"$out\"; "
   "  fi; "
   "else "
   "  rsvg-convert --background-color \"$dark_bg\" -z 1.5 -o \"$out\" \"$src\"; "
   "fi")
  "Shell pipeline: rasterizes SVG at 1.5x via librsvg, inspects opaque-pixel luminance,
and composites onto `#1D2127` (dark/opaque SVGs) or `#E9ECEF` card (external black-ink transparent SVGs).")

(defvar my/svg-smart-cache (make-hash-table :test 'equal)
  "Maps SVG path -> (MTIME . PNG-PATH) for both TTY and GUI smart SVG rendering.")

(defun my/svg-smart--cache-get (file)
  (when-let* ((entry (gethash file my/svg-smart-cache))
              (attrs (file-attributes file))
              (mtime (file-attribute-modification-time attrs)))
    (if (and (equal (car entry) mtime)
             (file-exists-p (cdr entry))
             (> (or (file-attribute-size (file-attributes (cdr entry))) 0) 0))
        (cdr entry)
      (remhash file my/svg-smart-cache)
      (ignore-errors (delete-file (cdr entry)))
      nil)))

(defun my/svg-smart--cache-put (file png)
  (when-let* ((attrs (file-attributes file))
              (mtime (file-attribute-modification-time attrs)))
    (when-let* ((old (gethash file my/svg-smart-cache)))
      (unless (string= (cdr old) png)
        (ignore-errors (delete-file (cdr old)))))
    (puthash file (cons mtime png) my/svg-smart-cache)
    (when (fboundp 'kitty-graphics--png-cache-put)
      (kitty-graphics--png-cache-put file png))
    png))

(defun my/svg-rasterize-smart-sync (file)
  "Synchronously rasterize SVG FILE with smart dark/light luminance matte."
  (or (my/svg-smart--cache-get file)
      (when (and (file-exists-p file) (executable-find "rsvg-convert"))
        (let ((out (make-temp-file "doom-svg-smart-" nil ".png")))
          (if (and (zerop (call-process "sh" nil nil nil "-c"
                                        my/svg-smart-raster-script "_"
                                        file out my/diagram-dark-bg my/diagram-light-matte))
                   (file-exists-p out)
                   (> (or (file-attribute-size (file-attributes out)) 0) 0))
              (my/svg-smart--cache-put file out)
            (ignore-errors (delete-file out))
            nil)))))

(defvar my/svg-smart--in-flight (make-hash-table :test 'equal)
  "Maps SVG path -> list of callbacks awaiting truly-async rasterization.")

(defun my/svg-rasterize-smart-async (file callback)
  "Truly asynchronously rasterize SVG FILE via `make-process' and invoke CALLBACK with PNG path."
  (let ((cached (my/svg-smart--cache-get file)))
    (cond
     (cached (funcall callback cached))
     ((not (and (file-exists-p file) (executable-find "rsvg-convert")))
      (funcall callback nil))
     ((gethash file my/svg-smart--in-flight)
      (puthash file (cons callback (gethash file my/svg-smart--in-flight))
               my/svg-smart--in-flight))
     (t
      (puthash file (list callback) my/svg-smart--in-flight)
      (let ((out (make-temp-file "doom-svg-smart-" nil ".png")))
        (condition-case nil
            (make-process
             :name (concat "doom-svg-" (file-name-nondirectory file))
             :command (list "sh" "-c" my/svg-smart-raster-script "_"
                            file out my/diagram-dark-bg my/diagram-light-matte)
             :noquery t
             :connection-type 'pipe
             :sentinel
             (lambda (proc _event)
               (when (memq (process-status proc) '(exit signal))
                 (let* ((ok (and (zerop (process-exit-status proc))
                                 (file-exists-p out)
                                 (> (or (file-attribute-size (file-attributes out)) 0) 0)))
                        (res (if ok
                                 (my/svg-smart--cache-put file out)
                               (ignore-errors (delete-file out))
                               nil))
                        (cbs (prog1 (gethash file my/svg-smart--in-flight)
                               (remhash file my/svg-smart--in-flight))))
                   (dolist (cb (nreverse cbs))
                     (ignore-errors (funcall cb res)))))))
          (error
           (ignore-errors (delete-file out))
           (let ((cbs (prog1 (gethash file my/svg-smart--in-flight)
                        (remhash file my/svg-smart--in-flight))))
             (dolist (cb (nreverse cbs))
               (ignore-errors (funcall cb nil)))))))))))

;; Cleanup smart-SVG temp PNGs on Emacs exit
(add-hook 'kill-emacs-hook
          (lambda ()
            (maphash (lambda (_k entry)
                       (ignore-errors (delete-file (cdr entry))))
                     my/svg-smart-cache)
            (clrhash my/svg-smart-cache)))

;; --- 2. Kitty-Graphics Integration + Mtime-Aware Cache Eviction ---
(defun my/kitty-graphics-evict-file (file)
  "Evict expanded FILE (and its `file-truename' if symlinked) from image/PNG/smart-SVG caches."
  (let* ((abs (expand-file-name file))
         (true (ignore-errors (file-truename abs)))
         (keys (if (and true (not (string= true abs))) (list abs true) (list abs))))
    (dolist (k keys)
      ;; Clear smart SVG cache
      (when-let* ((entry (gethash k my/svg-smart-cache)))
        (ignore-errors (delete-file (cdr entry)))
        (remhash k my/svg-smart-cache))
      ;; Clear kitty-graphics PNG conversion cache
      (when (and (boundp 'kitty-graphics--png-cache) (hash-table-p kitty-graphics--png-cache))
        (when-let* ((entry (gethash k kitty-graphics--png-cache)))
          (unless (string= (cdr entry) k)
            (ignore-errors (delete-file (cdr entry))))
          (remhash k kitty-graphics--png-cache)))
      ;; Clear kitty-graphics image-id cache (path-only keyed upstream -> stale without eviction!)
      (when (and (boundp 'kitty-graphics--image-cache) (hash-table-p kitty-graphics--image-cache))
        (when-let* ((old-id (gethash k kitty-graphics--image-cache)))
          (when (fboundp 'kitty-graphics--evict-image-everywhere)
            (ignore-errors (kitty-graphics--evict-image-everywhere k old-id)))
          (remhash k kitty-graphics--image-cache)
          (when (boundp 'kitty-graphics--cache-lru)
            (setq kitty-graphics--cache-lru (delete k kitty-graphics--cache-lru))))))))

(defun my/buffer-linked-image-files ()
  "Return list of existing expanded image paths linked in current Org/Markdown buffer."
  (let ((base-dir (if buffer-file-name
                      (file-name-directory buffer-file-name)
                    default-directory))
        (files nil))
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (cond
         ((derived-mode-p 'org-mode)
          (while (re-search-forward
                  "\\[\\[\\(?:file:\\)?\\([^]\n]+?\\.\\(?:svg\\|png\\|jpe?g\\|webp\\|gif\\)\\)\\(?:\\]\\[[^]\n]*\\)?\\]\\]"
                  nil t)
            (unless (save-excursion (beginning-of-line) (looking-at-p "^[ \t]*#"))
              (let ((abs (expand-file-name (match-string-no-properties 1) base-dir)))
                (when (file-exists-p abs)
                  (cl-pushnew abs files :test #'equal))))))
         ((derived-mode-p 'markdown-mode)
          (while (re-search-forward
                  "!\\[[^]\n]*\\](\\([^)\n]+?\\.\\(?:svg\\|png\\|jpe?g\\|webp\\|gif\\)\\))"
                  nil t)
            (let ((abs (expand-file-name (match-string-no-properties 1) base-dir)))
              (when (file-exists-p abs)
                (cl-pushnew abs files :test #'equal))))))))
    (nreverse files)))

(defun my/diagram--evict-changed-linked-images (&optional force)
  "Check mtimes of all linked images in buffer. Evict & return changed file list."
  (unless my/diagram--file-mtimes
    (setq my/diagram--file-mtimes (make-hash-table :test 'equal)))
  (let ((changed nil))
    (dolist (abs (my/buffer-linked-image-files))
      (let* ((attrs (file-attributes abs))
             (mtime (and attrs (file-attribute-modification-time attrs)))
             (prev (gethash abs my/diagram--file-mtimes)))
        (when (or force (and prev (not (equal prev mtime))))
          (my/kitty-graphics-evict-file abs)
          (when (fboundp 'image-flush)
            (ignore-errors (clear-image-cache abs)))
          (push abs changed))
        (when mtime
          (puthash abs mtime my/diagram--file-mtimes))))
    changed))

(defun my/diagram--refresh-linked-images (&optional force)
  "Refresh linked inline images in Org/Markdown, evicting any files whose mtime changed."
  (when (or (derived-mode-p 'org-mode) (derived-mode-p 'markdown-mode))
    (let ((changed (my/diagram--evict-changed-linked-images force)))
      (cond
       ((derived-mode-p 'org-mode)
        (when (or force changed)
          (if (and (not (display-graphic-p)) (bound-and-true-p kitty-graphics-mode))
              (progn
                ;; Remove only non-diagram kitty overlays so changed links re-create cleanly
                (dolist (ov (overlays-in (point-min) (point-max)))
                  (when (and (overlay-get ov 'kitty-graphics)
                             (not (overlay-get ov 'my-diagram)))
                    (let ((ov-file (overlay-get ov 'kitty-graphics-file)))
                      (when (or force (member ov-file changed))
                        (ignore-errors (kitty-graphics--remove-overlay ov))))))
                (ignore-errors (org-display-inline-images))
                (when (fboundp 'kitty-graphics--schedule-refresh)
                  (kitty-graphics--schedule-refresh t)))
            (ignore-errors (org-redisplay-inline-images)))))
       ((derived-mode-p 'markdown-mode)
        (when (or force changed)
          (if (and (not (display-graphic-p)) (bound-and-true-p kitty-graphics-mode))
              (progn
                (dolist (ov (overlays-in (point-min) (point-max)))
                  (when (and (overlay-get ov 'kitty-graphics)
                             (not (overlay-get ov 'my-diagram)))
                    (let ((ov-file (overlay-get ov 'kitty-graphics-file)))
                      (when (or force (member ov-file changed))
                        (ignore-errors (kitty-graphics--remove-overlay ov))))))
                (when (fboundp 'markdown-display-inline-images)
                  (ignore-errors (markdown-display-inline-images)))
                (when (fboundp 'kitty-graphics--schedule-refresh)
                  (kitty-graphics--schedule-refresh t)))
            (when (fboundp 'markdown-display-inline-images)
              (ignore-errors
                (markdown-remove-inline-images)
                (markdown-display-inline-images))))))))))

;; Lightweight inotify watches on linked-image parent directories so agent image overwrites
;; reload live even when the .org file itself wasn't touched.
(defun my/diagram--clear-dir-watches ()
  (dolist (pair my/diagram--dir-watches)
    (ignore-errors (file-notify-rm-watch (cdr pair))))
  (setq my/diagram--dir-watches nil))

(defun my/diagram--sync-dir-watches ()
  (when (and (or (derived-mode-p 'org-mode) (derived-mode-p 'markdown-mode))
             (fboundp 'file-notify-add-watch))
    (let* ((buf (current-buffer))
           (dirs (cl-remove-duplicates
                  (mapcar #'file-name-directory (my/buffer-linked-image-files))
                  :test #'equal))
           (new-watches nil))
      ;; Drop obsolete watches
      (dolist (pair my/diagram--dir-watches)
        (if (member (car pair) dirs)
            (push pair new-watches)
          (ignore-errors (file-notify-rm-watch (cdr pair)))))
      ;; Add missing watches
      (dolist (dir dirs)
        (when (and (file-directory-p dir)
                   (not (assoc dir new-watches)))
          (when-let* ((desc
                       (ignore-errors
                         (file-notify-add-watch
                          dir '(change)
                          (lambda (event)
                            (when (memq (nth 1 event) '(changed created renamed))
                              (let ((ev-file (nth 2 event)))
                                (when (and (stringp ev-file)
                                           (string-match-p "\\.\\(?:svg\\|png\\|jpe?g\\|webp\\|gif\\)\\'"
                                                           (downcase ev-file))
                                           (buffer-live-p buf))
                                  (run-with-idle-timer
                                   0.15 nil
                                   (lambda ()
                                     (when (buffer-live-p buf)
                                       (with-current-buffer buf
                                         (my/diagram--refresh-linked-images nil)))))))))))))
            (push (cons dir desc) new-watches))))
      (setq my/diagram--dir-watches new-watches))))

;; Wire smart async SVG converter + GUI SVG matte + Kitty Tern detection
(after! kitty-graphics
  (advice-add 'kitty-graphics--kitty-detect :around
              (lambda (orig-fn &rest args)
                (or (apply orig-fn args)
                    (and (kitty-graphics--frame-getenv "TERN_PANE")
                         (not (kitty-graphics--frame-getenv "TMUX"))))))
  (advice-add 'kitty-graphics--convert-to-png :around
              (lambda (orig-fn file)
                (if (and (stringp file)
                         (string-suffix-p ".svg" file t)
                         (executable-find "rsvg-convert"))
                    (or (my/svg-rasterize-smart-sync file) (funcall orig-fn file))
                  (funcall orig-fn file))))
  (advice-add 'kitty-graphics--convert-to-png-async :around
              (lambda (orig-fn file callback)
                (if (and (stringp file)
                         (string-suffix-p ".svg" file t)
                         (executable-find "rsvg-convert"))
                    (my/svg-rasterize-smart-async
                     file
                     (lambda (png)
                       (if png
                           (funcall callback png)
                         (funcall orig-fn file callback))))
                  (funcall orig-fn file callback))))
  (setq kitty-graphics-max-width 140
        kitty-graphics-max-height 22
        kitty-graphics-org-image-scale 'fit
        kitty-graphics-org-image-fit-width 0.96
        kitty-graphics-org-image-fit-height 16
        kitty-graphics-markdown-image-scale 'fit
        kitty-graphics-markdown-image-fit-width 0.96
        kitty-graphics-markdown-image-fit-height 18))

;; GUI Emacs: also apply smart dark/light SVG matte so external black-ink transparent SVGs are legible!
(after! org
  (setq org-image-actual-width '(800))
  (advice-add 'org--create-inline-image :around
              (lambda (orig-fn file width)
                (if (and (display-graphic-p)
                         (stringp file)
                         (string-suffix-p ".svg" file t)
                         (file-exists-p file)
                         (executable-find "rsvg-convert"))
                    (let ((smart-png (my/svg-rasterize-smart-sync (expand-file-name file))))
                      (if smart-png
                          (funcall orig-fn smart-png width)
                        (funcall orig-fn file width)))
                  (funcall orig-fn file width)))))

;; --- 3. Unified Async Non-Mutating Diagram Block Renderer (Org + Markdown) ---
(defun my/diagram--find-cli ()
  "Return path to canonical `doc-diagram' CLI."
  (or (let ((p (expand-file-name "~/.local/bin/doc-diagram")))
        (and (file-executable-p p) p))
      (executable-find "doc-diagram")))

(defun my/diagram--display-mode ()
  "Return `gui', `kitty', `ascii', or nil."
  (cond
   ((display-graphic-p) 'gui)
   ((and (bound-and-true-p kitty-graphics-mode)
         (bound-and-true-p kitty-graphics--active-backend))
    'kitty)
   (t 'ascii)))

(defun my/diagram--hash (lang src)
  (secure-hash 'sha256 (concat "v2|" lang "\n" (string-trim src))))

(defun my/diagram--remove-overlay (ov)
  (when (overlayp ov)
    (if (and (overlay-get ov 'kitty-graphics)
             (fboundp 'kitty-graphics--remove-overlay))
        (ignore-errors (kitty-graphics--remove-overlay ov))
      (when (overlay-buffer ov)
        (delete-overlay ov)))))

(defun my/diagram-clear-buffer ()
  "Remove all inline diagram overlays in current buffer."
  (dolist (ov my/diagram--overlays)
    (my/diagram--remove-overlay ov))
  (setq my/diagram--overlays nil))

(defun my/diagram--org-has-file-results-p (header-args block-end)
  "Return non-nil if Org src block has explicit `:file' AND a following `#+RESULTS:'."
  (and header-args
       (string-match-p ":file\\b" header-args)
       (save-excursion
         (goto-char block-end)
         (forward-line 1)
         (skip-chars-forward " \t\n")
         (looking-at-p "^[ \t]*#\\+RESULTS:"))))

(defun my/diagram--find-blocks ()
  "Find all renderable d2/mermaid source blocks in current Org or Markdown buffer.
Never mutates buffer text; skips Org blocks that already carry explicit `:file` + `#+RESULTS:`."
  (let ((blocks nil))
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (cond
         ((derived-mode-p 'org-mode)
          (let ((case-fold-search t))
            (while (re-search-forward
                    "^[ \t]*#\\+begin_src[ \t]+\\(d2\\|mermaid\\)\\([ \t].*\\)?$"
                    nil t)
              (let* ((block-beg (match-beginning 0))
                     (lang (downcase (match-string-no-properties 1)))
                     (hdr-args (or (match-string-no-properties 2) "")))
                (forward-line 1)
                (let ((body-beg (point)))
                  (if (re-search-forward "^[ \t]*#\\+end_src[ \t]*$" nil t)
                      (let* ((body-end (match-beginning 0))
                             (block-end (match-end 0))
                             (src (buffer-substring-no-properties body-beg body-end)))
                        (when (and (> body-end body-beg)
                                   (not (string-empty-p (string-trim src)))
                                   (not (my/diagram--org-has-file-results-p hdr-args block-end)))
                          (push (list :lang lang
                                      :block-beg block-beg
                                      :body-beg body-beg
                                      :body-end body-end
                                      :block-end block-end
                                      :source src
                                      :hash (my/diagram--hash lang src))
                                blocks)))
                    (goto-char (point-max))))))))
         ((derived-mode-p 'markdown-mode)
          (while (re-search-forward
                  "^[ \t]*\\(`\\{3,\\}\\|~\\{3,\\}\\)[ \t]*\\([Dd]2\\|[Mm][Ee][Rr][Mm][Aa][Ii][Dd]\\)\\(?:[ \t].*\\)?$"
                  nil t)
            (let* ((block-beg (match-beginning 0))
                   (delim (match-string-no-properties 1))
                   (lang (downcase (match-string-no-properties 2)))
                   (dch (aref delim 0))
                   (dlen (length delim))
                   (close-re (format "^[ \t]*%c\\{%d,\\}[ \t]*$" dch dlen)))
              (forward-line 1)
              (let ((body-beg (point)))
                (if (re-search-forward close-re nil t)
                    (let* ((body-end (match-beginning 0))
                           (block-end (match-end 0))
                           (src (buffer-substring-no-properties body-beg body-end)))
                      (when (and (> body-end body-beg)
                                 (not (string-empty-p (string-trim src))))
                        (push (list :lang lang
                                    :block-beg block-beg
                                    :body-beg body-beg
                                    :body-end body-end
                                    :block-end block-end
                                    :source src
                                    :hash (my/diagram--hash lang src))
                              blocks)))
                  (goto-char (point-max))))))))))
    (nreverse blocks)))

(defun my/diagram--block-at-point ()
  "Return diagram block plist enclosing point, or nil."
  (let ((pt (point)))
    (cl-find-if (lambda (b)
                  (and (>= pt (plist-get b :block-beg))
                       (<= pt (plist-get b :block-end))))
                (my/diagram--find-blocks))))

(defun my/diagram--first-block-in-subtree ()
  "Return first diagram block inside current Org subtree, or nil."
  (when (derived-mode-p 'org-mode)
    (save-excursion
      (let* ((start (if (ignore-errors (org-back-to-heading t)) (point) (point-min)))
             (bound (if (ignore-errors (org-end-of-subtree t t)) (point) (point-max))))
        (cl-find-if (lambda (b)
                      (and (>= (plist-get b :block-beg) start)
                           (<= (plist-get b :block-end) bound)))
                    (my/diagram--find-blocks))))))

(defun my/diagram--first-block-in-buffer ()
  (car (my/diagram--find-blocks)))

(defun my/diagram--parse-json-output (text)
  "Parse JSON object emitted by `doc-diagram --json', returning hash-table or nil."
  (let ((trimmed (string-trim (or text ""))))
    (when (and (not (string-empty-p trimmed))
               (string-prefix-p "{" trimmed))
      (ignore-errors (json-parse-string trimmed :object-type 'hash-table :array-type 'list)))))

(defun my/diagram--extract-error (obj fallback)
  (let ((errs (and (hash-table-p obj) (gethash "errors" obj))))
    (if (and (listp errs) (car errs) (hash-table-p (car errs)))
        (let* ((code (or (gethash "code" (car errs)) "ERROR"))
               (msg (car (split-string (or (gethash "message" (car errs)) "") "\n"))))
          (if (string-prefix-p (concat code ":") msg)
              msg
            (format "%s: %s" code msg)))
      (string-trim (or fallback "doc-diagram failed")))))

(defun my/diagram--attach-error-badge (body-beg body-end hash lang mode err-msg)
  "Show a non-destructive inline Ember-red error badge instead of failing silently."
  (let* ((ov-end (max body-beg (if (and (> body-end body-beg)
                                        (eq (char-before body-end) ?\n))
                                   (1- body-end)
                                 body-end)))
         (short (if (> (length err-msg) 110)
                    (concat (substring err-msg 0 107) "...")
                  err-msg))
         (badge (concat
                 (propertize (format " ⚠ [%s] " lang)
                             'face '(:background "#36252B" :foreground "#FF8A97" :weight bold))
                 (propertize (concat " " short " ")
                             'face '(:background "#252A30" :foreground "#F1F3F5"))
                 (propertize " (Insert to edit · M-x doc-diagram-show-log)"
                             'face '(:foreground "#ADB5BD"))))
         (ov (make-overlay body-beg ov-end nil t nil)))
    (overlay-put ov 'display badge)
    (overlay-put ov 'evaporate t)
    (overlay-put ov 'my-diagram t)
    (overlay-put ov 'my-diagram-hash hash)
    (overlay-put ov 'my-diagram-mode mode)
    (overlay-put ov 'my-diagram-span (cons body-beg body-end))
    (push ov my/diagram--overlays)
    ov))

(defun my/diagram--attach-overlay (body-beg body-end hash lang res mode)
  "Attach rendered image/ASCII/error overlay onto BODY-BEG..BODY-END."
  (let ((err (plist-get res :error))
        (file (plist-get res :file))
        (aspect-warn (plist-get res :aspect-warn))
        (ov nil))
    (if err
        (my/diagram--attach-error-badge body-beg body-end hash lang mode err)
      (when (and file (file-exists-p file))
        (pcase mode
          ('kitty
           (let ((fn (if (derived-mode-p 'org-mode)
                         'kitty-graphics--org-display-image
                       'kitty-graphics--markdown-display-image)))
             (when (fboundp fn)
               (setq ov (ignore-errors (funcall fn file body-beg body-end))))))
          ('gui
           (let* ((ov-end (max body-beg (if (and (> body-end body-beg)
                                                 (eq (char-before body-end) ?\n))
                                            (1- body-end)
                                          body-end)))
                  (win (get-buffer-window (current-buffer)))
                  (max-px (if (window-live-p win)
                              (max 360 (min 960 (- (window-body-width win t) 48)))
                            800))
                  (img (ignore-errors (create-image file 'png nil :max-width max-px))))
             (when img
               (setq ov (make-overlay body-beg ov-end nil t nil))
               (overlay-put ov 'display img)
               (overlay-put ov 'evaporate t))))
          ('ascii
           (when-let* ((txt (ignore-errors
                              (with-temp-buffer
                                (insert-file-contents file)
                                (buffer-string))))
                       ((not (string-empty-p (string-trim txt)))))
             (let ((disp (propertize (if (string-suffix-p "\n" txt) txt (concat txt "\n"))
                                     'face '(:foreground "#CED4DA"))))
               (setq ov (make-overlay body-beg body-end nil t nil))
               (overlay-put ov 'display disp)
               (overlay-put ov 'evaporate t)))))
        (when (overlayp ov)
          (overlay-put ov 'my-diagram t)
          (overlay-put ov 'my-diagram-hash hash)
          (overlay-put ov 'my-diagram-mode mode)
          (overlay-put ov 'my-diagram-file file)
          (overlay-put ov 'my-diagram-span (cons body-beg body-end))
          (when aspect-warn
            (overlay-put ov 'after-string
                         (propertize "  ↳ wide diagram — SPC o p for full-res Tern preview\n"
                                     'face '(:foreground "#ADB5BD" :slant italic))))
          (push ov my/diagram--overlays))
        ov))))

(defun my/diagram--render-async (buf cli block mode)
  "Run `doc-diagram' asynchronously for BLOCK without blocking Emacs."
  (let* ((lang (plist-get block :lang))
         (hash (plist-get block :hash))
         (src (plist-get block :source))
         (fmt (if (eq mode 'ascii) "ascii" "png"))
         (key (concat hash ":" fmt)))
    (unless my/diagram--in-flight
      (setq my/diagram--in-flight (make-hash-table :test 'equal)))
    (unless my/diagram--results
      (setq my/diagram--results (make-hash-table :test 'equal)))
    (unless (or (gethash key my/diagram--in-flight)
                (gethash key my/diagram--results))
      (make-directory my/diagram-cache-dir t)
      (let* ((in-file (make-temp-file (expand-file-name "src-" my/diagram-cache-dir) nil (concat "." lang)))
             (out-buf (generate-new-buffer " *doc-diagram-out*"))
             (cmd (list cli
                        "--lang" lang
                        "--input" in-file
                        "--cache-dir" my/diagram-cache-dir
                        "--format" fmt
                        "--theme" "dark"
                        "--json")))
        (with-temp-file in-file (insert src))
        (condition-case err
            (let ((proc (make-process
                         :name (concat "doc-diagram-" (substring hash 0 8))
                         :buffer out-buf
                         :command cmd
                         :noquery t
                         :connection-type 'pipe
                         :sentinel
                         (lambda (p _event)
                           (when (memq (process-status p) '(exit signal))
                             (let ((raw (when (buffer-live-p out-buf)
                                          (with-current-buffer out-buf (buffer-string)))))
                               (ignore-errors (kill-buffer out-buf))
                               (ignore-errors (delete-file in-file))
                               (let* ((obj (my/diagram--parse-json-output raw))
                                      (ok (and (zerop (process-exit-status p))
                                               (hash-table-p obj)
                                               (eq (gethash "ok" obj) t)))
                                      (out-file (and ok (or (gethash "output" obj)
                                                            (gethash "png" obj)
                                                            (gethash "svg" obj))))
                                      (res (if (and ok out-file (file-exists-p out-file))
                                               (list :file out-file
                                                     :width (gethash "width" obj)
                                                     :height (gethash "height" obj)
                                                     :aspect-warn (eq (gethash "aspect_warn" obj) t))
                                             (let ((emsg (my/diagram--extract-error obj raw)))
                                               (push (format "[%s %s] %s"
                                                             (format-time-string "%H:%M:%S")
                                                             lang emsg)
                                                     my/diagram--last-log)
                                               (list :error emsg)))))
                                 (when (buffer-live-p buf)
                                   (with-current-buffer buf
                                     (when my/diagram--in-flight
                                       (remhash key my/diagram--in-flight))
                                     (when my/diagram--results
                                       (puthash key res my/diagram--results))
                                     (my/diagram-render-buffer)
                                     (when (and (not (display-graphic-p))
                                                (bound-and-true-p kitty-graphics-mode)
                                                (fboundp 'kitty-graphics--schedule-refresh))
                                       (kitty-graphics--schedule-refresh t)))))))))))
              (puthash key proc my/diagram--in-flight))
          (error
           (ignore-errors (kill-buffer out-buf))
           (ignore-errors (delete-file in-file))
           (puthash key (list :error (error-message-string err)) my/diagram--results)))))))

(defun my/diagram--render-for-preview (block callback)
  "Render BLOCK to crisp SVG/PNG asynchronously via `doc-diagram' and pass path to CALLBACK."
  (let ((cli (my/diagram--find-cli)))
    (if (not cli)
        (funcall callback nil)
      (make-directory my/diagram-cache-dir t)
      (let* ((lang (plist-get block :lang))
             (src (plist-get block :source))
             ;; PNG @2x (or native D2 PNG) renders identically in Tern preview without ComicShannsMono fallback
             (in-file (make-temp-file (expand-file-name "prev-" my/diagram-cache-dir) nil (concat "." lang)))
             (out-buf (generate-new-buffer " *doc-diagram-prev*"))
             (cmd (list cli
                        "--lang" lang
                        "--input" in-file
                        "--cache-dir" my/diagram-cache-dir
                        "--format" "png"
                        "--theme" "dark"
                        "--json")))
        (with-temp-file in-file (insert src))
        (make-process
         :name "doc-diagram-preview"
         :buffer out-buf
         :command cmd
         :noquery t
         :connection-type 'pipe
         :sentinel
         (lambda (p _event)
           (when (memq (process-status p) '(exit signal))
             (let ((raw (when (buffer-live-p out-buf)
                          (with-current-buffer out-buf (buffer-string)))))
               (ignore-errors (kill-buffer out-buf))
               (ignore-errors (delete-file in-file))
               (let* ((obj (my/diagram--parse-json-output raw))
                      (out-file (and (zerop (process-exit-status p))
                                     (hash-table-p obj)
                                     (eq (gethash "ok" obj) t)
                                     (or (gethash "output" obj) (gethash "png" obj)))))
                 (funcall callback (and out-file (file-exists-p out-file) out-file)))))))))))

(defun my/diagram-render-buffer (&rest _)
  "Render all inline d2/mermaid blocks in current Org or Markdown buffer (non-blocking)."
  (when (or (derived-mode-p 'org-mode) (derived-mode-p 'markdown-mode))
    (let* ((cli (my/diagram--find-cli))
           (mode (and cli (my/diagram--display-mode)))
           (md-hidden-ok (or (derived-mode-p 'org-mode)
                             (bound-and-true-p markdown-hide-markup))))
      (if (not (and my/diagram-enabled md-hidden-ok cli mode))
          (my/diagram-clear-buffer)
        (let* ((blocks (my/diagram--find-blocks))
               (pt (point))
               (in-insert (and (bound-and-true-p evil-state) (eq evil-state 'insert)))
               (fmt (if (eq mode 'ascii) "ascii" "png"))
               (active-blocks
                (cl-remove-if
                 (lambda (b)
                   (and in-insert
                        (>= pt (plist-get b :block-beg))
                        (<= pt (plist-get b :block-end))))
                 blocks))
               (kept nil))
          ;; Prune stale overlays (edited hash, moved span, or block now in Insert mode)
          (dolist (ov my/diagram--overlays)
            (let* ((live (and (overlayp ov) (overlay-buffer ov)))
                   (ov-hash (and live (overlay-get ov 'my-diagram-hash)))
                   (ov-mode (and live (overlay-get ov 'my-diagram-mode)))
                   (ov-span (and live (overlay-get ov 'my-diagram-span)))
                   (match (and live
                               (eq ov-mode mode)
                               (cl-find-if
                                (lambda (b)
                                  (and (equal ov-hash (plist-get b :hash))
                                       (equal ov-span (cons (plist-get b :body-beg)
                                                            (plist-get b :body-end)))))
                                active-blocks))))
              (if match
                  (push ov kept)
                (my/diagram--remove-overlay ov))))
          (setq my/diagram--overlays (nreverse kept))
          ;; Attach ready results or start async render
          (dolist (b active-blocks)
            (let* ((body-beg (plist-get b :body-beg))
                   (body-end (plist-get b :body-end))
                   (hash (plist-get b :hash))
                   (lang (plist-get b :lang))
                   (key (concat hash ":" fmt))
                   (already (cl-some (lambda (ov)
                                       (and (equal (overlay-get ov 'my-diagram-hash) hash)
                                            (equal (overlay-get ov 'my-diagram-span)
                                                   (cons body-beg body-end))))
                                     my/diagram--overlays)))
              (unless already
                (let ((res (and my/diagram--results (gethash key my/diagram--results))))
                  (if res
                      (my/diagram--attach-overlay body-beg body-end hash lang res mode)
                    (my/diagram--render-async (current-buffer) cli b mode)))))))))))

;; --- 4. Interactive Commands (Zero Keybinding Collisions with SPC m d / SPC m e m) ---
(defun doc-diagram-toggle ()
  "Toggle inline d2/mermaid diagram rendering in current Org/Markdown buffer."
  (interactive)
  (setq-local my/diagram-enabled (not my/diagram-enabled))
  (if my/diagram-enabled
      (progn
        (when my/diagram--results (clrhash my/diagram--results))
        (my/diagram-render-buffer)
        (message "doc-diagram inline render: ON"))
    (my/diagram-clear-buffer)
    (message "doc-diagram inline render: OFF")))

(defun doc-diagram-refresh ()
  "Force-evict stale caches and re-render all inline diagrams & linked images in buffer."
  (interactive)
  (when my/diagram--results (clrhash my/diagram--results))
  (my/diagram-clear-buffer)
  (my/diagram--refresh-linked-images t)
  (my/diagram-render-buffer)
  (my/diagram--sync-dir-watches)
  (message "doc-diagram: refreshed diagrams & linked images"))

(defun doc-diagram-export (&optional slug)
  "Export d2/mermaid block at point to sibling `assets/<slug>.png' via `doc-diagram'."
  (interactive)
  (let* ((block (or (my/diagram--block-at-point)
                    (user-error "Point is not inside a d2 or mermaid source block")))
         (cli (or (my/diagram--find-cli)
                  (user-error "doc-diagram CLI not found")))
         (lang (plist-get block :lang))
         (base-dir (if buffer-file-name
                       (file-name-directory buffer-file-name)
                     default-directory))
         (assets-dir (expand-file-name "assets" base-dir))
         (default-slug (format "diagram-%s" (substring (plist-get block :hash) 0 8)))
         (name (or slug (read-string "Asset filename (without .png): " default-slug)))
         (out-png (expand-file-name (concat name ".png") assets-dir))
         (in-file (make-temp-file "doc-diagram-exp-" nil (concat "." lang))))
    (make-directory assets-dir t)
    (unwind-protect
        (progn
          (with-temp-file in-file (insert (plist-get block :source)))
          (let ((rc (call-process cli nil nil nil
                                  "--lang" lang
                                  "--input" in-file
                                  "--output" out-png
                                  "--format" "png"
                                  "--theme" "dark")))
            (if (and (zerop rc) (file-exists-p out-png))
                (progn
                  (kill-new (format "[[file:assets/%s.png]]" name))
                  (message "Exported %s (Org link copied to kill-ring)" out-png))
              (user-error "doc-diagram export failed (rc=%s)" rc))))
      (ignore-errors (delete-file in-file)))))

(defun doc-mobile-export ()
  "Export current Org file to self-contained mobile Markdown (`generated/<stem>.md`) via `org-export'."
  (interactive)
  (unless (and buffer-file-name (derived-mode-p 'org-mode))
    (user-error "doc-mobile-export requires a saved .org buffer"))
  (let ((cli (or (let ((p (expand-file-name "~/.local/bin/org-export")))
                   (and (file-executable-p p) p))
                 (executable-find "org-export"))))
    (unless cli
      (user-error "org-export CLI not found at ~/.local/bin/org-export"))
    (save-buffer)
    (let* ((buf (get-buffer-create "*doc-mobile-export*"))
           (rc (call-process cli nil buf nil buffer-file-name "--md")))
      (if (zerop rc)
          (message "org-export: generated mobile Markdown for %s" (file-name-nondirectory buffer-file-name))
        (display-buffer buf)
        (user-error "org-export failed (rc=%s); see *doc-mobile-export*" rc)))))

(defun doc-diagram-show-log ()
  "Show recent `doc-diagram' diagnostics/errors."
  (interactive)
  (let ((buf (get-buffer-create "*doc-diagram-log*")))
    (with-current-buffer buf
      (erase-buffer)
      (if my/diagram--last-log
          (dolist (line (reverse my/diagram--last-log))
            (insert line "\n"))
        (insert "No doc-diagram errors recorded in this session.\n")))
    (display-buffer buf)))

;; Backward-compatible aliases for Markdown hooks in config.el
(defalias 'my/md-render-mermaid-blocks #'my/diagram-render-buffer)
(defalias 'my/md-mermaid--clear-all #'my/diagram-clear-buffer)
(defalias 'my/md-toggle-mermaid #'doc-diagram-toggle)

;; --- 5. Hooks: Clean Org/Markdown Lifecycle (No org-cycle-hook Transmit Storm!) ---
(defun my/org-setup-diagrams-h ()
  "Initialize inline images, diagrams, smooth scrolling, and dir watches for Org buffers."
  (when (derived-mode-p 'org-mode)
    (setq-local scroll-margin 2
                scroll-conservatively 101
                org-appear-autolinks nil)
    (add-hook 'kill-buffer-hook #'my/diagram-clear-buffer nil t)
    (add-hook 'kill-buffer-hook #'my/diagram--clear-dir-watches nil t)
    (add-hook 'change-major-mode-hook #'my/diagram-clear-buffer nil t)
    (add-hook 'change-major-mode-hook #'my/diagram--clear-dir-watches nil t)
    (my/diagram--evict-changed-linked-images nil)
    (my/diagram--sync-dir-watches)
    (my/diagram-render-buffer)
    ;; Single one-shot initial Tern relayout recovery (never re-fired on every TAB!)
    (when (and (not (display-graphic-p))
               (bound-and-true-p kitty-graphics-mode)
               (not my/diagram--tty-initial-refresh-done))
      (setq my/diagram--tty-initial-refresh-done t)
      (let ((buf (current-buffer)))
        (run-with-idle-timer
         0.25 nil
         (lambda ()
           (when (buffer-live-p buf)
             (with-current-buffer buf
               (when (and (derived-mode-p 'org-mode)
                          (bound-and-true-p kitty-graphics-mode))
                 (ignore-errors
                   (org-display-inline-images)
                   (my/diagram-render-buffer)
                   (setq kitty-graphics--force-redisplay t)
                   (kitty-graphics--refresh)))))))
        (run-with-idle-timer
         0.75 nil
         (lambda ()
           (when (buffer-live-p buf)
             (with-current-buffer buf
               (when (and (derived-mode-p 'org-mode)
                          (bound-and-true-p kitty-graphics-mode))
                 (ignore-errors
                   (when (fboundp 'kitty-graphics--forget-terminal-transmits)
                     (kitty-graphics--forget-terminal-transmits (frame-terminal (selected-frame))))
                   (dolist (ov (overlays-in (point-min) (point-max)))
                     (when (overlay-get ov 'kitty-graphics)
                       (overlay-put ov 'kitty-graphics-last-row nil)
                       (overlay-put ov 'kitty-graphics-placements nil)))
                   (setq kitty-graphics--force-redisplay t)
                   (kitty-graphics--refresh)))))))))))

(defun my/org-on-cycle-h (&rest _)
  "Lightweight fold-change update: never forgets terminal transmits on TAB."
  (when (derived-mode-p 'org-mode)
    (when (and (not (display-graphic-p))
               (bound-and-true-p kitty-graphics-mode))
      (ignore-errors (org-display-inline-images))
      (my/diagram-render-buffer)
      (when (fboundp 'kitty-graphics--on-org-cycle)
        (ignore-errors (kitty-graphics--on-org-cycle))))))

(defun my/diagram-on-save-or-revert-h ()
  (when (or (derived-mode-p 'org-mode) (derived-mode-p 'markdown-mode))
    (my/diagram--refresh-linked-images nil)
    (my/diagram-render-buffer)
    (my/diagram--sync-dir-watches)))

(defun my/diagram-rerender-visible-h (&rest _)
  (dolist (win (window-list nil 'no-mini))
    (with-current-buffer (window-buffer win)
      (when (or (derived-mode-p 'org-mode) (derived-mode-p 'markdown-mode))
        (my/diagram-render-buffer)))))

(add-hook 'org-mode-hook #'my/org-setup-diagrams-h)
(add-hook 'org-cycle-hook #'my/org-on-cycle-h)
(add-hook 'after-save-hook #'my/diagram-on-save-or-revert-h)
(add-hook 'after-revert-hook #'my/diagram-on-save-or-revert-h)
(add-hook 'window-setup-hook
          (lambda ()
            (dolist (buf (buffer-list))
              (with-current-buffer buf
                (when (derived-mode-p 'org-mode)
                  (my/org-setup-diagrams-h))))))
(add-hook 'window-configuration-change-hook #'my/diagram-rerender-visible-h)
(add-hook 'window-size-change-functions #'my/diagram-rerender-visible-h)

(after! evil
  (add-hook 'evil-insert-state-entry-hook #'my/diagram-render-buffer)
  (add-hook 'evil-insert-state-exit-hook #'my/diagram-render-buffer))

(provide 'my-diagrams)
;;; lisp/my-diagrams.el ends here
