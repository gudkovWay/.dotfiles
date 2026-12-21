---
alwaysApply: false
description: "Caller contract for guarded-run: flags, RAM/PID/runtime profiles, admission deferral (75), error classification, and retry ladder."
---

# Heavy Jobs Resource Guard (`guarded-run`)

Все тяжёлые локальные команды (тесты, typecheck, сборки, браузер, `ai build`, rsync, медиа) запускаются через `~/.config/worktrunk/projects/guarded-run`. Авторизацию задают `rule://testing-policy` и `skill://repository-testing`; сам guard полномочий не выдаёт. Внутренняя спека планировщика — в `~/.dotfiles/config/worktrunk/docs/resource-guard-spec.md`.

## Вызов и профили
- **Стандартный конечный запуск:** `guarded-run --need <MEM> --wait 60 -- <native command>` (`--need` — ожидаемый пик до динамического запаса; legacy `--memory 6G` — точный fixed hard max; для известных задач использовать измеренные пики, не занижать ради допуска).
- **PID-профиль:** по умолчанию `--tasks 256`; для Nuxt preview / owned UI — `--tasks 512` (нехватка PID-бюджета = `deferred`, не заниженный cap).
- **Elastic:** `--elastic --ceiling SIZE` разрешает рост `MemoryMax` живого дерева до `SIZE` (не резервируется заранее и не является retry после OOM).
- **Runtime:**
  - Tests / build / typecheck: default `1800s` (внешний deadline ≥ `1900s` для 60/1800 и ≥ `3700s` для 60/3600).
  - Управляемые agent/review процессы и явно запрошенный ручной localhost: `--runtime 0` (без общего wall-clock kill / bash timeout, но со всеми RAM/PID/CPU caps, ownership и cleanup).

## Очередь, сбои и retry
- **Admission busy (`exit 75`):** для одной неизменённой команды допустимо `--wait 60 --admission-windows 2` (в одном queued job). `exit 75` сам по себе не доказывает `never-started` — нужен машинный `event=deferred, phase=admission, admitted=false, workload_started=false`. После исчерпания — сохранить pending и точный prerequisite; не пересоздавать job бесконечно и не просить владельца «освободить RAM».
- **Runtime timeout уже начавшего tests/build/typecheck:** разрешена ровно **одна** retry-ladder: новый допуск с той же командой, cwd и caps, но runtime `3600s` (без увеличения memory и без нового owner approval). Выше `3600s` — только с явного разрешения владельца.
- **OOM, resource kill, scope/guard/infra/bootstrap failure, unknown accounting:** **СТОП** (повтор запрещён без нового разрешения). Runtime timeout ≠ доказательство OOM.

## Жёсткие запреты
- Не обходить guard ручным `systemctl`/cgroup, другим процессом/агентом или сменой раннера после сбоя.
- Nested-команды переиспользуют свой scope и не вправе расширять его caps.
- Не использовать бесхозный `nohup` для долгих задач; один writable environment key на job.
- Не запускать owned UI/browser/game вне разрешённой изолированной поверхности.
