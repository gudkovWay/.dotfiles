---
alwaysApply: false
description: "Когда нужны локальные эффекты EffectCraft, плагины OFX, Sapphire (сапфир), S_Glow, Twixtor, RSMB или FFX: выбрать нужную сборку и найти эффект по имени или ID. Не для поиска звуков."
---

# Локальные визуальные эффекты EffectCraft

На машине владельца две установки. Для сторонних OFX используй `~/.local/bin/effectcraft-ofx` (CLI: тот же лаунчер с `--cli`). Обычный `effectcraft` запускает отдельную сборку с аудиоинструментами. Пустой реестр в ней, отказ MCP на порту 9877 или отсутствие имени в upstream-каталоге не означают, что локального OFX нет.

Для ответа о текущем наличии запроси реестр без GUI. Сканирование запускает нативные плагины: используй установленный изолированный Wine-мост и resource guard, а не произвольный `.exe` из коллекции. Пример поиска по части имени (пустая строка показывает все записи):

```bash
set -o pipefail
~/.config/worktrunk/projects/guarded-run --need 3G --wait 60 -- \
  ~/.local/bin/effectcraft-ofx --cli exec effect.helpers.scan --json |
  jq -Rr --arg q 'glow' 'fromjson? | select(has("loaded")) | .loaded[] | select((.name+" "+.id+" "+.category | ascii_downcase) | contains($q|ascii_downcase)) | [.name,.id,.category] | @tsv'
```

При пустом результате проверь exit status, `.helpers`, `.errors` и наличие массива `.loaded` в ответе сканирования. Без успешного скана ответ «не проверено», не «не установлен». В headless CLI скан и `effect.apply` выполняй в одном процессе (`--cli run effect.helpers.scan '{}' …`): отдельный вызов `effect.plugins.list` может начать с пустого реестра. Для текущего GUI аналог скана — Effect → Scan for Effect Helpers.

Ориентир на 2026-11-22: сборка OFX 0.24.1, API 2; скан зарегистрировал 277 Sapphire и 20 RE:Vision, включая `S_Glow`, `S_Shake`, `TwixtorPRO`, `RSMB`. `com.genarts.sapphire.lighting.s_glow` применялся к слою; это не проверка рендера или лицензии. Не обещай весь пакет: были ошибки у `S_FilmEffect`, части RE:Vision и Ignite.

`~/storage/effectcraft/effects/` — исходная коллекция, не список зарегистрированных эффектов. `.aex` этот мост не загружает; FFX Bridge переносит поддержанные настройки `.ffx`, а не сторонний движок эффекта. Не переключай основной лаунчер и не переустанавливай мост ради поиска.
