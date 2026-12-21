# tern-tg-post

Нативный Tern-плагин (`tg-post`) для сборки и живого превью постов/презентаций под **Telegram Rich Messages (`sendRichMessage`)** через `remote-ai-manage`.

## Возможности

- **Живое Telegram-превью** в соседней панели Tern (автоматически подхватывает правки из редактора или от агента).
- **Режимы отображения**: `Mobile 390px` / `Desktop 640px`, `TG Dark` / `TG Light`, отсечка **«край 1-го экрана телефона»** (сразу видно, что попадёт в первый экран при открытии).
- **Нативный рендер Rich-элементов**:
  - `tg://photo?id=...` → встроенные картинки с зумом по клику;
  - `<tg-slideshow>` → нативная карусель (`carousel`) со стрелками;
  - `<details><summary>` → сворачиваемые секции (включая вложенные картинки, код и таблицы);
  - `tg://document?id=...` → карточка вложения с размером;
  - ```` ```mermaid ```` → честно показывается сырым кодом + жёлтое предупреждение (Telegram Rich Message не рендерит Mermaid).
- **Живой линтер под реальные ограничения Telegram RPC / `remote-ai-manage`**:
  - UTF-16 бюджет (`<= 32768`);
  - оценка числа блоков (`RICH_MESSAGE_BLOCKS_TOO_MANY`);
  - проверка объявленных и использованных `tg://photo?id=...` / `tg://document?id=...`, существования файлов, лимита размера и `publish_media_roots`;
  - перехват локальных путей в `![alt](/path)` (`RICH_MESSAGE_PHOTO_URL_INVALID`);
  - баланс `<details>` и валидность `<tg-slideshow>`.
- **Быстрое редактирование исходника** прямо внутри блока (`e` / `Ctrl+S` / `Esc`) или открытие во внешнем редакторе (`Editor`).
- **Интеграция с `remote-ai-manage`**: `Dry-run` (клавиша `d`) и `Send…` строго через модальное подтверждение; YAML frontmatter автоматически вырезается перед отправкой.

## Формат файла `.tg.md`

```markdown
---
project: posts
format: markdown
silent: true
media:
  arch: ./architecture.png
  slide1: ./slide1.png
  slide2: ./slide2.png
---

Живое вступление — первый экран телефона.

![Схема](tg://photo?id=arch)

<tg-slideshow>
<img src="tg://photo?id=slide1" alt="Слайд 1">
<img src="tg://photo?id=slide2" alt="Слайд 2">
</tg-slideshow>

<details>
<summary>Технические детали</summary>

Таблица, код, подробности.

</details>
```

Также поддерживается sidecar `<file>.media.json` рядом с постом (формат списка `[{"id": "...", "path": "...", "type": "photo"}]` или словаря `{"id": "path"}`).

## Как открыть в Tern

- Из CLI или агента: `tern open --split right /abs/path/to/post.tg.md`
- Через палитру команд: `Telegram Post: Preview file` / `Telegram Post: New draft (.tg.md)`
- В панели Files: выделить любой `.md` / `.html` и нажать иконку газеты в заголовке.
