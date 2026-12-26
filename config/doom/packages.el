;; -*- no-byte-compile: t; -*-
;;; $DOOMDIR/packages.el

;; Русская раскладка работает во всех биндах/Evil автоматически (не нужно дублировать ол/оо)
(package! reverse-im)

;; Минималистичный чистый рендер Org-файлов (аналог render-markdown.nvim, но для Org)
(package! org-modern)

;; Центрирование колонки чтения/презентации в Org-mode (без растягивания текста на весь монитор)
(package! visual-fill-column)

;; Подсветка синтаксиса для #+begin_src d2 блоков в Org/Markdown
(package! d2-mode)

;; Рендер встроенных изображений/SVG/PDF прямо в терминальном Emacs (-nw) внутри Tern / Kitty
;; через Kitty Graphics Protocol (и Sixel fallback)
(package! kitty-graphics
  :recipe (:host github :repo "cashmeredev/kitty-graphics.el" :branch "master"))

;; Опционально: включить позже для нативного ACP-агента и PR-style ревью прямо в Emacs
;; (package! shell-maker)
;; (package! acp :recipe (:host github :repo "xenodium/acp.el"))
;; (package! agent-shell :recipe (:host github :repo "xenodium/agent-shell"))
;; (package! diff-review :recipe (:host github :repo "chumpage/diff-review"))
