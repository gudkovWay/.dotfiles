---
name: repo-deep-audit
description: >-
  Manual multi-stage repository deep audit and progressive cleanup workflow combining
  subsystem security/SOLID/DRY/KISS audits, adversarial verification, 4 first-principles
  architecture lenses, caldoai untangle-codebase analysis, and cleanliness-gated fix waves.
disable-model-invocation: true
argument-hint: "[scope|path|branch|diff|cleanliness] [--mode workflow|swarm|subagent]"
---

# Repo Deep Audit

Ручной многоэтапный протокол глубокого аудита и постепенной очистки репозитория. Спроектирован с учётом реальных сбоев ad-hoc запусков роя (`c7b4d6ba`, 2026-12-22): строгий барьер верификации, проверка актуальности/живости кода до траты квоты, запрет «архитектурного космоса» и обязательный diff-cleanliness gate на волнах правок.

## Выбор режима выполнения

- **По умолчанию (Фазы 0–4, read-only аудит в AGY):** `run_workflow` со скриптом [`scripts/audit_workflow.py`](./scripts/audit_workflow.py) — детерминированный DAG (`phase`/`parallel`), структурированный вывод через JSON schema, защита от обрезки `read_board` и от отмены активных воркеров при отправке сообщения в Tern ACP.
- **`--mode swarm`:** когда владелец явно просит живой `/swarm board`, закрепление моделей на воркеров или интерактивный цикл Фазы 5 (`author ↔ verifier`). **Обязательно:** предупреди владельца не отправлять новые сообщения в Tern во время активного раунда (ACP `session/cancel` убивает воркеров), а по завершении волны вызывай `swarm{action:"kill"}` на отработавших воркерах.
- **`--mode subagent`:** для узкого скоупа (один модуль/дифф), или в OMP, где `run_workflow` / `/swarm` недоступны.

## Протокол (6 фаз)

### Фаза 0 — Freshness, Scope & Liveness Scout (ОБЯЗАТЕЛЬНО)
До запуска любых аудиторов:
1. Выполни `git fetch origin --prune` и сравни `HEAD` с `origin/<default_branch>`. **Запрещено** аудировать устаревший локальный `main`/`dev` или переписывать находки из старых `.superpowers/plans/*.md` без сверки с кодом.
2. Проверь недавний git churn (`git log --since='60 days ago' --stat`), entrypoints и достижимость модулей по импортам. Пометь явно мёртвые/экспериментальные подсистемы (неиспользуемые папки вроде `colab/`, истёкшие compat-шимы, заброшенные скрипты).
3. Если есть сомнения, какие директории активны, — **спроси владельца до траты квоты на аудит**.
4. Зафиксируй базовые метрики: LOC по подсистемам, граф импортов (ищи циклы и инверсии «стабильное импортирует волатильное»), список существующих `AGENTS.md` / `.agents/rules/*`.

### Фаза 1 — Параллельный аудит подсистем (Read-Only)
Раздели активный скоуп на 2–4 непересекающихся среза:
- **Security / Contracts / Boundaries** — API, валидация, авторизация, PII, секреты, конфиги, Docker/CI.
- **Core Architecture / SOLID-DRY-KISS** — владение логикой, границы слоёв, дублирование, скрытые сайд-эффекты.
- **Hot-path / Runtime / Tests** — память, конкурентность, I/O, таймауты, хрупкие/тавтологичные тесты.
- **Code Cleanliness / AST smells** — длинные функции, ручной парсинг вместо схем/типов, `# type: ignore` / `any`, безымянные tuple, мусорные обёртки, ARIA/SEO карго-культ во внутренних админках.

**Правило scratch-файлов (против обрезки доски):** каждый воркер пишет полный отчёт (`file:line`, макс. 12 содержательных находок без вкусовщины) в `<scratch>/audit-<role>.md`, а в чат/доску возвращает **только 10–15 строк оглавления + путь к файлу**.

