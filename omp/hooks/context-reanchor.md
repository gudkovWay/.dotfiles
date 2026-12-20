Контекст был сжат. Прежде чем продолжать — короткая пересборка ориентиров.

- Язык ответа — русский.
- Состояние работы: проверить `todo view`; восстановить собственные handles
  агентов/сервисов из summary и доступного process registry (`proc://`).
  `hub` не shell-команда: не пытаться запускать `hub jobs/list/ps` через bash.
- Где лежат знания: `skill://storage-map` (структура `~/storage`),
  `skill://project-ask` (проекты и их решения), `~/.agents/skills/kisa/knowledge/`
  (снимки каталога KISA). Досье Choirboy читать адресно через AI Memory.
- Действующие правила: `rule://delegation-pipeline` — самостоятельно текущей
  LLM; дети только по явному запуску человеком для текущей задачи.
  `rule://no-autotests` и `skill://repository-testing` определяют проверку
  и разрешённую подготовку; `rule://atomic-commits`,
  `rule://heavy-jobs-resource-guard`, `rule://verdict-first`,
  `rule://multipart-answer`.
- Не пересобирать контекст с нуля: сначала summary и текущий запрос, потом
  точечный re-read только тех файлов, которые правишь дальше.
- Восстановить исходную задачу, acceptance, owned worktree, запреты с их scope,
  согласованный delivery target и ВСЕ недоставленные части. «Продолжай»,
  `/commit` и последнее уточнение не заменяют исходную задачу. Продолжение
  того же экрана не требует нового worktree или повторного апрува «сделай».
  Push task branch не равен доставке.
