;;; tests/test-org-diagrams.el --- Batch verification for Doom Org UX & Diagrams -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)

(defvar test/doom-dir (expand-file-name "~/.config/doom"))
(defvar test/fixture (expand-file-name "tests/presentation-stress.org" test/doom-dir))
(defvar test/dark-svg (expand-file-name "tests/assets/linked-dark.svg" test/doom-dir))
(defvar test/light-svg (expand-file-name "tests/assets/linked-light-black-strokes.svg" test/doom-dir))
(defvar test/reload-png (expand-file-name "tests/assets/linked-reload.png" test/doom-dir))

(defun test/png-corner-hex (png-file)
  "Return uppercase #RRGGBB of pixel (2,2) in PNG-FILE using ImageMagick."
  (string-trim
   (with-output-to-string
     (call-process "magick" nil standard-output nil
                   png-file "-format" "%[hex:u.p{2,2}]" "info:"))))

(ert-deftest test-01-unified-faces-and-no-collisions ()
  (my/org-apply-unified-faces)
  (should (equal (face-attribute 'org-meta-line :foreground) "#ADB5BD"))
  (should (equal (face-attribute 'org-level-1 :foreground) "#F1F3F5"))
  (should (equal (face-attribute 'org-level-2 :foreground) "#9BB1FF"))
  (should (equal (face-attribute 'org-level-3 :foreground) "#FFC6FF"))
  (should (equal (face-attribute 'org-level-4 :foreground) "#93CE70"))
  (should (equal (face-attribute 'org-block :background) "#252A30"))
  ;; GUI scaling cap
  (should (equal org-image-actual-width '(800)))
  ;; Zero Org-Babel auto-execution for d2/mermaid
  (should-not (fboundp 'org-babel-execute:d2))
  (should-not (fboundp 'org-babel-execute:mermaid))
  ;; Interactive export commands exist without hijacking SPC m d / SPC m e m
  (should (commandp 'doc-diagram-toggle))
  (should (commandp 'doc-diagram-refresh))
  (should (commandp 'doc-diagram-export))
  (should (commandp 'doc-mobile-export))
  (should (commandp 'my/org-present-mode))
  ;; org-tree-slide-stop-hook must NOT contain destructive org-remove-inline-images
  (should-not (memq 'org-remove-inline-images (bound-and-true-p org-tree-slide-stop-hook))))

(ert-deftest test-02-block-discovery-org-and-markdown ()
  (with-current-buffer (find-file-noselect test/fixture)
    (org-mode)
    (let ((blocks (my/diagram--find-blocks)))
      (should (= (length blocks) 4))
      (should (equal (mapcar (lambda (b) (plist-get b :lang)) blocks)
                     '("d2" "mermaid" "mermaid" "mermaid")))))
  ;; Skip Org block with :file + #+RESULTS:
  (with-temp-buffer
    (org-mode)
    (insert "#+begin_src d2 :file out.png\na -> b\n#+end_src\n#+RESULTS:\n[[file:out.png]]\n")
    (should (= (length (my/diagram--find-blocks)) 0)))
  ;; Markdown d2 + mermaid discovery
  (with-temp-buffer
    (let ((major-mode 'markdown-mode))
      (insert "```d2\na -> b\n```\n\n```mermaid\nflowchart TD\nA-->B\n```\n")
      (cl-letf (((symbol-function 'derived-mode-p)
                 (lambda (&rest modes) (memq 'markdown-mode modes))))
        (let ((blocks (my/diagram--find-blocks)))
          (should (= (length blocks) 2))
          (should (equal (mapcar (lambda (b) (plist-get b :lang)) blocks)
                         '("d2" "mermaid"))))))))

(ert-deftest test-03-async-render-and-error-badge ()
  (let* ((buf (find-file-noselect test/fixture))
         (orig-text (with-current-buffer buf (buffer-string))))
    (with-current-buffer buf
      (org-mode)
      (my/diagram-clear-buffer)
      (when my/diagram--results (clrhash my/diagram--results))
      ;; Force PNG mode (gui) so batch Emacs exercises full doc-diagram PNG path
      (cl-letf (((symbol-function 'my/diagram--display-mode) (lambda () 'gui))
                ((symbol-function 'create-image)
                 (lambda (file _type &rest _args) (list 'image :file file))))
        (my/diagram-render-buffer)
        ;; Wait up to 8s for all async doc-diagram processes to finish
        (let ((deadline (+ (float-time) 8.0)))
          (while (and (< (float-time) deadline)
                      my/diagram--in-flight
                      (> (hash-table-count my/diagram--in-flight) 0))
            (accept-process-output nil 0.05)))
        (my/diagram-render-buffer)
        ;; Buffer text must remain 100% unmutated
        (should (string= (buffer-string) orig-text))
        ;; All 4 blocks should have overlays (3 rendered PNGs + 1 error badge for gantt)
        (should (= (length my/diagram--overlays) 4))
        (let ((png-ovs (cl-remove-if-not (lambda (ov) (overlay-get ov 'my-diagram-file))
                                         my/diagram--overlays))
              (err-ovs (cl-remove-if (lambda (ov) (overlay-get ov 'my-diagram-file))
                                     my/diagram--overlays)))
          (should (= (length png-ovs) 3))
          (should (= (length err-ovs) 1))
          (dolist (ov png-ovs)
            (should (file-exists-p (overlay-get ov 'my-diagram-file))))
          (let ((badge (overlay-get (car err-ovs) 'display)))
            (should (stringp badge))
            (should (string-match-p "UNSUPPORTED_DIAGRAM_TYPE" badge))))))))

(ert-deftest test-04-smart-svg-dark-and-light-matte ()
  (my/kitty-graphics-evict-file test/dark-svg)
  (my/kitty-graphics-evict-file test/light-svg)
  (let ((dark-png (my/svg-rasterize-smart-sync test/dark-svg))
        (light-png (my/svg-rasterize-smart-sync test/light-svg)))
    (should (and dark-png (file-exists-p dark-png)))
    (should (and light-png (file-exists-p light-png)))
    ;; Dark SVG stays on dark #1D2127 canvas
    (should (string-prefix-p "1D2127" (test/png-corner-hex dark-png)))
    ;; External black-ink transparent SVG gets #E9ECEF light card matte
    (should (string-prefix-p "E9ECEF" (test/png-corner-hex light-png))))
  ;; Verify truly async path invokes callback with valid PNG
  (my/kitty-graphics-evict-file test/light-svg)
  (let ((async-res nil)
        (done nil))
    (my/svg-rasterize-smart-async
     test/light-svg
     (lambda (png) (setq async-res png done t)))
    (let ((deadline (+ (float-time) 5.0)))
      (while (and (not done) (< (float-time) deadline))
        (accept-process-output nil 0.05)))
    (should done)
    (should (and async-res (file-exists-p async-res)))
    (should (string-prefix-p "E9ECEF" (test/png-corner-hex async-res)))))

(ert-deftest test-05-mtime-cache-eviction ()
  (let* ((tmp-dir (make-temp-file "doom-mtime-test-" t))
         (tmp-org (expand-file-name "doc.org" tmp-dir))
         (tmp-png (expand-file-name "reload.png" tmp-dir)))
    (unwind-protect
        (progn
          (copy-file test/reload-png tmp-png t)
          (with-temp-file tmp-org
            (insert "* Test\n[[file:reload.png]]\n"))
          (with-current-buffer (find-file-noselect tmp-org)
            (unwind-protect
                (progn
                  (org-mode)
                  (unless (boundp 'kitty-graphics--image-cache)
                    (defvar kitty-graphics--image-cache (make-hash-table :test 'equal)))
                  (unless (boundp 'kitty-graphics--png-cache)
                    (defvar kitty-graphics--png-cache (make-hash-table :test 'equal)))
                  (unless (boundp 'kitty-graphics--cache-lru)
                    (defvar kitty-graphics--cache-lru nil))
                  (let ((abs (expand-file-name tmp-png)))
                    ;; Seed initial mtimes
                    (my/diagram--evict-changed-linked-images nil)
                    (puthash abs 42 kitty-graphics--image-cache)
                    (push abs kitty-graphics--cache-lru)
                    ;; Simulate external agent overwriting reload.png (+2s mtime bump)
                    (set-file-times abs (time-add (current-time) 2))
                    (let ((changed (my/diagram--evict-changed-linked-images nil)))
                      (should (member abs changed))
                      (should-not (gethash abs kitty-graphics--image-cache))
                      (should-not (member abs kitty-graphics--cache-lru)))))
              (kill-buffer (current-buffer)))))
      (ignore-errors (delete-directory tmp-dir t)))))

(ert-deftest test-06-present-mode-and-sticky-placeholder ()
  (with-current-buffer (find-file-noselect test/fixture)
    (org-mode)
    (goto-char (point-min))
    (re-search-forward "^\\* 5\\.")
    (let* ((info (my/org-slide-info))
           (svg (my/org-present--write-placeholder info)))
      (should (= (plist-get info :index) 5))
      (should (= (plist-get info :total) 5))
      (should (file-exists-p svg))
      (with-temp-buffer
        (insert-file-contents svg)
        (should (string-match-p "SLIDE 5 / 5" (buffer-string)))
        (should (string-match-p "#1D2127" (buffer-string)))))
    ;; Verify preview-rev increments on BOTH entry and exit of my/org-present-mode
    (let ((rev0 my/org-present--preview-rev))
      (my/org-present-mode 1)
      (let ((rev1 my/org-present--preview-rev))
        (should (> rev1 rev0))
        (my/org-present-mode -1)
        (should (> my/org-present--preview-rev rev1))))))

(provide 'test-org-diagrams)
;;; tests/test-org-diagrams.el ends here
