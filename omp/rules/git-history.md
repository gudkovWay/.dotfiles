---
alwaysApply: false
description: "Перед Git-синхронизацией, подготовкой commit/push/PR/MR, исправлением non-fast-forward или доставкой: читать канон истории и применимости CI в starting-worktree-work."
---

# Git-синхронизация — единый канон

Перед синхронизацией веток, включая подготовку к commit/push/MR и исправление
non-fast-forward отказа, прочитай `skill://starting-worktree-work`, §5a.
Политика истории живёт только там; общий скилл, slash-команда или привычный
Git workflow не заменяют её. Перед доставкой прочитай §7 того же скилла:
он определяет применимость CI, merge и cleanup. Правило не даёт разрешения
на commit/push/merge/rewrite или настройку CI.
