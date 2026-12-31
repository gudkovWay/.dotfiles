---
alwaysApply: false
description: "guarded-run: exit 75 deferral, --elastic/--runtime 0, UI PIDs, guard errors (not routine)."
---

# Heavy Jobs Resource Guard (`guarded-run`)

Все тяжёлые локальные команды (тесты, typecheck, сборки, браузер, `ai build`, rsync, медиа) запускаются через `~/.config/worktrunk/projects/guarded-run`. Авторизацию задают `rule://testing-policy` и `skill://repository-testing`; сам guard полномочий не выдаёт. Внутренняя спека планировщика — в `~/.dotfiles/config/worktrunk/docs/resource-guard-spec.md`.

## Вызов и профили
- **Стандартный конечный запуск:** `guarded-run --need <MEM> --wait 60 -- <native command>` (`--need` — ожидаемый пик до динамического запаса; legacy `--memory 6G` — точный fixed hard max; для известных задач использовать измеренные пики, не занижать ради допуска). `--job <LABEL>` сохраняет явный `--need` как нижнюю границу (никогда не уменьшает `--need`) и поднимает `oom_floor` после подтверждённого OOM.
- **PID-профиль:** глобально по умолчанию `--tasks 256`; для Nuxt preview / owned UI и тяжёлых Rust-сборок (`cargo check`/`test`/`build`) передавать `--tasks 512` (нехватка PID-бюджета = `deferred`, не заниженный cap).
- **Tern (`~/dev/qol/workflow/tern`):** запускать проверки, тесты и сборки строго через канонический `tools/tern-cargo.sh` или `just agent-*` (`agent-check`, `agent-test-lib`, `agent-test-it`, `agent-test-pkg`, `agent-build`, `agent-build-ship`) — не устраивать ad-hoc рулетку с `--need`/`-j`/`CARGO_INCREMENTAL`/`RUSTFLAGS`/`CARGO_TARGET_DIR`.
- **Elastic:** `--elastic --ceiling SIZE` разрешает рост `MemoryMax` живого дерева до `SIZE` (не резервируется заранее и не является retry после OOM). Для тяжёлых задач (`--need >= 12G`) обязательный начальный запас — `2 GiB`, поэтому `--ceiling` должен быть ≥ `effective_need + mandatory_buffer`.
- **Runtime:**
  - Tests / build / typecheck: default `1800s` (внешний deadline ≥ `1900s` для 60/1800 и ≥ `3700s` для 60/3600).
  - Управляемые agent/review процессы и явно запрошенный ручной localhost: `--runtime 0` (без общего wall-clock kill / bash timeout, но со всеми RAM/PID/CPU caps, ownership и cleanup).

## Очередь, сбои и retry
- **Admission busy (`exit 75`):** для одной неизменённой команды допустимо `--wait 60 --admission-windows 2` (в одном queued job). `exit 75` сам по себе не доказывает `never-started` — нужен машинный `event=deferred, phase=admission, admitted=false, workload_started=false`. Если `event=completed` содержит `workload_started=true`, выход `75` принадлежит самой нагрузке, а не отложенному допуску. После исчерпания — сохранить pending и точный prerequisite; не пересоздавать job бесконечно и не просить владельца «освободить RAM».
- **Терминальная телеметрия (`event=completed`):** опираться на машинные поля `result` (`success`/`oom-kill`/`timeout`/`pids-exhausted`/`cleanup-error`/`signal`/`exit-code`), `oom_kill`, `pids_exhausted`, `workload_started` и `accounting_complete` (`null` означает «неизвестно», а не `0`). Истощение PID (`pids_exhausted=true` при `oom_kill=false`) ≠ OOM.
- **Runtime timeout уже начавшего tests/build/typecheck:** разрешена ровно **одна** retry-ladder: новый допуск с той же командой, cwd и caps, но runtime `3600s` (без увеличения memory и без нового owner approval). Выше `3600s` — только с явного разрешения владельца (`--approved-runtime`).
- **OOM, resource kill, scope/guard/infra/bootstrap failure, unknown accounting:** **СТОП** (повтор запрещён без нового разрешения). Runtime timeout ≠ доказательство OOM.

## Жёсткие запреты
- Не обходить guard ручным `systemctl`/cgroup, другим процессом/агентом или сменой раннера после сбоя.
- Nested-команды переиспользуют свой scope и не вправе расширять его caps.
- Не использовать бесхозный `nohup` для долгих задач; один writable environment key на job.
- Не запускать owned UI/browser/game вне разрешённой изолированной поверхности.
