"""Owned launch lifecycle: one registry, queued admission and pre-OOM growth."""
import errno
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import random
import select
import signal
import stat
import subprocess
import sys
import time
import uuid

from resource_policy import (GIB, STEP, MAX_JOBS, DEFAULT_TASKS, admit_tasks, GuardError, Busy, allocate_memory,
    admission, free_capacity, enqueue, queue_choice, estimate_wait, pressure_action,
    jitter_margin, round_up, explicit_memory_high, mandatory_buffer, mandatory_reservation,
    profile_need, record_profile_sample)


QUEUED_HEARTBEAT_SECONDS = 15.0
FAST_POLL_SECONDS = 0.15
SLOW_POLL_SECONDS = 0.5
NEAR_HIGH_MARGIN = 2 * GIB
_QUEUED_OMITTED_KEYS = frozenset(('active_jobs', 'host_floor_bytes', 'jitter_bytes', 'accounting_monotonic_seconds'))


def _parse_pressure(lines):
    some, full = {}, {}
    for line in lines:
        parts = line.split()
        if not parts:
            continue
        kv = dict(item.split('=', 1) for item in parts[1:] if '=' in item)
        if parts[0] == 'some':
            some = kv
        elif parts[0] == 'full':
            full = kv
    return some, full


def _parse_sd_uint(value):
    if not isinstance(value, str) or not value.isdigit():
        return None
    num = int(value)
    return num if 0 <= num < (1 << 63) else None


def _read_cgroup_telemetry(root, observed):
    """Best-effort read of cgroup memory/pid counters into observed dict."""
    if root is None:
        return
    try:
        current_path = root / 'memory.current'
        stat_path = root / 'memory.stat'
        if current_path.exists():
            charged = int(current_path.read_text().strip())
            prev_mp = observed.get('memory_peak_bytes')
            observed['memory_peak_bytes'] = charged if prev_mp is None else max(prev_mp, charged)
            if stat_path.exists():
                stats = dict(line.split() for line in stat_path.read_text().splitlines())
                reclaimable = (max(0, int(stats['file']) - int(stats['shmem']))
                               + int(stats['slab_reclaimable']))
                working = max(0, charged - reclaimable)
                prev_wp = observed.get('working_peak_bytes')
                observed['working_peak_bytes'] = working if prev_wp is None else max(prev_wp, working)
        peak_path = root / 'memory.peak'
        if peak_path.exists():
            peak = int(peak_path.read_text().strip())
            prev_mp = observed.get('memory_peak_bytes')
            observed['memory_peak_bytes'] = peak if prev_mp is None else max(prev_mp, peak)
        events_path = root / 'memory.events'
        if events_path.exists():
            ev = dict(line.split() for line in events_path.read_text().splitlines())
            for key, obs_key in (('high', 'memory_high_events'), ('oom_kill', 'oom_kill_events')):
                if key in ev:
                    val = int(ev[key])
                    prev = observed.get(obs_key)
                    observed[obs_key] = val if prev is None else max(prev, val)
        pids_peak_path = root / 'pids.peak'
        if pids_peak_path.exists():
            pp = int(pids_peak_path.read_text().strip())
            prev_pp = observed.get('pids_peak')
            observed['pids_peak'] = pp if prev_pp is None else max(prev_pp, pp)
        pids_events_path = root / 'pids.events'
        if pids_events_path.exists():
            pev = dict(line.split() for line in pids_events_path.read_text().splitlines())
            if 'max' in pev:
                pm = int(pev['max'])
                prev_pm = observed.get('pids_max_events')
                observed['pids_max_events'] = pm if prev_pm is None else max(prev_pm, pm)
    except (OSError, ValueError, KeyError):
        pass


def _merge_systemd_info(sd_info, observed):
    """Merge systemd Result/MemoryPeak into observed without downgrading non-success Result."""
    if not isinstance(sd_info, dict):
        return
    load_state = sd_info.get('LoadState', '')
    if load_state and load_state != 'not-found':
        res = sd_info.get('Result', '')
        if res:
            prev_res = observed.get('sd_result')
            if res != 'success' or prev_res in (None, ''):
                observed['sd_result'] = res
        sd_peak = _parse_sd_uint(sd_info.get('MemoryPeak'))
        if sd_peak is not None:
            prev_mp = observed.get('memory_peak_bytes')
            observed['memory_peak_bytes'] = sd_peak if prev_mp is None else max(prev_mp, sd_peak)


