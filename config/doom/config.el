;;; $DOOMDIR/config.el -*- lexical-binding: t; -*-

;; --- 0. Безопасность (как modeline=false / exrc=false в Neovim init.lua) ---
(setq enable-local-variables :safe
      enable-local-eval nil
      enable-dir-local-variables t)

;; POSIX-оболочка для внутренних команд Emacs (diff-hl/tramp/dired),
;; а интерактивный терминал vterm остаётся на fish (рекомендация doom doctor).
(setq shell-file-name (executable-find "bash"))
(setq-default vterm-shell (or (executable-find "fish") "/bin/fish"))
(setq-default explicit-shell-file-name (or (executable-find "fish") "/bin/fish"))

;; На Wayland (Hyprland) xclip.el по умолчанию выбирает X11 `xclip` раньше `wl-copy`,
;; из-за чего `y` в терминальном Emacs не попадает в Wayland-буфер обмена.
(when (and (getenv "WAYLAND_DISPLAY") (executable-find "wl-copy"))
  (setq xclip-method 'wl-copy))

;; --- 1. Реюз бинарников из Neovim Mason (zero duplication) ---
(let ((mason-bin (expand-file-name "~/.local/share/nvim/mason/bin")))
  (when (file-directory-p mason-bin)
    (add-to-list 'exec-path mason-bin)
    (setenv "PATH" (concat mason-bin path-separator (getenv "PATH")))))

;; --- 2. Синхронизация шрифтов, прозрачности и эстетики с Tern (~/.config/tern/settings.json) ---
(defun my/read-tern-settings ()
  "Прочитать ~/.config/tern/settings.json как хэш-таблицу (или nil)."
  (let ((path (expand-file-name "~/.config/tern/settings.json")))
    (when (file-readable-p path)
      (ignore-errors
        (with-temp-buffer
          (insert-file-contents path)
          (json-parse-buffer :object-type 'hash-table))))))

(defvar my/tern-settings (my/read-tern-settings))

(let* ((tern-font (and my/tern-settings (gethash "font_family" my/tern-settings)))
       (tern-code (and my/tern-settings (gethash "code_font" my/tern-settings)))
       (tern-ui   (and my/tern-settings (gethash "ui_font" my/tern-settings)))
       (tern-size (and my/tern-settings (gethash "ui_font_size" my/tern-settings)))
       (tern-op   (and my/tern-settings (gethash "opacity" my/tern-settings)))
       (mono-fam  (string-trim (or (and (stringp tern-font) (not (string-empty-p (string-trim tern-font))) tern-font)
                                   (and (stringp tern-code) tern-code)
                                   "JetBrainsMono Nerd Font")))
       (ui-fam    (string-trim (or (and (stringp tern-ui) tern-ui) "Maple Mono")))
       (font-sz   (if (numberp tern-size) tern-size 16)))
  (setq doom-font (font-spec :family mono-fam :size font-sz)
        doom-variable-pitch-font (font-spec :family ui-fam :size font-sz))
  ;; Для standalone GUI-фрейма подхватываем прозрачность Tern (внутри Tern прозрачность даёт сам Tern Glass)
  (when (and (numberp tern-op) (display-graphic-p))
    (add-to-list 'default-frame-alist `(alpha-background . ,tern-op))))

;; Оригинальная тема Nibelung Dark
(let ((nibelung-dir (expand-file-name "~/storage/projects/nibelung-theme")))
  (when (file-directory-p nibelung-dir)
    (add-to-list 'load-path nibelung-dir)
    (add-to-list 'custom-theme-load-path nibelung-dir)
    (setq doom-theme 'nibelung-dark)))

;; Внутри терминального Tern (-nw) делаем фон прозрачным, чтобы просвечивал Tern Glass + dark-ember,
;; правим контрастность Org-кода/таблиц и убираем белый-по-белому баг modeline в nibelung-dark.
(defun my/tty-transparent-bg (&optional frame)
  (with-selected-frame (or frame (selected-frame))
    ;; Фикс нечитаемого светлого статус-бара: в TTY mode-line наследует :inverse-video t
    ;; (меняя фон и текст местами в светлый #CED4DA). Явно выключаем :inverse-video nil.
    (dolist (f '(mode-line mode-line-active solaire-mode-line-face))
      (when (facep f)
        (set-face-attribute f nil
                            :background "#2B3035"
                            :foreground "#CED4DA"
                            :inverse-video nil
                            :box nil)))
    (dolist (f '(mode-line-inactive solaire-mode-line-inactive-face))
      (when (facep f)
        (set-face-attribute f nil
                            :background "#212529"
                            :foreground "#ADB5BD"
                            :inverse-video nil
                            :box nil)))
    (when (facep 'doom-modeline-buffer-file)
      (set-face-attribute 'doom-modeline-buffer-file nil :foreground "#F1F3F5" :weight 'bold))
    (when (facep 'doom-modeline-buffer-path)
      (set-face-attribute 'doom-modeline-buffer-path nil :foreground "#9BB1FF"))
    ;; Контрастные цвета для =code= и ~verbatim~ в Org (иначе в TTY слишком тёмные)
    (when (facep 'org-code)
      (set-face-attribute 'org-code nil :foreground "#FFC6FF" :background 'unspecified))
    (when (facep 'org-verbatim)
      (set-face-attribute 'org-verbatim nil :foreground "#9BB1FF" :background 'unspecified))
    (when (facep 'org-formula)
      (set-face-attribute 'org-formula nil :foreground "#9BB1FF" :background 'unspecified))
    (when (facep 'org-table)
      (set-face-attribute 'org-table nil :foreground "#CED4DA" :background 'unspecified))
    (when (facep 'org-meta-line)
      (set-face-attribute 'org-meta-line nil :foreground "#ADB5BD" :background 'unspecified))
    ;; Чистые цвета для centaur-tabs и header-line в TTY (без инверсии и белых полос)
    (when (facep 'header-line)
      (set-face-attribute 'header-line nil :background "#1D2127" :foreground "#CED4DA" :inverse-video nil :box nil))
    (when (facep 'centaur-tabs-default)
      (set-face-attribute 'centaur-tabs-default nil :background "#1D2127" :foreground "#ADB5BD" :inverse-video nil :box nil))
    (dolist (f '(centaur-tabs-selected centaur-tabs-selected-modified))
      (when (facep f)
        (set-face-attribute f nil :background "#2B3035" :foreground "#F1F3F5" :weight 'bold :inverse-video nil :box nil)))
    (dolist (f '(centaur-tabs-unselected centaur-tabs-unselected-modified))
      (when (facep f)
        (set-face-attribute f nil :background "#1D2127" :foreground "#ADB5BD" :weight 'normal :inverse-video nil :box nil)))
    (when (facep 'centaur-tabs-active-bar-face)
      (set-face-attribute 'centaur-tabs-active-bar-face nil :background "#9BB1FF" :foreground "#9BB1FF"))
    (when (facep 'centaur-tabs-modified-marker-selected)
      (set-face-attribute 'centaur-tabs-modified-marker-selected nil :background "#2B3035" :foreground "#FFC6FF"))
    (when (facep 'centaur-tabs-modified-marker-unselected)
      (set-face-attribute 'centaur-tabs-modified-marker-unselected nil :background "#1D2127" :foreground "#FFC6FF"))
    ;; Чистые цвета для Markdown/GFM (убираем жёсткий оранжевый бокс на `#` и выравниваем под Nibelung Dark)
    (when (facep 'markdown-header-face-1)
      (set-face-attribute 'markdown-header-face-1 nil :foreground "#F1F3F5" :background 'unspecified :weight 'bold))
    (when (facep 'markdown-header-face-2)
      (set-face-attribute 'markdown-header-face-2 nil :foreground "#9BB1FF" :background 'unspecified :weight 'bold))
    (when (facep 'markdown-header-face-3)
      (set-face-attribute 'markdown-header-face-3 nil :foreground "#FFC6FF" :background 'unspecified :weight 'bold))
    (when (facep 'markdown-header-face-4)
      (set-face-attribute 'markdown-header-face-4 nil :foreground "#93CE70" :background 'unspecified :weight 'bold))
    (dolist (f '(markdown-header-face-5 markdown-header-face-6))
      (when (facep f)
        (set-face-attribute f nil :foreground "#CED4DA" :background 'unspecified :weight 'bold)))
    (dolist (f '(markdown-header-delimiter-face markdown-markup-face markdown-url-face))
      (when (facep f)
        (set-face-attribute f nil :foreground "#ADB5BD" :background 'unspecified :weight 'normal)))
    (when (facep 'markdown-inline-code-face)
      (set-face-attribute 'markdown-inline-code-face nil :foreground "#FFC6FF" :background "#2B3035"))
    (dolist (f '(markdown-code-face markdown-pre-face))
      (when (facep f)
        (set-face-attribute f nil :background "#252A30" :extend t)))
    (when (facep 'markdown-link-face)
      (set-face-attribute 'markdown-link-face nil :foreground "#9BB1FF" :underline t))
    (when (facep 'markdown-blockquote-face)
      (set-face-attribute 'markdown-blockquote-face nil :foreground "#ADB5BD" :slant 'italic))
    (when (facep 'markdown-list-face)
      (set-face-attribute 'markdown-list-face nil :foreground "#9BB1FF" :weight 'bold))
    (when (facep 'markdown-bold-face)
      (set-face-attribute 'markdown-bold-face nil :foreground "#F1F3F5" :weight 'bold))
    (unless (display-graphic-p)
      (set-face-background 'default "unspecified-bg" (selected-frame))
      (when (facep 'solaire-default-face)
        (set-face-background 'solaire-default-face "unspecified-bg" (selected-frame)))
      (when (facep 'line-number)
        (set-face-background 'line-number "unspecified-bg" (selected-frame)))
      (when (facep 'fringe)
        (set-face-background 'fringe "unspecified-bg" (selected-frame))))))

(add-hook 'doom-load-theme-hook #'my/tty-transparent-bg)
(add-hook 'after-make-frame-functions #'my/tty-transparent-bg)
(add-hook 'window-setup-hook #'my/tty-transparent-bg)
(add-hook 'org-mode-hook #'my/tty-transparent-bg)

(setq display-line-numbers-type 'relative
      scroll-margin 8
      confirm-kill-emacs nil)

;; --- 2b. Inline-графика (SVG/PNG/PDF) прямо внутри терминального Tern (-nw) ---
;; Детали smart async SVG matte, mtime-инвалидации и Org/Markdown диаграмм вынесены в lisp/my-diagrams.el.
(use-package! kitty-graphics
  :demand t
  :config
  (when (and (not (display-graphic-p))
             (getenv "TERN_PANE")
             (not (getenv "TMUX")))
    (setq kitty-graphics-preferred-protocol 'kitty))
  (kitty-graphics-setup))

;; --- 2c. Красивый рендер Org-таблиц (как render-markdown.nvim round preset) ---
;; Рисует тонкие скруглённые Unicode-рамки (╭─┬─╮ / │ / ├─┼─┤ / ╰─┴─╯) с точным
;; выравниванием колонок и переносом длинных ячеек под ширину окна Tern.
;; При входе в Insert-режим внутри таблицы временно показывает исходный текст для правки,
;; при выходе (Esc/jk) мгновенно возвращает красивый вид.
(defvar-local my/org-table-overlays nil)

(defun my/org-table--clear-overlays ()
  (dolist (ov my/org-table-overlays)
    (when (overlayp ov) (delete-overlay ov)))
  (setq my/org-table-overlays nil))

(defun my/org-table--split-row (line)
  "Разбить строку Org/GFM-таблицы на ячейки, не ломая экранированный \\| и | внутри `code`."
  (let* ((trimmed (string-trim line))
         (inner (cond
                 ((and (string-prefix-p "|" trimmed) (string-suffix-p "|" trimmed)
                       (>= (length trimmed) 2))
                  (substring trimmed 1 -1))
                 ((string-prefix-p "|" trimmed) (substring trimmed 1))
                 (t trimmed)))
         (len (length inner))
         (i 0)
         (in-code nil)
         (cur nil)
         (cells nil))
    (while (< i len)
      (let ((ch (aref inner i)))
        (cond
         ((and (eq ch ?\\) (< (1+ i) len) (eq (aref inner (1+ i)) ?|))
          (push ?| cur)
          (setq i (+ i 2)))
         ((eq ch ?`)
          (setq in-code (not in-code))
          (push ch cur)
          (setq i (1+ i)))
         ((and (eq ch ?|) (not in-code))
          (push (string-trim (apply #'string (nreverse cur))) cells)
          (setq cur nil)
          (setq i (1+ i)))
         (t
          (push ch cur)
          (setq i (1+ i))))))
    (push (string-trim (apply #'string (nreverse cur))) cells)
    (nreverse cells)))

(defun my/org-table--clean-text (raw)
  "Очистить разметку в ячейке Org/GFM: ссылки, <br>, **bold**, *italic*, `code`, =code=, ~code~."
  (let* ((s (string-trim raw))
         ;; 1. HTML <br> / <br/> -> перенос строки
         (s (replace-regexp-in-string "<[Bb][Rr][ \t]*/?>" "\n" s))
         ;; 2. Org-ссылки [[url][label]] -> label, [[url]] -> url
         (s (replace-regexp-in-string "\\[\\[[^]\n]+\\]\\[\\([^]\n]+\\)\\]\\]" "\\1" s))
         (s (replace-regexp-in-string "\\[\\[\\([^]\n]+\\)\\]\\]" "\\1" s))
         ;; 3. Markdown-ссылки [label](url) -> label (убирает длинные file:///... и https://...)
         (s (replace-regexp-in-string "\\[\\([^]\n]+\\)\\]([^)\n]+)" "\\1" s))
         ;; 4. Снимаем разметку строго от двойных маркеров к одиночным (** до *, ~~ до ~)
         (s (replace-regexp-in-string "`\\([^`\n]+\\)`" "\\1" s))
         (s (replace-regexp-in-string "\\*\\*\\([^*\n]+\\)\\*\\*" "\\1" s))
         (s (replace-regexp-in-string "__\\([^_\n]+\\)__" "\\1" s))
         (s (replace-regexp-in-string "~~\\([^~\n]+\\)~~" "\\1" s))
         (s (replace-regexp-in-string "=\\([^=\n]+\\)=" "\\1" s))
         (s (replace-regexp-in-string "~\\([^~\n]+\\)~" "\\1" s))
         (s (replace-regexp-in-string "\\*\\([^*\n]+\\)\\*" "\\1" s)))
    ;; Подчищаем лишние пробелы на каждой строке, сохраняя переносы от <br>
    (mapconcat (lambda (ln) (string-trim (replace-regexp-in-string "[ \t]+" " " ln)))
               (split-string s "\n")
               "\n")))

(defun my/org-table--style-cell (raw is-header)
  "Очистить Org/Markdown-маркеры и подкрасить текст ячейки."
  (let* ((trimmed (string-trim raw))
         (clean (my/org-table--clean-text trimmed)))
    (cond
     (is-header
      (propertize clean 'face '(:foreground "#9BB1FF" :weight bold)))
     ((string-match-p "^[=~`][^=~`\n]+[=~`]$" trimmed)
      (propertize clean 'face '(:foreground "#9BB1FF" :weight semi-bold)))
     ((string-match-p "^\\*\\*[^*\n]+\\*\\*$" trimmed)
      (propertize clean 'face '(:foreground "#F1F3F5" :weight bold)))
     (t
      (propertize clean 'face '(:foreground "#CED4DA"))))))

(defun my/org-table--break-word (word max-w)
  "Разбить длинное слово WORD на куски шириной не более MAX-W (предпочитая /, -, _, .)."
  (let ((wmax (max 1 max-w)))
    (if (<= (string-width word) wmax)
        (list word)
      (let ((chunks nil)
            (rest word))
        (while (> (string-width rest) wmax)
          (let ((len (length rest))
                (idx 0)
                (w 0)
                (best-sep nil)
                (min-sep-w (max 1 (/ wmax 2))))
            (while (and (< idx len)
                        (<= (+ w (char-width (aref rest idx))) wmax))
              (let ((ch (aref rest idx)))
                (setq w (+ w (char-width ch)))
                (setq idx (1+ idx))
                (when (and (>= w min-sep-w) (memq ch '(?/ ?- ?_ ?. ?: ?,)))
                  (setq best-sep idx))))
            (let ((cut (cond
                        ((and best-sep (> best-sep 0)) best-sep)
                        ((> idx 0) idx)
                        (t 1))))
              (push (substring rest 0 cut) chunks)
              (setq rest (substring rest cut)))))
        (unless (string-empty-p rest) (push rest chunks))
        (nreverse chunks)))))

(defun my/org-table--wrap-string (str max-w)
  "Разбить STR (с учётом \\n от <br>) на строки display-шириной строго <= MAX-W."
  (let ((wmax (max 1 max-w))
        (all-lines nil))
    (dolist (para (split-string str "\n"))
      (if (string-empty-p para)
          (push "" all-lines)
        (let ((words (split-string para " +" t))
              (cur ""))
          (dolist (raw-w words)
            (dolist (w (my/org-table--break-word raw-w wmax))
              (cond
               ((string-empty-p cur) (setq cur w))
               ((<= (+ (string-width cur) 1 (string-width w)) wmax)
                (setq cur (concat cur " " w)))
               (t
                (push cur all-lines)
                (setq cur w)))))
          (unless (string-empty-p cur) (push cur all-lines)))))
    (or (nreverse all-lines) (list ""))))

(defun my/org-table--pad (s width)
  (let ((pad (max 0 (- width (string-width s)))))
    (concat s (make-string pad ?\s))))

(defun my/org-table--fit-widths (natural max-total-w)
  "Сжать список естественных ширин NATURAL так, чтобы таблица строго поместилась в MAX-TOTAL-W.
Узкие колонки (вроде # или ID) не раздуваются выше их естественной ширины."
  (let* ((ncols (length natural))
         (overhead (+ 1 (* 3 ncols)))
         (avail (max ncols (- max-total-w overhead)))
         (widths (copy-sequence natural))
         (sum-w (apply #'+ widths)))
    (when (> sum-w avail)
      ;; Водораздел: колонки <= средней доли фиксируем на их естественной ширине,
      ;; оставшийся бюджет делим пропорционально между широкими колонками.
      (let ((fixed (make-vector ncols nil))
            (rem-avail avail)
            (rem-count ncols)
            (changed t))
        (while (and changed (> rem-count 0))
          (setq changed nil)
          (let ((share (/ rem-avail rem-count)))
            (dotimes (i ncols)
              (when (and (not (aref fixed i))
                         (<= (nth i widths) share))
                (aset fixed i t)
                (setq rem-avail (- rem-avail (nth i widths)))
                (setq rem-count (1- rem-count))
                (setq changed t)))))
        (when (> rem-count 0)
          (let ((wide-sum 0.0))
            (dotimes (i ncols)
              (unless (aref fixed i)
                (setq wide-sum (+ wide-sum (sqrt (float (nth i widths)))))))
            (dotimes (i ncols)
              (unless (aref fixed i)
                (let* ((nat (nth i widths))
                       (alloc (max 1 (min nat (floor (/ (* (sqrt (float nat)) rem-avail) (max 1.0 wide-sum)))))))
                  (setf (nth i widths) alloc))))
            ;; Раздаём остаток округления самым широким урезанным колонкам
            (let ((leftover (- avail (apply #'+ widths))))
              (while (> leftover 0)
                (let ((best-i nil) (best-gap 0))
                  (dotimes (i ncols)
                    (let ((gap (- (nth i natural) (nth i widths))))
                      (when (> gap best-gap)
                        (setq best-gap gap best-i i))))
                  (if best-i
                      (progn
                        (setf (nth best-i widths) (1+ (nth best-i widths)))
                        (setq leftover (1- leftover)))
                    (setq leftover 0))))
              ;; Защитный инвариант: сумма строго <= avail
              (while (> (apply #'+ widths) avail)
                (let ((max-i 0))
                  (dotimes (i ncols)
                    (when (> (nth i widths) (nth max-i widths))
                      (setq max-i i)))
                  (if (> (nth max-i widths) 1)
                      (setf (nth max-i widths) (1- (nth max-i widths)))
                    (setq avail (apply #'+ widths))))))))))
    widths))

(defun my/org-table--hline (widths left mid right border-face)
  (propertize
   (concat left
           (mapconcat (lambda (w) (make-string (+ w 2) ?─)) widths mid)
           right)
   'face border-face))

(defun my/org-table--format-rows (lines max-total-w)
  "Превратить список сырых строк Org/GFM-таблицы в список рендеров 1-к-1 по строкам.
Каждая исходная строка таблицы получает свой отдельный overlay, поэтому j/k, C-e/C-y
и скролл в Emacs плавно ходят по таблице построчно, а не прыгают через весь блок."
  (let* ((border-face '(:foreground "#4B5263"))
         (parsed nil)
         (ncols 0))
    (dolist (line lines)
      (if (string-match-p "^[ \t]*|[-+:| ]+|[ \t]*$" line)
          (push :sep parsed)
        (let ((cells (my/org-table--split-row line)))
          (setq ncols (max ncols (length cells)))
          (push cells parsed))))
    (setq parsed (nreverse parsed))
    (when (> ncols 0)
      ;; Вычисляем естественную ширину каждой колонки (по самой длинной строке внутри ячейки)
      (let* ((natural (make-list ncols 1))
             (seen-sep nil))
        (dolist (row parsed)
          (if (eq row :sep)
              (setq seen-sep t)
            (dotimes (i (min ncols (length row)))
              (let* ((styled (my/org-table--style-cell (nth i row) (not seen-sep)))
                     (w (apply #'max 1 (mapcar #'string-width (split-string (substring-no-properties styled) "\n")))))
                (when (> w (nth i natural))
                  (setf (nth i natural) w))))))
        (let* ((widths (my/org-table--fit-widths natural max-total-w))
               (top-line (my/org-table--hline widths "╭" "┬" "╮" border-face))
               (mid-line (my/org-table--hline widths "├" "┼" "┤" border-face))
               (bot-line (my/org-table--hline widths "╰" "┴" "╯" border-face))
               (vbar (propertize "│" 'face border-face))
               (in-header (memq :sep parsed))
               (nrows (length parsed))
               (idx 0)
               (rendered-rows nil))
          (dolist (row parsed)
            (let ((body
                   (if (eq row :sep)
                       (progn
                         (setq in-header nil)
                         mid-line)
                     (let* ((wrapped-cols
                             (cl-loop for i below ncols
                                      for raw = (or (nth i row) "")
                                      for styled = (my/org-table--style-cell raw in-header)
                                      for face = (get-text-property 0 'face styled)
                                      for parts = (my/org-table--wrap-string (substring-no-properties styled) (nth i widths))
                                      collect (mapcar (lambda (p) (propertize p 'face face)) parts)))
                            (row-h (apply #'max 1 (mapcar #'length wrapped-cols)))
                            (sublines nil))
                       (dotimes (r row-h)
                         (push
                          (concat vbar
                                  (mapconcat
                                   (lambda (i)
                                     (let ((cell-line (or (nth r (nth i wrapped-cols)) "")))
                                       (concat " " (my/org-table--pad cell-line (nth i widths)) " ")))
                                   (number-sequence 0 (1- ncols))
                                   vbar)
                                  vbar)
                          sublines))
                       (mapconcat #'identity (nreverse sublines) "\n")))))
              (when (= idx 0)
                (setq body (concat top-line "\n" body)))
              (when (= idx (1- nrows))
                (setq body (concat body "\n" bot-line)))
              (push body rendered-rows)
              (setq idx (1+ idx))))
          (nreverse rendered-rows))))))

(defun my/org-table--format-block (lines max-total-w)
  "Собрать отрендеренную таблицу в единую строку (для тестов/превью)."
  (when-let* ((rows (my/org-table--format-rows lines max-total-w)))
    (mapconcat #'identity rows "\n")))

(defun my/org-render-pretty-tables (&rest _)
  "Отрисовать все Org-таблицы в текущем буфере красивыми Unicode-рамками (построчно, со скроллом)."
  (when (derived-mode-p 'org-mode)
    (my/org-table--clear-overlays)
    (let* ((win (get-buffer-window (current-buffer)))
           (gutter (if (and win (bound-and-true-p display-line-numbers-mode))
                       (+ (max 4 (line-number-display-width)) 1)
                     0))
           ;; Реальная ширина текста внутри сплита (минус gutter номеров строк и 3 символа запаса под TTY-край)
           (max-w (if (window-live-p win)
                      (max 28 (- (window-body-width win) gutter 3))
                    50))
           (pt (point))
           (in-insert (and (bound-and-true-p evil-state) (eq evil-state 'insert))))
      (save-excursion
        (save-restriction
          (widen)
          (goto-char (point-min))
          (while (re-search-forward "^[ \t]*|.*|[ \t]*$" nil t)
            (let ((beg (line-beginning-position))
                  (lines nil)
                  (bounds nil))
              (goto-char beg)
              (while (and (not (eobp))
                          (looking-at "^[ \t]*|.*|[ \t]*$"))
                (let ((rlb (line-beginning-position))
                      (rle (line-end-position)))
                  (push (buffer-substring-no-properties rlb rle) lines)
                  (push (cons rlb rle) bounds))
                (forward-line 1))
              (let ((end (cdar bounds)))
                ;; Не перекрываем таблицу, если пользователь сейчас редактирует её в Insert-моде
                (unless (and in-insert (>= pt beg) (<= pt end))
                  (when-let* ((rendered-rows (my/org-table--format-rows (nreverse lines) max-w)))
                    (cl-loop for (rlb . rle) in (nreverse bounds)
                             for disp in rendered-rows
                             do (let ((ov (make-overlay rlb rle nil t nil)))
                                  (overlay-put ov 'my-org-pretty-table t)
                                  (overlay-put ov 'display disp)
                                  (overlay-put ov 'evaporate t)
                                  (push ov my/org-table-overlays)))))))))))))

(defun my/org-rerender-visible-tables (&rest _)
  (dolist (win (window-list nil 'no-mini))
    (with-current-buffer (window-buffer win)
      (when (derived-mode-p 'org-mode)
        (my/org-render-pretty-tables)))))

(defun my/org-setup-pretty-tables-h ()
  "Включить плавный построчный скролл и отрисовать Org-таблицы."
  (when (derived-mode-p 'org-mode)
    (setq-local scroll-margin 1
                scroll-conservatively 101
                scroll-step 1)
    (my/org-render-pretty-tables)))

(add-hook 'org-mode-hook #'my/org-setup-pretty-tables-h)
(add-hook 'after-save-hook #'my/org-render-pretty-tables)
(add-hook 'after-revert-hook #'my/org-render-pretty-tables)
(add-hook 'window-setup-hook #'my/org-rerender-visible-tables)
(add-hook 'window-configuration-change-hook #'my/org-rerender-visible-tables)
(add-hook 'window-size-change-functions #'my/org-rerender-visible-tables)
(after! evil
  (add-hook 'evil-insert-state-entry-hook #'my/org-render-pretty-tables)
  (add-hook 'evil-insert-state-exit-hook #'my/org-render-pretty-tables))

;; --- 3. Русская раскладка в Evil + привычная мышечная память из Neovim ---
(use-package! reverse-im
  :config
  (reverse-im-activate "russian-computer"))

(setq evil-escape-key-sequence "jk"
      evil-escape-delay 0.2)

;; Разрешаем выход из Visual mode по `jk` (Doom по умолчанию кладёт `visual` в excluded-states)
(after! evil-escape
  (setq evil-escape-excluded-states '(normal multiedit emacs motion)))

;; Фикс ошибки `M-[ 2 7 u is undefined` (Esc) и поломки Ctrl+g в Tern:
;; evil-esc-mode вешает menu-item на [?\e] в input-decode-map ДО того, как kkp асинхронно
;; получит ответ от Tern и пропишет туда \e[1..\e[9. Из-за menu-item kkp не может декодировать
;; CSI ... u, и \e[27u падает как `M-[ 2 7 u`.
;; Как только kkp подтвердил поддержку KKP в терминале (вызов kkp-setup-function-keys),
;; снимаем обёртку evil-deinit-esc — после чего kkp сам мгновенно переводит \e[27u в <escape>
;; и \e[103;5u в C-g с нулевой задержкой.
(after! kkp
  (advice-add 'kkp-setup-function-keys :before
              (lambda (&optional terminal)
                (dolist (frame (frames-on-display-list (or terminal (selected-frame))))
                  (when (fboundp 'evil-deinit-esc)
                    (evil-deinit-esc frame))))))

(map! :n ";" #'evil-ex
      :niv "C-s" #'save-buffer
      :leader
      :desc "Delete buffer"         "b d" #'kill-current-buffer
      :desc "Close other buffers"   "b o" #'doom/kill-other-buffers
      :desc "Search project (rg)"   "/"   #'+default/search-project
      :desc "Open OMP (vterm)"      "o o" #'my/open-omp
      :desc "Worktrunk switch"      "f w" #'my/wt-switch
      :desc "Open Org Cockpit"      "o c" #'my/open-cockpit
      :desc "Preview SVG in Tern"   "o p" #'my/tern-preview-slide-image
      :desc "File explorer sidebar" "o e" #'dirvish-side
      :desc "Reveal file in sidebar" "o E" #'+dired/dirvish-side-and-follow)

;; --- 3b. Табы буферов (centaur-tabs) и боковой проводник (dirvish-side) ---
(after! centaur-tabs
  (setq centaur-tabs-style "bar"
        centaur-tabs-height 24
        centaur-tabs-set-icons t
        centaur-tabs-plain-icons t
        centaur-tabs-set-bar 'left
        centaur-tabs-set-modified-marker t
        centaur-tabs-modified-marker "●"
        centaur-tabs-close-button "×"
        centaur-tabs-show-new-tab-button nil
        centaur-tabs-show-navigation-buttons nil
        centaur-tabs-cycle-scope 'tabs)
  (add-hook! '(dired-mode-hook dirvish-mode-hook)
    (defun my/tabs-disable-in-explorer-h ()
      (when (and (fboundp 'centaur-tabs-mode-on-p) (centaur-tabs-mode-on-p))
        (centaur-tabs-local-mode 1))))
  (my/tty-transparent-bg))

(add-hook 'window-setup-hook
          (defun my/ensure-centaur-tabs-h ()
            (when (and (fboundp 'centaur-tabs-mode)
                       (not (bound-and-true-p centaur-tabs-mode)))
              (centaur-tabs-mode 1)
              (my/tty-transparent-bg))))

(after! dirvish
  (setq dirvish-side-width 34
        dirvish-side-auto-close nil
        dirvish-side-attributes '(vc-state subtree-state nerd-icons collapse)))

;; --- 3c. Красивый рендер Markdown/GFM (аналог render-markdown.nvim в Emacs -nw) ---
(add-to-list 'auto-mode-alist '("\\.\\(?:md\\|markdown\\|mdx\\)\\'" . gfm-mode))

(setq-default markdown-hide-markup t
              markdown-hide-urls t
              markdown-fontify-code-blocks-natively t
              markdown-fontify-whole-heading-line t
              markdown-asymmetric-header t
              markdown-enable-math t
              markdown-enable-highlighting-syntax t
              markdown-gfm-uppercase-checkbox t)

(after! markdown-mode
  ;; Возврат назад по C-o после перехода по Markdown-ссылке (как в Org)
  (when (fboundp 'doom-set-jump-a)
    (advice-add #'markdown-follow-link-at-point :around #'doom-set-jump-a)
    (advice-add #'markdown-follow-thing-at-point :around #'doom-set-jump-a))
  (my/tty-transparent-bg))

(defconst my/md-heading-colors
  [nil "#F1F3F5" "#9BB1FF" "#FFC6FF" "#8CE99A" "#CED4DA" "#ADB5BD"]
  "Цвета ATX-заголовков Markdown (#..######) в палитре Nibelung Dark.")

(defun my/md-heading-folded-p (eol)
  "Вернуть non-nil, если секция заголовка, заканчивающегося в EOL, свёрнута."
  (when (< eol (point-max))
    (let ((inv (get-char-property eol 'invisible)))
      (and inv (not (memq inv '(markdown-markup org-link)))))))

(defun my/md-heading-glyph (lvl folded)
  "Индикатор ATX-заголовка уровня LVL с учётом состояния FOLDED.
Свёрнутый: ▶ (H1–H3) / ▸ (H4–H6); развёрнутый: ▼ (H1–H3) / ▾ (H4–H6)."
  (let* ((color (or (and (>= lvl 1) (<= lvl 6) (aref my/md-heading-colors lvl)) "#CED4DA"))
         (sym (if (<= lvl 3)
                  (if folded "▶ " "▼ ")
                (if folded "▸ " "▾ "))))
    (propertize sym 'face `(:foreground ,color :weight bold))))

(defun my/md-setup-pretty-h ()
  "Включить скрытие разметки/URL, плавный построчный скролл, рендер Markdown/GFM и Mermaid."
  (when (derived-mode-p 'markdown-mode)
    (setq-local markdown-hide-markup t
                markdown-hide-urls t
                ;; Плавный построчный скролл без резких полуэкранных прыжков на высоких строках таблиц
                scroll-margin 1
                scroll-conservatively 101
                scroll-step 1)
    (add-to-invisibility-spec 'markdown-markup)
    (add-hook 'kill-buffer-hook #'my/md-mermaid--clear-all nil t)
    (add-hook 'change-major-mode-hook #'my/md-mermaid--clear-all nil t)
    (my/tty-transparent-bg)
    (my/md-render-pretty)
    (my/md-render-mermaid-blocks)
    (my/md-auto-display-images-tty)))

(defvar-local my/md-pretty-overlays nil)

(defun my/md-pretty--clear ()
  (dolist (ov my/md-pretty-overlays)
    (when (overlayp ov) (delete-overlay ov)))
  (setq my/md-pretty-overlays nil))

(defun my/md-pretty--add (beg end display)
  (let ((ov (make-overlay beg end nil t nil)))
    (overlay-put ov 'my-md-pretty t)
    (overlay-put ov 'display display)
    (overlay-put ov 'evaporate t)
    (push ov my/md-pretty-overlays)
    ov))

(defun my/md-render-pretty (&rest _)
  "Отрисовать Markdown/GFM чисто: таблицы в Unicode-рамках, заголовки с ▶/▼, код-блоки, списки, цитаты и чекбоксы."
  (when (and (derived-mode-p 'markdown-mode)
             (bound-and-true-p markdown-hide-markup))
    (my/md-pretty--clear)
    (let* ((win (get-buffer-window (current-buffer)))
           (gutter (if (and win (bound-and-true-p display-line-numbers-mode))
                       (+ (max 4 (line-number-display-width)) 1)
                     0))
           (max-w (if (window-live-p win)
                      (max 28 (- (window-body-width win) gutter 3))
                    64))
           (pt (point))
           (in-insert (and (bound-and-true-p evil-state) (eq evil-state 'insert)))
           (in-fence nil)
           (fence-char nil)
           (border-face '(:foreground "#4B5263")))
      (save-excursion
        (save-restriction
          (widen)
          (goto-char (point-min))
          (while (not (eobp))
            (let* ((lb (line-beginning-position))
                   (le (line-end-position))
                   (line (buffer-substring-no-properties lb le))
                   (editing-line (and in-insert (>= pt lb) (<= pt le))))
              (cond
               ;; 1. Fenced code block open/close (``` или ~~~)
               ((string-match "^\\([ \t]*\\)\\(`\\{3,\\}\\|~\\{3,\\}\\)\\([^ \t\n]*\\).*$" line)
                (let* ((indent (match-string 1 line))
                       (delim (match-string 2 line))
                       (lang (string-trim (or (match-string 3 line) "")))
                       (dch (aref delim 0))
                       (has-nl (and (< le (point-max)) (eq (char-after le) ?\n)))
                       (ov-end (if has-nl (1+ le) le))
                       (nl (if has-nl "\n" ""))
                       (line-w (max 16 (- max-w (string-width indent) 2))))
                  (if (not in-fence)
                      (progn
                        (setq in-fence t fence-char dch)
                        (unless editing-line
                          (let* ((label (if (string-empty-p lang) "" (concat "[" lang "]")))
                                 (bar-w (max 4 (- line-w 3 (string-width label))))
                                 (disp (concat indent
                                               (propertize "╭──" 'face border-face)
                                               (propertize label 'face '(:foreground "#9BB1FF" :weight bold))
                                               (propertize (make-string bar-w ?─) 'face border-face)
                                               nl)))
                            (my/md-pretty--add lb ov-end disp))))
                    (when (eq dch fence-char)
                      (setq in-fence nil fence-char nil)
                      (unless editing-line
                        (let* ((bar-w (max 6 (- line-w 1)))
                               (disp (concat indent
                                             (propertize (concat "╰" (make-string bar-w ?─)) 'face border-face)
                                             nl)))
                          (my/md-pretty--add lb ov-end disp))))))
                (forward-line 1))

               ;; Внутри код-блока не трогаем содержимое (работает нативная подсветка синтаксиса / Mermaid)
               (in-fence
                (forward-line 1))

               ;; 2. GFM-таблицы (построчные overlay-и для плавного j/k и скролла внутри таблицы)
               ((string-match-p "^[ \t]*|.*|[ \t]*$" line)
                (let ((beg lb)
                      (tbl-lines nil)
                      (tbl-bounds nil))
                  (while (and (not (eobp))
                              (looking-at "^[ \t]*|.*|[ \t]*$"))
                    (let ((rlb (line-beginning-position))
                          (rle (line-end-position)))
                      (push (buffer-substring-no-properties rlb rle) tbl-lines)
                      (push (cons rlb rle) tbl-bounds))
                    (forward-line 1))
                  (let ((end (cdar tbl-bounds)))
                    (unless (and in-insert (>= pt beg) (<= pt end))
                      (when (and (>= (length tbl-lines) 2)
                                 (cl-some (lambda (l) (string-match-p "^[ \t]*|[-+:| ]+|[ \t]*$" l)) tbl-lines))
                        (when-let* ((rendered-rows (my/org-table--format-rows (nreverse tbl-lines) max-w)))
                          (cl-loop for (rlb . rle) in (nreverse tbl-bounds)
                                   for disp in rendered-rows
                                   do (my/md-pretty--add rlb rle disp))))))))

               ;; 3. ATX-заголовки (# .. ######) с живым индикатором сворачивания ▶ (folded) / ▼ (expanded)
               ((string-match "^\\(#\\{1,6\\}\\)\\([ \t]+\\)" line)
                (unless editing-line
                  (let* ((lvl (length (match-string 1 line)))
                         (m-end (+ lb (match-end 2)))
                         (folded (my/md-heading-folded-p le))
                         (ov (my/md-pretty--add lb m-end (my/md-heading-glyph lvl folded))))
                    (overlay-put ov 'my-md-heading-lvl lvl)))
                (forward-line 1))

               ;; 4. Горизонтальная линия (--- / *** / ___)
               ((string-match-p "^[ \t]*\\(?:---+\\|\\*\\*\\*+\\|___+\\)[ \t]*$" line)
                (unless editing-line
                  (my/md-pretty--add lb le (propertize (make-string (max 12 max-w) ?─) 'face border-face)))
                (forward-line 1))

               ;; 5. Чекбоксы (- [ ] / - [x])
               ((string-match "^\\([ \t]*\\)\\([-*+][ \t]+\\[\\([ xX]\\)\\][ \t]+\\)" line)
                (unless editing-line
                  (let* ((checked (not (string= (match-string 3 line) " ")))
                         (m-beg (+ lb (match-beginning 2)))
                         (m-end (+ lb (match-end 2)))
                         (glyph (if checked
                                    (propertize "☑ " 'face '(:foreground "#8CE99A" :weight bold))
                                  (propertize "☐ " 'face '(:foreground "#9BB1FF")))))
                    (my/md-pretty--add m-beg m-end glyph)))
                (forward-line 1))

               ;; 6. Маркированные списки (- / * / +)
               ((string-match "^\\([ \t]*\\)\\([-*+]\\)[ \t]+" line)
                (unless editing-line
                  (let ((m-beg (+ lb (match-beginning 2)))
                        (m-end (+ lb (match-end 2))))
                    (my/md-pretty--add m-beg m-end (propertize "•" 'face '(:foreground "#9BB1FF" :weight bold)))))
                (forward-line 1))

               ;; 7. GitHub Alert callouts (> [!NOTE|TIP|IMPORTANT|WARNING|CAUTION])
               ((string-match "^\\([ \t]*\\)>+[ \t]*\\[!\\(NOTE\\|TIP\\|IMPORTANT\\|WARNING\\|CAUTION\\)\\][ \t]*$" line)
                (unless editing-line
                  (let* ((kind (match-string 2 line))
                         (color (pcase kind
                                  ("NOTE" "#9BB1FF")
                                  ("TIP" "#8CE99A")
                                  ("IMPORTANT" "#FFC6FF")
                                  ("WARNING" "#FFD43B")
                                  ("CAUTION" "#FF8787")
                                  (_ "#9BB1FF"))))
                    (my/md-pretty--add lb le
                                       (concat (match-string 1 line)
                                               (propertize (concat "┃ ◈ " kind)
                                                           'face `(:foreground ,color :weight bold))))))
                (forward-line 1))

               ;; 8. Цитаты (> )
               ((string-match "^\\([ \t]*\\)\\(>+\\)[ \t]?" line)
                (unless editing-line
                  (let* ((depth (length (match-string 2 line)))
                         (m-beg (+ lb (match-beginning 2)))
                         (m-end (+ lb (match-end 0)))
                         (bars (mapconcat (lambda (_) "┃ ") (number-sequence 1 depth) "")))
                    (my/md-pretty--add m-beg m-end (propertize bars 'face '(:foreground "#9BB1FF")))))
                (forward-line 1))

               (t
                (forward-line 1))))))))))

(defun my/md-refresh-heading-icons (&rest _)
  "Мгновенно обновить индикаторы ▶/▼ всех ATX-заголовков без перерисовки таблиц и диаграмм."
  (when (and (derived-mode-p 'markdown-mode)
             (bound-and-true-p markdown-hide-markup))
    (save-excursion
      (dolist (ov my/md-pretty-overlays)
        (when-let* (((overlayp ov))
                    ((overlay-buffer ov))
                    (lvl (overlay-get ov 'my-md-heading-lvl)))
          (goto-char (overlay-start ov))
          (let ((folded (my/md-heading-folded-p (line-end-position))))
            (overlay-put ov 'display (my/md-heading-glyph lvl folded))))))))

(defun my/md-on-fold-change (&rest _)
  "Обновить иконки ▶/▼ и синхронизировать Kitty-графику после сворачивания/разворачивания."
  (when (derived-mode-p 'markdown-mode)
    (my/md-refresh-heading-icons)
    (when (and (not (display-graphic-p))
               (bound-and-true-p kitty-graphics-mode)
               (fboundp 'kitty-graphics--on-org-cycle))
      (kitty-graphics--on-org-cycle))))

;; --- 3d. Inline-рендер блоков d2 / mermaid вынесен в lisp/my-diagrams.el (единый для Org и Markdown) ---

(defun my/md-auto-display-images-tty (&rest _)
  "Показать Markdown-картинки и Mermaid-диаграммы через Kitty Graphics в Tern (-nw)."
  (when (and (derived-mode-p 'markdown-mode)
             (not (display-graphic-p))
             (bound-and-true-p kitty-graphics-mode))
    (let ((buf (current-buffer)))
      (run-with-idle-timer
       0.25 nil
       (lambda ()
         (when (buffer-live-p buf)
           (with-current-buffer buf
             (when (and (derived-mode-p 'markdown-mode)
                        (bound-and-true-p kitty-graphics-mode))
               (ignore-errors
                 (when (fboundp 'markdown-display-inline-images)
                   (markdown-display-inline-images))
                 (my/md-render-mermaid-blocks)
                 (setq kitty-graphics--force-redisplay t)
                 (kitty-graphics--refresh)))))))
      ;; Повторяем однократный сброс кеша передач через 0.7с (как для Org в Tern),
      ;; чтобы после стартового relayout окна Tern первая диаграмма гарантированно отрисовалась.
      (run-with-idle-timer
       0.7 nil
       (lambda ()
         (when (buffer-live-p buf)
           (with-current-buffer buf
             (when (and (derived-mode-p 'markdown-mode)
                        (bound-and-true-p kitty-graphics-mode))
               (ignore-errors
                 (when (fboundp 'kitty-graphics--forget-terminal-transmits)
                   (kitty-graphics--forget-terminal-transmits (frame-terminal (selected-frame))))
                 (dolist (ov (overlays-in (point-min) (point-max)))
                   (when (overlay-get ov 'kitty-graphics)
                     (overlay-put ov 'kitty-graphics-last-row nil)
                     (overlay-put ov 'kitty-graphics-placements nil)))
                 (my/md-render-mermaid-blocks)
                 (setq kitty-graphics--force-redisplay t)
                 (kitty-graphics--refresh))))))))))

(defun my/md-rerender-visible (&rest _)
  (dolist (win (window-list nil 'no-mini))
    (with-current-buffer (window-buffer win)
      (when (derived-mode-p 'markdown-mode)
        (if (bound-and-true-p markdown-hide-markup)
            (progn
              (my/md-render-pretty)
              (my/md-render-mermaid-blocks))
          (my/md-pretty--clear)
          (my/md-mermaid--clear-all))))))

(add-hook 'markdown-mode-hook #'my/md-setup-pretty-h)
(add-hook 'after-save-hook #'my/md-render-pretty)
(add-hook 'after-save-hook #'my/md-render-mermaid-blocks)
(add-hook 'after-revert-hook #'my/md-render-pretty)
(add-hook 'after-revert-hook #'my/md-render-mermaid-blocks)
(add-hook 'window-setup-hook #'my/md-rerender-visible)
(add-hook 'window-setup-hook
          (lambda ()
            (dolist (buf (buffer-list))
              (with-current-buffer buf
                (my/md-auto-display-images-tty)))))
(add-hook 'window-configuration-change-hook #'my/md-rerender-visible)
(add-hook 'window-size-change-functions #'my/md-rerender-visible)
(add-hook 'outline-view-change-hook #'my/md-refresh-heading-icons)
(after! evil
  (add-hook 'evil-insert-state-entry-hook #'my/md-render-pretty)
  (add-hook 'evil-insert-state-entry-hook #'my/md-render-mermaid-blocks)
  (add-hook 'evil-insert-state-exit-hook #'my/md-render-pretty)
  (add-hook 'evil-insert-state-exit-hook #'my/md-render-mermaid-blocks))
(after! markdown-mode
  (map! :map (markdown-mode-map gfm-mode-map)
        :localleader
        (:prefix ("t" . "toggle")
         :desc "Mermaid diagrams" "d" #'my/md-toggle-mermaid))
  (advice-add #'markdown-toggle-markup-hiding :after
              (lambda (&rest _)
                (if (bound-and-true-p markdown-hide-markup)
                    (progn
                      (my/md-render-pretty)
                      (my/md-render-mermaid-blocks))
                  (my/md-pretty--clear)
                  (my/md-mermaid--clear-all))))
  (dolist (fn '(markdown-cycle
                markdown-shifttab
                outline-toggle-children
                outline-hide-subtree
                outline-show-subtree
                outline-show-children
                outline-show-all
                outline-hide-body
                outline-hide-sublevels
                outline-show-entry
                outline-cycle
                outline-cycle-buffer
                +fold/toggle
                +fold/close
                +fold/open
                +fold/open-rec
                +fold/close-all
                +fold/open-all))
    (advice-add fn :after #'my/md-on-fold-change)))

;; --- 4. Безопасный авто-релоад файлов после правок агентов (аналог autoreload.lua) ---
(global-auto-revert-mode 1)
(setq auto-revert-use-notify t
      auto-revert-avoid-polling t
      global-auto-revert-non-file-buffers t)

;; --- 5. LSP: Vue 3 Hybrid (vtsls + vue-language-server + eslint) ---
(after! lsp-mode
  (setq lsp-idle-delay 0.25
        lsp-log-io nil
        lsp-enable-file-watchers nil      ; экономим RAM на больших node_modules
        lsp-headerline-breadcrumb-enable nil
        lsp-ui-doc-enable nil
        lsp-eslint-auto-fix-on-save nil)  ; порядок задаём явно ниже!
  (add-to-list 'lsp-language-id-configuration '(web-mode . "vue")))

(after! lsp-volar
  (setq lsp-volar-hybrid-mode t
        lsp-clients-typescript-plugins
        (vector
         (list :name "@vue/typescript-plugin"
               :location (expand-file-name
                          "~/.local/share/nvim/mason/packages/vue-language-server/node_modules/@vue/typescript-plugin")
               :languages ["vue"]))))

(add-to-list 'auto-mode-alist '("\\.vue\\'" . web-mode))
(add-hook 'web-mode-hook
          (defun my/vue-lsp-h ()
            (when (and buffer-file-name
                       (string-equal (file-name-extension buffer-file-name) "vue"))
              (lsp-deferred))))

;; Строгий порядок на сохранении (1-в-1 с conform.lua):
;; 1) синхронный eslint.applyAllFixes -> 2) Apheleia (prettier/stylua/gofmt)
(defun my/eslint-fix-before-format ()
  (when (and (bound-and-true-p lsp-mode)
             (fboundp 'lsp-eslint-apply-all-fixes)
             (seq-some (lambda (w) (eq (lsp--workspace-server-id w) 'eslint))
                       (lsp-workspaces)))
    (ignore-errors (lsp-eslint-apply-all-fixes))))

(add-hook 'before-save-hook #'my/eslint-fix-before-format -50)

;; --- 6. Org-mode: чистый человеческий кокпит (НЕ мешать с ai-memory Markdown!) ---
(setq org-directory (expand-file-name "~/org/")
      org-agenda-files (list (expand-file-name "~/org/inbox.org")
                             (expand-file-name "~/org/projects.org")
                             (expand-file-name "~/org/work.org"))
      org-todo-keywords
      '((sequence "TODO(t)" "NEXT(n)" "IN-PROGRESS(i)" "REVIEW(r)" "WAITING(w@/!)" "|" "DONE(d)" "CANCELLED(c@)"))
      org-log-done 'time
      org-hide-emphasis-markers t
      org-ellipsis " ▾"
      org-startup-folded 'content
      org-startup-with-inline-images t
      org-image-actual-width '(800)
      org-appear-autolinks nil
      ;; В TTY org-modern-table рисует толстые серые блоки вместо тонких линий — отключаем его
      org-modern-table nil
      org-modern-block-fringe nil)

(after! org
  (when (fboundp 'global-org-modern-mode)
    (global-org-modern-mode 1))
  (setq org-capture-templates
        '(("i" "Inbox" entry (file "~/org/inbox.org")
           "* TODO %?\n:PROPERTIES:\n:CREATED: %U\n:END:\n%a\n")
          ("r" "Agent Review" entry (file+headline "~/org/projects.org" "Review Queue")
           "* REVIEW %? :review:\n:PROPERTIES:\n:CREATED: %U\n:END:\n%a\n"))))

;; Модули Org UX / Presentation (my-org-ux.el) и единый рендер диаграмм/SVG (my-diagrams.el)
(load! "lisp/my-org-ux")
(load! "lisp/my-diagrams")

;; --- 7. Интеграция с Worktrunk (wt) + OMP + Cockpit ---
(defun my/wt-switch ()
  "Переключиться на git worktree через vertico в изолированном Doom workspace."
  (interactive)
  (let* ((lines (process-lines "git" "worktree" "list"))
         (choice (completing-read "Worktree (wt): " lines nil t))
         (path (car (split-string choice))))
    (when (and path (file-directory-p path))
      (+workspace-switch (file-name-nondirectory (directory-file-name path)) t)
      (dired path))))

(defun my/open-omp ()
  "Открыть OMP в нижнем popup-буфере vterm в корне текущего проекта/worktree."
  (interactive)
  (let ((default-directory (or (doom-project-root) default-directory)))
    (+vterm/toggle nil)
    (when (fboundp 'vterm-send-string)
      (vterm-send-string "omp --allow-home\n"))))

(defun my/open-cockpit ()
  "Открыть главный кокпит проектов ~/org/projects.org."
  (interactive)
  (find-file (expand-file-name "~/org/projects.org")))
