;;; lisp/my-org-ux.el --- Unified Ember x Nibelung Dark Org UX, Reading & Slide Mode -*- lexical-binding: t; -*-

(require 'cl-lib)

;; --- 1. Unified Ember x Nibelung Dark Palette Tokens (locked #11) ---
(defconst my/ui-canvas      "#1D2127")
(defconst my/ui-surface     "#252A30")
(defconst my/ui-elevated    "#2B3035")
(defconst my/ui-border      "#4B5263")
(defconst my/ui-stroke      "#748094")
(defconst my/ui-text-hi     "#F1F3F5")
(defconst my/ui-text        "#CED4DA")
(defconst my/ui-text-muted  "#ADB5BD") ; >= 6.30:1 AA on #1D2127/#282C34 (replaces #6C757D)
(defconst my/ui-accent      "#9BB1FF")
(defconst my/ui-ember       "#FF8F71")
(defconst my/ui-secondary   "#FFC6FF")
(defconst my/ui-ok          "#93CE70")
(defconst my/ui-warn        "#F2C36A")
(defconst my/ui-error       "#FF8A97")

(defun my/org-apply-unified-faces (&optional frame)
  "Apply locked Ember x Nibelung Dark faces for Org-mode (both TTY and GUI)."
  (let ((gui (display-graphic-p (or frame (selected-frame)))))
    (with-selected-frame (or frame (selected-frame))
      ;; Document title & metadata
      (when (facep 'org-document-title)
        (set-face-attribute 'org-document-title nil
                            :foreground my/ui-text-hi
                            :background 'unspecified
                            :weight 'bold
                            :height (if gui 1.35 1.0)))
      (dolist (f '(org-document-info org-document-info-keyword org-meta-line
                   org-drawer org-special-keyword org-ellipsis org-property-value))
        (when (facep f)
          (set-face-attribute f nil
                              :foreground my/ui-text-muted
                              :background 'unspecified
                              :weight 'normal)))
      ;; Heading hierarchy aligned with Markdown & Tern
      (when (facep 'org-level-1)
        (set-face-attribute 'org-level-1 nil
                            :foreground my/ui-text-hi :background 'unspecified
                            :weight 'bold :height (if gui 1.22 1.0)))
      (when (facep 'org-level-2)
        (set-face-attribute 'org-level-2 nil
                            :foreground my/ui-accent :background 'unspecified
                            :weight 'bold :height (if gui 1.12 1.0)))
      (when (facep 'org-level-3)
        (set-face-attribute 'org-level-3 nil
                            :foreground my/ui-secondary :background 'unspecified
                            :weight 'bold :height (if gui 1.05 1.0)))
      (when (facep 'org-level-4)
        (set-face-attribute 'org-level-4 nil
                            :foreground my/ui-ok :background 'unspecified
                            :weight 'bold :height 1.0))
      (dolist (f '(org-level-5 org-level-6 org-level-7 org-level-8))
        (when (facep f)
          (set-face-attribute f nil
                              :foreground my/ui-text :background 'unspecified
                              :weight 'bold :height 1.0)))
      ;; Code, blocks, quotes, links, tables
      (when (facep 'org-block)
        (set-face-attribute 'org-block nil
                            :background my/ui-surface :extend t))
      (dolist (f '(org-block-begin-line org-block-end-line))
        (when (facep f)
          (set-face-attribute f nil
                              :foreground my/ui-text-muted
                              :background my/ui-surface
                              :weight 'normal
                              :extend t)))
      (when (facep 'org-quote)
        (set-face-attribute 'org-quote nil
                            :foreground my/ui-text-muted
                            :background my/ui-surface
                            :slant 'italic
                            :extend t))
      (when (facep 'org-code)
        (set-face-attribute 'org-code nil
                            :foreground my/ui-secondary
                            :background (if gui my/ui-elevated 'unspecified)))
      (when (facep 'org-verbatim)
        (set-face-attribute 'org-verbatim nil
                            :foreground my/ui-accent
                            :background (if gui my/ui-elevated 'unspecified)))
      (when (facep 'org-formula)
        (set-face-attribute 'org-formula nil
                            :foreground my/ui-accent :background 'unspecified))
      (when (facep 'org-link)
        (set-face-attribute 'org-link nil
                            :foreground my/ui-accent :underline t))
      (when (facep 'org-table)
        (set-face-attribute 'org-table nil
                            :foreground my/ui-text :background 'unspecified))
      (when (facep 'org-checkbox)
        (set-face-attribute 'org-checkbox nil
                            :foreground my/ui-accent :weight 'bold))
      (when (facep 'org-tag)
        (set-face-attribute 'org-tag nil
                            :foreground my/ui-text-muted :weight 'normal))
      (when (facep 'org-date)
        (set-face-attribute 'org-date nil
                            :foreground my/ui-accent :underline nil))
      ;; org-modern readability polish
      (when (facep 'org-modern-label)
        (set-face-attribute 'org-modern-label nil
                            :background my/ui-elevated :foreground my/ui-text-hi
                            :box nil))
      (when (facep 'org-modern-tag)
        (set-face-attribute 'org-modern-tag nil
                            :background my/ui-elevated :foreground my/ui-text-muted
                            :box nil))
      (when (facep 'org-modern-todo)
        (set-face-attribute 'org-modern-todo nil
                            :background my/ui-elevated :foreground my/ui-ember
                            :weight 'bold :box nil))
      (when (facep 'org-modern-done)
        (set-face-attribute 'org-modern-done nil
                            :background my/ui-elevated :foreground my/ui-ok
                            :weight 'bold :box nil))
      (when (facep 'org-modern-block-name)
        (set-face-attribute 'org-modern-block-name nil
                            :foreground my/ui-accent :weight 'semi-bold)))))

(add-hook 'doom-load-theme-hook #'my/org-apply-unified-faces 90)
(add-hook 'after-make-frame-functions #'my/org-apply-unified-faces 90)
(add-hook 'window-setup-hook #'my/org-apply-unified-faces 90)
(after! org
  (my/org-apply-unified-faces))
(after! org-modern
  (setq org-modern-star 'replace
        org-modern-replace-stars "◉○◈◇▸"
        org-modern-hide-stars nil
        org-modern-table nil
        org-modern-block-fringe nil
        org-modern-list '((?+ . "•") (?- . "•") (?* . "◦"))
        org-modern-checkbox '((?X . "☑") (?- . "◐") (?\s . "☐")))
  (my/org-apply-unified-faces))

;; --- 2. Responsive Reading Width (visual-fill-column) ---
(defvar my/org-reading-width 96
  "Target text width when centering Org presentations / reading views.")

(defvar my/org-reading-min-window-width 114
  "Only center via `visual-fill-column-mode' when window is at least this wide.")

(defun my/org-sync-visual-fill (&optional win)
  "Enable/disable `visual-fill-column-mode' responsively so narrow splits never squish."
  (when (and (bound-and-true-p my/org-present-mode)
             (fboundp 'visual-fill-column-mode))
    (let* ((w (or win (get-buffer-window (current-buffer))))
           (cols (and (window-live-p w) (window-total-width w))))
      (if (and cols (>= cols my/org-reading-min-window-width))
          (progn
            (setq-local visual-fill-column-width my/org-reading-width
                        visual-fill-column-center-text t)
            (unless (bound-and-true-p visual-fill-column-mode)
              (visual-fill-column-mode 1)))
        (when (bound-and-true-p visual-fill-column-mode)
          (visual-fill-column-mode -1))))))

(defun my/org-sync-all-visual-fills (&rest _)
  (dolist (win (window-list nil 'no-mini))
    (with-current-buffer (window-buffer win)
      (when (bound-and-true-p my/org-present-mode)
        (my/org-sync-visual-fill win)))))

(add-hook 'window-size-change-functions #'my/org-sync-all-visual-fills)
(add-hook 'window-configuration-change-hook #'my/org-sync-all-visual-fills)

;; --- 3. Upgraded Tern Preview (SPC o p) with Sticky Slide Geometry & Revision Guard ---
(defvar-local my/org-present--preview-active nil
  "Non-nil once Tern preview pane has been opened during `my/org-present-mode'.")

(defvar-local my/org-present--preview-rev 0
  "Monotonic revision counter guarding async preview renders against stale updates.")

(defvar-local my/org-present--had-inline-images nil
  "Whether inline images were active before entering `my/org-present-mode'.")

(defvar-local my/org-present--saved-line-numbers nil)
(defvar-local my/org-present--saved-hl-line nil)
(defvar-local my/org-present--saved-header-line nil)
(defvar-local my/org-present--saved-tabs nil)

(defconst my/org-present-placeholder-dir
  (expand-file-name "~/.cache/doom-diagrams/slide-placeholders")
  "Directory storing quiet dark SVG placeholders for text-only slides.")

(defun my/org-slide-info ()
  "Return plist (:index N :total M :title STR :id KEY) for current Org heading."
  (if (not (derived-mode-p 'org-mode))
      (list :index 1 :total 1 :title (buffer-name) :id (buffer-name))
    (save-excursion
      (save-restriction
        (let ((cur-pos (progn
                         (ignore-errors (org-back-to-heading t))
                         (point))))
          (widen)
          (let ((total 0)
                (idx 0)
                (title (or (and buffer-file-name (file-name-nondirectory buffer-file-name))
                           (buffer-name))))
            (goto-char (point-min))
            (while (re-search-forward "^\\* \\(.+\\)$" nil t)
              (setq total (1+ total))
              (when (<= (match-beginning 0) cur-pos)
                (setq idx total
                      title (string-trim
                             (replace-regexp-in-string
                              "[ \t]+:[[:alnum:]_@#%:]+:[ \t]*$" ""
                              (match-string-no-properties 1))))))
            (list :index (max 1 idx)
                  :total (max 1 total)
                  :title title
                  :id (format "%s:%d" (or buffer-file-name (buffer-name)) (max 1 idx)))))))))

(defun my/org--svg-escape (s)
  (let ((out (or s "")))
    (setq out (replace-regexp-in-string "&" "&amp;" out t t))
    (setq out (replace-regexp-in-string "<" "&lt;" out t t))
    (setq out (replace-regexp-in-string ">" "&gt;" out t t))
    (setq out (replace-regexp-in-string "\"" "&quot;" out t t))
    out))

(defun my/org-present--write-placeholder (info)
  "Write a quiet dark slide-number SVG placeholder so Tern preview keeps geometry."
  (make-directory my/org-present-placeholder-dir t)
  (let* ((idx (plist-get info :index))
         (tot (plist-get info :total))
         (title (plist-get info :title))
         (short-title (if (> (length title) 54)
                          (concat (substring title 0 51) "...")
                        title))
         (hash (substring (secure-hash 'sha256 (format "%d/%d:%s" idx tot short-title)) 0 12))
         (out (expand-file-name (format "slide-%s.svg" hash) my/org-present-placeholder-dir)))
    (unless (file-exists-p out)
      (with-temp-file out
        (insert
         (format
          (concat
           "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
           "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1200\" height=\"720\" viewBox=\"0 0 1200 720\">\n"
           "  <rect width=\"1200\" height=\"720\" fill=\"%s\"/>\n"
           "  <rect x=\"64\" y=\"64\" width=\"1072\" height=\"592\" rx=\"16\" fill=\"%s\" stroke=\"%s\" stroke-width=\"1.5\"/>\n"
           "  <text x=\"600\" y=\"300\" text-anchor=\"middle\" font-family=\"Noto Sans, DejaVu Sans, sans-serif\" font-size=\"24\" font-weight=\"600\" fill=\"%s\">SLIDE %d / %d</text>\n"
           "  <text x=\"600\" y=\"368\" text-anchor=\"middle\" font-family=\"Noto Sans, DejaVu Sans, sans-serif\" font-size=\"34\" font-weight=\"700\" fill=\"%s\">%s</text>\n"
           "  <text x=\"600\" y=\"430\" text-anchor=\"middle\" font-family=\"Noto Sans, DejaVu Sans, sans-serif\" font-size=\"18\" fill=\"%s\">No diagram on this slide · preview geometry preserved</text>\n"
           "</svg>\n")
          my/ui-canvas my/ui-surface my/ui-border
          my/ui-accent idx tot
          my/ui-text-hi (my/org--svg-escape short-title)
          my/ui-text-muted))))
    out))

(defun my/tern--open-preview-file (file)
  "Send FILE to Tern's native preview pane (keeps focus in Emacs)."
  (when (and file
             (file-exists-p file)
             (getenv "TERN_PANE")
             (executable-find "tern"))
    (start-process "tern-preview" nil "tern" "open" "--preview" (expand-file-name file))
    t))

(defun my/org--image-at-point ()
  "Return absolute image file path if point is on an Org image link, else nil."
  (when (derived-mode-p 'org-mode)
    (let ((base-dir (if buffer-file-name
                        (file-name-directory buffer-file-name)
                      default-directory)))
      (save-excursion
        (let ((line-beg (line-beginning-position))
              (line-end (line-end-position))
              (pt (point))
              (found nil))
          (goto-char line-beg)
          (while (and (not found)
                      (re-search-forward
                       "\\[\\[\\(?:file:\\)?\\([^]\n]+?\\.\\(?:svg\\|png\\|jpe?g\\|webp\\|gif\\)\\)\\(?:\\]\\[[^]\n]*\\)?\\]\\]"
                       line-end t))
            (when (and (<= (match-beginning 0) pt) (<= pt (match-end 0)))
              (let ((cand (expand-file-name (match-string-no-properties 1) base-dir)))
                (when (file-exists-p cand)
                  (setq found cand)))))
          found)))))

(defun my/org--first-image-in-subtree ()
  "Return first existing image path in current Org subtree, else nil."
  (when (derived-mode-p 'org-mode)
    (let ((base-dir (if buffer-file-name
                        (file-name-directory buffer-file-name)
                      default-directory)))
      (save-excursion
        (let* ((start (if (ignore-errors (org-back-to-heading t)) (point) (point-min)))
               (bound (if (ignore-errors (org-end-of-subtree t t)) (point) (point-max)))
               (found nil))
          (goto-char start)
          (while (and (not found)
                      (re-search-forward
                       "\\[\\[\\(?:file:\\)?\\([^]\n]+?\\.\\(?:svg\\|png\\|jpe?g\\|webp\\|gif\\)\\)\\(?:\\]\\[[^]\n]*\\)?\\]\\]"
                       bound t))
            (unless (save-excursion (beginning-of-line) (looking-at-p "^[ \t]*#"))
              (let ((cand (expand-file-name (match-string-no-properties 1) base-dir)))
                (when (file-exists-p cand)
                  (setq found cand)))))
          found)))))

(defun my/md--image-at-or-first ()
  "Return Markdown image at point, or first existing image in buffer."
  (when (derived-mode-p 'markdown-mode)
    (let ((base-dir (if buffer-file-name
                        (file-name-directory buffer-file-name)
                      default-directory))
          (pt (point))
          (found nil))
      (save-excursion
        (goto-char (line-beginning-position))
        (while (and (not found)
                    (re-search-forward
                     "!\\[[^]\n]*\\](\\([^)\n]+?\\.\\(?:svg\\|png\\|jpe?g\\|webp\\|gif\\)\\))"
                     (line-end-position) t))
          (when (and (<= (match-beginning 0) pt) (<= pt (match-end 0)))
            (let ((cand (expand-file-name (match-string-no-properties 1) base-dir)))
              (when (file-exists-p cand) (setq found cand))))))
      (unless found
        (save-excursion
          (goto-char (point-min))
          (while (and (not found)
                      (re-search-forward
                       "!\\[[^]\n]*\\](\\([^)\n]+?\\.\\(?:svg\\|png\\|jpe?g\\|webp\\|gif\\)\\))"
                       nil t))
            (let ((cand (expand-file-name (match-string-no-properties 1) base-dir)))
              (when (file-exists-p cand) (setq found cand))))))
      found)))

(defun my/tern-preview-slide-image (&optional from-slide-hook)
  "Open image or diagram block (Org/Markdown) in Tern --preview with stale-render guard.
When called from `org-tree-slide-after-narrow-hook' (FROM-SLIDE-HOOK non-nil),
keeps sticky preview geometry on text-only slides once a diagram slide has opened it."
  (interactive)
  (when (and (getenv "TERN_PANE") (executable-find "tern"))
    (setq my/org-present--preview-rev (1+ my/org-present--preview-rev))
    (let* ((buf (current-buffer))
           (rev my/org-present--preview-rev)
           (info (my/org-slide-info))
           (slide-id (plist-get info :id))
           (target-file nil)
           (target-block nil))
      (cond
       ((derived-mode-p 'org-mode)
        (setq target-file (my/org--image-at-point))
        (unless target-file
          (when (fboundp 'my/diagram--block-at-point)
            (setq target-block (my/diagram--block-at-point))))
        (unless (or target-file target-block)
          (setq target-file (my/org--first-image-in-subtree)))
        (unless (or target-file target-block)
          (when (fboundp 'my/diagram--first-block-in-subtree)
            (setq target-block (my/diagram--first-block-in-subtree)))))
       ((derived-mode-p 'markdown-mode)
        (when (fboundp 'my/diagram--block-at-point)
          (setq target-block (my/diagram--block-at-point)))
        (unless target-block
          (setq target-file (my/md--image-at-or-first)))
        (unless (or target-file target-block)
          (when (fboundp 'my/diagram--first-block-in-buffer)
            (setq target-block (my/diagram--first-block-in-buffer))))))
      (cond
       (target-file
        (when (bound-and-true-p my/org-present-mode)
          (setq my/org-present--preview-active t))
        (my/tern--open-preview-file target-file))
       ((and target-block (fboundp 'my/diagram--render-for-preview))
        (when (bound-and-true-p my/org-present-mode)
          (setq my/org-present--preview-active t))
        (my/diagram--render-for-preview
         target-block
         (lambda (rendered-path)
           (when (and (buffer-live-p buf) rendered-path (file-exists-p rendered-path))
             (with-current-buffer buf
               (let ((cur-info (my/org-slide-info)))
                 ;; Guard against stale async completion after fast slide flipping
                 (when (and (= rev my/org-present--preview-rev)
                            (equal slide-id (plist-get cur-info :id)))
                   (my/tern--open-preview-file rendered-path))))))))
       ((and from-slide-hook
             (bound-and-true-p my/org-present-mode)
             my/org-present--preview-active)
        ;; Sticky preview geometry: show quiet placeholder instead of collapsing split
        (my/tern--open-preview-file (my/org-present--write-placeholder info)))
       ((called-interactively-p 'interactive)
        (message "Tern preview: no diagram block or SVG/PNG image found here"))))))

;; --- 4. Org Presentation Mode (org-tree-slide + visual-fill-column + header progress) ---
(defun my/org-present--update-header ()
  (when (bound-and-true-p my/org-present-mode)
    (let* ((info (my/org-slide-info))
           (idx (plist-get info :index))
           (tot (plist-get info :total))
           (title (plist-get info :title)))
      (setq-local header-line-format
                  (concat
                   (propertize (format "  SLIDE %d/%d " idx tot)
                               'face `(:background ,my/ui-elevated :foreground ,my/ui-ember :weight bold))
                   (propertize " · " 'face `(:background ,my/ui-canvas :foreground ,my/ui-text-muted))
                   (propertize title 'face `(:background ,my/ui-canvas :foreground ,my/ui-text-hi :weight bold))
                   (propertize "   ([ / ] slides · SPC o p preview · q exit)"
                               'face `(:background ,my/ui-canvas :foreground ,my/ui-text-muted)))))))

(defun my/org-present--after-narrow-h ()
  (when (bound-and-true-p my/org-present-mode)
    (my/org-present--update-header)
    (my/org-sync-visual-fill)
    (ignore-errors (org-display-inline-images))
    (when (fboundp 'my/diagram-render-buffer)
      (my/diagram-render-buffer))
    (my/tern-preview-slide-image t)))

(defvar my/org-present-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-<") #'org-tree-slide-move-previous-tree)
    (define-key map (kbd "C->") #'org-tree-slide-move-next-tree)
    map)
  "Keymap for `my/org-present-mode'.")

(define-minor-mode my/org-present-mode
  "Clean Doom Org presentation mode wrapping `org-tree-slide-mode' + centered reading."
  :lighter " Present"
  :keymap my/org-present-mode-map
  (unless (derived-mode-p 'org-mode)
    (setq my/org-present-mode nil)
    (user-error "my/org-present-mode requires org-mode"))
  (if my/org-present-mode
      (progn
        ;; Snapshot prior state so exit restores cleanly without destroying images
        (setq my/org-present--had-inline-images
              (or (not (null (bound-and-true-p org-inline-image-overlays)))
                  (not (null (bound-and-true-p org-link-preview-overlays)))
                  (cl-some (lambda (ov)
                             (or (overlay-get ov 'kitty-graphics)
                                 (eq (overlay-get ov 'org-overlay-type) 'org-link-preview)))
                           (overlays-in (point-min) (point-max))))
              my/org-present--saved-line-numbers (bound-and-true-p display-line-numbers-mode)
              my/org-present--saved-hl-line (bound-and-true-p hl-line-mode)
              my/org-present--saved-header-line header-line-format
              my/org-present--saved-tabs (bound-and-true-p centaur-tabs-local-mode)
              my/org-present--preview-active nil
              my/org-present--preview-rev (1+ my/org-present--preview-rev))
        (when (fboundp 'display-line-numbers-mode) (display-line-numbers-mode -1))
        (when (fboundp 'hl-line-mode) (hl-line-mode -1))
        (when (and (bound-and-true-p centaur-tabs-mode)
                   (fboundp 'centaur-tabs-local-mode))
          (ignore-errors (centaur-tabs-local-mode 1)))
        (when (display-graphic-p) (text-scale-set 1))
        (when (fboundp 'org-tree-slide-mode)
          (org-tree-slide-mode 1))
        (my/org-sync-visual-fill)
        (my/org-present--update-header)
        (ignore-errors (org-display-inline-images))
        (when (fboundp 'my/diagram-render-buffer)
          (my/diagram-render-buffer)))
    ;; Exit cleanly and restore prior visual state
    (when (bound-and-true-p org-tree-slide-mode)
      (org-tree-slide-mode -1))
    (when (display-graphic-p) (text-scale-set 0))
    (when (bound-and-true-p visual-fill-column-mode)
      (visual-fill-column-mode -1))
    (setq-local header-line-format my/org-present--saved-header-line)
    (when (and my/org-present--saved-line-numbers (fboundp 'display-line-numbers-mode))
      (display-line-numbers-mode 1))
    (when (and my/org-present--saved-hl-line (fboundp 'hl-line-mode))
      (hl-line-mode 1))
    (when (and (not my/org-present--saved-tabs)
               (bound-and-true-p centaur-tabs-mode)
               (fboundp 'centaur-tabs-local-mode))
      (ignore-errors (centaur-tabs-local-mode -1)))
    (setq my/org-present--preview-active nil
          my/org-present--preview-rev (1+ my/org-present--preview-rev))
    ;; Restore prior inline-image state (never wipe images that were already visible!)
    (if my/org-present--had-inline-images
        (progn
          (ignore-errors (org-display-inline-images))
          (when (fboundp 'my/diagram-render-buffer)
            (my/diagram-render-buffer))
          (when (and (not (display-graphic-p))
                     (bound-and-true-p kitty-graphics-mode)
                     (fboundp 'kitty-graphics--refresh))
            (setq kitty-graphics--force-redisplay t)
            (ignore-errors (kitty-graphics--refresh))))
      (ignore-errors (org-remove-inline-images)))))

(after! evil
  (evil-define-key 'normal my/org-present-mode-map
    (kbd "]") #'org-tree-slide-move-next-tree
    (kbd "[") #'org-tree-slide-move-previous-tree
    (kbd "q") (lambda () (interactive) (my/org-present-mode -1))))

(after! org-tree-slide
  ;; Neutralize Doom's destructive +org-present hooks (which scale text +5, fold #+begin_src
  ;; into [...], call org-remove-inline-images, and re-run (org-mode) wiping all overlays on exit).
  (remove-hook 'org-tree-slide-mode-hook #'+org-present-prettify-slide-h)
  (remove-hook 'org-tree-slide-play-hook #'+org-present-hide-blocks-h)
  (remove-hook 'org-tree-slide-stop-hook #'+org-present-hide-blocks-h)
  (remove-hook 'org-tree-slide-after-narrow-hook #'+org-present-detect-slide-h)
  (remove-hook 'org-tree-slide-stop-hook #'org-remove-inline-images)
  (remove-hook 'org-tree-slide-after-narrow-hook #'my/tern-preview-slide-image)
  (setq +org-present-text-scale 1
        org-tree-slide-skip-outline-level 0
        org-tree-slide-header nil
        org-tree-slide-slide-in-effect nil)
  (add-hook 'org-tree-slide-play-hook #'org-display-inline-images)
  (add-hook 'org-tree-slide-after-narrow-hook #'my/org-present--after-narrow-h))

(after! org
  (map! :map org-mode-map
        :localleader
        :desc "Presentation mode" "p" #'my/org-present-mode))

(provide 'my-org-ux)
;;; lisp/my-org-ux.el ends here
