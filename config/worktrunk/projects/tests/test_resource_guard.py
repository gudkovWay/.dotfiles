#!/usr/bin/env python3
"""Finite resource-guard regressions; Python standard library only."""
import contextlib
import io
import json
import copy
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import resource_guard as guard

G = 1024 ** 3
SCOPE = 'omp-heavy-job-' + 'a' * 32 + '.scope'
OTHER = 'omp-heavy-job-' + 'b' * 32 + '.scope'


def job(limit=3 * G, pid=1, start=1, keys=()):
    return {'limit': limit, 'pid': pid, 'start': start,
            'launcher_pid': 0, 'launcher_start': 0, 'keys': list(keys)}


class Observations:
    """External process/systemd observations, not an allocation double."""
    def __init__(self, alive=(), live=()):
        self.identities = set(alive)
        self.live = set(live)

    def alive(self, pid, start):
        return (pid, start) in self.identities

    def populated(self, unit):
        return unit in self.live

    def units(self):
        return sorted(self.live)


class AdmissionReceiptTests(unittest.TestCase):
    def test_two_windows_never_launch_or_reserve_when_admission_stays_busy(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as directory:
            registry = guard.Registry(Path(directory))
            backend = guard.Systemd()
            args = guard.argparse.Namespace(elastic=False, memory=None,
                need=G, ceiling=None, runtime=600, exclusive_key=None, job_id=None,
                gpu_key=None, tasks=256, wait=60, admission_windows=2)
            now = [0.]
            with patch.object(guard, 'Registry', return_value=registry), \
                    patch.object(guard, 'Systemd', return_value=backend), \
                    patch.object(backend, 'infrastructure'), \
                    patch.object(guard, 'reconcile', side_effect=guard.Busy('environment_busy')) as reconcile, \
                    patch.object(guard, 'start_launcher') as launch, \
                    patch.object(executor.signal, 'signal'), \
                    patch.object(executor.time, 'monotonic', side_effect=lambda: now[0]), \
                    patch.object(executor.time, 'sleep', side_effect=lambda _: now.__setitem__(0, now[0] + 60)), \
                    contextlib.redirect_stdout(io.StringIO()) as output:
                with self.assertRaises(guard.Busy):
                    guard.execute(args, ['/usr/bin/true'], '')
            launch.assert_not_called()
            self.assertEqual(reconcile.call_count, 3)
            self.assertEqual(registry.load()['jobs'], {})
            receipts = [json.loads(line) for line in output.getvalue().splitlines()]
            self.assertEqual(receipts[-1]['event'], 'deferred')
            self.assertEqual(receipts[-1]['phase'], 'admission')
            self.assertIs(receipts[-1]['workload_started'], False)
            self.assertIs(receipts[-1]['admitted'], False)
            self.assertEqual(receipts[-1]['admission_windows'], 2)


class BudgetTests(unittest.TestCase):
    def test_small_job_can_fit_below_old_ten_gib_threshold(self):
        state = {'budget': 0, 'jobs': {}}
        self.assertEqual(guard.admission(state, 5 * G, G), 4 * G)
        self.assertEqual(guard.admission(state, 2 * G, G), G)
        with self.assertRaises(guard.Busy):
            guard.admission(state, 2 * G, 2 * G)
        self.assertEqual(guard.admission(state, 20 * G + 1, 16 * G), 19 * G)

    def test_live_epoch_keeps_budget_and_accounts_for_unused_headroom(self):
        state = {'budget': 8 * G, 'jobs': {SCOPE: job()}}
        original = copy.deepcopy(state)
        self.assertEqual(guard.admission(state, 20 * G, 3 * G, {SCOPE: G}), 20 * G)
        with self.assertRaises(guard.Busy):
            guard.admission(state, 4 * G, 2 * G, {SCOPE: G})
        self.assertEqual(state, original)
        with self.assertRaises(guard.GuardError):
            guard.admission(state, 20 * G, G)

    def test_unused_promises_and_eight_job_backstop_bound_admission(self):
        state = {'budget': 6 * G, 'jobs': {SCOPE: job(), OTHER: job()}}
        with self.assertRaises(guard.Busy):
            guard.admission(state, 6 * G, 2 * G, {SCOPE: G, OTHER: G})
        state = {'budget': 8 * G, 'jobs': {
            'omp-heavy-job-' + f'{n:032x}' + '.scope': job(G) for n in range(8)}}
        with self.assertRaisesRegex(guard.Busy, 'job_slots'):
            guard.admission(state, 30 * G, G, {name: 0 for name in state['jobs']})

    def test_old_parent_cap_does_not_bypass_fresh_admission(self):
        state = {'budget': 16 * G, 'jobs': {}}
        self.assertEqual(guard.admission(state, 8 * G, 3 * G), 16 * G)
        with self.assertRaises(guard.Busy):
            guard.admission(state, 3 * G, 3 * G)

    def test_memory_request_is_not_silently_clamped(self):
        for value in ['0', '-1G', 'infinity', '80%']:
            with self.subTest(value=value), self.assertRaises(ValueError):
                guard.parse_memory(value)
        self.assertEqual(guard.parse_memory('3G'), 3 * G)
        self.assertEqual(guard.parse_memory('512M'), G // 2)
        self.assertEqual(guard.parse_memory('12G'), 12 * G)

    def test_large_request_uses_fresh_shared_budget_not_a_fixed_cap(self):
        state = {'budget': 0, 'jobs': {}}
        self.assertEqual(guard.admission(state, 20 * G, 12 * G), 19 * G)
        with self.assertRaises(guard.Busy):
            guard.admission(state, 10 * G, 12 * G)
        state = {'budget': 16 * G, 'jobs': {SCOPE: job(12 * G)}}
        self.assertEqual(guard.admission(state, 20 * G, 8 * G, {SCOPE: 12 * G}), 31 * G)
        with self.assertRaises(guard.Busy):
            guard.admission(state, 20 * G, 20 * G, {SCOPE: 12 * G})
        self.assertEqual(guard.admission(state, 20 * G, 4 * G, {SCOPE: 12 * G}), 31 * G)

    def test_budget_rounds_down_and_rejects_invalid_memory_accounting(self):
        cases = ((0, 0), (1, 0), (G, 0), (3 * G + 123, 2 * G), (20 * G - 1, 75 * G // 4))
        for available, expected in cases:
            with self.subTest(available=available):
                self.assertEqual(guard.available_budget(available), expected)
        for available in (-1, None, True, 1.5):
            with self.subTest(available=available), self.assertRaises(guard.GuardError):
                guard.available_budget(available)

    def test_node_heap_preserves_smaller_limits_and_other_flags(self):
        self.assertEqual(guard.node_options('--trace-warnings --max_old_space_size=512'),
                         '--trace-warnings --max-old-space-size=512')


class AllocationTests(unittest.TestCase):
    def test_default_reserves_expected_peak_and_buffer_not_all_available_ram(self):
        state = {'budget': 0, 'jobs': {}}
        self.assertEqual(guard.allocate_memory(state, 20 * G, None, {}),
                         (19 * G, 3 * G, 5 * G // 2))
        self.assertEqual(state, {'budget': 0, 'jobs': {}})
        self.assertEqual(guard.allocate_memory(state, 20 * G, 4 * G, {}),
                         (19 * G, 4 * G, 4 * G * 85 // 100))

    def test_default_uses_remaining_epoch_capacity_and_prevents_double_reservation(self):
        state = {'budget': 8 * G, 'jobs': {SCOPE: job()}}
        original = copy.deepcopy(state)
        self.assertEqual(guard.allocate_memory(state, 20 * G, None, {SCOPE: G}),
                         (20 * G, 3 * G, 5 * G // 2))
        self.assertEqual(state, original)
        state['jobs'][OTHER] = job(5 * G)
        with self.assertRaises(guard.Busy):
            guard.allocate_memory(state, 8 * G, None, {SCOPE: G, OTHER: G})

    def test_adaptive_maximum_is_bounded_by_fresh_ram_and_reserved_headroom(self):
        state = {'budget': 16 * G, 'jobs': {SCOPE: job()}}
        self.assertEqual(guard.allocate_memory(state, 6 * G, None, {SCOPE: G}),
                         (16 * G, 3 * G, 5 * G // 2))
        for available in (4 * G, 5 * G):
            with self.assertRaises(guard.Busy):
                guard.allocate_memory(state, available, None, {SCOPE: G})
        with self.assertRaises(guard.GuardError):
            guard.allocate_memory(state, 20 * G, None, {})
        with self.assertRaises(guard.Busy):
            guard.allocate_memory({'budget': 0, 'jobs': {}}, 2 * G, None, {})

    def test_buffer_scales_to_two_gib_for_heavy_jobs_and_keeps_proportional_small_buffer(self):
        import resource_policy as policy
        # Small peak -> 1.0 GiB floor buffer, 256 MiB mandatory buffer.
        self.assertEqual(policy.memory_buffer(G // 2), G)
        self.assertEqual(policy.memory_buffer(2 * G), G)
        self.assertEqual(policy.mandatory_buffer(2 * G), policy.STEP)
        # example-admin (~4.5 GiB peak) -> 1.25 GiB buffer -> 5.75 GiB limit.
        self.assertEqual(policy.memory_buffer(9 * G // 2), 5 * G // 4)
        _, admin_limit, admin_high = guard.allocate_memory({'budget': 0, 'jobs': {}}, 20 * G, None, {}, need=9 * G // 2)
        self.assertEqual(admin_limit, 23 * G // 4)  # 5.75 GiB
        self.assertGreater(admin_high, 9 * G // 2)
        # Heavy peak (>= 12 GiB) -> 2.0 GiB mandatory/initial buffer -> 14 GiB limit, 13 GiB high (1 GiB margin).
        self.assertEqual(policy.memory_buffer(12 * G), 2 * G)
        self.assertEqual(policy.mandatory_buffer(12 * G), 2 * G)
        self.assertEqual(policy.mandatory_reservation(12 * G), 14 * G)
        _, large_limit, large_high = guard.allocate_memory({'budget': 0, 'jobs': {}}, 20 * G, None, {}, need=12 * G)
        self.assertEqual(large_limit, 14 * G)
        self.assertEqual(large_high, 13 * G)
        self.assertEqual(large_limit - large_high, G)

    def test_explicit_memory_high_ratio_is_85_percent(self):
        import resource_policy as policy
        self.assertEqual(policy.explicit_memory_high(6 * G), 6 * G * 85 // 100)
        self.assertEqual(policy.explicit_memory_high(8 * G), 8 * G * 85 // 100)

    def test_node_heap_scales_with_hard_maximum_and_keeps_non_heap_headroom(self):
        self.assertEqual(guard.node_options('--trace-warnings', 4 * G),
                         '--trace-warnings --max-old-space-size=3072')
        self.assertEqual(guard.node_options('--max-old-space-size=512', 16 * G),
                         '--max-old-space-size=512')
        self.assertEqual(guard.node_options('--max-old-space-size=20000', 16 * G),
                         '--max-old-space-size=12288')
        with self.assertRaises(guard.GuardError):
            guard.node_options('--max-old-space-size=0', 4 * G)

    def test_native_heap_flags_cannot_override_the_admitted_heap_budget(self):
        guard.validate_node_command(['node', '--max-old-space-size=3072'], 4 * G)
        for command in (['node', '--max-old-space-size=4096'],
                        ['node', '--max_old_space_size', '4096'],
                        ['node', '--max-old-space-size=0']):
            with self.subTest(command=command), self.assertRaises(guard.GuardError):
                guard.validate_node_command(command, 4 * G)


class RegistryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.registry = guard.Registry(Path(self.tmp.name))

    def test_pending_reservation_is_durable_and_not_double_allocated(self):
        state = {'budget': 6 * G, 'jobs': {SCOPE: job(6 * G)}}
        with self.registry.lock():
            self.registry.save(state)
        with self.registry.lock():
            observed = self.registry.load()
            with self.assertRaises(guard.Busy):
                guard.admission(observed, 7 * G, G, {SCOPE: 0})

    def test_admission_lock_is_exclusive_and_does_not_wait_without_permission(self):
        with self.registry.lock():
            with self.assertRaises(guard.Busy):
                with guard.Registry(Path(self.tmp.name)).lock():
                    self.fail('second caller acquired the admission lock')
        with self.registry.lock():
            self.registry.save({'budget': 0, 'jobs': {}})

    def test_same_stable_lock_is_reusable_after_short_admission(self):
        other = guard.Registry(Path(self.tmp.name))
        with self.registry.lock():
            inode = self.registry.lock_path.stat().st_ino
            self.registry.save({'budget': 0, 'jobs': {}})
            with self.assertRaises(guard.Busy):
                with other.lock():
                    pass
        with other.lock():
            self.assertEqual(other.load()['jobs'], {})
            self.assertEqual(other.lock_path.stat().st_ino, inode)

    def test_dead_owner_cannot_release_a_live_scope(self):
        state = {'budget': 6 * G, 'jobs': {SCOPE: job(6 * G)}}
        guard.reconcile(state, Observations(live=[SCOPE]))
        self.assertIn(SCOPE, state['jobs'])

    def test_launcher_identity_retains_reservation_before_scope_creation(self):
        pending = job()
        pending.update(launcher_pid=2, launcher_start=23)
        state = {'budget': 6 * G, 'jobs': {SCOPE: pending}}
        guard.reconcile(state, Observations(alive=[(2, 23)]))
        self.assertIn(SCOPE, state['jobs'])

    def test_pid_reuse_does_not_keep_a_completed_reservation(self):
        state = {'budget': 6 * G, 'jobs': {SCOPE: job(start=11)}}
        guard.reconcile(state, Observations(alive=[(1, 12)]))
        self.assertEqual(state['jobs'], {})

    def test_unknown_scope_cannot_be_ignored_as_if_it_were_registered(self):
        with self.assertRaises(guard.GuardError):
            guard.reconcile({'budget': 0, 'jobs': {}}, Observations(live=[SCOPE]))

    def test_corrupted_or_symlinked_state_is_rejected_not_reset(self):
        self.registry.state_path.write_text('{broken')
        with self.assertRaises(guard.GuardError):
            self.registry.load()
        self.registry.state_path.unlink()
        outside = Path(self.tmp.name) / 'outside'
        outside.write_text('{}')
        self.registry.state_path.symlink_to(outside)
        with self.assertRaises(guard.GuardError):
            self.registry.load()

    def test_environment_claim_is_reentrant_only_within_its_own_reservation(self):
        state = {'budget': 6 * G,
                 'jobs': {SCOPE: job(), OTHER: job(keys=['/other'])}}
        guard.claim_key(state, SCOPE, '/one')
        guard.claim_key(state, SCOPE, '/one')
        self.assertEqual(state['jobs'][SCOPE]['keys'], ['/one'])
        with self.assertRaises(guard.Busy):
            guard.claim_key(state, SCOPE, '/other')

    def test_native_command_starts_only_after_durable_launcher_reservation(self):
        marker = Path(self.tmp.name) / 'launched'
        state = {'budget': 6 * G,
                 'jobs': {SCOPE: job(pid=os.getpid(), start=guard.pid_identity(os.getpid()))}}
        with self.registry.lock() as fd:
            pid = guard.start_launcher(self.registry, fd, state, SCOPE,
                                       ['/usr/bin/touch', str(marker)])
        _, status = os.waitpid(pid, 0)
        self.assertEqual(os.waitstatus_to_exitcode(status), 0)
        self.assertTrue(marker.is_file())
        self.assertEqual(self.registry.load()['jobs'][SCOPE]['launcher_pid'], pid)

    def test_failed_publication_cannot_launch_an_unreserved_command(self):
        marker = Path(self.tmp.name) / 'unreserved'
        state = {'budget': 6 * G,
                 'jobs': {SCOPE: job(pid=os.getpid(), start=guard.pid_identity(os.getpid()))}}
        with self.registry.lock() as fd, patch.object(
                self.registry, 'save', side_effect=guard.GuardError('publication failed')):
            with self.assertRaises(guard.GuardError):
                guard.start_launcher(self.registry, fd, state, SCOPE,
                                     ['/usr/bin/touch', str(marker)])
        self.assertFalse(marker.exists())

    def test_runtime_is_durable_and_invalid_values_are_rejected(self):
        reservation = job(12 * G)
        reservation['runtime'] = 1200
        state = {'budget': 16 * G, 'jobs': {SCOPE: reservation}}
        with self.registry.lock():
            self.registry.save(state)
        self.assertEqual(self.registry.load()['jobs'][SCOPE]['runtime'], 1200)
        for runtime in (0, 600.0, True, 28801, None, '600', 'unlimited'):
            invalid = copy.deepcopy(state)
            invalid['jobs'][SCOPE]['runtime'] = runtime
            with self.subTest(runtime=runtime), self.assertRaises(guard.GuardError):
                guard.validate_state(invalid)

    def test_explicit_infinite_runtime_survives_registry_roundtrip(self):
        reservation = job()
        reservation['runtime'] = 'infinity'
        state = {'budget': 6 * G, 'jobs': {SCOPE: reservation}}
        with self.registry.lock():
            self.registry.save(state)
        self.assertEqual(self.registry.load()['jobs'][SCOPE]['runtime'], 'infinity')

    def test_soft_limit_is_durable_and_legacy_reservations_remain_readable(self):
        reservation = job(8 * G)
        reservation['memory_high'] = 2 * G
        state = {'budget': 16 * G, 'jobs': {SCOPE: reservation, OTHER: job()}}
        with self.registry.lock():
            self.registry.save(state)
        self.assertEqual(self.registry.load(), state)
        for high in (0, -1, True, None, 9 * G):
            invalid = copy.deepcopy(state)
            invalid['jobs'][SCOPE]['memory_high'] = high
            with self.subTest(high=high), self.assertRaises(guard.GuardError):
                guard.validate_state(invalid)



class ContextTests(unittest.TestCase):
    def test_foreign_cgroup_is_rejected_even_when_environment_claims_ownership(self):
        with patch.object(guard, 'current_cgroup', return_value='/app.slice/foreign.scope'):
            with self.assertRaises(guard.GuardError):
                guard.assert_guarded()


class CliTests(unittest.TestCase):
    def launch_options(self, arguments):
        with patch.object(sys, 'argv', ['guarded-run', *arguments, '--', '/usr/bin/true']), \
                patch.object(guard, 'current_cgroup', return_value='/foreign'), \
                patch.object(guard, 'execute', return_value=0) as execute:
            self.assertEqual(guard.main(), 0)
        return execute.call_args.args[0]

    def test_default_selects_adaptive_allocation_and_explicit_retry_doubles_fixed_caps(self):
        ordinary = self.launch_options([])
        self.assertIsNone(ordinary.memory)
        self.assertEqual(ordinary.runtime, guard.DEFAULT_RUNTIME)
        retry = self.launch_options(['--memory', '6G', '--approved-double'])
        self.assertEqual((retry.memory, retry.runtime), (12 * G, guard.DEFAULT_RUNTIME * 2))
        self.assertLessEqual(retry.runtime, guard.RETRY_RUNTIME)
        with self.assertRaises(guard.GuardError):
            self.launch_options(['--approved-double'])

    def test_runtime_retry_budget_cap(self):
        retry = self.launch_options(['--runtime', str(guard.RETRY_RUNTIME)])
        self.assertEqual(retry.runtime, guard.RETRY_RUNTIME)
        with self.assertRaises(SystemExit):
            self.launch_options(['--runtime', str(guard.RETRY_RUNTIME + 1)])

    def test_no_timeout_preserves_memory_and_can_combine_with_separate_double_approval(self):
        approved = self.launch_options(['--memory', '6G', '--approved-no-timeout'])
        self.assertEqual((approved.memory, approved.runtime), (6 * G, 'infinity'))
        both = self.launch_options(['--memory', '6G', '--approved-double', '--approved-no-timeout'])
        self.assertEqual((both.memory, both.runtime), (12 * G, 'infinity'))

    def test_zero_runtime_is_unlimited_without_changing_resource_limits(self):
        options = self.launch_options(['--runtime', '0', '--need', '3G', '--tasks', '512'])
        self.assertEqual(options.runtime, 'infinity')
        self.assertEqual(options.need, 3 * G)
        self.assertEqual(options.tasks, 512)
        self.assertIsNone(options.memory)

    def test_nested_zero_runtime_cannot_extend_finite_parent(self):
        with patch.object(sys, 'argv', ['guarded-run', '--runtime', '0', '--', '/usr/bin/true']), \
                patch.object(guard, 'current_cgroup', return_value='/omp-heavy.slice/' + SCOPE), \
                patch.object(guard, 'assert_guarded', return_value=SCOPE), \
                patch.object(guard, 'Registry') as registry:
            registry.return_value.lock.return_value = contextlib.nullcontext()
            registry.return_value.load.return_value = {'jobs': {SCOPE: {**job(), 'runtime': 600}}}
            with self.assertRaisesRegex(guard.GuardError, 'runtime'):
                guard.main()

    def test_second_admission_window_does_not_extend_runtime_or_caps(self):
        args = self.launch_options(['--wait', '60', '--admission-windows', '2', '--memory', '3G'])
        self.assertEqual((args.wait, args.admission_windows, args.runtime, args.memory),
                         (60, 2, guard.DEFAULT_RUNTIME, 3 * G))
        with self.assertRaises(SystemExit):
            self.launch_options(['--admission-windows', '3'])

    def test_approval_cannot_raise_a_nested_reservation(self):
        for flag in ('--approved-double', '--approved-no-timeout'):
            with self.subTest(flag=flag), \
                    patch.object(sys, 'argv', ['guarded-run', flag, '--', '/usr/bin/true']), \
                    patch.object(guard, 'current_cgroup', return_value='/omp-heavy.slice/' + SCOPE):
                with self.assertRaises(guard.GuardError):
                    guard.main()


class LifecycleTests(unittest.TestCase):
    def test_admission_lock_releases_but_reservation_lives_until_teardown(self):
        self.run_lifecycle(600)

    def test_no_timeout_retains_reservation_and_releases_after_native_exit(self):
        self.run_lifecycle('infinity')
    def test_adaptive_reservation_lives_until_teardown(self):
        self.run_lifecycle(600, memory=None)

    def run_lifecycle(self, runtime, memory=6 * G):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as directory:
            registry = guard.Registry(Path(directory))
            other = guard.Registry(Path(directory))
            backend = guard.Systemd()
            marker = Path(directory) / 'launched'
            start = guard.start_launcher
            cleanup = executor.cleanup_launcher

            def launch(*args):
                with self.assertRaises(guard.Busy):
                    with other.lock():
                        self.fail('admission lock released before publication')
                return start(*args)

            def teardown(*args):
                self.assertTrue(marker.is_file())
                with other.lock():
                    jobs = other.load()['jobs']
                    self.assertEqual(len(jobs), 1)
                    reservation = next(iter(jobs.values()))
                    self.assertEqual(reservation['runtime'], runtime)
                    self.assertEqual(reservation['limit'], 3 * G if memory is None else memory)
                    self.assertEqual(reservation['memory_high'],
                                     5 * G // 2 if memory is None else memory * 85 // 100)
                cleanup(*args)

            args = guard.argparse.Namespace(exclusive_key=None, wait=0, memory=memory, runtime=runtime,
                elastic=False, need=None, ceiling=None, job_id=None,
                gpu_key=None, tasks=256, admission_windows=1)
            with patch.object(guard, 'Registry', return_value=registry), \
                    patch.object(guard, 'Systemd', return_value=backend), \
                    patch.object(backend, 'infrastructure'), \
                    patch.object(backend, 'configure_slice'), \
                    patch.object(backend, 'units', return_value=[]), \
                    patch.object(backend, 'populated', return_value=False), \
                    patch.object(guard, 'mem_available', return_value=10 * G), \
                    patch.object(guard, 'scope_command', return_value=['/usr/bin/touch', str(marker)]), \
                    patch.object(guard, 'start_launcher', side_effect=launch), \
                    patch.object(executor, 'cleanup_launcher', side_effect=teardown):
                self.assertEqual(guard.execute(args, ['/usr/bin/touch', str(marker)], ''), 0)
            self.assertEqual(registry.load()['jobs'], {})
            with other.lock():
                pass


class CapsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        page = os.sysconf('SC_PAGE_SIZE')
        for name, value in {'memory.high': (6 * G * 85 // 100) // page * page, 'memory.max': 6442450944,
                            'memory.swap.max': 0, 'pids.max': 256,
                            'cpu.max': '200000 100000'}.items():
            (self.root / name).write_text(str(value))
        self.backend = guard.Systemd()
        self.info = {'ActiveState': 'active', 'ControlGroup': '/private/job.scope',
                     'CPUWeight': '20', 'IOWeight': '20',
                     'RuntimeMaxUSec': f'{guard.DEFAULT_RUNTIME}s',
                     'OOMPolicy': 'kill'}
        self.info_patch = patch.object(self.backend, 'info', return_value=self.info)
        self.root_patch = patch.object(guard, 'cgroup_root', return_value=self.root)
        self.info_patch.start()
        self.root_patch.start()
        self.addCleanup(self.info_patch.stop)
        self.addCleanup(self.root_patch.stop)

    def test_valid_task_count_is_not_page_rounded(self):
        guard.verify_caps(self.backend, SCOPE, 6 * G, True)
        (self.root / 'pids.max').write_text('max')
        with self.assertRaises(guard.GuardError):
            guard.verify_caps(self.backend, SCOPE, 6 * G, True)

    def test_missing_or_unbounded_resource_caps_are_rejected(self):
        for name in ('memory.max', 'memory.swap.max', 'cpu.max'):
            with self.subTest(name=name):
                path = self.root / name
                original = path.read_text()
                path.write_text('max 100000' if name == 'cpu.max' else 'max')
                with self.assertRaises(guard.GuardError):
                    guard.verify_caps(self.backend, SCOPE, 6 * G, True)
                path.write_text(original)

    def test_scope_without_runtime_or_oom_protection_is_rejected(self):
        self.info['OOMPolicy'] = 'continue'
        with self.assertRaises(guard.GuardError):
            guard.verify_caps(self.backend, SCOPE, 6 * G, True)

    def test_runtime_must_match_the_registered_approved_duration(self):
        self.info['RuntimeMaxUSec'] = '20min'
        with self.assertRaises(guard.GuardError):
            guard.verify_caps(self.backend, SCOPE, 6 * G, True)
        guard.verify_caps(self.backend, SCOPE, 6 * G, True, runtime=1200)
        self.info['RuntimeMaxUSec'] = '1200000000'
        guard.verify_caps(self.backend, SCOPE, 6 * G, True, runtime=1200)
        self.info['RuntimeMaxUSec'] = 'infinity'
        with self.assertRaises(guard.GuardError):
            guard.verify_caps(self.backend, SCOPE, 6 * G, True, runtime=1200)

    def test_infinite_runtime_requires_matching_systemd_and_keeps_oom_and_memory_caps(self):
        with self.assertRaises(guard.GuardError):
            guard.verify_caps(self.backend, SCOPE, 6 * G, True, runtime='infinity')
        self.info['RuntimeMaxUSec'] = 'infinity'
        guard.verify_caps(self.backend, SCOPE, 6 * G, True, runtime='infinity')
        self.info['OOMPolicy'] = 'continue'
        with self.assertRaises(guard.GuardError):
            guard.verify_caps(self.backend, SCOPE, 6 * G, True, runtime='infinity')
        self.info['OOMPolicy'] = 'kill'
        (self.root / 'memory.max').write_text('max')
        with self.assertRaises(guard.GuardError):
            guard.verify_caps(self.backend, SCOPE, 6 * G, True, runtime='infinity')

    def test_adaptive_soft_threshold_is_verified_separately_from_hard_maximum(self):
        (self.root / 'memory.high').write_text(str(2 * G))
        guard.verify_caps(self.backend, SCOPE, 6 * G, True, memory_high=2 * G)
        with self.assertRaises(guard.GuardError):
            guard.verify_caps(self.backend, SCOPE, 6 * G, True)
        (self.root / 'memory.high').write_text(str(4 * G))
        with self.assertRaises(guard.GuardError):
            guard.verify_caps(self.backend, SCOPE, 6 * G, True, memory_high=2 * G)

    def test_entering_adaptive_scope_uses_recorded_soft_threshold_and_keeps_legacy_caps(self):
        parent = '/private/omp-heavy.slice'
        child = parent + '/' + SCOPE
        parent_root = self.root / 'parent'
        parent_root.mkdir()
        page = os.sysconf('SC_PAGE_SIZE')
        for name, value in {'memory.high': (8 * G * 85 // 100) // page * page,
                            'memory.max': 8 * G, 'memory.swap.max': 0,
                            'pids.max': 256, 'cpu.max': '200000 100000'}.items():
            (parent_root / name).write_text(str(value))
        (self.root / 'memory.high').write_text(str(2 * G))
        reservation = {**job(6 * G), 'memory_high': 2 * G}
        state = {'budget': 8 * G, 'jobs': {SCOPE: reservation}}
        with patch.object(self.backend, 'info', side_effect=lambda unit: {
                **self.info, 'ControlGroup': parent if unit == guard.SLICE else child}), \
                patch.object(guard, 'cgroup_root',
                             side_effect=lambda path: parent_root if path == parent else self.root):
            self.assertEqual(guard.context_from_state(state, self.backend, child), SCOPE)
            (self.root / 'memory.high').write_text(str((6 * G * 85 // 100) // page * page))
            with self.assertRaises(guard.GuardError):
                guard.context_from_state(state, self.backend, child)
            del reservation['memory_high']
            self.assertEqual(guard.context_from_state(state, self.backend, child), SCOPE)

    def test_no_timeout_scope_request_does_not_remove_other_protections(self):
        command = guard.scope_command(SCOPE, 6 * G, ['/usr/bin/true'], '', runtime='infinity')
        properties = [command[index + 1] for index, value in enumerate(command) if value == '-p']
        self.assertIn('RuntimeMaxSec=infinity', properties)
        self.assertIn('MemoryMax=6442450944', properties)
        self.assertIn('OOMPolicy=kill', properties)
        self.assertIn('MemorySwapMax=0', properties)
        self.assertIn(f'CPUQuota={max(1, (os.cpu_count() or 2) - 2) * 100}%', properties)
        self.assertIn('TasksMax=256', properties)

    def test_reclaimable_cache_does_not_reduce_reserved_headroom(self):
        (self.root / 'memory.current').write_text(str(3 * G))
        (self.root / 'memory.stat').write_text(
            f'file {2 * G}\nshmem {G // 2}\nslab_reclaimable {G // 4}\n')
        self.assertEqual(self.backend.memory_usage(SCOPE), 5 * G // 4)
        state = {'budget': 8 * G, 'jobs': {SCOPE: job()}}
        with self.assertRaises(guard.Busy):
            guard.admission(state, 3 * G, 2 * G, {SCOPE: self.backend.memory_usage(SCOPE)})
        (self.root / 'memory.stat').unlink()
        with self.assertRaises(guard.GuardError):
            self.backend.memory_usage(SCOPE)

    def test_membership_requires_real_scope_under_matching_parent(self):
        state = {'budget': 8 * G, 'jobs': {SCOPE: job()}}
        parent = '/user.slice/omp-heavy.slice'
        child = parent + '/' + SCOPE
        def caps(_backend, unit, _limit, _timed, **_kwargs):
            return parent if unit == guard.SLICE else child
        with patch.object(guard, 'verify_caps', side_effect=caps):
            self.assertEqual(guard.context_from_state(state, self.backend, child), SCOPE)
            with self.assertRaises(guard.GuardError):
                guard.context_from_state(state, self.backend, '/foreign/' + SCOPE)


class PidProfileTests(unittest.TestCase):
    def test_ui_profile_has_512_tasks_without_changing_parent_budget(self):
        import resource_policy as policy
        self.assertEqual(policy.PARENT_PIDS, 2048)
        policy.admit_tasks({'jobs': {}}, 512)
        command = guard.scope_command(SCOPE, G, ['/usr/bin/true'], '', tasks=512)
        self.assertIn('TasksMax=512', command)
        self.assertNotIn('TasksMax=256', command)

    def test_promised_caps_are_counted_and_legacy_jobs_keep_256(self):
        import resource_policy as policy
        state = {'jobs': {str(n): {'tasks': 512} for n in range(3)}}
        policy.admit_tasks(state, 512)
        state['jobs']['old'] = {}
        with self.assertRaisesRegex(guard.Busy, 'pid_budget'):
            policy.admit_tasks(state, 512)
        for tasks in (0, -1, 2049, True):
            with self.assertRaises(guard.GuardError):
                policy.admit_tasks({'jobs': {}}, tasks)

    def test_pid_queue_skips_unfittable_request_without_blocking_smaller_one(self):
        import resource_policy as policy
        state = {'jobs': {'running': {'tasks': 1792}}, 'queue': [
            {'id': 'ui', 'tasks': 512, 'deadline': 100, 'keys': [], 'enqueued_at': 0, 'required': G, 'goal': 'a'},
            {'id': 'small', 'tasks': 256, 'deadline': 100, 'keys': [], 'enqueued_at': 1, 'required': G, 'goal': 'b'}]}
        self.assertEqual(policy.queue_choice(state, 2 * G, set(), 2)['selected'], 'small')
        state['jobs']['running']['tasks'] = 2048
        self.assertIsNone(policy.queue_choice(state, 2 * G, set(), 2)['selected'])

    def test_registry_keeps_pid_measurements_and_rejects_overcommit(self):
        reservation = {**job(), 'tasks': 512, 'pids_peak': 107, 'pids_events': 0}
        state = {'budget': 6 * G, 'jobs': {SCOPE: reservation},
                 'history': {'a' * 64: [{'seconds': 1, 'peak': 0, 'exit': 0, 'pids_peak': 107, 'pids_events': 0}]}}
        guard.validate_state(state)
        invalid = copy.deepcopy(state)
        invalid['jobs'][SCOPE]['tasks'] = 2049
        with self.assertRaises(guard.GuardError):
            guard.validate_state(invalid)
        invalid = copy.deepcopy(state)
        invalid['history']['a' * 64][0]['pids_peak'] = -1
        with self.assertRaises(guard.GuardError):
            guard.validate_state(invalid)

    def test_ui_kernel_cap_is_verified_not_merely_requested(self):
        fixture = CapsTests()
        fixture.setUp()
        self.addCleanup(fixture.doCleanups)
        (fixture.root / 'cpu.max').write_text(f'{guard.CPU_COUNT * 100000} 100000')
        (fixture.root / 'pids.max').write_text('512')
        guard.verify_caps(fixture.backend, SCOPE, 6 * G, True, tasks=512, policy_version=2)
        with self.assertRaises(guard.GuardError):
            guard.verify_caps(fixture.backend, SCOPE, 6 * G, True, tasks=256, policy_version=2)

    def test_nested_command_cannot_request_a_larger_task_cap(self):
        from contextlib import contextmanager
        @contextmanager
        def unlocked():
            yield
        registry = unittest.mock.Mock()
        registry.lock = unlocked
        registry.load.return_value = {'jobs': {SCOPE: {'limit': G, 'tasks': 256}}}
        with patch.object(sys, 'argv', ['guarded-run', '--tasks', '512', '--', '/usr/bin/true']), \
                patch.object(guard, 'current_cgroup', return_value='/omp-heavy.slice/' + SCOPE), \
                patch.object(guard, 'assert_guarded', return_value=SCOPE), \
                patch.object(guard, 'Registry', return_value=registry):
            with self.assertRaisesRegex(guard.GuardError, 'task'):
                guard.main()


class CollectedCgroupTests(unittest.TestCase):
    def test_inactive_collected_scope_has_no_root(self):
        backend = guard.Systemd()
        with patch.object(backend, 'info', return_value={'ActiveState': 'inactive', 'ControlGroup': ''}):
            self.assertIsNone(backend.scope_root(SCOPE))

    def test_active_scope_without_accounting_stays_fail_closed(self):
        backend = guard.Systemd()
        with patch.object(backend, 'info', return_value={'ActiveState': 'active', 'ControlGroup': ''}):
            with self.assertRaisesRegex(guard.GuardError, 'accounting'):
                backend.scope_root(SCOPE)

    def test_scope_collected_between_info_and_read_is_rechecked(self):
        backend = guard.Systemd()
        with tempfile.TemporaryDirectory() as temporary, \
                patch.object(backend, 'info', side_effect=[
                    {'ActiveState': 'active', 'ControlGroup': '/gone'},
                    {'ActiveState': 'inactive', 'ControlGroup': ''}]), \
                patch.object(guard, 'cgroup_root', return_value=Path(temporary) / 'gone'):
            self.assertIsNone(backend.scope_root(SCOPE))

    def test_cleanup_stops_scope_before_reaping_launcher(self):
        import resource_executor as executor
        events = []
        backend = unittest.mock.Mock()
        backend.populated.side_effect = [True, False]
        backend.stop.side_effect = lambda unit: events.append('stop')
        with patch.object(executor.os, 'waitpid', side_effect=lambda *args: (events.append('reap') or (123, 0))):
            executor.cleanup_launcher(backend, guard, SCOPE, 123, 1)
        self.assertEqual(events, ['stop', 'reap'])

    def test_stop_ignores_transient_scope_collected_before_stop(self):
        backend = guard.Systemd()
        with patch.object(backend, 'command', side_effect=guard.GuardError('exit status 5')), \
                patch.object(backend, 'populated', return_value=False):
            backend.stop(SCOPE)

    def test_stop_raises_when_scope_remains_populated(self):
        backend = guard.Systemd()
        with patch.object(backend, 'command', side_effect=guard.GuardError('exit status 1')), \
                patch.object(backend, 'populated', return_value=True):
            with self.assertRaises(guard.GuardError):
                backend.stop(SCOPE)

    def _make_monitor_fixture(self, tmp, *, extra_jobs=None, used_bytes=None, memory_high=None):
        run_dir = Path(tmp) / 'run'
        run_dir.mkdir(mode=0o700)
        registry = guard.Registry(run_dir)
        cgroup = Path(tmp) / 'cgroup'
        cgroup.mkdir()
        (cgroup / 'memory.stat').write_text('file 0\nshmem 0\nslab_reclaimable 0\n')
        limit = 4 * G
        high = memory_high if memory_high is not None else 3 * G
        jobs = {
            SCOPE: {
                **job(limit=limit),
                'elastic': True,
                'ceiling': 8 * G,
                'memory_high': high,
                'runtime': 600,
                'policy_version': 2,
                'tasks': 256,
            }
        }
        budget = limit
        if extra_jobs:
            for name, rec in extra_jobs.items():
                jobs[name] = rec
                budget += rec['limit']
        state = {'budget': budget, 'jobs': jobs, 'policy_version': 2}
        with registry.lock():
            registry.save(state)
        return registry, cgroup, used_bytes if used_bytes is not None else high

    def test_monitor_tolerates_reaped_cgroup_before_memory_pressure_read(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            registry, cgroup, used = self._make_monitor_fixture(tmp)
            # memory.pressure does NOT exist (simulating cgroup reaped right after memory.stat/memory_usage).
            backend = unittest.mock.Mock()
            backend.scope_root.side_effect = [cgroup, None]
            backend.memory_usage.return_value = used
            with patch.object(guard, 'mem_available', return_value=16 * G):
                executor.monitor(registry, backend, guard, SCOPE, [])
            saved = registry.load()['jobs'][SCOPE]
            self.assertEqual(saved['peak'], used)

    def test_monitor_surfaces_missing_memory_pressure_on_live_scope(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            registry, cgroup, used = self._make_monitor_fixture(tmp)
            backend = unittest.mock.Mock()
            # Scope stays live (non-None) when re-checked after FileNotFoundError.
            backend.scope_root.side_effect = [cgroup, cgroup]
            backend.memory_usage.return_value = used
            with patch.object(guard, 'mem_available', return_value=16 * G):
                with self.assertRaises(FileNotFoundError):
                    executor.monitor(registry, backend, guard, SCOPE, [])

    def test_monitor_tolerates_reaped_cgroup_during_growth_memory_usage_read(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            registry, cgroup, used = self._make_monitor_fixture(tmp)
            (cgroup / 'memory.pressure').write_text('some avg10=5.00 avg60=1.00 avg300=0.50 total=100\n')
            backend = unittest.mock.Mock()
            # First scope_root returns cgroup; after growth-loop memory_usage raises ENOENT, scope_root returns None.
            backend.scope_root.side_effect = [cgroup, None]
            backend.memory_usage.side_effect = [used, FileNotFoundError('cgroup reaped')]
            with patch.object(guard, 'mem_available', return_value=16 * G), \
                    patch.object(executor, 'grow') as grow_mock:
                executor.monitor(registry, backend, guard, SCOPE, [])
            grow_mock.assert_not_called()
            self.assertEqual(registry.load()['jobs'][SCOPE]['peak'], used)

    def test_monitor_tolerates_reaped_peer_scope_during_growth_memory_usage_read(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            registry, cgroup, used = self._make_monitor_fixture(
                tmp, extra_jobs={OTHER: {**job(limit=2 * G), 'policy_version': 2, 'tasks': 256}}
            )
            (cgroup / 'memory.pressure').write_text('some avg10=5.00 avg60=1.00 avg300=0.50 total=100\n')
            backend = unittest.mock.Mock()
            def scope_root_for(name):
                return cgroup if name == SCOPE else None
            backend.scope_root.side_effect = scope_root_for
            calls = {'scope': 0}
            def mem_usage_for(name):
                if name == SCOPE:
                    calls['scope'] += 1
                    return used
                raise FileNotFoundError('peer scope reaped')
            backend.memory_usage.side_effect = mem_usage_for
            with patch.object(guard, 'mem_available', return_value=16 * G), \
                    patch.object(executor, 'grow', return_value=True) as grow_mock:
                executor.monitor(registry, backend, guard, SCOPE, [])
            grow_mock.assert_called_once()
            usage_arg = grow_mock.call_args.args[7]
            self.assertEqual(usage_arg, {SCOPE: used, OTHER: 0})

    def test_monitor_skips_grow_when_unit_reaped_after_memory_usage_returns_zero(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            registry, cgroup, used = self._make_monitor_fixture(tmp)
            (cgroup / 'memory.pressure').write_text('some avg10=5.00 avg60=1.00 avg300=0.50 total=100\n')
            backend = unittest.mock.Mock()
            # Initial scope_root succeeds; by the time growth checks scope_root again, unit was reaped.
            backend.scope_root.side_effect = [cgroup, None]
            backend.memory_usage.side_effect = [used, 0]
            with patch.object(guard, 'mem_available', return_value=16 * G), \
                    patch.object(executor, 'grow') as grow_mock:
                executor.monitor(registry, backend, guard, SCOPE, [])
            grow_mock.assert_not_called()

    def test_monitor_surfaces_memory_usage_error_on_live_scope(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            registry, cgroup, used = self._make_monitor_fixture(tmp)
            (cgroup / 'memory.pressure').write_text('some avg10=5.00 avg60=1.00 avg300=0.50 total=100\n')
            backend = unittest.mock.Mock()
            backend.scope_root.return_value = cgroup
            backend.memory_usage.side_effect = [used, FileNotFoundError('unexpected live error')]
            with patch.object(guard, 'mem_available', return_value=16 * G), \
                    patch.object(executor, 'grow') as grow_mock:
                with self.assertRaises(FileNotFoundError):
                    executor.monitor(registry, backend, guard, SCOPE, [])
            grow_mock.assert_not_called()


class ProfileStoreTests(unittest.TestCase):
    def test_profiles_path_uses_xdg_state_home_without_hardcoded_home(self):
        with tempfile.TemporaryDirectory() as tmp:
            with patch.dict(os.environ, {'XDG_STATE_HOME': tmp}):
                self.assertEqual(guard.default_profiles_path(),
                                 Path(tmp) / 'omp-heavy-jobs' / 'profiles.json')

    def test_job_label_validation(self):
        self.assertEqual(guard.validate_job_label('typecheck:example-admin'), 'typecheck:example-admin')
        self.assertEqual(guard.validate_job_label('env:admin-tests'), 'env:admin-tests')
        for bad in ('', 'has space', '../escape;rm', 'a' * 129):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                guard.validate_job_label(bad)

    def test_profile_decaying_window_and_oom_floor(self):
        import resource_policy as policy
        profiles = {}
        key = guard.make_profile_key('/repo', 'typecheck:example-admin')
        # Cold spike of 9 GiB raises next reservation.
        policy.record_profile_sample(profiles, key, repo_key='/repo', label='typecheck:example-admin',
                                     peak=9 * G, exit_code=0, now=1.0)
        self.assertEqual(policy.profile_need(profiles[key], 5 * G), 9 * G)
        # Six newer ~4.5 GiB runs decay the stale 9 GiB spike out of the window.
        for i in range(policy.PROFILE_WINDOW):
            policy.record_profile_sample(profiles, key, repo_key='/repo', label='typecheck:example-admin',
                                         peak=9 * G // 2, exit_code=0, now=2.0 + i)
        # Explicit --need (5 GiB) is NEVER reduced by learned peak (4.5 GiB).
        self.assertEqual(policy.profile_need(profiles[key], 5 * G), 5 * G)
        # Smaller explicit --need (4 GiB) or omitted --need uses learned 4.5 GiB.
        self.assertEqual(policy.profile_need(profiles[key], 4 * G), 9 * G // 2)
        self.assertEqual(policy.profile_need(profiles[key], None), 9 * G // 2)
        # OOM raises floor ABOVE the killed limit (censored observation + bump); 3 substantial clean runs clear it.
        policy.record_profile_sample(profiles, key, repo_key='/repo', label='typecheck:example-admin',
                                     peak=6 * G, working_peak=5 * G, charged_peak=6 * G,
                                     exit_code=-9, limit=6 * G, oom=True, now=20.0)
        self.assertEqual(profiles[key]['oom_floor'], 7 * G)
        self.assertEqual(policy.profile_need(profiles[key], 4 * G), 7 * G)
        for i in range(3):
            policy.record_profile_sample(profiles, key, repo_key='/repo', label='typecheck:example-admin',
                                         peak=9 * G // 2, working_peak=4 * G, charged_peak=9 * G // 2,
                                         exit_code=0, effective_need=7 * G, now=21.0 + i)
        self.assertEqual(profiles[key]['oom_floor'], 0)
        self.assertEqual(policy.profile_need(profiles[key], 4 * G), 9 * G // 2)

    def test_repo_key_is_shared_across_linked_worktrees(self):
        import subprocess
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp) / 'myrepo'
            wt = Path(tmp) / 'myrepo-wt'
            repo.mkdir()
            subprocess.check_call(['git', 'init', '-q', str(repo)])
            subprocess.check_call(['git', '-C', str(repo), 'config', 'user.email', 'test@example.com'])
            subprocess.check_call(['git', '-C', str(repo), 'config', 'user.name', 'Test'])
            (repo / 'README.md').write_text('hi\n')
            subprocess.check_call(['git', '-C', str(repo), 'add', 'README.md'])
            subprocess.check_call(['git', '-C', str(repo), 'commit', '-q', '-m', 'init'])
            subprocess.check_call(['git', '-C', str(repo), 'worktree', 'add', '-q', '-b', 'feat', str(wt)])
            self.assertEqual(guard.resolve_repo_key(repo), str(repo.resolve()))
            self.assertEqual(guard.resolve_repo_key(wt), str(repo.resolve()))

    def test_profile_persists_outside_registry_and_adapts_future_reservation(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            runtime = Path(tmp) / 'run'
            state_home = Path(tmp) / 'state'
            runtime.mkdir()
            profiles_path = state_home / 'omp-heavy-jobs' / 'profiles.json'
            registry = guard.Registry(runtime, profiles_path=profiles_path)
            backend = guard.Systemd()
            marker = Path(tmp) / 'done'
            # Pre-seed a learned profile for typecheck:example-admin at 4.5 GiB peak.
            pkey = guard.make_profile_key(str(Path(tmp).resolve()), 'typecheck:example-admin')
            registry.profiles.save({'version': 1, 'profiles': {pkey: {
                'repo': str(Path(tmp).resolve()),
                'job': 'typecheck:example-admin',
                'samples': [{'peak': 9 * G // 2, 'exit': 0, 'seconds': 30.0, 'pids_peak': 40}],
                'oom_floor': 0, 'clean_streak': 1, 'updated_at': 1.0,
            }}})
            seen = {}

            def capture_scope(unit, limit, command, options, runtime=None, memory_high=None, tasks=None):
                seen['limit'] = limit
                seen['high'] = memory_high
                return ['/usr/bin/touch', str(marker)]

            args = guard.argparse.Namespace(exclusive_key=None, wait=0, memory=None, runtime=600,
                elastic=True, need=5500 * 1024 ** 2, ceiling=8 * G, job_id=None,
                job='typecheck:example-admin', gpu_key=None, tasks=256, admission_windows=1)
            with patch.object(guard, 'Registry', return_value=registry), \
                    patch.object(guard, 'Systemd', return_value=backend), \
                    patch.object(guard, 'resolve_repo_key', return_value=str(Path(tmp).resolve())), \
                    patch.object(backend, 'infrastructure'), \
                    patch.object(backend, 'configure_slice'), \
                    patch.object(backend, 'units', return_value=[]), \
                    patch.object(backend, 'populated', return_value=False), \
                    patch.object(guard, 'mem_available', return_value=20 * G), \
                    patch.object(guard, 'scope_command', side_effect=capture_scope), \
                    patch.object(executor, 'cleanup_launcher'):
                self.assertEqual(guard.execute(args, ['/usr/bin/touch', str(marker)], ''), 0)
            # Explicit --need 5500M is NEVER shrunk by smaller learned peak (4.5 GiB):
            # round_up(5500M)=5.5 GiB + 1.5 GiB buffer = 7.0 GiB.
            self.assertEqual(seen['limit'], 7 * G)
            self.assertGreater(seen['high'], 5500 * 1024 ** 2)
            # When --need is omitted (None), learned 4.5 GiB peak applies -> 5.75 GiB limit.
            args.need = None
            with patch.object(guard, 'Registry', return_value=registry), \
                    patch.object(guard, 'Systemd', return_value=backend), \
                    patch.object(guard, 'resolve_repo_key', return_value=str(Path(tmp).resolve())), \
                    patch.object(backend, 'infrastructure'), \
                    patch.object(backend, 'configure_slice'), \
                    patch.object(backend, 'units', return_value=[]), \
                    patch.object(backend, 'populated', return_value=False), \
                    patch.object(guard, 'mem_available', return_value=20 * G), \
                    patch.object(guard, 'scope_command', side_effect=capture_scope), \
                    patch.object(executor, 'cleanup_launcher'):
                self.assertEqual(guard.execute(args, ['/usr/bin/touch', str(marker)], ''), 0)
            self.assertEqual(seen['limit'], 23 * G // 4)
            # Verify profiles file is symlink-rejected when replaced with symlink.
            profiles_path.unlink()
            profiles_path.symlink_to(marker)
            with self.assertRaises(guard.GuardError):
                registry.profiles.load()


class GuardHardeningRegressionTests(unittest.TestCase):
    """Covers all 11 hardening regressions for elastic growth, OOM/PID telemetry, profiles, and cleanup."""

    def test_01_single_queued_job_at_exact_need_plus_mandatory_buffer_admits_without_spinloop(self):
        import resource_policy as policy
        # Small job: 2G + 256M = 2.25G
        req_small = policy.mandatory_reservation(2 * G)
        self.assertEqual(req_small, 2 * G + policy.STEP)
        state = {
            'budget': 0, 'jobs': {},
            'queue': [{'id': SCOPE, 'pid': 1, 'start': 1, 'goal': 'g', 'enqueued_at': 0,
                       'deadline': 100, 'required': req_small, 'keys': [], 'tasks': 256}],
        }
        # MemAvailable = HOST_FLOOR (1G) + req_small -> free_capacity == req_small exactly.
        available = G + req_small
        decision = policy.queue_choice(state, req_small, set(), 1, request=SCOPE)
        self.assertEqual(decision['selected'], SCOPE)
        budget, limit, high = policy.allocate_memory(state, available, None, {}, need=2 * G, request=SCOPE, now=1)
        self.assertEqual(limit, req_small)
        self.assertGreater(limit, high)
        self.assertEqual(budget, req_small)

        # Heavy job (>= 12G): 12G + 2G mandatory buffer = 14G
        req_heavy = policy.mandatory_reservation(12 * G)
        self.assertEqual(req_heavy, 14 * G)
        state_h = {
            'budget': 0, 'jobs': {},
            'queue': [{'id': SCOPE, 'pid': 1, 'start': 1, 'goal': 'g', 'enqueued_at': 0,
                       'deadline': 100, 'required': req_heavy, 'keys': [], 'tasks': 512}],
        }
        decision_h = policy.queue_choice(state_h, req_heavy, set(), 1, request=SCOPE)
        self.assertEqual(decision_h['selected'], SCOPE)
        _, limit_h, high_h = policy.allocate_memory(state_h, G + req_heavy, None, {}, need=12 * G, request=SCOPE, now=1)
        self.assertEqual(limit_h, 14 * G)
        self.assertEqual(high_h, 13 * G)

    def test_02_multiple_waiters_with_blocked_exclusive_key_and_fair_optional_split(self):
        import resource_policy as policy
        # Waiter B is blocked on /repo/target held by active job (or by candidate SCOPE itself).
        # Candidate SCOPE requests need=2G (mandatory=2.25G, desired=3.0G).
        # Free capacity = 3.0G -> optional_free = 768M.
        # Because waiter B is blocked on /repo/target, other_waiters == 0 -> SCOPE gets full 3.0G!
        state = {
            'budget': 4 * G,
            'jobs': {'active': {**job(limit=2 * G, keys=['/repo/target']), 'tasks': 256}},
            'queue': [
                {'id': SCOPE, 'pid': 1, 'start': 1, 'goal': 'g1', 'enqueued_at': 0,
                 'deadline': 100, 'required': 9 * G // 4, 'keys': ['/other'], 'tasks': 256},
                {'id': OTHER, 'pid': 2, 'start': 2, 'goal': 'g2', 'enqueued_at': 1,
                 'deadline': 100, 'required': 9 * G // 4, 'keys': ['/repo/target'], 'tasks': 256},
            ],
        }
        # usage={'active': 2*G} -> headroom=0, available=4*G -> free=3*G.
        _, limit_blocked, _ = policy.allocate_memory(
            state, 4 * G, None, {'active': 2 * G}, need=2 * G, request=SCOPE, candidate_keys=['/other'], now=5)
        self.assertEqual(limit_blocked, 3 * G)

        # Now if waiter B has an independent key (unblocked), ONLY optional_free (768M) is split by 2 -> 256M extra,
        # mandatory_buffer (256M) is NEVER shrunk!
        state['queue'][1]['keys'] = ['/independent']
        _, limit_shared, _ = policy.allocate_memory(
            state, 4 * G, None, {'active': 2 * G}, need=2 * G, request=SCOPE, candidate_keys=['/other'], now=5)
        self.assertEqual(limit_shared, 2 * G + policy.STEP + policy.STEP)  # 2.5 GiB (mandatory 256M + 256M optional)

        # And if waiter B shares SCOPE's own exclusive key, it also cannot run concurrently -> excluded!
        state['queue'][1]['keys'] = ['/other']
        _, limit_same_key, _ = policy.allocate_memory(
            state, 4 * G, None, {'active': 2 * G}, need=2 * G, request=SCOPE, candidate_keys=['/other'], now=5)
        self.assertEqual(limit_same_key, 3 * G)

    def test_03_charged_near_high_with_low_working_and_psi_or_events_triggers_growth_and_no_reclaim_early_return(self):
        import resource_executor as executor
        import resource_policy as policy
        with tempfile.TemporaryDirectory() as tmp:
            run_dir = Path(tmp) / 'run'
            run_dir.mkdir(mode=0o700)
            registry = guard.Registry(run_dir)
            cgroup = Path(tmp) / 'cgroup'
            cgroup.mkdir()
            # Low working memory (1 GiB), high charged memory (3.1 GiB) due to 2.1 GiB file cache,
            # near memory_high=3.25 GiB, with rising PSI full avg10=2.0 and rate == 0!
            working = 1 * G
            charged = 3100 * 1024 ** 2
            (cgroup / 'memory.current').write_text(str(charged))
            (cgroup / 'memory.peak').write_text(str(charged))
            (cgroup / 'memory.stat').write_text(f'file {charged - working}\nshmem 0\nslab_reclaimable 0\n')
            (cgroup / 'memory.events').write_text('high 2\nmax 0\noom_kill 0\n')
            (cgroup / 'memory.pressure').write_text(
                'some avg10=0.20 avg60=0.10 avg300=0.00 total=100\n'
                'full avg10=2.00 avg60=0.50 avg300=0.00 total=500\n'
            )
            state = {
                'budget': 4 * G, 'policy_version': 2,
                'jobs': {SCOPE: {
                    **job(limit=4 * G), 'elastic': True, 'ceiling': 8 * G,
                    'memory_high': 13 * G // 4, 'runtime': 600, 'policy_version': 2, 'tasks': 256,
                    'last_sample': 10.0, 'last_usage': working, 'last_charged': charged,
                }},
            }
            with registry.lock():
                registry.save(state)
            backend = unittest.mock.Mock()
            backend.scope_root.return_value = cgroup
            backend.memory_usage.return_value = working
            with patch.object(guard, 'mem_available', return_value=16 * G), \
                    patch.object(executor, 'grow', return_value=True) as grow_mock:
                interval = executor.monitor(registry, backend, guard, SCOPE, [])
            grow_mock.assert_called_once()
            self.assertEqual(interval, executor.FAST_POLL_SECONDS)
            # Grow target must be based on charged (not low working 1G), so target > 4G limit.
            target_arg = grow_mock.call_args.args[5]
            self.assertGreater(target_arg, 4 * G)

            # Verify reclaim_cache does NOT return early before updating last_sample/last_usage/last_charged.
            (cgroup / 'memory.reclaim').write_text('')
            with patch.object(guard, 'mem_available', return_value=G // 2), \
                    patch.object(executor.time, 'monotonic', return_value=100.0):
                executor.monitor(registry, backend, guard, SCOPE, [])
            saved = registry.load()['jobs'][SCOPE]
            self.assertEqual(saved['last_reclaim'], 100.0)
            self.assertEqual(saved['last_sample'], 100.0)
            self.assertEqual(saved['last_usage'], working)
            self.assertEqual(saved['last_charged'], charged)

        # Verify jitter_margin does not self-cannibalize on registered working growth (but keeps conservative floor).
        samples = []
        self.assertEqual(policy.jitter_margin(samples, 0.0, 20 * G, working_total=2 * G), 0)
        # 4 GiB drop entirely explained by +4 GiB registered working growth -> conservative STEP floor, NOT 4 GiB!
        self.assertEqual(policy.jitter_margin(samples, 2.0, 16 * G, working_total=6 * G), policy.STEP)
        # Additional 3 GiB external drop (working unchanged) -> full 3 GiB jitter!
        self.assertEqual(policy.jitter_margin(samples, 4.0, 13 * G, working_total=6 * G), 3 * G)

    def test_04_partial_elastic_grant_and_skip_redundant_parent_slice_update(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            run_dir = Path(tmp) / 'run'
            run_dir.mkdir(mode=0o700)
            registry = guard.Registry(run_dir)
            cgroup = Path(tmp) / 'cgroup'
            slice_cg = Path(tmp) / 'slice'
            cgroup.mkdir()
            slice_cg.mkdir()
            page = os.sysconf('SC_PAGE_SIZE')
            # Parent slice already has 16 GiB budget configured (sufficient for 4G -> 6G growth).
            (slice_cg / 'memory.max').write_text(str(16 * G // page * page))
            (slice_cg / 'memory.high').write_text(str(16 * G // page * page))
            (cgroup / 'memory.max').write_text(str(4 * G))
            (cgroup / 'memory.high').write_text(str(3 * G))
            (cgroup / 'memory.swap.max').write_text('0')
            (cgroup / 'pids.max').write_text('256')
            state = {
                'budget': 16 * G, 'policy_version': 2,
                'jobs': {SCOPE: {
                    **job(limit=4 * G), 'elastic': True, 'ceiling': 10 * G,
                    'memory_high': 3 * G, 'runtime': 600, 'policy_version': 2, 'tasks': 256,
                }},
            }
            with registry.lock():
                registry.save(state)

            backend = unittest.mock.Mock()
            backend.scope_root.return_value = cgroup
            backend.slice_root.return_value = slice_cg

            def apply_props(*args):
                for item in args:
                    if item.startswith('MemoryMax='):
                        (cgroup / 'memory.max').write_text(item.split('=', 1)[1])
                    elif item.startswith('MemoryHigh='):
                        (cgroup / 'memory.high').write_text(item.split('=', 1)[1])
                return ''

            backend.command.side_effect = apply_props
            # Request +4G (target=8G) when free_capacity is only 2G:
            # usage=4G (headroom=0), available=3G -> available_budget=2G -> free=2G.
            with contextlib.redirect_stdout(io.StringIO()) as output:
                grew = executor.grow(state, backend, registry, guard, SCOPE, 8 * G, 3 * G, {SCOPE: 4 * G}, 0, charged=4 * G)
            self.assertTrue(grew)
            # Partial grant: +2G (4G -> 6G) instead of refusing 4G all-or-nothing!
            self.assertEqual(state['jobs'][SCOPE]['limit'], 6 * G)
            self.assertNotIn('pending_limit', state['jobs'][SCOPE])
            # Parent slice budget was already 16G >= 6G and kernel caps matched -> skipped redundant configure_slice!
            backend.configure_slice.assert_not_called()
            expanded = json.loads(output.getvalue().strip())
            self.assertEqual(expanded['event'], 'expanded')
            self.assertEqual(expanded['previous'], 4 * G)
            self.assertEqual(expanded['memory'], 6 * G)

    def test_05_fast_oom_before_first_monitor_sample_detected_updates_oom_floor_and_resets_failed(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            runtime = Path(tmp) / 'run'
            runtime.mkdir(mode=0o700)
            profiles_path = Path(tmp) / 'state' / 'profiles.json'
            cgroup = Path(tmp) / 'cgroup'
            cgroup.mkdir()
            (cgroup / 'memory.peak').write_text(str(12 * G))
            (cgroup / 'memory.events').write_text('high 4\nmax 1\noom_kill 1\n')
            (cgroup / 'pids.peak').write_text('140')
            (cgroup / 'pids.events').write_text('max 0\n')
            registry = guard.Registry(runtime, profiles_path=profiles_path)
            backend = guard.Systemd()
            args = guard.argparse.Namespace(
                exclusive_key=None, wait=0, memory=None, runtime=600,
                elastic=False, need=10 * G, ceiling=None, job_id=None,
                job='tern.test.lib', gpu_key=None, tasks=512, admission_windows=1)

            def fake_start(_reg, _fd, st, unit, _cmd):
                # Spawn a child that kills itself immediately with SIGKILL before any monitor tick!
                pid = os.fork()
                if pid == 0:
                    os.kill(os.getpid(), guard.signal.SIGKILL)
                    os._exit(137)
                st['jobs'][unit]['launcher_pid'] = pid
                st['jobs'][unit]['launcher_start'] = guard.pid_identity(pid)
                _reg.save(st)
                return pid

            sd_failed = {
                'LoadState': 'loaded', 'ActiveState': 'failed',
                'ControlGroup': '/user.slice/omp-heavy.slice/unit',
                'Result': 'oom-kill', 'MemoryPeak': str(12 * G),
            }
            with patch.object(guard, 'Registry', return_value=registry), \
                    patch.object(guard, 'Systemd', return_value=backend), \
                    patch.object(guard, 'resolve_repo_key', return_value='/repo/tern'), \
                    patch.object(guard, 'cgroup_root', return_value=cgroup), \
                    patch.object(backend, 'infrastructure'), \
                    patch.object(backend, 'configure_slice'), \
                    patch.object(backend, 'units', return_value=[]), \
                    patch.object(backend, 'populated', return_value=False), \
                    patch.object(backend, 'info', return_value=sd_failed), \
                    patch.object(backend, 'reset_failed') as reset_mock, \
                    patch.object(guard, 'mem_available', return_value=24 * G), \
                    patch.object(guard, 'start_launcher', side_effect=fake_start), \
                    contextlib.redirect_stdout(io.StringIO()) as output:
                rc = guard.execute(args, ['/usr/bin/false'], '')
            self.assertEqual(rc, 137)
            reset_mock.assert_called_once()
            # Registry job removed and idle budget decayed back to 0.
            saved_reg = registry.load()
            self.assertEqual(saved_reg['jobs'], {})
            self.assertEqual(saved_reg['budget'], 0)
            # Terminal completed JSON emitted AFTER finalization with full OOM telemetry!
            receipts = [json.loads(line) for line in output.getvalue().splitlines()]
            comp = receipts[-1]
            self.assertEqual(comp['event'], 'completed')
            self.assertEqual(comp['job'], 'tern.test.lib')
            self.assertIs(comp['admitted'], True)
            self.assertEqual(comp['exit'], 137)
            self.assertEqual(comp['result'], 'oom-kill')
            self.assertIs(comp['oom_kill'], True)
            self.assertIs(comp['pids_exhausted'], False)
            self.assertEqual(comp['memory_peak_bytes'], 12 * G)
            self.assertEqual(comp['memory_high_events'], 4)
            self.assertEqual(comp['oom_kill_events'], 1)
            self.assertEqual(comp['pids_peak'], 140)
            self.assertEqual(comp['pids_max_events'], 0)
            self.assertIs(comp['accounting_complete'], True)
            # Profile oom_floor was raised above limit/peak (censored observation + bump)!
            pkey = guard.make_profile_key('/repo/tern', 'tern.test.lib')
            prof = registry.profiles.load()['profiles'][pkey]
            self.assertGreater(prof['oom_floor'], 12 * G)

    def test_06_failure_between_pending_limit_and_cap_apply_recovers_safely(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            run_dir = Path(tmp) / 'run'
            run_dir.mkdir(mode=0o700)
            registry = guard.Registry(run_dir)
            cgroup = Path(tmp) / 'cgroup'
            cgroup.mkdir()
            page = os.sysconf('SC_PAGE_SIZE')
            (cgroup / 'memory.max').write_text(str(4 * G))
            (cgroup / 'memory.high').write_text(str(3 * G))
            (cgroup / 'memory.swap.max').write_text('0')
            (cgroup / 'pids.max').write_text('256')
            (cgroup / 'cpu.max').write_text(f'{guard.CPU_COUNT * 100000} 100000')
            state = {
                'budget': 4 * G, 'policy_version': 2,
                'jobs': {SCOPE: {
                    **job(limit=4 * G), 'elastic': True, 'ceiling': 8 * G,
                    'memory_high': 3 * G, 'runtime': 600, 'policy_version': 2, 'tasks': 256,
                }},
            }
            with registry.lock():
                registry.save(state)
            backend = unittest.mock.Mock()
            backend.scope_root.return_value = cgroup
            backend.slice_root.return_value = None
            # Simulate failure AFTER pending_limit is saved and BEFORE cgroup memory.max is updated.
            backend.command.side_effect = guard.GuardError('systemd D-Bus timeout')
            with patch.object(guard, 'verify_caps'):
                with self.assertRaisesRegex(guard.GuardError, 'D-Bus timeout'):
                    executor.grow(state, backend, registry, guard, SCOPE, 6 * G, 16 * G, {SCOPE: 3 * G}, 0)
            # Crash safety: pending_limit remains reserved in persisted registry!
            persisted = registry.load()
            self.assertEqual(persisted['jobs'][SCOPE]['pending_limit'], 6 * G)
            self.assertEqual(persisted['budget'], 6 * G)

            # Case A: kernel still has old memory.max (4G) -> recover_growth clears pending without shrinking.
            backend.command.side_effect = None
            backend.info.return_value = {'ControlGroup': '/user.slice/omp-heavy.slice/' + SCOPE}
            with patch.object(guard, 'cgroup_root', return_value=cgroup), \
                    patch.object(guard, 'verify_caps'):
                executor.recover_growth(persisted, backend, registry, guard)
            self.assertEqual(persisted['jobs'][SCOPE]['limit'], 4 * G)
            self.assertNotIn('pending_limit', persisted['jobs'][SCOPE])

            # Case B: crash happened AFTER kernel applied 6G -> recover_growth commits 6G and applies MemoryHigh!
            persisted['jobs'][SCOPE]['pending_limit'] = 6 * G
            persisted['jobs'][SCOPE]['pending_high'] = 5 * G
            with registry.lock():
                registry.save(persisted)
            (cgroup / 'memory.max').write_text(str(6 * G // page * page))
            with patch.object(guard, 'cgroup_root', return_value=cgroup), \
                    patch.object(guard, 'verify_caps'):
                executor.recover_growth(persisted, backend, registry, guard)
            self.assertEqual(persisted['jobs'][SCOPE]['limit'], 6 * G)
            self.assertEqual(persisted['jobs'][SCOPE]['memory_high'], 5 * G)
            self.assertNotIn('pending_limit', persisted['jobs'][SCOPE])

    def test_07_three_warm_noops_after_oom_do_not_reset_oom_floor_or_shrink_dirty_peak(self):
        import resource_policy as policy
        profiles = {}
        key = guard.make_profile_key('/repo/tern', 'tern.test.lib')
        # Seed a real dirty run at 14 GiB, then an OOM at 14 GiB.
        policy.record_profile_sample(
            profiles, key, repo_key='/repo/tern', label='tern.test.lib',
            peak=14 * G, working_peak=12 * G, charged_peak=14 * G, exit_code=0, now=1.0)
        policy.record_profile_sample(
            profiles, key, repo_key='/repo/tern', label='tern.test.lib',
            peak=14 * G, working_peak=13 * G, charged_peak=14 * G,
            exit_code=-9, limit=14 * G, oom=True, effective_need=14 * G, now=2.0)
        oom_floor_after = profiles[key]['oom_floor']
        self.assertGreater(oom_floor_after, 14 * G)
        # 5 warm no-op runs (1.2 GiB each) MUST NOT clear oom_floor or evict the dirty 14 GiB peak!
        for i in range(5):
            policy.record_profile_sample(
                profiles, key, repo_key='/repo/tern', label='tern.test.lib',
                peak=1200 * 1024 ** 2, working_peak=900 * 1024 ** 2, charged_peak=1200 * 1024 ** 2,
                exit_code=0, effective_need=oom_floor_after, now=10.0 + i)
        self.assertEqual(profiles[key]['oom_floor'], oom_floor_after)
        self.assertEqual(profiles[key]['clean_streak'], 0)
        self.assertEqual(policy.profile_need(profiles[key], 12 * G), oom_floor_after)

    def test_08_job_never_shrinks_explicit_need_and_ceiling_conflict_raises_explicit_error(self):
        import resource_executor as executor
        # CLI rejects --need 12G --elastic --ceiling 13G upfront (12G + 2G mandatory = 14G > 13G).
        with patch.object(sys, 'argv', ['guarded-run', '--need', '12G', '--elastic', '--ceiling', '13G', '--', '/usr/bin/true']), \
                contextlib.redirect_stderr(io.StringIO()) as err:
            with self.assertRaises(SystemExit) as cm:
                guard.main()
        self.assertEqual(cm.exception.code, 2)
        self.assertIn('profile_conflict', err.getvalue())

        # Runtime profile conflict: learned oom_floor=16G + 2G mandatory = 18G > ceiling=16G -> GuardError (no silent shrink!).
        with tempfile.TemporaryDirectory() as tmp:
            runtime = Path(tmp) / 'run'
            runtime.mkdir(mode=0o700)
            registry = guard.Registry(runtime)
            pkey = guard.make_profile_key('/repo/tern', 'tern.test.lib')
            registry.profiles.save({'version': 1, 'profiles': {pkey: {
                'repo': '/repo/tern', 'job': 'tern.test.lib',
                'samples': [], 'oom_floor': 16 * G, 'clean_streak': 0, 'updated_at': 1.0,
            }}})
            backend = guard.Systemd()
            args = guard.argparse.Namespace(
                exclusive_key=None, wait=0, memory=None, runtime=600,
                elastic=True, need=12 * G, ceiling=16 * G, job_id=None,
                job='tern.test.lib', gpu_key=None, tasks=512, admission_windows=1)
            with patch.object(guard, 'Registry', return_value=registry), \
                    patch.object(guard, 'Systemd', return_value=backend), \
                    patch.object(guard, 'resolve_repo_key', return_value='/repo/tern'), \
                    patch.object(backend, 'infrastructure'), \
                    patch.object(backend, 'units', return_value=[]), \
                    patch.object(guard, 'mem_available', return_value=24 * G):
                with self.assertRaisesRegex(guard.GuardError, 'profile_conflict'):
                    executor.execute(args, ['/usr/bin/true'], '', guard)

    def test_09_pid_exhaustion_is_not_classified_as_oom(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            runtime = Path(tmp) / 'run'
            runtime.mkdir(mode=0o700)
            profiles_path = Path(tmp) / 'state' / 'profiles.json'
            cgroup = Path(tmp) / 'cgroup'
            cgroup.mkdir()
            (cgroup / 'memory.peak').write_text(str(3 * G))
            (cgroup / 'memory.events').write_text('high 0\nmax 0\noom_kill 0\n')
            (cgroup / 'pids.peak').write_text('256')
            (cgroup / 'pids.events').write_text('max 7\n')
            registry = guard.Registry(runtime, profiles_path=profiles_path)
            backend = guard.Systemd()
            args = guard.argparse.Namespace(
                exclusive_key=None, wait=0, memory=None, runtime=600,
                elastic=False, need=4 * G, ceiling=None, job_id=None,
                job='rust.job', gpu_key=None, tasks=256, admission_windows=1)
            sd_info = {
                'LoadState': 'loaded', 'ActiveState': 'inactive',
                'ControlGroup': '/user.slice/omp-heavy.slice/u', 'Result': 'exit-code',
            }
            with patch.object(guard, 'Registry', return_value=registry), \
                    patch.object(guard, 'Systemd', return_value=backend), \
                    patch.object(guard, 'resolve_repo_key', return_value='/repo/x'), \
                    patch.object(guard, 'cgroup_root', return_value=cgroup), \
                    patch.object(backend, 'infrastructure'), \
                    patch.object(backend, 'configure_slice'), \
                    patch.object(backend, 'units', return_value=[]), \
                    patch.object(backend, 'populated', return_value=False), \
                    patch.object(backend, 'info', return_value=sd_info), \
                    patch.object(guard, 'mem_available', return_value=16 * G), \
                    patch.object(guard, 'scope_command', return_value=['/usr/bin/false']), \
                    patch.object(executor, 'cleanup_launcher', return_value=False), \
                    contextlib.redirect_stdout(io.StringIO()) as output:
                rc = executor.execute(args, ['/usr/bin/false'], '', guard)
            self.assertEqual(rc, 1)
            comp = [json.loads(line) for line in output.getvalue().splitlines()][-1]
            self.assertEqual(comp['event'], 'completed')
            self.assertIs(comp['oom_kill'], False)
            self.assertIs(comp['pids_exhausted'], True)
            self.assertEqual(comp['pids_max_events'], 7)
            self.assertEqual(comp['result'], 'pids-exhausted')
            # Must NOT raise oom_floor for PID exhaustion!
            pkey = guard.make_profile_key('/repo/x', 'rust.job')
            self.assertEqual(registry.profiles.load()['profiles'][pkey]['oom_floor'], 0)

    def test_10_child_exit_75_after_workload_start_is_not_deferred(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            runtime = Path(tmp) / 'run'
            runtime.mkdir(mode=0o700)
            registry = guard.Registry(runtime)
            backend = guard.Systemd()
            args = guard.argparse.Namespace(
                exclusive_key=None, wait=0, memory=None, runtime=600,
                elastic=False, need=2 * G, ceiling=None, job_id=None,
                job=None, gpu_key=None, tasks=256, admission_windows=1)

            def fake_scope(unit, limit, command, options, runtime=None, memory_high=None,
                           tasks=None, started_marker=None):
                # Simulate --inside writing the started marker and then child exiting 75!
                return [sys.executable, '-c',
                        f'from pathlib import Path; Path({str(started_marker)!r}).write_text("1"); raise SystemExit(75)']

            with patch.object(guard, 'Registry', return_value=registry), \
                    patch.object(guard, 'Systemd', return_value=backend), \
                    patch.object(backend, 'infrastructure'), \
                    patch.object(backend, 'configure_slice'), \
                    patch.object(backend, 'units', return_value=[]), \
                    patch.object(backend, 'populated', return_value=False), \
                    patch.object(backend, 'info', return_value={'LoadState': 'not-found', 'ActiveState': 'inactive'}), \
                    patch.object(guard, 'mem_available', return_value=16 * G), \
                    patch.object(guard, 'scope_command', side_effect=fake_scope), \
                    patch.object(executor, 'cleanup_launcher', return_value=False), \
                    contextlib.redirect_stdout(io.StringIO()) as output:
                rc = executor.execute(args, ['/usr/bin/true'], '', guard)
            self.assertEqual(rc, 75)
            receipts = [json.loads(line) for line in output.getvalue().splitlines()]
            self.assertFalse(any(r.get('event') == 'deferred' for r in receipts))
            comp = receipts[-1]
            self.assertEqual(comp['event'], 'completed')
            self.assertIs(comp['admitted'], True)
            self.assertIs(comp['workload_started'], True)
            self.assertEqual(comp['exit'], 75)
            self.assertEqual(comp['result'], 'exit-code')

    def test_11_cleanup_error_is_never_masked_as_clean_completion(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            runtime = Path(tmp) / 'run'
            runtime.mkdir(mode=0o700)
            registry = guard.Registry(runtime)
            backend = guard.Systemd()
            args = guard.argparse.Namespace(
                exclusive_key=None, wait=0, memory=None, runtime=600,
                elastic=False, need=2 * G, ceiling=None, job_id=None,
                job=None, gpu_key=None, tasks=256, admission_windows=1)
            with patch.object(guard, 'Registry', return_value=registry), \
                    patch.object(guard, 'Systemd', return_value=backend), \
                    patch.object(backend, 'infrastructure'), \
                    patch.object(backend, 'configure_slice'), \
                    patch.object(backend, 'units', return_value=[]), \
                    patch.object(backend, 'populated', return_value=False), \
                    patch.object(backend, 'info', return_value={'LoadState': 'not-found', 'ActiveState': 'inactive'}), \
                    patch.object(guard, 'mem_available', return_value=16 * G), \
                    patch.object(guard, 'scope_command', return_value=['/usr/bin/true']), \
                    patch.object(executor, 'cleanup_launcher', side_effect=guard.GuardError('owned scope still populated')), \
                    contextlib.redirect_stdout(io.StringIO()) as output:
                with self.assertRaisesRegex(guard.GuardError, 'still populated'):
                    executor.execute(args, ['/usr/bin/true'], '', guard)
            receipts = [json.loads(line) for line in output.getvalue().splitlines()]
            completed = [r for r in receipts if r.get('event') == 'completed']
            self.assertEqual(len(completed), 1)
            self.assertEqual(completed[0]['result'], 'cleanup-error')
            self.assertEqual(completed[0]['exit'], 1)
            self.assertIn('still populated', completed[0]['cleanup_error'])

    def test_idle_budget_decays_and_stale_failed_scope_is_reset_in_reconcile(self):
        state = {'budget': 24 * G, 'jobs': {SCOPE: job(start=11)}}
        backend = unittest.mock.Mock()
        backend.units.return_value = [SCOPE]
        backend.alive.return_value = False
        backend.populated.return_value = False
        guard.reconcile(state, backend)
        backend.reset_failed.assert_called_once_with(SCOPE)
        self.assertEqual(state['jobs'], {})
        self.assertEqual(state['budget'], 0)

    def test_approved_runtime_flag_resolves_3600_vs_28800_cap(self):
        with patch.object(sys, 'argv', ['guarded-run', '--runtime', '5400', '--approved-runtime', '--', '/usr/bin/true']), \
                patch.object(guard, 'current_cgroup', return_value='/foreign'), \
                patch.object(guard, 'execute', return_value=0) as ex:
            self.assertEqual(guard.main(), 0)
        self.assertEqual(ex.call_args.args[0].runtime, 5400)
        with patch.object(sys, 'argv', ['guarded-run', '--runtime', '28801', '--approved-runtime', '--', '/usr/bin/true']), \
                contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit):
                guard.main()

    def test_12_delayed_failed_transition_after_teardown_updates_oom_and_calls_reset_failed(self):
        import resource_executor as executor
        with tempfile.TemporaryDirectory() as tmp:
            runtime = Path(tmp) / 'run'
            runtime.mkdir(mode=0o700)
            profiles_path = Path(tmp) / 'state' / 'profiles.json'
            registry = guard.Registry(runtime, profiles_path=profiles_path)
            backend = guard.Systemd()
            args = guard.argparse.Namespace(
                exclusive_key=None, wait=0, memory=None, runtime=600,
                elastic=False, need=10 * G, ceiling=None, job_id=None,
                job='tern.teardown.race', gpu_key=None, tasks=512, admission_windows=1)

            def fake_start(_reg, _fd, st, unit, _cmd):
                pid = os.fork()
                if pid == 0:
                    os.kill(os.getpid(), guard.signal.SIGKILL)
                    os._exit(137)
                st['jobs'][unit]['launcher_pid'] = pid
                st['jobs'][unit]['launcher_start'] = guard.pid_identity(pid)
                _reg.save(st)
                return pid

            # Pre-cleanup: transiently ActiveState=deactivating, Result=success.
            # Post-cleanup: finalized to ActiveState=failed, Result=oom-kill, MemoryPeak=13 GiB.
            info_seq = [
                {'LoadState': 'loaded', 'ActiveState': 'deactivating', 'ControlGroup': '', 'Result': 'success'},
                {'LoadState': 'loaded', 'ActiveState': 'failed', 'ControlGroup': '',
                 'Result': 'oom-kill', 'MemoryPeak': str(13 * G)},
            ]
            with patch.object(guard, 'Registry', return_value=registry), \
                    patch.object(guard, 'Systemd', return_value=backend), \
                    patch.object(guard, 'resolve_repo_key', return_value='/repo/tern'), \
                    patch.object(backend, 'infrastructure'), \
                    patch.object(backend, 'configure_slice'), \
                    patch.object(backend, 'units', return_value=[]), \
                    patch.object(backend, 'populated', return_value=False), \
                    patch.object(backend, 'info', side_effect=info_seq), \
                    patch.object(backend, 'reset_failed') as reset_mock, \
                    patch.object(guard, 'mem_available', return_value=24 * G), \
                    patch.object(guard, 'start_launcher', side_effect=fake_start), \
                    contextlib.redirect_stdout(io.StringIO()) as output:
                rc = executor.execute(args, ['/usr/bin/false'], '', guard)
            self.assertEqual(rc, 137)
            reset_mock.assert_called_once()
            comp = [json.loads(line) for line in output.getvalue().splitlines()][-1]
            self.assertEqual(comp['event'], 'completed')
            self.assertEqual(comp['result'], 'oom-kill')
            self.assertIs(comp['oom_kill'], True)
            self.assertEqual(comp['memory_peak_bytes'], 13 * G)
            pkey = guard.make_profile_key('/repo/tern', 'tern.teardown.race')
            self.assertGreater(registry.profiles.load()['profiles'][pkey]['oom_floor'], 13 * G)

    def test_13_scope_death_mid_growth_does_not_mask_oom_and_dead_sibling_pending_does_not_crash_monitor(self):
        import resource_executor as executor
        # Part A: Scope OOM-dies mid-growth (set-property fails and scope_root becomes None) ->
        # grow() returns False cleanly (retaining pending_limit for teardown) instead of crashing waitpid!
        with tempfile.TemporaryDirectory() as tmp:
            run_dir = Path(tmp) / 'run'
            run_dir.mkdir(mode=0o700)
            registry = guard.Registry(run_dir)
            state = {
                'budget': 4 * G, 'policy_version': 2,
                'jobs': {SCOPE: {
                    **job(limit=4 * G), 'elastic': True, 'ceiling': 8 * G,
                    'memory_high': 3 * G, 'runtime': 600, 'policy_version': 2, 'tasks': 256,
                }},
            }
            with registry.lock():
                registry.save(state)
            backend = unittest.mock.Mock()
            backend.slice_root.return_value = None
            backend.command.side_effect = guard.GuardError('unit already stopped/oom-killed')
            backend.scope_root.return_value = None
            with patch.object(guard, 'verify_caps'):
                grew = executor.grow(state, backend, registry, guard, SCOPE, 6 * G, 16 * G, {SCOPE: 3 * G}, 0)
            self.assertFalse(grew)
            # pending_limit stays reserved until teardown/reconcile reaps the dead job.
            self.assertEqual(registry.load()['jobs'][SCOPE]['pending_limit'], 6 * G)

            # Also verify readback disappearance returns False cleanly instead of raising GuardError.
            backend.command.side_effect = None
            state2 = {
                'budget': 4 * G, 'policy_version': 2,
                'jobs': {SCOPE: {
                    **job(limit=4 * G), 'elastic': True, 'ceiling': 8 * G,
                    'memory_high': 3 * G, 'runtime': 600, 'policy_version': 2, 'tasks': 256,
                }},
            }
            with registry.lock():
                registry.save(state2)
            with patch.object(guard, 'verify_caps'):
                grew2 = executor.grow(state2, backend, registry, guard, SCOPE, 6 * G, 16 * G, {SCOPE: 3 * G}, 0)
            self.assertFalse(grew2)

        # Part B: Dead sibling Job B with pending_limit (scope_root -> None) MUST NOT crash healthy Job A's monitor()!
        with tempfile.TemporaryDirectory() as tmp:
            run_dir = Path(tmp) / 'run'
            run_dir.mkdir(mode=0o700)
            registry = guard.Registry(run_dir)
            cg_a = Path(tmp) / 'cg_a'
            cg_a.mkdir()
            (cg_a / 'memory.current').write_text(str(2 * G))
            (cg_a / 'memory.stat').write_text('file 0\nshmem 0\nslab_reclaimable 0\n')
            (cg_a / 'memory.pressure').write_text('some avg10=0.00 avg60=0.00 avg300=0.00 total=0\n')
            state = {
                'budget': 12 * G, 'policy_version': 2,
                'jobs': {
                    SCOPE: {
                        **job(limit=4 * G), 'elastic': True, 'ceiling': 8 * G,
                        'memory_high': 3 * G, 'runtime': 600, 'policy_version': 2, 'tasks': 256,
                    },
                    OTHER: {
                        **job(limit=4 * G), 'elastic': True, 'ceiling': 8 * G,
                        'memory_high': 3 * G, 'pending_limit': 6 * G, 'pending_high': 5 * G,
                        'runtime': 600, 'policy_version': 2, 'tasks': 256,
                    },
                },
            }
            with registry.lock():
                registry.save(state)
            backend = unittest.mock.Mock()
            backend.scope_root.side_effect = lambda u: cg_a if u == SCOPE else None
            backend.memory_usage.side_effect = lambda u: 2 * G if u == SCOPE else 0
            with patch.object(guard, 'mem_available', return_value=16 * G):
                interval = executor.monitor(registry, backend, guard, SCOPE, [])
            self.assertEqual(interval, executor.FAST_POLL_SECONDS)
            saved = registry.load()
            self.assertEqual(saved['jobs'][SCOPE]['peak'], 2 * G)
            # Dead sibling OTHER keeps its pending_limit untouched until reconcile()/finally: reaps it.
            self.assertEqual(saved['jobs'][OTHER]['pending_limit'], 6 * G)


class NativeGuardRuntimeTests(unittest.TestCase):
    def test_actual_scope_caps_match_the_durable_profile(self):
        import json
        import time
        unit = guard.assert_guarded()
        registry = guard.Registry()
        with registry.lock():
            record = registry.load()['jobs'][unit]
        root = guard.cgroup_root(guard.current_cgroup())
        tasks = int((root / 'pids.max').read_text())
        self.assertEqual(tasks, record['tasks'])
        self.assertLessEqual(tasks, guard.PARENT_PIDS)
        self.assertEqual((root.parent / 'pids.max').read_text().strip(), str(guard.PARENT_PIDS))
        print(json.dumps({'event': 'native-profile-verified', 'unit': unit, 'tasks': tasks,
                          'parent_tasks': guard.PARENT_PIDS}), flush=True)
        # Keep the native fixture alive for one controller sample.
        time.sleep(.6)


if __name__ == '__main__':
    unittest.main(verbosity=2)