def _capture_terminal_telemetry(backend, base, unit, observed):
    """Capture systemd Result/MemoryPeak and final cgroup counters BEFORE reset-failed."""
    cached_root = None
    cache = getattr(backend, '_root_cache', None)
    if isinstance(cache, dict):
        cached_root = cache.get(unit)
    sd_info = None
    try:
        sd_info = backend.info(unit)
    except Exception:
        sd_info = None
    root = None
    if isinstance(sd_info, dict):
        _merge_systemd_info(sd_info, observed)
        cg = sd_info.get('ControlGroup', '')
        if cg:
            try:
                root = base.cgroup_root(cg)
            except Exception:
                root = None
    if root is None:
        root = cached_root
    _read_cgroup_telemetry(root, observed)


def _merge_record_telemetry(record, observed):
    if not isinstance(record, dict):
        return
    if 'peak' in record and record['peak'] > 0:
        prev = observed.get('working_peak_bytes')
        observed['working_peak_bytes'] = record['peak'] if prev is None else max(prev, record['peak'])
    if 'scope_peak' in record and record['scope_peak'] > 0:
        prev = observed.get('memory_peak_bytes')
        observed['memory_peak_bytes'] = record['scope_peak'] if prev is None else max(prev, record['scope_peak'])
    for rec_key, obs_key in (
        ('memory_high_events', 'memory_high_events'),
        ('oom_events', 'oom_kill_events'),
        ('pids_peak', 'pids_peak'),
        ('pids_events', 'pids_max_events'),
    ):
        if rec_key in record:
            prev = observed.get(obs_key)
            observed[obs_key] = record[rec_key] if prev is None else max(prev, record[rec_key])


def _classify_completion(observed, exit_status, *, timed_out=False, cleanup_error=None):
    sd_result = observed.get('sd_result')
    oom_events = observed.get('oom_kill_events')
    pids_events = observed.get('pids_max_events')
    mem_peak = observed.get('memory_peak_bytes')

    if sd_result == 'oom-kill' or (oom_events is not None and oom_events > 0):
        oom_kill = True
    elif (oom_events is not None and oom_events == 0) or (sd_result is not None and sd_result != 'oom-kill'):
        oom_kill = False
    elif exit_status == 0:
        oom_kill = False
    else:
        oom_kill = None

    pids_exhausted = None if pids_events is None else bool(pids_events > 0)

    mem_accounted = (mem_peak is not None) and (oom_events is not None or sd_result is not None)
    pids_accounted = pids_events is not None
    accounting_complete = bool(mem_accounted and pids_accounted)

    if cleanup_error is not None:
        result = 'cleanup-error'
    elif oom_kill is True:
        result = 'oom-kill'
    elif sd_result == 'timeout' or timed_out:
        result = 'timeout'
    elif pids_exhausted is True and not oom_kill and exit_status != 0:
        result = 'pids-exhausted'
    elif sd_result and sd_result != 'success':
        result = sd_result
    elif exit_status == 0:
        result = 'success'
    elif exit_status is not None and exit_status < 0:
        result = 'signal'
    elif exit_status is not None and exit_status > 0:
        result = 'exit-code'
    else:
        result = 'unknown'

    return result, oom_kill, pids_exhausted, accounting_complete


def _compact_queued_details(details):
    compact = {key: value for key, value in details.items() if key not in _QUEUED_OMITTED_KEYS}
    if 'active_jobs' in details:
        compact['active_job_count'] = len(details['active_jobs'])
    return compact


def admission_receipt(event, unit, reason, details, **fields):
    print(json.dumps(dict(event=event, job_id=unit, reason=reason,
                          timestamp_utc=datetime.now(timezone.utc).isoformat(),
                          monotonic_seconds=time.monotonic(),
                          boot_id=Path('/proc/sys/kernel/random/boot_id').read_text().strip(),
                          **details, **fields)), flush=True)


def reconcile_queue(state, backend, now):
    state['queue'] = [e for e in state.get('queue', [])
                      if e['deadline'] > now and backend.alive(e['pid'], e['start'])]


def recover_growth(state, backend, registry, base):
    """A published increase remains reserved until actual caps prove its state."""
    for unit, job in state['jobs'].items():
        if 'pending_limit' not in job:
            continue
        if hasattr(backend, 'invalidate_root'):
            backend.invalidate_root(unit)
        root = backend.scope_root(unit)
        if root is None:
            # Dead/reaped sibling scope: leave its reservation for reconcile()/finally:.
            continue
        backend.configure_slice(state['budget'])
        base.verify_caps(backend, base.SLICE, state['budget'], False, policy_version=2)
        try:
            actual = int((root / 'memory.max').read_text())
        except FileNotFoundError:
            if hasattr(backend, 'invalidate_root'):
                backend.invalidate_root(unit)
            if backend.scope_root(unit) is None:
                continue
            raise
        if actual not in (job['limit'], job['pending_limit']):
            raise GuardError('unknown memory growth state: ' + unit)
        if actual == job['pending_limit']:
            job['limit'] = actual
            high = job['pending_high']
            backend.command('set-property', '--runtime', unit, f'MemoryHigh={high}')
            job['memory_high'] = high
            base.verify_caps(backend, unit, actual, True, runtime=job['runtime'],
                             memory_high=high, policy_version=2, tasks=job.get('tasks', DEFAULT_TASKS))
        job.pop('pending_limit')
        job.pop('pending_high')
        registry.save(state)