### Фаза 2 — Состязательный Verifier Gate (СТРОГИЙ БАРЬЕР)
Один независимый `verifier` читает все scratch-отчёты Фазы 1 и перепроверяет **каждый** Critical/High по живому коду (проверь достижимость, реальные типы, callers). Классификация:
- **Confirmed P0** (реальный сбой/дыра в продакшене или потеря данных)
- **Confirmed P1** (существенный риск / баг на границе модулей)
- **Confirmed P2** (локальная хрупкость / долг с окупаемостью)
- **Downgraded** (преувеличенная критичность; с обоснованием почему)
- **False Positive** (недостижимо / неверная предпосылка)

**Запрещено запускать Фазу 3 параллельно с Фазой 2.** Линзы Фазы 3 получают **только подтверждённые находки + живой код**, чтобы не раздувать False Positive.

### Фаза 3 — Параллельные архитектурные линзы 4+1 (Read-Only)
Шаблоны промптов и брифов — в [`references/prompts.md`](./references/prompts.md), чек-лист `untangle-codebase` — в [`references/untangle-checklist.md`](./references/untangle-checklist.md):
- **`architect-zero`:** Prompt #1 (*irreducible constraints + rebuild from zero*) + Prompt #4 (*higher-level abstraction*). **Обязан** приложить секции **«Explicitly Keep / Do NOT Rewrite»** и **«Smallest Structural Wedge (≥80% пользы минимальным diff)»**.
- **`principal-breaker`:** Prompt #2 (*immediate principal rewrite*) + Prompt #3 (*single Day-One breaking test*). Трассирует конкретный сквозной сценарий реального трафика (input → точка взрыва → почему текущие тесты не поймали).
- **`untangler`:** Фазы 2–3 `caldoai/untangle-codebase` строго read-only (Hidden Links, Needless Links, Surplus, Special Cases, граф импортов, объединяющий Decision Log `D1..Dn`, гигиена комментариев и тестов).

### Фаза 4 — Единый синтез и дорожная карта волн
Сведи всё в один каноничный Org-документ в `~/storage/projects/<repo>/audit-YYYY-MM-DD.org` (следуй `presenting/references/org-docs.md` + `doc-diagrams.md` для схем в `assets/*.png`, при необходимости экспортируй мобильную версию через `org-export --md`; `.md` напрямую — только по явному запросу; **не авто-открывай через `tern open`**, дай кликабельную `file://`-ссылку):
1. Таблица `Confirmed P0 / P1 / P2 / Downgraded / False Positive`
2. Day-One Breaker (сквозной тест + 2–3 runner-up сценария)
3. Decision Log (`D1..Dn`): каждое структурное упрощение **над** списком проблем, которые оно закрывает
4. **Explicitly SKIP (negative ROI)** — что сознательно НЕ трогаем
5. Волны правок:
   - **Wave A:** P0, безопасность, Day-One Breaker тесты
   - **Wave B:** минимальные structural wedges (≥80% пользы)
   - **Wave C:** очистка, удаление мёртвого кода, DRY тестов

**Остановись и жди явного выбора волны от владельца.**

### Фаза 5 — Выполнение одобренной волны + Cleanliness & Parity Gate
Только после команды владельца:
- Непересекающееся владение файлами на каждого воркера.
- Тяжёлые команды (`vitest`, `pytest`, `typecheck`, `cargo`) — **только** через `guarded-run` или `wt typecheck`.
- Перед отчётом о готовности `verifier` проверяет 3 гейта:
  1. **Tests & Full Consumers Typecheck:** нативные тесты + typecheck **всех** потребителей при правке shared-слоёв (`common-layer`, общих пакетов).
  2. **Diff Cleanliness Gate:** нет новых необоснованных `# type: ignore` / `any` / ручного парсинга вместо схем / ARIA-карго-культа в админках; тесты не раздуты копипастом фикстур; `wc -l` и `git diff --stat` соответствуют обещанной декомпозиции (если файл обещали ужать вдвое — он реально ужался).
  3. **Fresh Visual Evidence Gate (для UI):** скриншоты сняты **после** последней правки (`mtime` новее SHA/правки); старые скрины не засчитываются.
- После финализации/мержа — проверь, нужно ли перепривязать `wt linear -- mr` после доп-пушей, и при чистом `wt cleanup` (если заблокирован внешним PID) сообщи причину честно, без обхода guard.
