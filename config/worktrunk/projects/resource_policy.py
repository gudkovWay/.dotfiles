"""Deterministic resource decisions. No signals, host mutations or model calls."""
import math
import os
import statistics

GIB = 1024 ** 3
STEP = 256 * 1024 ** 2
DEFAULT_MEMORY = 2 * GIB
MIN_BUFFER = GIB
MAX_BUFFER = 2 * GIB
HEAVY_NEED_THRESHOLD = 12 * GIB
PROFILE_WINDOW = 6
MAX_PROFILES = 256
EXPLICIT_HIGH_PCT = 85
MAX_JOBS = 8
HOST_FLOOR = GIB
CPU_COUNT = max(1, (os.cpu_count() or 2) - 2)
PARENT_PIDS = MAX_JOBS * 256
DEFAULT_TASKS = 256
UI_TASKS = 512


def admit_tasks(state, requested):
    if type(requested) is not int or not 1 <= requested <= PARENT_PIDS:
        raise GuardError('invalid task cap; must be within parent PID budget')
    promised = sum(job.get('tasks', DEFAULT_TASKS) for job in state['jobs'].values())
    if promised + requested > PARENT_PIDS:
        raise Busy(f'pid_budget: requested={requested}; promised={promised}; parent={PARENT_PIDS}',
                   reason_code='pid_budget', requested_tasks=requested,
                   promised_tasks=promised, parent_tasks=PARENT_PIDS)


class GuardError(RuntimeError):
    code = 1


class Busy(GuardError):
    code = 75

    def __init__(self, message, *, reason_code='resource_busy', **details):
        super().__init__(message)
        self.details = dict(reason_code=reason_code, **details)


def round_up(value):
    return math.ceil(value / STEP) * STEP


def available_budget(available, jitter=0):
    if type(available) is not int or available < 0 or jitter < 0:
        raise GuardError('invalid MemAvailable accounting')
    return max(0, available - HOST_FLOOR - jitter) // STEP * STEP


def reservation_headroom(state, usage):
    jobs = state['jobs']
    if set(usage) != set(jobs) or any(type(v) is not int or v < 0 for v in usage.values()):
        raise GuardError('missing/invalid live memory accounting')
    return sum(max(0, max(j['limit'], j.get('pending_limit', 0)) - usage[name])
               for name, j in jobs.items())


def free_capacity(state, available, usage, jitter=0):
    return max(0, available_budget(available, jitter) - reservation_headroom(state, usage))


