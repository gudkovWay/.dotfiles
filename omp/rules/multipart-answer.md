---
alwaysApply: true
trigger: always_on
description: "Treat multi-part prompts as a checklist; preserve prior requirements across turns."
agents: main
---

# Многосоставный запрос
- Закрыть все явные/неявные пункты по порядку, без пропусков.
- «Нет» на gating-вопрос не отменяет хвост: пояснить и закрыть остальное (гипотетически).
- Нет ответа → назвать пробел (пропуск = не выполнено).
- Уточнения/compaction: 1 список в todo/плане (без 2-го ledger); старые требования действуют до отмены владельцем; реализация и проверки отдельно.
