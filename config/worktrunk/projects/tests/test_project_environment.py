#!/usr/bin/env python3
"""Unit tests and synthetic benchmark for `project-environment` `generated_key()`."""
from __future__ import annotations

import hashlib
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest

PROJECTS_DIR = Path(__file__).resolve().parents[1]
SCRIPT = PROJECTS_DIR / "project-environment"
sys.path.insert(0, str(PROJECTS_DIR))


def _load_project_environment():
    loader = importlib.machinery.SourceFileLoader("project_environment", str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec is not None
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


PE = _load_project_environment()


def _legacy_generated_key(root: Path, dirs: list[str], depkey: str) -> str:
    """Reference copy of the previous full-byte hashing implementation for A/B comparison."""
    h = hashlib.sha256(depkey.encode())
    for rel in dirs:
        base = root / rel
        if not base.is_dir():
            continue
        for current, directories, files in os.walk(base):
            directories[:] = sorted(
                d for d in directories if d not in {".nuxt", ".output", ".playground", "node_modules", ".git"}
            )
            for name in sorted(files):
                path = Path(current) / name
                if path.suffix not in {".ts", ".mts", ".vue"} or name.endswith((".test.ts", ".spec.ts")):
                    continue
                h.update(str(path.relative_to(root)).encode())
                if path.suffix != ".vue":
                    h.update(path.read_bytes())
    return h.hexdigest()


def _write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


class GeneratedKeyCorrectnessTests(unittest.TestCase):
    def _build_nuxt_tree(self, root: Path) -> list[str]:
        _write(root / "package.json", '{"name":"mono","private":true}\n')
        _write(root / "tsconfig.json", '{"compilerOptions":{"strict":true}}\n')
        _write(root / ".nuxtrc", "telemetry=false\n")
        _write(
            root / "lib/shared/nuxt.config.ts",
            "export default defineNuxtConfig({ compatibilityDate: '2025-01-01' })\n",
        )
        _write(root / "lib/shared/router.options.ts", "export default { strict: true }\n")
        _write(root / "lib/shared/i18n/locales.ts", "export default { en: { ok: 'OK' } }\n")
        _write(root / "lib/shared/public/icons/check.svg", "<svg />\n")
        _write(root / "lib/shared/shared/api/orders.ts", "export function fetchOrders() {\n  return []\n}\n")
        _write(root / "lib/shared/package.json", '{"name":"@mono/shared"}\n')
        _write(
            root / "lib/shared/utils/money.ts",
            "export function formatMoney(amount: number): string {\n"
            "  const fixed = amount.toFixed(2)\n"
            "  return `${fixed} USD`\n"
            "}\n",
        )
        _write(
            root / "lib/shared/utils/reexport.ts",
            "export {\n"
            "  formatMoney,\n"
            "} from './money'\n",
        )
        _write(
            root / "apps/admin/nuxt.config.ts",
            "export default defineNuxtConfig({ extends: ['../../lib/shared'] })\n",
        )
        _write(root / "apps/admin/package.json", '{"name":"@mono/admin"}\n')
        _write(
            root / "apps/admin/composables/useTransfer.ts",
            "export function useTransfer(id: string) {\n"
            "  const step = 1\n"
            "  return { id, step }\n"
            "}\n",
        )
        _write(
            root / "apps/admin/features/transfer/internal.ts",
            "export function internalHelper(x: number) {\n"
            "  return x + 1\n"
            "}\n",
        )
        _write(
            root / "apps/admin/components/TransferCard.vue",
            "<template><div>card</div></template>\n",
        )
        _write(
            root / "apps/admin/pages/index.vue",
            "<template><main>home</main></template>\n",
        )
        return ["lib/shared", "apps/admin"]

    def test_editing_ts_function_body_keeps_generated_key_unchanged_and_skips_prepare(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dirs = self._build_nuxt_tree(root)
            depkey = "dep-key-abc"
            before = PE.generated_key(root, dirs, depkey)

            # Seed ready schema-4 stamp and fake prepare output.
            _write(root / "apps/admin/.nuxt/tsconfig.json", "{}\n")
            stamp = root / ".superpowers/environment/admin.json"
            _write(stamp, json.dumps({"schema": PE.GENERATED_SCHEMA, "key": before}) + "\n")

            # Edit bodies inside composables/, utils/, non-auto-import features/, and .vue template.
            _write(
                root / "apps/admin/composables/useTransfer.ts",
                "export function useTransfer(id: string) {\n"
                "  const step = 999\n"
                "  const bonus = id.trim()\n"
                "  return { id: bonus, step }\n"
                "}\n",
            )
            _write(
                root / "lib/shared/utils/money.ts",
                "export function formatMoney(amount: number): string {\n"
                "  return Number(amount).toFixed(4)\n"
                "}\n",
            )
            _write(
                root / "lib/shared/shared/api/orders.ts",
                "export function fetchOrders() {\n"
                "  return ['updated-body']\n"
                "}\n",
            )
            _write(
                root / "apps/admin/features/transfer/internal.ts",
                "export function internalHelper(x: number) {\n"
                "  return x * 42\n"
                "}\n",
            )
            _write(
                root / "apps/admin/components/TransferCard.vue",
                "<template><div>updated card body</div></template>\n",
            )

            after = PE.generated_key(root, dirs, depkey)
            self.assertEqual(after, before, "body-only edits must not invalidate generated_key")

            spec = {
                "steps": [
                    {
                        "dir": "apps/admin",
                        "command": ["npm", "run", "prepare"],
                        "outputs": [".nuxt/tsconfig.json"],
                        "hash_dirs": dirs,
                    }
                ]
            }
            steps = PE.step_status(root, spec, depkey)
            self.assertEqual(len(steps), 1)
            self.assertTrue(steps[0]["ready"], "step_status must remain ready (skip nuxt prepare)")

    def test_structural_and_config_changes_invalidate_generated_key(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dirs = self._build_nuxt_tree(root)
            depkey = "dep-key-abc"
            baseline = PE.generated_key(root, dirs, depkey)

            mutations = []

            # 1. Add a new composable file.
            def add_composable():
                p = root / "apps/admin/composables/useNew.ts"
                _write(p, "export function useNew() { return 1 }\n")
                return lambda: p.unlink()
            mutations.append(("add_composable", add_composable))

            # 2. Add a new Vue component.
            def add_component():
                p = root / "apps/admin/components/Badge.vue"
                _write(p, "<template><span /></template>\n")
                return lambda: p.unlink()
            mutations.append(("add_component", add_component))

            # 3. Rename a page file.
            def rename_page():
                src = root / "apps/admin/pages/index.vue"
                dst = root / "apps/admin/pages/home.vue"
                src.rename(dst)
                return lambda: dst.rename(src)
            mutations.append(("rename_page", rename_page))

            # 4. Delete a file in utils/.
            def delete_util():
                p = root / "lib/shared/utils/money.ts"
                orig = p.read_text(encoding="utf-8")
                p.unlink()
                return lambda: _write(p, orig)
            mutations.append(("delete_util", delete_util))

            # 5. Add a new export in existing composable.
            def add_export():
                p = root / "apps/admin/composables/useTransfer.ts"
                orig = p.read_text(encoding="utf-8")
                _write(p, orig + "export const MAX_RETRIES = 3\n")
                return lambda: _write(p, orig)
            mutations.append(("add_export", add_export))

            # 6. Change an export signature.
            def change_export_signature():
                p = root / "apps/admin/composables/useTransfer.ts"
                orig = p.read_text(encoding="utf-8")
                _write(p, orig.replace("useTransfer(id: string)", "useTransfer(id: number)"))
                return lambda: _write(p, orig)
            mutations.append(("change_export_signature", change_export_signature))

            # 7. Edit a multi-line export { ... } re-export list.
            def edit_multiline_reexport():
                p = root / "lib/shared/utils/reexport.ts"
                orig = p.read_text(encoding="utf-8")
                _write(p, "export {\n  formatMoney,\n  formatMoney as formatAmount,\n} from './money'\n")
                return lambda: _write(p, orig)
            mutations.append(("edit_multiline_reexport", edit_multiline_reexport))

            # 8. Edit nuxt.config.ts.
            def edit_nuxt_config():
                p = root / "apps/admin/nuxt.config.ts"
                orig = p.read_text(encoding="utf-8")
                _write(p, orig + "// ssr: false\n")
                return lambda: _write(p, orig)
            mutations.append(("edit_nuxt_config", edit_nuxt_config))

            # 9. Edit package.json.
            def edit_package_json():
                p = root / "apps/admin/package.json"
                orig = p.read_text(encoding="utf-8")
                _write(p, '{"name":"@mono/admin","version":"1.0.1"}\n')
                return lambda: _write(p, orig)
            mutations.append(("edit_package_json", edit_package_json))

            # 10. Edit root tsconfig.json and .nuxtrc.
            def edit_tsconfig():
                p = root / "tsconfig.json"
                orig = p.read_text(encoding="utf-8")
                _write(p, '{"compilerOptions":{"strict":false}}\n')
                return lambda: _write(p, orig)
            mutations.append(("edit_tsconfig", edit_tsconfig))

            def edit_nuxtrc():
                p = root / ".nuxtrc"
                orig = p.read_text(encoding="utf-8")
                _write(p, "telemetry=true\n")
                return lambda: _write(p, orig)
            mutations.append(("edit_nuxtrc", edit_nuxtrc))

            # 11. FSD layer additions: .vue under features/*/ui/, export under features/*/model/ and shared/api/.
            def add_fsd_vue_modal():
                p = root / "apps/admin/features/orders/ui/NewModal.vue"
                _write(p, "<template><div>modal</div></template>\n")
                return lambda: p.unlink()
            mutations.append(("add_fsd_vue_modal", add_fsd_vue_modal))

            def add_fsd_model_export():
                p = root / "apps/admin/features/orders/model/useOrders.ts"
                _write(p, "export function useOrders() {\n  return []\n}\n")
                return lambda: p.unlink()
            mutations.append(("add_fsd_model_export", add_fsd_model_export))

            def add_fsd_shared_api_export():
                p = root / "lib/shared/shared/api/orders.ts"
                orig = p.read_text(encoding="utf-8")
                _write(p, orig + "export function createOrder() {\n  return true\n}\n")
                return lambda: _write(p, orig)
            mutations.append(("add_fsd_shared_api_export", add_fsd_shared_api_export))

            # 12. SVGO icon .svg under public/icons/, router.options.ts, and i18n/*.
            def add_svgo_icon():
                p = root / "lib/shared/public/icons/new-icon.svg"
                _write(p, "<svg />\n")
                return lambda: p.unlink()
            mutations.append(("add_svgo_icon", add_svgo_icon))

            def edit_router_options():
                p = root / "lib/shared/router.options.ts"
                orig = p.read_text(encoding="utf-8")
                _write(p, "export default { strict: false }\n")
                return lambda: _write(p, orig)
            mutations.append(("edit_router_options", edit_router_options))

            def edit_i18n_locales():
                p = root / "lib/shared/i18n/locales.ts"
                orig = p.read_text(encoding="utf-8")
                _write(p, "export default { en: { ok: 'Done' } }\n")
                return lambda: _write(p, orig)
            mutations.append(("edit_i18n_locales", edit_i18n_locales))

            for label, mutate in mutations:
                with self.subTest(mutation=label):
                    revert = mutate()
                    try:
                        changed = PE.generated_key(root, dirs, depkey)
                        self.assertNotEqual(
                            changed,
                            baseline,
                            f"{label} must invalidate generated_key",
                        )
                    finally:
                        revert()
                    self.assertEqual(PE.generated_key(root, dirs, depkey), baseline)

    def test_stale_schema_3_stamp_upgrades_cleanly(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dirs = self._build_nuxt_tree(root)
            depkey = "dep-key-abc"
            key = PE.generated_key(root, dirs, depkey)
            _write(root / "apps/admin/.nuxt/tsconfig.json", "{}\n")
            stamp = root / ".superpowers/environment/admin.json"
            _write(stamp, json.dumps({"schema": 3, "key": key}) + "\n")
            spec = {
                "steps": [
                    {
                        "dir": "apps/admin",
                        "command": ["npm", "run", "prepare"],
                        "outputs": [".nuxt/tsconfig.json"],
                        "hash_dirs": dirs,
                    }
                ]
            }
            steps = PE.step_status(root, spec, depkey)
            self.assertFalse(steps[0]["ready"], "schema-3 stamp must not satisfy schema-4 check")


class GeneratedKeyBenchmarkTests(unittest.TestCase):
    def test_synthetic_200_ts_multilayer_benchmark_and_cache_hit_rate(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            dirs = ["lib/core", "lib/ui", "apps/admin", "apps/merchant"]
            _write(root / "package.json", '{"name":"bench-mono"}\n')
            _write(root / "tsconfig.json", '{"compilerOptions":{"strict":true}}\n')
            body_padding = "\n".join(
                f"  const line_{i} = input * {i} + 'padding-implementation-body'"
                for i in range(60)
            )
            ts_files: list[Path] = []
            # 200 synthetic .ts files split across auto-imported dirs and non-auto-imported app feature/service dirs.
            for idx in range(200):
                layer = dirs[idx % len(dirs)]
                if idx % 2 == 0:
                    subdir = ("composables", "utils", "stores", "types")[(idx // 2) % 4]
                else:
                    subdir = ("features/orders", "services/api")[(idx // 2) % 2]
                path = root / layer / subdir / f"module_{idx:03d}.ts"
                _write(
                    path,
                    f"export function fn_{idx:03d}(input: number): string {{\n"
                    f"{body_padding}\n"
                    f"  return String(line_0)\n"
                    f"}}\n",
                )
                ts_files.append(path)
            for layer in dirs:
                _write(root / layer / "nuxt.config.ts", "export default defineNuxtConfig({})\n")
                _write(root / layer / "package.json", f'{{"name":"{layer}"}}\n')
                for c in range(10):
                    _write(root / layer / "components" / f"Comp{c}.vue", "<template><div /></template>\n")

            depkey = "bench-dep-key"
            rounds = 15

            t0 = time.perf_counter()
            old_base = ""
            for _ in range(rounds):
                old_base = _legacy_generated_key(root, dirs, depkey)
            old_ms = (time.perf_counter() - t0) * 1000.0 / rounds

            t1 = time.perf_counter()
            new_base = ""
            for _ in range(rounds):
                new_base = PE.generated_key(root, dirs, depkey)
            new_ms = (time.perf_counter() - t1) * 1000.0 / rounds

            # Simulate 20 body-only edits across both auto-imported and non-auto-imported .ts files.
            old_hits = 0
            new_hits = 0
            for i in range(20):
                target = ts_files[i * 5]
                updated = target.read_text(encoding="utf-8").replace(
                    "const line_0 = input * 0",
                    f"const line_0 = input * {i + 100}",
                )
                target.write_text(updated, encoding="utf-8")
                if _legacy_generated_key(root, dirs, depkey) == old_base:
                    old_hits += 1
                if PE.generated_key(root, dirs, depkey) == new_base:
                    new_hits += 1

            print(
                json.dumps(
                    {
                        "benchmark": "generated_key_200_ts_multilayer",
                        "files_ts": len(ts_files),
                        "old_ms_per_call": round(old_ms, 2),
                        "new_ms_per_call": round(new_ms, 2),
                        "speedup_ratio": round(old_ms / new_ms, 2) if new_ms > 0 else None,
                        "body_edits_tested": 20,
                        "old_cache_hits": old_hits,
                        "new_cache_hits": new_hits,
                    }
                ),
                flush=True,
            )

            self.assertEqual(old_hits, 0, "legacy full-byte hashing misses on every .ts body edit")
            self.assertEqual(new_hits, 20, "new structural hashing hits on every .ts body edit")
            self.assertLess(new_ms, 250.0, "structural hashing should stay fast (<250ms) on 200 files")


if __name__ == "__main__":
    unittest.main(verbosity=2)
