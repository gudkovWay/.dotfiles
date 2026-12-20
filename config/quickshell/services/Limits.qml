pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Лимиты подписок моделей: источник — `omp usage --json`, тот же, что был у
// плагина q/ai-triage в noctalia. Панель: modules/limits/LimitsPanel.qml,
// триггер — левая полоса экрана и SUPER+ALT+A.
Singleton {
    id: root

    // bun ставит omp в ~/.cache/.bun/bin, в PATH оболочки этого нет
    readonly property string bin: Quickshell.env("OMP_BIN") || ((Quickshell.env("HOME") || "") + "/.cache/.bun/bin/omp")

    property bool open: false
    property bool loading: false
    property bool ready: false
    property string error: ""
    property double generatedAt: 0
    property var providers: []
    property real worst: -1

    // Балансы живут отдельно от лимитов подписки: у DeepSeek и Vast это
    // остаток по API-ключу, а `omp usage` о них ничего не знает. Ключи в
    // состояние не попадают: DeepSeek отдаёт `omp token deepseek`, Vast —
    // файл, и оба уходят только в заголовок запроса.
    readonly property string vastKeyFile: (Quickshell.env("HOME") || "") + "/.secrets/vast/api_key"
    property var reports: []
    property string deepseekText: ""
    property string deepseekError: ""
    property string vastText: ""
    property string vastError: ""
    property double balancesAt: 0

    // Antigravity идёт в omp не провайдером, а локальным шлюзом
    // antigravity-gateway (127.0.0.1:9897), поэтому `omp usage` о его
    // подписке не знает ничего. Лимиты отдаёт сам шлюз — /dashboard/data,
    // те же окна 5ч/неделя, что видит дашборд.
    readonly property string agyUrl: "http://127.0.0.1:9897/dashboard/data"
    property var agyAccounts: []
    property string agyError: ""
    property double agyAt: 0

    readonly property var titles: ({
        "anthropic": "Claude",
        "openai-codex": "Codex",
        "zai": "Z.AI",
        "deepseek": "DeepSeek"
    })

    function refresh() {
        if (!proc.running) {
            loading = true;
            proc.running = true;
        }
        // Раз просят обновить — балансы тоже, но не чаще раза в минуту
        refreshBalances(Date.now() - balancesAt > 60000);
        // Шлюз держит квоту у себя, дёргать его чаще раза в полминуты незачем
        if (Date.now() - agyAt > 30000)
            fetchAgy();
    }
    function toggle() {
        open = !open;
        if (open)
            refresh();
    }
    onOpenChanged: if (open) refresh()

    function minutesSince() {
        return generatedAt > 0 ? Math.max(0, Math.round((Date.now() - generatedAt) / 60000)) : -1;
    }
    function countdown(at) {
        if (!at)
            return "";
        const left = Math.floor((at - Date.now()) / 1000);
        if (left <= 0)
            return "скоро";
        if (left >= 86400)
            return Math.floor(left / 86400) + "д " + Math.floor(left % 86400 / 3600) + "ч";
        if (left >= 3600)
            return Math.floor(left / 3600) + "ч " + Math.floor(left % 3600 / 60) + "м";
        return Math.max(1, Math.floor(left / 60)) + "м";
    }
    function amountText(a) {
        if (!a)
            return "";
        if (a.unit === "percent") {
            const n = Math.round((a.usedFraction ?? 0) * 100);
            return (n > 999 ? ">999" : String(n)) + "%";
        }
        if (a.used !== undefined && a.limit !== undefined)
            return a.used + "/" + a.limit;
        return "";
    }
    function apply(text) {
        let data;
        try {
            data = JSON.parse(text);
        } catch (e) {
            error = "omp usage: " + e;
            return;
        }
        reports = data.reports || [];
        generatedAt = Number(data.generatedAt) || Date.now();
        error = data.reports ? "" : "omp usage: пустой ответ";
        ready = true;
        rebuild();
    }

    // Собирает карточки из последних отчётов `omp usage` плюс балансовые
    // строки. Отдельно от apply(), чтобы ответ баланса не ждал лимитов и
    // наоборот.
    function rebuild() {
        const grouped = {}, order = [];
        for (const r of reports) {
            const id = r.provider || "";
            if (!grouped[id])
                grouped[id] = order.push(id) && [];
            grouped[id].push(r);
        }
        // Claude, Codex, Z.AI первыми, остальные как пришли
        const known = ["anthropic", "openai-codex", "zai"];
        const ids = known.filter(id => grouped[id]).concat(order.filter(id => !known.includes(id)));
        const out = [];
        let worst = -1;
        for (const id of ids) {
            const list = grouped[id] || [];
            for (const report of list) {
                const meta = report.metadata || {};
                const plan = String(meta.planType || meta.tier || "");
                // Несколько аккаунтов одного провайдера различимы по мылу
                let title = titles[id] || id;
                if (list.length > 1) {
                    const mark = meta.email ? String(meta.email).split("@")[0]
                        : String(meta.accountId || "").slice(0, 6);
                    if (mark)
                        title += " · " + mark;
                }
                const rows = [];
                for (const limit of report.limits || []) {
                    const f = Number(limit.amount?.usedFraction);
                    if (!isFinite(f) || f < 0)
                        continue;
                    rows.push({
                        label: limit.window?.label || limit.label || "",
                        fraction: f,
                        text: amountText(limit.amount),
                        resetsAt: limit.window?.resetsAt || 0
                    });
                    if (f > worst)
                        worst = f;
                }
                out.push({ id, title, plan, error: report.error || "", rows });
            }
        }
        // Antigravity — подписочные лимиты шлюза: те же шкалы «использовано»,
        // что у `omp usage`, только источник другой.
        for (const acc of agyAccounts) {
            for (const row of acc.rows || []) {
                if (row.fraction > worst)
                    worst = row.fraction;
            }
            out.push({ id: "antigravity", title: acc.title, plan: acc.plan, error: acc.error, rows: acc.rows || [] });
        }
        if (agyError)
            out.push({ id: "antigravity", title: "Antigravity", plan: "", error: agyError, rows: [] });

        // Карточки по API-ключам: без шкалы, только остаток. Вторая строка
        // подписки DeepSeek, если она когда-нибудь появится в `omp usage`,
        // остаётся отдельной карточкой выше — это разные деньги.
        out.push({
            id: "deepseek", title: "DeepSeek", plan: "", error: deepseekError,
            rows: deepseekText ? [{ label: "Баланс", fraction: -1, text: deepseekText, resetsAt: 0 }] : []
        });
        // Vast показываем всегда, ещё до первого ответа: место ей уже обещано
        out.push({
            id: "vast", title: "Vast.ai", plan: "", error: vastError,
            rows: vastText ? [{ label: "Баланс", fraction: -1, text: vastText, resetsAt: 0 }] : []
        });
        providers = out;
        root.worst = worst;
    }

    function getJson(url, headers, done, fail) {
        const xhr = new XMLHttpRequest();
        xhr.onreadystatechange = () => {
            if (xhr.readyState !== XMLHttpRequest.DONE)
                return;
            if (xhr.status !== 200) {
                fail(xhr.status);
                return;
            }
            let data;
            try {
                data = JSON.parse(xhr.responseText);
            } catch (e) {
                fail(-1);
                return;
            }
            done(data);
        };
        xhr.open("GET", url);
        for (const k in headers)
            xhr.setRequestHeader(k, headers[k]);
        xhr.send();
    }

    function refreshBalances(force) {
        if (!force && Date.now() - balancesAt < 300000)
            return;
        balancesAt = Date.now();
        if (!tokenProc.running)
            tokenProc.running = true;
        if (!vastKeyProc.running)
            vastKeyProc.running = true;
    }

    function fetchDeepseek(key) {
        getJson("https://api.deepseek.com/user/balance", { "Authorization": "Bearer " + key }, data => {
            const info = (data.balance_infos || [])[0];
            const value = info && info.total_balance;
            if (value === undefined || value === null) {
                deepseekError = "баланс DeepSeek не разобран";
                deepseekText = "";
            } else {
                const c = String(info.currency || "");
                deepseekError = "";
                deepseekText = (c === "USD" ? "$" : c === "CNY" ? "¥" : "") + value
                    + (c === "USD" || c === "CNY" ? "" : (c ? " " + c : ""));
            }
            rebuild();
        }, status => {
            deepseekError = "баланс DeepSeek: HTTP " + status;
            deepseekText = "";
            rebuild();
        });
    }

    function fetchVast(key) {
        getJson("https://console.vast.ai/api/v0/users/current/", { "Authorization": "Bearer " + key }, data => {
            const credit = Number(data.credit);
            if (isFinite(credit)) {
                vastError = "";
                vastText = "$" + credit.toFixed(2);
            } else {
                vastError = "баланс Vast не разобран";
                vastText = "";
            }
            rebuild();
        }, status => {
            vastError = "баланс Vast: HTTP " + status;
            vastText = "";
            rebuild();
        });
    }

    // /dashboard/data → карточка на каждый аккаунт шлюза. Шкала панели — доля
    // использованного, шлюз отдаёт остаток: считаем 1 - remaining.
    function fetchAgy() {
        getJson(agyUrl, {}, data => {
            const accounts = data.accounts || [];
            const out = [];
            for (const acc of accounts) {
                const protection = acc.quotaProtection || {};
                const rows = [];
                const add = (label, bucket) => {
                    const remaining = Number(bucket && bucket.remainingFraction);
                    if (!isFinite(remaining))
                        return;
                    const used = Math.min(1, Math.max(0, 1 - remaining));
                    rows.push({
                        label: label,
                        fraction: used,
                        text: Math.round(used * 100) + "%",
                        resetsAt: bucket.resetTime ? Date.parse(bucket.resetTime) || 0 : 0
                    });
                };
                add("5 часов", protection.fiveHour);
                add("Неделя", protection.weekly);
                let title = "Antigravity";
                if (accounts.length > 1 && acc.email)
                    title += " · " + String(acc.email).split("@")[0];
                let problem = "";
                if (!rows.length)
                    problem = "шлюз ещё не наблюдал квоту";
                else if (acc.state && acc.state !== "available")
                    problem = String(acc.state);
                out.push({
                    title: title,
                    // Тариф лежит в квоте аккаунта (g1-ultra-tier), не в защите
                    plan: String((acc.quota || {}).plan || "").replace(/-tier$/, "").replace(/-/g, " "),
                    rows: rows,
                    error: problem
                });
            }
            agyAccounts = out;
            agyError = out.length ? "" : "нет аккаунтов в шлюзе Antigravity";
            agyAt = Date.now();
            rebuild();
        }, status => {
            agyAccounts = [];
            agyError = status > 0 ? "лимиты Antigravity: HTTP " + status : "лимиты Antigravity: ответ не разобран";
            agyAt = Date.now();
            rebuild();
        });
    }

    Process {
        id: proc
        command: ["env", "-u", "OMP_PROFILE", "-u", "PI_PROFILE",
                  "PI_CODING_AGENT_DIR=" + (Quickshell.env("HOME") || "") + "/.omp/agent", root.bin, "usage", "--json"]
        stdout: StdioCollector {
            onStreamFinished: root.apply(text)
        }
        onExited: root.loading = false
    }

    // Токен DeepSeek живёт только внутри этого вызова: он уходит в заголовок
    // запроса к api.deepseek.com и ни в состояние, ни в лог не попадает.
    Process {
        id: tokenProc
        command: ["env", "-u", "OMP_PROFILE", "-u", "PI_PROFILE",
                  "PI_CODING_AGENT_DIR=" + (Quickshell.env("HOME") || "") + "/.omp/agent", root.bin, "token", "deepseek"]
        stdout: StdioCollector {
            onStreamFinished: {
                const key = text.trim();
                if (!key) {
                    root.deepseekError = "ключ DeepSeek не отдался";
                    root.deepseekText = "";
                    root.rebuild();
                    return;
                }
                root.fetchDeepseek(key);
            }
        }
    }

    Process {
        id: vastKeyProc
        command: ["cat", root.vastKeyFile]
        stdout: StdioCollector {
            onStreamFinished: {
                const key = text.trim();
                if (!key) {
                    root.vastError = "ключ Vast не читается";
                    root.vastText = "";
                    root.rebuild();
                    return;
                }
                root.fetchVast(key);
            }
        }
    }

    // Пока панель открыта, лимиты обновляются сами
    Timer {
        interval: 60000
        repeat: true
        running: root.open
        onTriggered: root.refresh()
    }
}
