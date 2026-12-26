;;; init.el -*- lexical-binding: t; -*-
;; Минимальный конфиг Doom Emacs под рабочий воркфлоу (Org-кокпит + Magit + Vue/TS/Py/Go/Lua).

(doom! :completion
       (corfu +orderless +icons)  ; быстрый минимальный completion (аналог blink.cmp)
       (vertico +icons)           ; современный fzf-аналог внутри Emacs

       :ui
       doom                       ; базовые фиксы UI/тем Doom
       dashboard                  ; чистый стартовый экран
       hl-todo                    ; подсветка TODO/FIXME/NOTE
       modeline                   ; компактный статус-лайн (покрыт nibelung-dark)
       ophints                    ; подсветка yank (аналог vim.hl.on_yank)
       (popup +defaults)          ; предсказуемые нижние сплиты (как snacks)
       tabs                       ; centaur-tabs: вкладки открытых буферов сверху
       (vc-gutter +pretty)        ; аналог gitsigns.nvim (diff-hl)
       vi-tilde-fringe
       workspaces                 ; изоляция буферов по проектам/worktree

       :editor
       (evil +everywhere)         ; Vim-бинды везде (включая Magit, Org, Dired)
       file-templates
       fold
       (format +onsave)           ; Apheleia (аналог conform.nvim)
       snippets

       :emacs
       (dired +icons +dirvish)    ; файловый менеджер + боковой проводник dirvish-side
       electric
       (ibuffer +icons)
       (undo +tree)               ; персистентное дерево undo
       vc

       :term
       vterm                      ; нативный C-терминал (libvterm) для omp/fish

       :checkers
       syntax                     ; диагностика (flycheck/flymake)

       :tools
       (eval +overlay)
       lookup                     ; gd / gD / gr (xref + LSP)
       lsp                        ; lsp-mode: multi-server из коробки (Vue + VTSLS + ESLint)
       magit                      ; локальный Git + ревью диффов по ханкам
       tree-sitter

       :os
       tty                        ; чистый UX при запуске emacs -nw в Kitty/Tern/tmux

       :lang
       emacs-lisp
       (go +lsp +tree-sitter)
       (javascript +lsp +tree-sitter) ; TS/JS/JSX
       (json +tree-sitter)
       (lua +lsp +tree-sitter)
       markdown
       (org +pretty +present)     ; Org-mode + красивая типографика + слайды-walkthrough
       (python +lsp +pyright +tree-sitter)
       (sh +fish)
       web                        ; HTML/CSS/Vue (web-mode)
       yaml

       :config
       (default +bindings +smartparens))

;; Без белой вспышки при старте GUI (фон Nibelung Dark)
(add-to-list 'initial-frame-alist '(background-color . "#212529"))
(add-to-list 'default-frame-alist '(background-color . "#212529"))