def admission(state, available, limit, usage=None, jitter=0):
    if type(limit) is not int or limit <= 0:
        raise GuardError('memory limit must be positive')
    if len(state['jobs']) >= MAX_JOBS:
        raise Busy('job_slots: all local job slots occupied', reason_code='job_slots')
    usage = {} if usage is None else usage
    free = free_capacity(state, available, usage, jitter)
    if limit > free:
        raise Busy(f'ram: requested={limit}; available-for-promises={free}; host-floor={HOST_FLOOR}',
                   reason_code='ram', required_bytes=limit, free_capacity_bytes=free)
    committed = sum(max(j['limit'], j.get('pending_limit', 0)) for j in state['jobs'].values())
    # Retain existing parent caps under foreign pressure; fresh admission still
    # checks every unused promise. An old low epoch is not a permanent ceiling.
    return max(state['budget'], round_up(committed + limit),
               (sum(usage.values()) + available_budget(available, jitter)) // STEP * STEP)


def memory_buffer(peak):
    if type(peak) is not int or peak <= 0:
        raise GuardError('expected memory must be positive')
    if peak >= HEAVY_NEED_THRESHOLD:
        return MAX_BUFFER
    raw = round_up(max(1, int(peak * 0.25)))
    return min(3 * GIB // 2, max(MIN_BUFFER, raw))


def mandatory_buffer(peak):
    """Minimum non-shrinkable buffer for expected peak (2 GiB for heavy jobs >= 12 GiB)."""
    if type(peak) is not int or peak <= 0:
        raise GuardError('expected memory must be positive')
    if peak >= HEAVY_NEED_THRESHOLD:
        return MAX_BUFFER
    return min(memory_buffer(peak), max(STEP, round_up(peak // 8)))


def mandatory_reservation(peak):
    """Single source of truth for minimum admission reservation (queue_choice + allocate_memory)."""
    if type(peak) is not int or peak <= 0:
        raise GuardError('expected memory must be positive')
    return round_up(peak) + mandatory_buffer(peak)


def explicit_memory_high(limit):
    return max(1, limit * EXPLICIT_HIGH_PCT // 100)


def allocate_memory(state, available, requested, usage, *, need=None, jitter=0,
                    request=None, candidate_keys=(), now=None, ceiling=None):
    if requested is not None:
        limit = requested
        high = explicit_memory_high(limit)
    else:
        peak = DEFAULT_MEMORY if need is None else need
        if type(peak) is not int or peak <= 0:
            raise GuardError('expected memory must be positive')
        free = free_capacity(state, available, usage, jitter)
        mand_buf = mandatory_buffer(peak)
        required = mandatory_reservation(peak)
        if ceiling is not None:
            aligned_ceiling = ceiling // STEP * STEP
            if required > aligned_ceiling:
                raise GuardError(
                    f'profile_conflict: effective need ({round_up(peak)}) + mandatory buffer ({mand_buf}) '
                    f'= {required} exceeds elastic ceiling ({ceiling})')
        if free < required:
            raise Busy(f'ram: expected={peak}; insufficient safe buffer; free={free}',
                       reason_code='ram', required_bytes=required,
                       free_capacity_bytes=free)
        desired = memory_buffer(peak)
        occupied = {k for j in state['jobs'].values() for k in j.get('keys', [])}
        if candidate_keys:
            occupied |= set(candidate_keys)
        other_waiters = sum(
            1 for e in state.get('queue', [])
            if e.get('id') != request
            and (now is None or e.get('deadline', float('inf')) > now)
            and not occupied.intersection(e.get('keys', []))
        )
        optional_free = max(0, free - required)
        optional_share = (optional_free // (1 + other_waiters)) // STEP * STEP
        extra = min(max(0, desired - mand_buf), optional_share)
        buffer = mand_buf + extra
        limit = round_up(peak) + buffer
        if ceiling is not None:
            aligned_ceiling = ceiling // STEP * STEP
            if limit > aligned_ceiling:
                limit = max(required, aligned_ceiling)
                buffer = limit - round_up(peak)
        high = round_up(peak) + buffer // 2
    return admission(state, available, limit, usage, jitter), limit, high


def _sample_peak(sample):
    if not isinstance(sample, dict):
        return 0
    vals = [sample.get(k, 0) for k in ('charged_peak', 'working_peak', 'peak')]
    return max((v for v in vals if type(v) is int and v > 0), default=0)


def profile_need(profile, explicit_need=None, *, fallback=DEFAULT_MEMORY):
    """Derive effective expected peak: max(explicit_need, learned_dirty_peak, oom_floor).

    --job NEVER reduces an explicit --need.
    """
    floor = fallback if explicit_need is None else explicit_need
    if not isinstance(profile, dict):
        return floor
    peaks = [_sample_peak(s) for s in profile.get('samples', [])
             if isinstance(s, dict) and s.get('exit') == 0 and not s.get('noop')]
    peaks = [p for p in peaks if p > 0]
    recent = peaks[-PROFILE_WINDOW:]
    oom_floor = profile.get('oom_floor', 0)
    if type(oom_floor) is not int or oom_floor < 0:
        oom_floor = 0
    learned = max(recent) if recent else 0
    if explicit_need is not None:
        return max(explicit_need, learned, oom_floor)
    if learned or oom_floor:
        return max(learned, oom_floor)
    return fallback


def record_profile_sample(profiles, key, *, repo_key, label, peak, exit_code,
                          working_peak=None, charged_peak=None, seconds=0.0,
                          pids_peak=0, limit=0, oom=False, effective_need=0, now=None):
    """Update a bounded persistent profile with dirty-run window, warm no-op protection, and OOM floor."""
    if type(peak) is not int or peak < 0:
        return False
    charged = charged_peak if type(charged_peak) is int and charged_peak >= 0 else peak
    working = working_peak if type(working_peak) is int and working_peak >= 0 else peak
    observed = max(peak, charged, working)
    if observed == 0 and not oom:
        return False
    entry = profiles.setdefault(key, {
        'repo': repo_key,
        'job': label,
        'samples': [],
        'oom_floor': 0,
        'clean_streak': 0,
        'updated_at': 0.0,
    })
    entry['repo'] = repo_key
    entry['job'] = label
    samples = entry.setdefault('samples', [])
    current_oom_floor = entry.get('oom_floor', 0)
    if type(current_oom_floor) is not int or current_oom_floor < 0:
        current_oom_floor = 0
    existing_dirty = max((_sample_peak(s) for s in samples
                          if isinstance(s, dict) and s.get('exit') == 0 and not s.get('noop')),
                         default=0)
    ref_need = max(int(effective_need or 0), current_oom_floor, existing_dirty)

    # Warm no-op runs (tiny peak relative to effective_need / active oom_floor)
    # MUST NOT zero oom_floor or evict dirty peak samples from the window.
    is_noop = (
        not oom
        and exit_code == 0
        and (
            (ref_need > 0 and observed < ref_need // 2)
            or (current_oom_floor >= 4 * GIB and observed < 4 * GIB)
        )
    )
    if is_noop:
        entry['last_noop_peak'] = observed
        if now is not None:
            entry['updated_at'] = round(float(now), 3)
        return True

    measurement = {
        'peak': observed,
        'working_peak': working,
        'charged_peak': charged,
        'exit': exit_code,
        'seconds': round(max(0.0, float(seconds)), 2),
        'pids_peak': max(0, int(pids_peak)),
    }
    if oom:
        measurement['oom'] = True
    samples.append(measurement)
    if len(samples) > PROFILE_WINDOW:
        del samples[:-PROFILE_WINDOW]
    if oom:
        base_oom = max(int(limit or 0), charged, observed)
        oom_bump = max(GIB, round_up(max(1, base_oom // 8)))
        entry['oom_floor'] = max(current_oom_floor, base_oom + oom_bump)
        entry['clean_streak'] = 0
    elif exit_code == 0 and observed > 0:
        entry['clean_streak'] = int(entry.get('clean_streak', 0)) + 1
        if entry['clean_streak'] >= 3:
            entry['oom_floor'] = 0
    if now is not None:
        entry['updated_at'] = round(float(now), 3)
    while len(profiles) > MAX_PROFILES:
        oldest = min(profiles, key=lambda k: profiles[k].get('updated_at', 0.0))
        if oldest == key:
            break
        del profiles[oldest]
    return True


def pressure_action(available, reclaimable, seconds_since_attempt):
    """Only file-cache reclaim or wait. Zero age denotes no previous attempt."""
    if available >= HOST_FLOOR or reclaimable <= 0:
        return 'wait', 0
    if seconds_since_attempt != 0 and seconds_since_attempt < 30:
        return 'wait', 0
    return 'reclaim_cache', min(STEP, reclaimable, HOST_FLOOR - available)


def jitter_margin(samples, now, available, *, working_total=None):
    """Largest recent external MemAvailable drop, adjusted for registered working growth."""
    kept = []
    for entry in samples:
        if 0 <= now - entry[0] <= 10:
            kept.append(entry)
    samples[:] = kept
    drop = 0
    for entry in samples:
        prev_a = entry[1]
        raw_drop = prev_a - available
        if raw_drop <= 0:
            continue
        if working_total is not None and len(entry) >= 3 and entry[2] is not None:
            own_growth = max(0, working_total - entry[2])
            if own_growth > 0:
                # Subtract registered working growth (never file cache), keeping a conservative floor.
                adjusted = max(0, raw_drop - own_growth)
                effective_drop = max(adjusted, min(raw_drop, STEP))
            else:
                effective_drop = raw_drop
        else:
            effective_drop = raw_drop
        if effective_drop > drop:
            drop = effective_drop
    samples.append((now, available, working_total))
    del samples[:-40]
    return round_up(drop)


def enqueue(state, entry):
    queue = state.setdefault('queue', [])
    previous = next((e for e in queue if e['id'] == entry['id']), None)
    if previous is not None:
        if any(previous[key] != entry[key] for key in ('pid', 'start', 'goal')):
            raise GuardError('queued job identity changed')
        previous.update(required=entry['required'], keys=list(entry['keys']),
                        tasks=entry.get('tasks', DEFAULT_TASKS),
                        deadline=min(previous['deadline'], entry['deadline']))
        return
    if len(queue) >= 128:
        raise Busy('queue_slots: pending queue is full', reason_code='queue_slots')
    queue.append(dict(entry))


def queue_choice(state, capacity, blocked_keys, now, request=None):
    queue = [e for e in state.get('queue', []) if e['deadline'] > now]
    target = next((e for e in queue if e['id'] == request), None)
    jobs = state['jobs']
    promised = sum(job.get('tasks', DEFAULT_TASKS) for job in jobs.values())
    pid_free = PARENT_PIDS - promised
    result = dict(selected=None, reason_code='queue_empty',
                  free_capacity_bytes=capacity,
                  required_bytes=target['required'] if target else None,
                  promised_tasks=promised, parent_tasks=PARENT_PIDS)
    if len(jobs) >= MAX_JOBS:
        return dict(result, reason_code='job_slots')
    eligible = sorted((e for e in queue if not blocked_keys.intersection(e['keys'])
                       and e.get('tasks', DEFAULT_TASKS) <= pid_free),
                      key=lambda e: (e['enqueued_at'], e['id']))
    selected, draining = None, None
    if eligible:
        first = eligible[0]
        age = now - first['enqueued_at']
        if age >= 60 and first['required'] <= capacity:
            selected = first['id']
        elif (60 <= age < 120 and jobs and
              capacity < first['required'] <= capacity + sum(
                  max(job['limit'], job.get('pending_limit', 0)) for job in jobs.values())):
            # Drain existing promises briefly; external RAM never holds an idle queue.
            draining = first['id']
        else:
            last = state.get('last_goal')
            selected = next((e['id'] for e in sorted(
                eligible, key=lambda e: (e['goal'] == last, e['enqueued_at'], e['id']))
                if e['required'] <= capacity), None)
    result['selected'] = selected
    if request is not None and target is None:
        return dict(result, reason_code='queue_expired')
    if target:
        blocked = sorted(blocked_keys.intersection(target['keys']))
        if blocked:
            blocker = next((name for name, job in jobs.items()
                            if set(job['keys']).intersection(blocked)), None)
            return dict(result, reason_code='gpu_busy' if '/gpu/host' in blocked else 'environment_busy',
                        blocked_keys=blocked, blocking_job_id=blocker)
        if target.get('tasks', DEFAULT_TASKS) > pid_free:
            return dict(result, reason_code='pid_budget',
                        requested_tasks=target.get('tasks', DEFAULT_TASKS))
        if target['required'] > capacity:
            return dict(result, reason_code='ram')
    if draining:
        return dict(result, reason_code='queue_head_drain', blocking_job_id=draining)
    if selected:
        return dict(result, reason_code='admitted' if request in (None, selected) else 'queue_turn',
                    blocking_job_id=selected if request not in (None, selected) else None)
    return dict(result, reason_code='ram' if eligible else 'queue_empty')


def estimate_wait(state, request, capacity, now):
    """Median conditional residual estimate; None is unknown, never a deadline."""
    target = next((e for e in state.get('queue', []) if e['id'] == request), None)
    if target is None:
        return None
    busy_keys = {key for j in state['jobs'].values() for key in j['keys']}
    if queue_choice(state, capacity, busy_keys, now)['selected'] == request:
        return 0
    releases = []
    for job in state['jobs'].values():
        history = state.get('history', {}).get(job.get('workload'), [])
        age = max(0, now-job.get('started_at', now))
        residuals = [r['seconds']-age for r in history
                     if r.get('exit') == 0 and r['seconds'] > age]
        if not residuals:
            return None
        releases.append((statistics.median(residuals), job))
    hypothetical = dict(state, jobs=dict(state['jobs']))
    for remaining, job in sorted(releases, key=lambda item: item[0]):
        unit = next(k for k, value in hypothetical['jobs'].items() if value is job)
        del hypothetical['jobs'][unit]
        capacity += job['limit']
        keys = {key for j in hypothetical['jobs'].values() for key in j['keys']}
        while True:
            chosen = queue_choice(hypothetical, capacity, keys, now+remaining)['selected']
            if chosen is None:
                break
            if chosen == request:
                return round(remaining)
            prior = next(e for e in hypothetical['queue'] if e['id'] == chosen)
            capacity -= prior['required']
            keys.update(prior['keys'])
            hypothetical['queue'] = [e for e in hypothetical['queue'] if e['id'] != chosen]
    return None
