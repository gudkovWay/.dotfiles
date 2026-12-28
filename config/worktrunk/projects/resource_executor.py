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
    jitter_margin, round_up, explicit_memory_high, profile_need, record_profile_sample)


QUEUED_HEARTBEAT_SECONDS = 15.0
_QUEUED_OMITTED_KEYS = frozenset(('active_jobs', 'host_floor_bytes', 'jitter_bytes', 'accounting_monotonic_seconds'))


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
        backend.configure_slice(state['budget'])
        base.verify_caps(backend, base.SLICE, state['budget'], False, policy_version=2)
        root = base.cgroup_root(backend.info(unit)['ControlGroup'])
        actual = int((root / 'memory.max').read_text())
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


def grow(state, backend, registry, base, unit, target, available, usage, jitter=0):
    job = state['jobs'][unit]
    if not job.get('elastic') or target <= job['limit']:
        return False
    target = min(round_up(target), job['ceiling']//STEP*STEP)
    delta = target-job['limit']
    if delta <= 0 or delta > free_capacity(state, available, usage, jitter):
        return False
    old_limit = job['limit']
    high = max(job['memory_high'], target-max(STEP, (target-usage[unit])//2))
    job['pending_limit'], job['pending_high'] = target, min(high, target)
    state['budget'] = max(state['budget'],
                          sum(max(j['limit'], j.get('pending_limit', 0)) for j in state['jobs'].values()))
    registry.save(state)
    # Any failure retains pending_limit. Never blindly shrink a process that
    # could already have consumed its increase.
    backend.configure_slice(state['budget'])
    base.verify_caps(backend, base.SLICE, state['budget'], False, policy_version=2)
    backend.command('set-property', '--runtime', unit, f'MemoryMax={target}')
    root = base.cgroup_root(backend.info(unit)['ControlGroup'])
    if int((root / 'memory.max').read_text()) != target:
        raise GuardError('growth MemoryMax readback failed')
    backend.command('set-property', '--runtime', unit, f'MemoryHigh={job["pending_high"]}')
    base.verify_caps(backend, unit, target, True, runtime=job['runtime'],
                     memory_high=job['pending_high'], policy_version=2, tasks=job.get('tasks', DEFAULT_TASKS))
    job['limit'], job['memory_high'] = target, job.pop('pending_high')
    job.pop('pending_limit')
    registry.save(state)
    print(json.dumps(dict(event='expanded', job_id=unit, previous=old_limit, memory=target)), flush=True)
    return True


def monitor(registry, backend, base, unit, samples):
    now = time.monotonic()
    with registry.lock():
        state = registry.load()
        recover_growth(state, backend, registry, base)
        job = state['jobs'][unit]
        root = backend.scope_root(unit)
        if root is None:
            return
        try:
            stats = dict(line.split() for line in (root / 'memory.stat').read_text().splitlines())
            used = backend.memory_usage(unit)
            if (root / 'memory.peak').exists():
                job['scope_peak'] = max(job.get('scope_peak', 0), int((root / 'memory.peak').read_text()))
            if (root / 'memory.events').exists():
                mem_events = dict(line.split() for line in (root / 'memory.events').read_text().splitlines())
                job['oom_events'] = max(job.get('oom_events', 0), int(mem_events.get('oom_kill', 0)))
            if (root / 'pids.peak').exists():
                job['pids_peak'] = max(job.get('pids_peak', 0), int((root / 'pids.peak').read_text()))
            if (root / 'pids.events').exists():
                events = dict(line.split() for line in (root / 'pids.events').read_text().splitlines())
                job['pids_events'] = int(events.get('max', 0))
        except FileNotFoundError:
            if backend.scope_root(unit) is None:
                return
            raise
        available = base.mem_available()
        jitter = jitter_margin(samples, now, available)
        cache = max(0, int(stats['file'])-int(stats['shmem']))
        job['peak'] = max(job.get('peak', 0), used)
        age = now-job.get('last_reclaim', -1e9)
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
            return
        dt = max(.1, now-job.get('last_sample', now))
        rate = max(0, used-job.get('last_usage', used))/dt
        job['last_sample'], job['last_usage'] = now, used
        if available >= GIB+jitter and job.get('elastic'):
            try:
                pressure_lines = (root / 'memory.pressure').read_text().splitlines()
            except FileNotFoundError:
                if backend.scope_root(unit) is None:
                    registry.save(state)
                    return
                raise
            pressure = (dict(line.split('=', 1) for line in pressure_lines[0].split()[1:])
                        if pressure_lines else {})
            # A margin on measured growth gives the control plane time to react;
            # no guarantee is made for instantaneous allocations.
            target = round_up(used + max(STEP, int(rate*3), used*3//10))
            if used >= job['memory_high']-STEP or (float(pressure.get('avg10', 0)) > 1 and rate > 0):
                usage = {}
                for name in state['jobs']:
                    try:
                        usage[name] = backend.memory_usage(name)
                    except FileNotFoundError:
                        if backend.scope_root(name) is None:
                            if name == unit:
                                registry.save(state)
                                return
                            usage[name] = 0
                            continue
                        raise
                if backend.scope_root(unit) is None:
                    registry.save(state)
                    return
                if grow(state, backend, registry, base, unit, target, available, usage, jitter):
                    return
        registry.save(state)


def cleanup_launcher(backend, base, unit, launcher, launcher_start):
    if backend.populated(unit):
        backend.stop(unit)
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
    digest = hashlib.sha256((cwd+'\0'+json.dumps(command)).encode()).hexdigest()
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
                    jitter = jitter_margin(samples, now, available)
                    usage = {name: backend.memory_usage(name) for name in state['jobs']}
                    need = args.need
                    history = state.get('history', {}).get(digest, [])
                    profile = None
                    if profile_key:
                        profile = registry.profiles.load()['profiles'].get(profile_key)
                    if args.memory is None:
                        if profile is not None:
                            need = profile_need(profile, need or base.DEFAULT_MEMORY)
                        elif history:
                            need = max(need or base.DEFAULT_MEMORY,
                                       max(h['peak'] for h in history if h['exit'] == 0) if any(h['exit'] == 0 for h in history) else 0)
                    required = args.memory or round_up(need or base.DEFAULT_MEMORY)+STEP
                    if args.elastic and args.memory is None and profile is not None and args.ceiling and required > args.ceiling:
                        required = max(STEP, args.ceiling // STEP * STEP)
                        need = min(need, max(STEP, required - STEP))
                    physical = int(next(line.split()[1] for line in Path('/proc/meminfo').read_text().splitlines()
                                        if line.startswith('MemTotal:')))*1024
                    if required > physical-GIB:
                        raise GuardError('impossible_memory_request: exceeds physical safe capacity')
                    enqueue(state, dict(id=unit, pid=os.getpid(), start=base.pid_identity(os.getpid()),
                            goal=goal, enqueued_at=start, deadline=max(deadline, now+10), required=required, keys=keys, tasks=tasks))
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
                    budget, limit, high = allocate_memory(state, available, args.memory, usage, need=need, jitter=jitter)
                    if args.elastic and limit > args.ceiling:
                        if profile is not None and args.memory is None and round_up(args.need or base.DEFAULT_MEMORY) <= args.ceiling:
                            limit = args.ceiling // STEP * STEP
                            high = min(limit, max(round_up(need or STEP), explicit_memory_high(limit)))
                            budget = admission(state, available, limit, usage, jitter)
                        else:
                            raise GuardError('initial buffered maximum exceeds elastic ceiling')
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
                        deadline=None, peak=0, tasks=tasks,
                        **({'job_label': job_label, 'repo_key': repo_key, 'profile_key': profile_key}
                           if profile_key else {}))
                    reserved = True
                    launcher = base.start_launcher(registry, lock_fd, state, unit,
                        base.scope_command(unit, limit, command, admitted_options, args.runtime,
                                           memory_high=high, tasks=tasks))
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
                time.sleep(min(delay, max(0, deadline-time.monotonic())))
        finish = time.monotonic()+args.runtime+10 if isinstance(args.runtime, int) else float('inf')
        next_monitor = time.monotonic() + 0.25
        launcher_pfd = _open_pidfd(launcher)
        try:
            while True:
                finished, status = os.waitpid(launcher, os.WNOHANG)
                if finished:
                    exit_status = os.waitstatus_to_exitcode(status)
                    break
                now = time.monotonic()
                if now >= finish:
                    raise GuardError('owned runtime deadline expired')
                if now >= next_monitor:
                    try:
                        if backend.populated(unit):
                            monitor(registry, backend, base, unit, samples)
                    except Busy:
                        pass  # Short admission-lock contention, not a workload retry.
                    next_monitor = time.monotonic() + 0.5
                wait_step = min(0.5, max(0.05, next_monitor - time.monotonic()))
                _wait_launcher_step(launcher_pfd, wait_step)
        finally:
            if launcher_pfd is not None:
                try:
                    os.close(launcher_pfd)
                except OSError:
                    pass
        launcher = None
        code = exit_status if exit_status >= 0 else 128-exit_status
        run_ms = max(0, int((time.monotonic() - (admitted_at or start)) * 1000))
        print(json.dumps(dict(event='completed', job_id=unit, exit=code,
                              admitted=True, workload_started=None, run_ms=run_ms)), flush=True)
        return code
    except Busy as exc:
        if not reserved and launcher is None:
            admission_receipt('deferred', unit, str(exc), exc.details,
                              phase='admission', workload=digest, workload_started=False,
                              admitted=False, admission_windows=windows)
        raise
    finally:
        if reserved:
            cleanup_launcher(backend, base, unit, launcher, launcher_start)
        end = time.monotonic()+5
        while True:
            try:
                with registry.lock():
                    state = registry.load()
                    if 'queue' in state:
                        state['queue'][:] = [e for e in state['queue'] if e['id'] != unit]
                    if reserved and not backend.populated(unit):
                        record = state['jobs'].pop(unit)
                        elapsed = max(0, time.monotonic()-record['started_at'])
                        observed_peak = record.get('scope_peak') or record.get('peak', 0)
                        oom_hit = bool(record.get('oom_events', 0) > 0)
                        history = state.setdefault('history', {}).setdefault(digest, [])
                        measurement = dict(seconds=elapsed, peak=record.get('peak', 0), exit=exit_status)
                        measurement.update({key: record[key] for key in ('pids_peak', 'pids_events') if key in record})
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
                                seconds=elapsed, pids_peak=record.get('pids_peak', 0),
                                limit=record.get('limit', 0), oom=oom_hit,
                                now=time.time(),
                            ):
                                registry.profiles.save(store)
                    if reserved or state.get('policy_version') == 2:
                        registry.save(state)
                break
            except Busy:
                if time.monotonic() >= end:
                    raise GuardError('cleanup lock unavailable; reservation retained')
                time.sleep(.1)