def grow(state, backend, registry, base, unit, target, available, usage, jitter=0, *, charged=None):
    job = state['jobs'][unit]
    if not job.get('elastic') or target <= job['limit']:
        return False
    ceiling_aligned = job['ceiling'] // STEP * STEP
    desired_delta = min(round_up(target), ceiling_aligned) - job['limit']
    if desired_delta <= 0:
        return False
    free = free_capacity(state, available, usage, jitter)
    grant = min(desired_delta, ceiling_aligned - job['limit'], free) // STEP * STEP
    if grant < STEP:
        return False
    target = job['limit'] + grant
    old_limit = job['limit']
    ref_mem = max(usage[unit], charged if charged is not None else usage[unit])
    margin = min(GIB, max(STEP, (target - ref_mem) // 2))
    high_cap = target - STEP if target > STEP else target
    high = min(high_cap, max(job['memory_high'], target - margin))
    job['pending_limit'], job['pending_high'] = target, min(high, target)
    needed_budget = sum(max(j['limit'], j.get('pending_limit', 0)) for j in state['jobs'].values())
    parent_needs_update = needed_budget > state['budget']
    if parent_needs_update:
        state['budget'] = needed_budget
    registry.save(state)
    # Any failure retains pending_limit. Never blindly shrink a process that
    # could already have consumed its increase.
    page = os.sysconf('SC_PAGE_SIZE')
    expected_slice = state['budget'] // page * page
    slice_ok = False
    if not parent_needs_update and hasattr(backend, 'slice_root'):
        sroot = backend.slice_root()
        if sroot is not None:
            try:
                slice_ok = (
                    int((sroot / 'memory.max').read_text().strip()) == expected_slice
                    and int((sroot / 'memory.high').read_text().strip()) == expected_slice
                )
            except (OSError, ValueError):
                slice_ok = False
    if not slice_ok:
        backend.configure_slice(state['budget'])
        base.verify_caps(backend, base.SLICE, state['budget'], False, policy_version=2)
    try:
        backend.command('set-property', '--runtime', unit,
                        f'MemoryMax={target}', f'MemoryHigh={job["pending_high"]}')
    except GuardError:
        if hasattr(backend, 'invalidate_root'):
            backend.invalidate_root(unit)
        if backend.scope_root(unit) is None:
            # Scope died (e.g. OOM-killed) mid-growth; retain pending_limit for teardown
            # and let the waitpid loop harvest the real exit status.
            return False
        raise
    root = backend.scope_root(unit)
    if root is None:
        return False
    try:
        if int((root / 'memory.max').read_text().strip()) != target // page * page:
            raise GuardError('growth MemoryMax readback failed')
        if int((root / 'memory.high').read_text().strip()) != job['pending_high'] // page * page:
            raise GuardError('growth MemoryHigh readback failed')
        if (root / 'memory.swap.max').exists() and (root / 'memory.swap.max').read_text().strip() != '0':
            raise GuardError('growth MemorySwapMax verification failed')
        if (root / 'pids.max').exists() and (root / 'pids.max').read_text().strip() != str(job.get('tasks', DEFAULT_TASKS)):
            raise GuardError('growth TasksMax verification failed')
    except FileNotFoundError:
        if hasattr(backend, 'invalidate_root'):
            backend.invalidate_root(unit)
        if backend.scope_root(unit) is None:
            return False
        raise
    job['limit'], job['memory_high'] = target, job.pop('pending_high')
    job.pop('pending_limit')
    registry.save(state)
    print(json.dumps(dict(event='expanded', job_id=unit, previous=old_limit, memory=target)), flush=True)
    return True


def monitor(registry, backend, base, unit, samples, *, observed=None):
    now = time.monotonic()
    with registry.lock():
        state = registry.load()
        recover_growth(state, backend, registry, base)
        job = state['jobs'][unit]
        root = backend.scope_root(unit)
        if root is None:
            return SLOW_POLL_SECONDS
        high_events_inc = False
        max_events_inc = False
        try:
            stats = dict(line.split() for line in (root / 'memory.stat').read_text().splitlines())
            used = backend.memory_usage(unit)
            current_path = root / 'memory.current'
            charged = int(current_path.read_text().strip()) if current_path.exists() else used
            scope_peak = max(job.get('scope_peak', 0), charged)
            if (root / 'memory.peak').exists():
                scope_peak = max(scope_peak, int((root / 'memory.peak').read_text().strip()))
            job['scope_peak'] = scope_peak
            if observed is not None:
                prev_wp = observed.get('working_peak_bytes')
                observed['working_peak_bytes'] = used if prev_wp is None else max(prev_wp, used)
                prev_mp = observed.get('memory_peak_bytes')
                observed['memory_peak_bytes'] = scope_peak if prev_mp is None else max(prev_mp, scope_peak)
            if (root / 'memory.events').exists():
                mem_events = dict(line.split() for line in (root / 'memory.events').read_text().splitlines())
                prev_high = job.get('memory_high_events', 0)
                prev_max = job.get('memory_max_events', 0)
                high_ev = int(mem_events.get('high', 0))
                max_ev = int(mem_events.get('max', 0))
                oom_ev = int(mem_events.get('oom_kill', 0))
                high_events_inc = high_ev > prev_high
                max_events_inc = max_ev > prev_max
                job['memory_high_events'] = max(prev_high, high_ev)
                job['memory_max_events'] = max(prev_max, max_ev)
                job['oom_events'] = max(job.get('oom_events', 0), oom_ev)
                if observed is not None:
                    prev_ohe = observed.get('memory_high_events')
                    observed['memory_high_events'] = high_ev if prev_ohe is None else max(prev_ohe, high_ev)
                    prev_ooe = observed.get('oom_kill_events')
                    observed['oom_kill_events'] = oom_ev if prev_ooe is None else max(prev_ooe, oom_ev)
            if (root / 'pids.peak').exists():
                pp = int((root / 'pids.peak').read_text().strip())
                job['pids_peak'] = max(job.get('pids_peak', 0), pp)
                if observed is not None:
                    prev_pp = observed.get('pids_peak')
                    observed['pids_peak'] = pp if prev_pp is None else max(prev_pp, pp)
            if (root / 'pids.events').exists():
                events = dict(line.split() for line in (root / 'pids.events').read_text().splitlines())
                pe = int(events.get('max', 0))
                job['pids_events'] = max(job.get('pids_events', 0), pe)
                if observed is not None:
                    prev_pe = observed.get('pids_max_events')
                    observed['pids_max_events'] = pe if prev_pe is None else max(prev_pe, pe)
        except FileNotFoundError:
            if hasattr(backend, 'invalidate_root'):
                backend.invalidate_root(unit)
            if backend.scope_root(unit) is None:
                return SLOW_POLL_SECONDS
            raise
        available = base.mem_available()
        working_total = used + sum(
            j.get('last_usage', 0) for name, j in state['jobs'].items() if name != unit
        )
        jitter = jitter_margin(samples, now, available, working_total=working_total)
        cache = max(0, int(stats['file']) - int(stats['shmem']))
        job['peak'] = max(job.get('peak', 0), used)
        age = now - job.get('last_reclaim', -1e9)
        action, amount = pressure_action(available, cache, age)
        if action == 'reclaim_cache':
            job['last_reclaim'] = now
            registry.save(state)
            try:
                # Owned file-cache only; swappiness=0 prevents swapping anonymous
                # application state. EAGAIN/unsupported reclaim is not retried.
                (root / 'memory.reclaim').write_text(f'{amount} swappiness=0')
            except OSError as exc:
                if exc.errno not in (errno.EAGAIN, errno.EINVAL, errno.EACCES, errno.ENOENT, errno.EPERM):
                    raise
            # Continue without early return so last_sample/last_usage/last_charged and
            # elastic checks still run on this tick.
        dt = max(.1, now - job.get('last_sample', now))
        rate_working = max(0, used - job.get('last_usage', used)) / dt
        rate_charged = max(0, charged - job.get('last_charged', charged)) / dt
        rate = max(rate_working, rate_charged)
        job['last_sample'], job['last_usage'], job['last_charged'] = now, used, charged
        near_high = charged >= job['memory_high'] - NEAR_HIGH_MARGIN
        next_poll = FAST_POLL_SECONDS if (near_high or high_events_inc or max_events_inc) else SLOW_POLL_SECONDS
        if available >= GIB + jitter and job.get('elastic'):
            try:
                pressure_lines = (root / 'memory.pressure').read_text().splitlines()
            except FileNotFoundError:
                if hasattr(backend, 'invalidate_root'):
                    backend.invalidate_root(unit)
                if backend.scope_root(unit) is None:
                    registry.save(state)
                    return SLOW_POLL_SECONDS
                raise
            some_psi, full_psi = _parse_pressure(pressure_lines)
            psi_spike = float(some_psi.get('avg10', 0)) > 1.0 or float(full_psi.get('avg10', 0)) > 0.5
            if psi_spike:
                next_poll = FAST_POLL_SECONDS
            headroom_trigger = min(GIB // 2, max(STEP, (job['limit'] - job['memory_high']) // 2))
            charged_near = charged >= job['memory_high'] - headroom_trigger
            working_near = used >= job['memory_high'] - STEP
            # Trigger elastic growth on charged (kernel enforces MemoryHigh/MemoryMax on
            # memory.current), memory.events high/max increments, or PSI spikes even if rate == 0.
            if charged_near or working_near or high_events_inc or max_events_inc or psi_spike:
                base_mem = max(charged, used)
                target = round_up(base_mem + max(STEP, int(rate * 3), base_mem * 3 // 10))
                if high_events_inc or max_events_inc or psi_spike:
                    target = max(target, job['limit'] + STEP)
                usage = {}
                for name in state['jobs']:
                    try:
                        usage[name] = backend.memory_usage(name)
                    except FileNotFoundError:
                        if hasattr(backend, 'invalidate_root'):
                            backend.invalidate_root(name)
                        if backend.scope_root(name) is None:
                            if name == unit:
                                registry.save(state)
                                return SLOW_POLL_SECONDS
                            usage[name] = 0
                            continue
                        raise
                if backend.scope_root(unit) is None:
                    registry.save(state)
                    return SLOW_POLL_SECONDS
                if grow(state, backend, registry, base, unit, target, available, usage, jitter, charged=charged):
                    return FAST_POLL_SECONDS
        registry.save(state)
        return next_poll


def cleanup_launcher(backend, base, unit, launcher, launcher_start):
    stopped = False
    if backend.populated(unit):
        backend.stop(unit)
        stopped = True
    deadline = time.monotonic() + 5
    signalled = False
    while launcher:
        finished, _status = os.waitpid(launcher, os.WNOHANG)
        if finished:
            break
        if not signalled and backend.alive(launcher, launcher_start):
            os.kill(launcher, signal.SIGTERM)
            signalled = True
        if time.monotonic() >= deadline:
            if backend.alive(launcher, launcher_start):
                os.kill(launcher, signal.SIGKILL)
            raise GuardError('launcher cleanup deadline; reservation retained: ' + unit)
        time.sleep(.05)
    while backend.populated(unit):
        if time.monotonic() >= deadline:
            raise GuardError('owned scope still populated; reservation retained: ' + unit)
        time.sleep(.05)
    return stopped


def _open_pidfd(pid):
    if hasattr(os, 'pidfd_open') and isinstance(pid, int) and pid > 0:
        try:
            return os.pidfd_open(pid, 0)
        except OSError:
            return None
    return None


def _wait_launcher_step(pfd, timeout_s):
    """Wait up to timeout_s for launcher exit via pidfd (instant wake-up on Linux)."""
    if pfd is not None:
        try:
            poller = select.poll()
            poller.register(pfd, select.POLLIN)
            poller.poll(max(1, int(timeout_s * 1000)))
            return
        except OSError:
            pass
    time.sleep(timeout_s)


def _is_scope_live_fast(backend, unit):
    cache = getattr(backend, '_root_cache', None)
    if isinstance(cache, dict):
        cached = cache.get(unit)
        if cached is not None and (cached / 'memory.current').exists():
            return True
    return backend.populated(unit)


def execute(args, command, options, base):
    registry, backend = base.Registry(), base.Systemd()
    cwd = str(Path.cwd().resolve())
    start = time.monotonic()
    windows = getattr(args, 'admission_windows', 1)
    deadline = start + args.wait * windows
    key = str(Path(args.exclusive_key).resolve(strict=True)) if args.exclusive_key else None
    keys = ([key] if key else []) + (['/gpu/host'] if args.gpu_key else [])
    identifier = args.job_id or uuid.uuid4().hex
    if not all(c in '0123456789abcdef' for c in identifier) or len(identifier) != 32:
        raise GuardError('job-id must be 32 lowercase hexadecimal characters')
    unit = 'omp-heavy-job-' + identifier + '.scope'
    started_marker = registry.directory / f'{unit}.started'
    started_marker.unlink(missing_ok=True)
    digest = hashlib.sha256((cwd + '\0' + json.dumps(command)).encode()).hexdigest()
    job_label = getattr(args, 'job', None)
    repo_key = base.resolve_repo_key(cwd) if job_label else None
    profile_key = base.make_profile_key(repo_key, job_label) if job_label else None
    goal = str(os.getppid())
    signal.signal(signal.SIGTERM, base.interrupt)
    launcher, launcher_start, reserved, exit_status = None, 0, False, None
    samples, last_print, last_print_at = [], None, -float('inf')
    tasks = args.tasks or DEFAULT_TASKS
    # Verify static systemd/cgroup prerequisites once outside the admission flock.
    backend.infrastructure()
    admitted_at = None
    uses_inside = False
    timed_out = False
    observed = {}
    effective_need_admitted = 0
    try:
        while True:
            now = time.monotonic()
            accounting = {}
            try:
                with registry.lock() as lock_fd:
                    launch_t0 = time.monotonic()
                    state = registry.load()
                    base.reconcile(state, backend)
                    reconcile_queue(state, backend, now)
                    if unit in state['jobs']:
                        raise GuardError('job-id already running; do not submit duplicate work')
                    if any(j.get('policy_version', 1) != 2 for j in state['jobs'].values()):
                        raise Busy('cutover: waiting for legacy scopes to drain without changing their caps',
                                   reason_code='cutover')
                    if any('tasks' not in job for job in state['jobs'].values()):
                        raise Busy('cutover: waiting for pre-PID-accounting controllers to drain',
                                   reason_code='cutover')
                    recover_growth(state, backend, registry, base)
                    available = base.mem_available()
                    usage = {name: backend.memory_usage(name) for name in state['jobs']}
                    jitter = jitter_margin(samples, now, available, working_total=sum(usage.values()))
                    explicit_need = args.need
                    need = explicit_need
                    history = state.get('history', {}).get(digest, [])
                    profile = None
                    if profile_key:
                        profile = registry.profiles.load()['profiles'].get(profile_key)
                    if args.memory is None:
                        if profile is not None:
                            need = profile_need(profile, explicit_need, fallback=base.DEFAULT_MEMORY)
                        elif history:
                            hist_peaks = [
                                max(h.get('charged_peak', 0), h.get('working_peak', 0), h.get('peak', 0))
                                for h in history if h.get('exit') == 0
                            ]
                            need = max(explicit_need or base.DEFAULT_MEMORY, max(hist_peaks, default=0))
                        else:
                            need = explicit_need or base.DEFAULT_MEMORY
                    effective_need_admitted = args.memory if args.memory is not None else need
                    required = args.memory if args.memory is not None else mandatory_reservation(need)
                    if args.elastic and args.memory is None and args.ceiling:
                        aligned_ceiling = args.ceiling // STEP * STEP
                        if required > aligned_ceiling:
                            raise GuardError(
                                f'profile_conflict: effective need ({round_up(need)}) + '
                                f'mandatory buffer ({mandatory_buffer(need)}) = {required} '
                                f'exceeds elastic ceiling ({args.ceiling})')
                    physical = int(next(line.split()[1] for line in Path('/proc/meminfo').read_text().splitlines()
                                        if line.startswith('MemTotal:'))) * 1024
                    if required > physical - GIB:
                        raise GuardError('impossible_memory_request: exceeds physical safe capacity')
                    enqueue(state, dict(id=unit, pid=os.getpid(), start=base.pid_identity(os.getpid()),
                            goal=goal, enqueued_at=start, deadline=max(deadline, now + 10),
                            required=required, keys=keys, tasks=tasks))
                    state['policy_version'] = 2
                    registry.save(state)
                    free = free_capacity(state, available, usage, jitter)
                    accounting = dict(available_bytes=available, host_floor_bytes=GIB,
                        jitter_bytes=jitter, unused_promises_bytes=base.reservation_headroom(state, usage),
                        free_capacity_bytes=free, required_bytes=required,
                        accounting_monotonic_seconds=now, queue_length=len(state['queue']),
                        active_jobs=[dict(job_id=name, memory_bytes=job['limit'],
                            working_bytes=usage[name],
                            unused_promise_bytes=max(0, max(job['limit'], job.get('pending_limit', 0)) - usage[name]))
                            for name, job in state['jobs'].items()])
                    occupied = {k for j in state['jobs'].values() for k in j['keys']}
                    decision = queue_choice(state, free, occupied, now, request=unit)
                    if decision['selected'] != unit:
                        eta = estimate_wait(state, unit, free, now)
                        detail = {key: value for key, value in decision.items() if key != 'selected'}
                        detail['eta_seconds'] = eta
                        raise Busy(f'{detail["reason_code"]}: required={required}; free={free}; '
                                   f'blocker={detail.get("blocking_job_id")}', **detail)
                    admit_tasks(state, tasks)
                    budget, limit, high = allocate_memory(
                        state, available, args.memory, usage, need=need, jitter=jitter,
                        request=unit, candidate_keys=keys, now=now,
                        ceiling=args.ceiling if args.elastic else None)
                    ceiling = args.ceiling if args.elastic else limit
                    base.validate_node_command(command, ceiling)
                    admitted_options = base.node_options(options, ceiling)
                    if state['jobs']:
                        base.verify_caps(backend, base.SLICE, state['budget'], False, policy_version=2)
                    backend.configure_slice(budget)
                    state['budget'] = budget
                    state['queue'] = [e for e in state['queue'] if e['id'] != unit]
                    state['last_goal'] = goal
                    state['jobs'][unit] = dict(limit=limit, memory_high=high, pid=os.getpid(),
                        start=base.pid_identity(os.getpid()), launcher_pid=0, launcher_start=0,
                        keys=keys, runtime=args.runtime, policy_version=2, ceiling=ceiling,
                        elastic=args.elastic, started_at=now, workload=digest, goal=goal,
                        deadline=None, peak=0, tasks=tasks, effective_need=effective_need_admitted,
                        **({'job_label': job_label, 'repo_key': repo_key, 'profile_key': profile_key}
                           if profile_key else {}))
                    reserved = True
                    try:
                        scope_cmd = base.scope_command(
                            unit, limit, command, admitted_options, args.runtime,
                            memory_high=high, tasks=tasks, started_marker=started_marker)
                    except TypeError:
                        scope_cmd = base.scope_command(
                            unit, limit, command, admitted_options, args.runtime,
                            memory_high=high, tasks=tasks)
                    uses_inside = '--inside' in scope_cmd
                    launcher = base.start_launcher(registry, lock_fd, state, unit, scope_cmd)
                    launcher_start = state['jobs'][unit]['launcher_start']
                    admitted_at = time.monotonic()
                queue_ms = max(0, int((launch_t0 - start) * 1000))
                launch_ms = max(0, int((admitted_at - launch_t0) * 1000))
                print(json.dumps(dict(event='admitted', job_id=unit, memory=limit, ceiling=ceiling,
                                      tasks=tasks, queue_ms=queue_ms, launch_ms=launch_ms)), flush=True)
                break
            except Busy as exc:
                exc.details = {**accounting, **exc.details}
                now_mono = time.monotonic()
                if now_mono >= deadline:
                    raise
                reason = str(exc)
                signature = (exc.details['reason_code'], exc.details.get('blocking_job_id'),
                             tuple(exc.details.get('blocked_keys', [])))
                if signature != last_print or (now_mono - last_print_at) >= QUEUED_HEARTBEAT_SECONDS:
                    admission_receipt('queued', unit, reason, _compact_queued_details(exc.details))
                    last_print = signature
                    last_print_at = now_mono
                eta = exc.details.get('eta_seconds')
                if exc.details.get('reason_code') == 'admission_lock':
                    delay = random.uniform(0.03, 0.08)
                else:
                    delay = .5 if eta is None else max(.5, min(5, eta / 8))
                time.sleep(min(delay, max(0, deadline - time.monotonic())))
        finish = time.monotonic() + args.runtime + 10 if isinstance(args.runtime, int) else float('inf')
        next_monitor = time.monotonic() + 0.2
        poll_interval = SLOW_POLL_SECONDS
        launcher_pfd = _open_pidfd(launcher)
        try:
            while True:
                finished, status = os.waitpid(launcher, os.WNOHANG)
                if finished:
                    exit_status = os.waitstatus_to_exitcode(status)
                    break
                now = time.monotonic()
                if now >= finish:
                    timed_out = True
                    raise GuardError('owned runtime deadline expired')
                if now >= next_monitor:
                    try:
                        if _is_scope_live_fast(backend, unit):
                            poll_interval = monitor(registry, backend, base, unit, samples, observed=observed)
                    except Busy:
                        pass  # Short admission-lock contention, not a workload retry.
                    next_monitor = time.monotonic() + poll_interval
                wait_step = min(poll_interval, max(0.05, next_monitor - time.monotonic()))
                _wait_launcher_step(launcher_pfd, wait_step)
        finally:
            if launcher_pfd is not None:
                try:
                    os.close(launcher_pfd)
                except OSError:
                    pass
        launcher = None
        code = exit_status if exit_status >= 0 else 128 - exit_status
        return code
    except Busy as exc:
        if not reserved and launcher is None:
            admission_receipt('deferred', unit, str(exc), exc.details,
                              phase='admission', workload=digest, workload_started=False,
                              admitted=False, admission_windows=windows)
        raise
    finally:
        cleanup_err = None
        record_for_receipt = None
        if reserved:
            # Capture systemd Result/MemoryPeak and final cgroup events BEFORE stopping/resetting.
            _capture_terminal_telemetry(backend, base, unit, observed)
            try:
                cleanup_launcher(backend, base, unit, launcher, launcher_start)
            except Exception as exc:
                cleanup_err = exc
            if cleanup_err is None:
                # Always re-read systemd state after teardown: a scope that was transiently
                # ActiveState=deactivating/Result=success can finalize to failed/oom-kill or
                # publish final MemoryPeak only after cleanup_launcher() drains it.
                info_after = None
                try:
                    info_after = backend.info(unit)
                except Exception:
                    info_after = None
                _merge_systemd_info(info_after, observed)
                if (isinstance(info_after, dict)
                        and info_after.get('ActiveState') == 'failed'
                        and hasattr(backend, 'reset_failed')):
                    try:
                        backend.reset_failed(unit)
                    except Exception as exc:
                        cleanup_err = exc
        end = time.monotonic() + 5
        try:
            while True:
                try:
                    with registry.lock():
                        state = registry.load()
                        if 'queue' in state:
                            state['queue'][:] = [e for e in state['queue'] if e['id'] != unit]
                        if reserved and cleanup_err is None and not backend.populated(unit):
                            record = state['jobs'].pop(unit, None)
                            record_for_receipt = record
                            if record is not None:
                                _merge_record_telemetry(record, observed)
                                elapsed = max(0, time.monotonic() - record['started_at'])
                                result_label, oom_hit, _pids_ex, _acc = _classify_completion(
                                    observed, exit_status, timed_out=timed_out)
                                working_pk = observed.get('working_peak_bytes')
                                charged_pk = observed.get('memory_peak_bytes')
                                observed_peak = max(
                                    working_pk if working_pk is not None else 0,
                                    charged_pk if charged_pk is not None else 0,
                                )
                                history = state.setdefault('history', {}).setdefault(digest, [])
                                measurement = dict(seconds=elapsed, peak=observed_peak, exit=exit_status)
                                if working_pk is not None:
                                    measurement['working_peak'] = working_pk
                                if charged_pk is not None:
                                    measurement['charged_peak'] = charged_pk
                                if observed.get('pids_peak') is not None:
                                    measurement['pids_peak'] = observed['pids_peak']
                                if observed.get('pids_max_events') is not None:
                                    measurement['pids_events'] = observed['pids_max_events']
                                history.append(measurement)
                                del history[:-20]
                                # Bounded metadata; no commands, credentials or payloads.
                                while len(state['history']) > 256:
                                    del state['history'][next(iter(state['history']))]
                                if record.get('profile_key'):
                                    store = registry.profiles.load()
                                    if record_profile_sample(
                                        store['profiles'], record['profile_key'],
                                        repo_key=record.get('repo_key', ''),
                                        label=record.get('job_label', ''),
                                        peak=observed_peak, exit_code=exit_status,
                                        working_peak=working_pk,
                                        charged_peak=charged_pk,
                                        seconds=elapsed,
                                        pids_peak=observed.get('pids_peak') or 0,
                                        limit=record.get('limit', 0),
                                        oom=bool(oom_hit is True),
                                        effective_need=record.get('effective_need', 0),
                                        now=time.time(),
                                    ):
                                        registry.profiles.save(store)
                            if not state['jobs']:
                                state['budget'] = 0
                        elif reserved and unit in state['jobs']:
                            record_for_receipt = state['jobs'][unit]
                            _merge_record_telemetry(record_for_receipt, observed)
                        if reserved or state.get('policy_version') == 2:
                            registry.save(state)
                    break
                except Busy:
                    if time.monotonic() >= end:
                        raise GuardError('cleanup lock unavailable; reservation retained')
                    time.sleep(.1)
        except Exception as exc:
            if cleanup_err is None:
                cleanup_err = exc
        finally:
            marker_exists = started_marker.exists()
            started_marker.unlink(missing_ok=True)
            if reserved:
                rec_started = (record_for_receipt.get('workload_started')
                               if isinstance(record_for_receipt, dict) else None)
                if marker_exists or rec_started is True:
                    workload_started = True
                elif uses_inside:
                    workload_started = False
                else:
                    workload_started = None
                result_label, oom_kill, pids_exhausted, accounting_complete = _classify_completion(
                    observed, exit_status, timed_out=timed_out, cleanup_error=cleanup_err)
                run_ms = max(0, int((time.monotonic() - (admitted_at or start)) * 1000))
                if exit_status is not None:
                    code_out = exit_status if exit_status >= 0 else 128 - exit_status
                else:
                    code_out = 1
                if cleanup_err is not None and code_out == 0:
                    code_out = 1
                receipt = dict(
                    event='completed',
                    job_id=unit,
                    job=job_label,
                    admitted=True,
                    workload_started=workload_started,
                    exit=code_out,
                    result=result_label,
                    oom_kill=oom_kill,
                    pids_exhausted=pids_exhausted,
                    working_peak_bytes=observed.get('working_peak_bytes'),
                    memory_peak_bytes=observed.get('memory_peak_bytes'),
                    memory_high_events=observed.get('memory_high_events'),
                    oom_kill_events=observed.get('oom_kill_events'),
                    pids_peak=observed.get('pids_peak'),
                    pids_max_events=observed.get('pids_max_events'),
                    accounting_complete=accounting_complete,
                    run_ms=run_ms,
                )
                if cleanup_err is not None:
                    receipt['cleanup_error'] = str(cleanup_err)
                print(json.dumps(receipt), flush=True)
        if cleanup_err is not None:
            raise cleanup_err
