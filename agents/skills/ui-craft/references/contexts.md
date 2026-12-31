# Context Resolution & Domain Routing

## 1. 11-Axis Design Brief

Fill one compact brief in working context (chat or existing local spec — never create an unrequested file in the repo):

```yaml
ownership: work | personal | external | unknown
stage: review | fix | refine | redesign | concept | greenfield
product: identity + authoritative sources (passport, live config, repo rules)
domain: subject + domain invariants (money, permissions, safety, privacy)
audience: role + expertise + usage frequency
job: primary task + observable success criterion
risk: consequence of error + reversibility
surface: platform + renderer + interaction model (keyboard, mouse, touch, IME)
density: sparse | medium | dense | extreme
identity: tone + theme (light/dark/dual/wallpaper) + visual anchors + anti-goals
constraints: DS + API + a11y + performance + evidence availability
```

**Rules:**
- Derive values directly from code, live screens, product passports, and the prompt; do not interrogate the owner with 11 questions.
- **Unknown ≠ permission to invent.** State missing facts explicitly and choose conservative, reversible boundaries.
- **Bounded fix short form:**
  ```text
  Object → requested delta → visible boundary → preserved behavior → verification state
  ```
- **Exit condition:** You can state (1) what the user tries to do, (2) why the chosen visual language serves that job, (3) what must remain unchanged, (4) what visibly changes, and (5) what observation proves success. Adjectives like "clean, modern, premium" fail this gate.

## 2. Mode Matrix (`ownership × surface × domain`)

`review`, `fix`, `refine`, `redesign`, `concept` are **procedure modifiers**, not visual styles.

| Context / Product Class | Operating Mode | Authoritative Sources & Mandatory Specialization |
|---|---|---|
| **Work B2B / Fintech Ops** (`p2p-frontend`, `ecom-frontend`) | **DS-Strict** | Resolve via `~/.config/agents/work_repos.py::find_repo_for_path` (supports linked worktrees). In `p2p-frontend`, `~/.config/worktrunk/projects/p2p-frontend/agent-override/rules/p2p-code.md` overrides repo `AGENTS.md`/`.agents/`. Reuse existing DS components/tokens/radii; preserve money/permission invariants and dense-ops ergonomics. |
| **Work Marketing Landings** (`landing-luckypay`, `landing-payscrow`) | **Brand-Bounded** | Compositional and expressive freedom strictly inside existing brand palette, typography, and claims. **Brand-Bounded ≠ rebranding.** Focus on conversion clarity, proof, and section pacing. |
| **Work Technical Docs** (`p2p-docs`) | **Documentation** | Readability, hierarchy, search/navigation, accurate code examples, copyable snippets, light/dark legibility. |
| **Personal Mature Product** (e.g., Nibelung, AyuGram, personal web tools) | **Evolve** | Inspect live product state and passport (`~/storage/projects/design/wiki/products/`) before editing; preserve signature anchors. |
| **Tern Desktop** | **Native GPU** | Rust `stencil_ui` + WGSL shaders + live `~/.config/tern/settings.json` + `wiki/products/tern.md`. Focus ownership, frame budget, explicit invalidation. |
| **Quickshell / Noctalia** | **Shell-Native** | Wayland layer-shell, QML/Qt 6 low-RAM budgets, wallpaper-adaptive chrome (original wallpaper pixels untouched), `wiki/products/linux-shell.md`. Follow `references/native.md` (personal Linux keyboard/focus rules) and `references/ux-review.md` for UX audits. |
| **Native Qt Application** | **Native Toolkit** | Existing theme tokens (e.g. `Obsidian Stealth`), platform DPI, native scroll/focus conventions. |
| **Android APK / Mobile** | **Native Mobile** | Touch targets (`48dp` recommended hit area), thumb zone, IME/insets, API 31+ blur with fail-closed opaque fallback, `ACTION_SCREEN_OFF`/lifecycle teardown. |
| **TUI** (`tmus`, CLI tools) | **Terminal-Native** | Character cells, Unicode/CJK width, resize reflow, limited terminal palettes, keyboard focus modes. Never import CSS geometry or hover-only affordances. |
| **Greenfield / Editorial** | **Art Direction** | Subject/data inventory, one primary reference direction, audience-specific visual thesis, original composition across all pages. |
| **AI / Agentic UI** | **Trust-Critical Overlay** | Overlays Web, Desktop, Mobile, or TUI with dual state machines and human-control invariants (§4). |

## 3. Policy vs Platform Separation

Keep three concerns strictly separate so they never overwrite one another:

1. **Product Theme Policy:** Light, dark, dual-theme (e.g., Nibelung Light/Dark), or wallpaper-adaptive — determined by the product contract and user request. Never enforce global dark-first or light-first across products.
2. **Harness Screenshot Policy:** OMP `wt ui` defaults to dark-mode captures unless light is explicitly requested. Respect that harness default when capturing routine work-app evidence, while respecting explicit light-theme product/task requests without conflict.
3. **Domain Rules Isolation:** Never leak client-specific tokens, internal URLs, or `p2p-code.md` rules into global `ui-craft` or other products. Store only anonymized transferable principles in `design/wiki/contexts/`.

## 4. AI / Agentic UI Overlay (Dual State Machines)

AI interfaces layer **two independent state machines** over the host platform:

```text
Message: queued → submitted → processing/streaming → complete | stopped | error
Tool:    preparing → ready → awaiting_approval? → executing → success | error | cancelled | unknown
```

**Non-Negotiable Trust Invariants:**
- **Truthful completion:** Never show success or completed styling before the authoritative result arrives. A network/UI timeout after submission is `unknown`, never confirmed failure or confirmed success.
- **No fabricated stages:** Never invent fake progress labels ("Analyzing database…") when the runtime emits no stage event; render only actual runtime status and honest elapsed time (`tabular-nums`).
- **Reasoning privacy:** Never expose private chain-of-thought or internal model reasoning; display only permitted summaries, tool titles, and status transitions.
- **Idempotent retries:** Retrying a failed or cancelled step must never silently double-execute side effects; show retry scope clearly.
- **Scroll & focus sovereignty:** Sticky auto-scroll yields immediately the moment the user scrolls up (showing a non-intrusive "Jump to latest" control). Mounting or updating a tool card must never steal keyboard focus from the composer or active selection.
- **Approval clarity:** Every HITL approval surface shows target, exact action, blast-radius consequences, and explicit options (`Approve / Edit / Reject` or platform equivalent). Visual confirmation never substitutes for required backend/policy authorization.
