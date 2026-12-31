"""Work-repo privacy scope detection, query/URL sanitizer, and typo normalization."""

from __future__ import annotations

import fnmatch
import importlib.util
import ipaddress
import os
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

import yaml

WORK_REPOS_MODULE_PATH = Path.home() / ".config" / "agents" / "work_repos.py"
DEFAULT_WORK_SANITIZER_PATH = Path.home() / ".config" / "agents" / "work-sanitizer.yaml"
DEFAULT_WORK_ROOT = Path.home() / "dev" / "work"

# Generic repository path segments that should NOT be auto-derived as standalone blocked terms
GENERIC_PATH_SEGMENTS = {
    "common",
    "frontend",
    "backend",
    "docs",
    "doc",
    "landing",
    "core",
    "proto",
    "ai",
    "app",
    "web",
    "api",
    "service",
    "services",
    "client",
    "server",
    "mobile",
    "sandbox",
    "src",
    "lib",
    "test",
    "tests",
    "infra",
    "ops",
    "tools",
}

BUILTIN_BLOCKED_HOSTS = [
    "localhost",
    "*.local",
    "*.internal",
    "*.intranet",
    "*.corp",
    "*.lan",
    "*.home.arpa",
    "r.jina.ai",
]

BUILTIN_BLOCKED_REGEXES: dict[str, str] = {
    "work_local_path": r"(?i)(?:/home/[^/\s]+/dev/work/|~/dev/work/)",
    "url_credentials": r"https?://[^/\s:@]+:[^/\s@]+@",
    "rfc1918_ip": (
        r"(?<![\d.])(?:10(?:\.\d{1,3}){3}|"
        r"172\.(?:1[6-9]|2\d|3[0-1])(?:\.\d{1,3}){2}|"
        r"192\.168(?:\.\d{1,3}){2}|"
        r"127(?:\.\d{1,3}){3})(?![\d.])"
    ),
    "tailscale_ip": r"(?<![\d.])100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])(?:\.\d{1,3}){2}(?![\d.])",
    "jwt_token": r"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b",
    "bearer_or_api_key": (
        r"(?i)(?:\bbearer\s+[A-Za-z0-9._~+/=-]{16,}|"
        r"\b(?:sk-[A-Za-z0-9]{16,}|ghp_[A-Za-z0-9]{20,}|glpat-[A-Za-z0-9_-]{16,}|"
        r"xox[baprs]-[A-Za-z0-9-]{12,}|AKIA[0-9A-Z]{16}|"
        r"lin_api_[A-Za-z0-9]{16,}|exa_[A-Za-z0-9_-]{16,}))"
    ),
    "linear_ticket": r"\b(?:FRONT|PSC|ECOM|CORE|APP|INFRA|SEC)-\d{2,6}\b",
}

DEFAULT_OSS_HINT = (
    "Rephrase using generic public OSS/CVE/framework terms without internal hosts, "
    "brand/repo identifiers, local work paths, tickets, or credentials."
)

SITE_TYPO_RE = re.compile(
    r"(?<![A-Za-z0-9_./:-])\bsite\.([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+)\b"
)


class PrivacyViolationError(RuntimeError):
    """Raised when a query or URL violates work-profile privacy rules."""

    def __init__(self, category: str, message: str) -> None:
        super().__init__(message)
        self.category = category


class SanitizerConfigError(PrivacyViolationError):
    """Raised fail-closed when sanitizer configuration is malformed or unusable."""

    def __init__(self, message: str) -> None:
        super().__init__("sanitizer_config", message)


@dataclass(frozen=True)
class WorkContext:
    profile: str  # "default" | "work"
    repo_id: str | None = None
    repo_root: str | None = None
    reason: str = "personal"

    @property
    def is_work(self) -> bool:
        return self.profile == "work"


@dataclass
class SanitizerPolicy:
    blocked_hosts: list[str] = field(default_factory=list)
    blocked_terms: list[str] = field(default_factory=list)
    blocked_regexes: dict[str, re.Pattern[str]] = field(default_factory=dict)
    allow_public_oss_hint: str = DEFAULT_OSS_HINT
    source: str = "builtin"
    warnings: list[str] = field(default_factory=list)


@dataclass(frozen=True)
class SanitizeDecision:
    allowed: bool
    category: str | None = None
    reason: str | None = None
    cleaned_text: str = ""
    fixed_site_typo: bool = False


def fix_site_domain_typo(query: str) -> tuple[str, bool]:
    """Fix accidental 'site.domain.tld' operator typo to 'site:domain.tld'."""
    if not query:
        return query, False
    fixed, count = SITE_TYPO_RE.subn(r"site:\1", query)
    return fixed, count > 0


def _load_work_repos_module(module_path: Path | None = None) -> Any | None:
    path = module_path or Path(
        os.environ.get("SCOUT_WORK_REPOS_MODULE", str(WORK_REPOS_MODULE_PATH))
    )
    if not path.exists():
        return None
    spec = importlib.util.spec_from_file_location("_scout_work_repos", str(path))
    if spec is None or spec.loader is None:
        return None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _is_inside_dir(path: str, root: Path) -> bool:
    try:
        real_p = os.path.realpath(os.path.abspath(os.path.expanduser(path)))
        real_r = os.path.realpath(os.path.abspath(os.path.expanduser(str(root))))
    except OSError:
        return False
    return real_p == real_r or real_p.startswith(real_r + os.sep)


def detect_work_context(
    requested_profile: str = "auto",
    cwd: str | None = None,
    *,
    registry_path: Path | str | None = None,
    work_repos_module_path: Path | None = None,
) -> WorkContext:
    """Resolve effective profile ('work' or 'default') and work repo ID."""
    target_cwd = cwd or os.getcwd()
    env_scope = (os.environ.get("SCOUT_WORK_SCOPE") or "").strip()
    env_profile = (os.environ.get("SCOUT_PROFILE") or "").strip().lower()

    if requested_profile not in ("auto", "default", "work"):
        raise ValueError(f"Unsupported profile: {requested_profile!r}")

    mod = _load_work_repos_module(work_repos_module_path)
    matched_repo: dict[str, Any] | None = None
    if mod is not None:
        try:
            matched_repo = mod.find_repo_for_path(target_cwd, registry_path=registry_path)
        except Exception:
            # If registry exists and is broken while under ~/dev/work, we handle fail-closed below
            matched_repo = None

    work_root = Path(os.environ.get("SCOUT_WORK_ROOT", str(DEFAULT_WORK_ROOT)))
    in_work_dir = _is_inside_dir(target_cwd, work_root)

    if requested_profile == "default":
        return WorkContext(profile="default", repo_id=None, repo_root=None, reason="explicit_default")

    if requested_profile == "work":
        repo_id = (
            (matched_repo.get("id") if matched_repo else None)
            or (env_scope if env_scope and env_scope not in {"1", "true", "yes"} else None)
            or "work-explicit"
        )
        repo_root = matched_repo.get("realpath") if matched_repo else None
        return WorkContext(
            profile="work",
            repo_id=str(repo_id),
            repo_root=repo_root,
            reason="explicit_work",
        )

    # requested_profile == "auto"
    if env_profile == "work" or env_scope:
        repo_id = (
            (matched_repo.get("id") if matched_repo else None)
            or (env_scope if env_scope and env_scope.lower() not in {"1", "true", "yes"} else None)
            or "work-env"
        )
        repo_root = matched_repo.get("realpath") if matched_repo else None
        return WorkContext(
            profile="work",
            repo_id=str(repo_id),
            repo_root=repo_root,
            reason="env_work_scope",
        )

    if matched_repo is not None:
        return WorkContext(
            profile="work",
            repo_id=str(matched_repo.get("id") or "work"),
            repo_root=matched_repo.get("realpath"),
            reason="work_repos_registry",
        )

    if in_work_dir:
        rel = os.path.relpath(os.path.realpath(target_cwd), os.path.realpath(str(work_root)))
        first_seg = rel.split(os.sep, 1)[0] if rel and rel != "." else "work"
        return WorkContext(
            profile="work",
            repo_id=first_seg,
            repo_root=os.path.realpath(target_cwd),
            reason="dev_work_path",
        )

    return WorkContext(profile="default", repo_id=None, repo_root=None, reason="personal")


def _derive_from_work_repos(
    mod: Any | None,
    registry_path: Path | str | None = None,
) -> tuple[list[str], list[str]]:
    """Derive internal host patterns and repo/org terms from work-repos.yaml."""
    hosts: set[str] = set()
    terms: set[str] = set()
    if mod is None:
        return [], []
    repos = mod.load_repos(registry_path)
    for repo in repos:
        repo_id = str(repo.get("id") or "").strip().lower()
        if repo_id and repo_id not in GENERIC_PATH_SEGMENTS and len(repo_id) >= 4:
            terms.add(repo_id)
        remote = str(repo.get("remote") or "").strip()
        if remote:
            norm = mod.normalize_remote(remote)
            parts = [p for p in norm.split("/") if p]
            if parts:
                host = parts[0]
                if host and host not in {"github.com", "gitlab.com", "bitbucket.org"}:
                    hosts.add(host)
                    # Also block parent domain like *.corp.example when host is gitlab.corp.example
                    host_labels = host.split(".")
                    if len(host_labels) >= 3:
                        parent = ".".join(host_labels[-2:])
                        hosts.add(f"*.{parent}")
                        hosts.add(parent)
                        if len(host_labels[-2]) >= 4:
                            terms.add(host_labels[-2])
                for seg in parts[1:]:
                    seg_l = seg.lower()
                    if (
                        len(seg_l) >= 5
                        and seg_l not in GENERIC_PATH_SEGMENTS
                        and not seg_l.isdigit()
                    ):
                        terms.add(seg_l)
    return sorted(hosts), sorted(terms)


def sanitizer_config_path() -> Path:
    override = os.environ.get("SCOUT_SANITIZER_FILE")
    if override:
        return Path(override).expanduser()
    return DEFAULT_WORK_SANITIZER_PATH


def load_sanitizer_policy(
    *,
    sanitizer_path: Path | None = None,
    registry_path: Path | str | None = None,
    work_repos_module_path: Path | None = None,
) -> SanitizerPolicy:
    """Load work-sanitizer.yaml merged with work-repos.yaml auto-derivation & built-ins.

    Fail-closed on malformed YAML or corrupted work-repos.yaml when present.
    """
    cfg_path = sanitizer_path or sanitizer_config_path()
    mod = _load_work_repos_module(work_repos_module_path)

    hosts: list[str] = list(BUILTIN_BLOCKED_HOSTS)
    terms: list[str] = []
    regex_map: dict[str, str] = dict(BUILTIN_BLOCKED_REGEXES)
    hint = DEFAULT_OSS_HINT
    warnings: list[str] = []
    auto_derive = True
    source = "builtin"

    if cfg_path.exists():
        try:
            raw_text = cfg_path.read_text(encoding="utf-8")
            parsed = yaml.safe_load(raw_text)
        except Exception as exc:
            raise SanitizerConfigError(
                f"Malformed work-sanitizer.yaml at {cfg_path}; failing closed ({type(exc).__name__})."
            ) from exc
        if not isinstance(parsed, dict):
            raise SanitizerConfigError(
                f"Invalid work-sanitizer.yaml root at {cfg_path}; expected mapping (failing closed)."
            )
        source = str(cfg_path)
        auto_derive = bool(parsed.get("auto_derive_from_work_repos", True))

        cfg_hosts = parsed.get("blocked_hosts")
        if cfg_hosts is not None:
            if not isinstance(cfg_hosts, list) or not all(isinstance(h, str) for h in cfg_hosts):
                raise SanitizerConfigError("work-sanitizer.yaml blocked_hosts must be a list of strings.")
            hosts.extend(h.strip().lower() for h in cfg_hosts if h.strip())

        cfg_terms = parsed.get("blocked_terms")
        if cfg_terms is not None:
            if not isinstance(cfg_terms, list) or not all(isinstance(t, str) for t in cfg_terms):
                raise SanitizerConfigError("work-sanitizer.yaml blocked_terms must be a list of strings.")
            terms.extend(t.strip().lower() for t in cfg_terms if t.strip())

        cfg_regexes = parsed.get("blocked_regexes")
        if cfg_regexes is not None:
            if isinstance(cfg_regexes, dict):
                for name, pattern in cfg_regexes.items():
                    if not isinstance(name, str) or not isinstance(pattern, str):
                        raise SanitizerConfigError("work-sanitizer.yaml blocked_regexes entries must be string pairs.")
                    regex_map[name.strip()] = pattern
            elif isinstance(cfg_regexes, list):
                for idx, entry in enumerate(cfg_regexes):
                    if not isinstance(entry, dict) or not isinstance(entry.get("pattern"), str):
                        raise SanitizerConfigError(f"work-sanitizer.yaml blocked_regexes[{idx}] invalid.")
                    name = str(entry.get("name") or f"custom_regex_{idx}").strip()
                    regex_map[name] = entry["pattern"]
            else:
                raise SanitizerConfigError("work-sanitizer.yaml blocked_regexes must be a mapping or list.")

        if isinstance(parsed.get("allow_public_oss_hint"), str) and parsed["allow_public_oss_hint"].strip():
            hint = parsed["allow_public_oss_hint"].strip()
    else:
        warnings.append(
            f"work-sanitizer.yaml not found at {cfg_path}; using built-in fail-closed rules derived from work-repos.yaml"
        )

    if auto_derive and mod is not None:
        reg_file = Path(registry_path) if registry_path else mod.default_registry_path()
        if reg_file.exists():
            try:
                derived_hosts, derived_terms = _derive_from_work_repos(mod, reg_file)
                hosts.extend(derived_hosts)
                terms.extend(derived_terms)
            except Exception as exc:
                raise SanitizerConfigError(
                    f"Failed to load work-repos.yaml for sanitizer derivation; failing closed ({type(exc).__name__})."
                ) from exc

    compiled_regexes: dict[str, re.Pattern[str]] = {}
    for name, pat in regex_map.items():
        try:
            compiled_regexes[name] = re.compile(pat)
        except re.error as exc:
            raise SanitizerConfigError(
                f"Invalid regex for category '{name}' in sanitizer config; failing closed."
            ) from exc

    dedup_hosts = sorted(set(h.lower() for h in hosts if h))
    dedup_terms = sorted(set(t.lower() for t in terms if t))
    return SanitizerPolicy(
        blocked_hosts=dedup_hosts,
        blocked_terms=dedup_terms,
        blocked_regexes=compiled_regexes,
        allow_public_oss_hint=hint,
        source=source,
        warnings=warnings,
    )


def is_private_or_internal_ip(host: str) -> str | None:
    """Return category name if host is a private/loopback/tailscale/link-local IP."""
    cleaned = (host or "").strip().strip("[]")
    if not cleaned:
        return None
    try:
        ip = ipaddress.ip_address(cleaned)
    except ValueError:
        return None
    if ip.version == 4:
        tailscale_net = ipaddress.ip_network("100.64.0.0/10")
        if ip in tailscale_net:
            return "tailscale_ip"
    if ip.is_loopback or ip.is_private or ip.is_link_local or ip.is_reserved or ip.is_unspecified:
        return "rfc1918_ip"
    return None


def _host_matches_pattern(host: str, pattern: str) -> bool:
    h = host.lower().strip(".")
    p = pattern.lower().strip(".")
    if not h or not p:
        return False
    if p.startswith("*."):
        suffix = p[2:]
        return h == suffix or h.endswith("." + suffix)
    return fnmatch.fnmatchcase(h, p)


ENV_LOCAL_DOTFILE_RE = re.compile(r"(?<![a-z0-9-])\.env(?:\.[a-z0-9_-]+)?\.local\b")


def _match_blocked_term(text_lower: str, term: str) -> bool:
    return bool(term) and (term in text_lower)


def _scan_text_against_policy(text: str, policy: SanitizerPolicy) -> tuple[str | None, str | None]:
    """Return (category, safe_reason) if blocked, else (None, None). NEVER echoes secret values."""
    if not text:
        return None, None
    lowered = text.lower()
    lowered_no_env_local = ENV_LOCAL_DOTFILE_RE.sub(" ", lowered)

    for host_pat in policy.blocked_hosts:
        if host_pat.startswith("*."):
            suffix = host_pat[2:]
            haystack = lowered_no_env_local if suffix == "local" else lowered
            if re.search(rf"(?<![a-z0-9.-])[a-z0-9.-]*\.{re.escape(suffix)}(?![a-z0-9-])", haystack):
                return "blocked_host", f"Blocked in work profile (category: blocked_host). {policy.allow_public_oss_hint}"
        else:
            if re.search(rf"(?<![a-z0-9.-]){re.escape(host_pat)}(?![a-z0-9-])", lowered):
                return "blocked_host", f"Blocked in work profile (category: blocked_host). {policy.allow_public_oss_hint}"

    for cat, pattern in policy.blocked_regexes.items():
        if pattern.search(text):
            return cat, f"Blocked in work profile (category: {cat}). {policy.allow_public_oss_hint}"

    for term in policy.blocked_terms:
        if _match_blocked_term(lowered, term):
            return "blocked_term", f"Blocked in work profile (category: blocked_term). {policy.allow_public_oss_hint}"

    return None, None


def sanitize_query(
    query: str,
    ctx: WorkContext,
    policy: SanitizerPolicy | None = None,
) -> SanitizeDecision:
    """Fix site.domain typo and validate query under work privacy rules."""
    cleaned, fixed = fix_site_domain_typo(query)
    if not ctx.is_work:
        return SanitizeDecision(allowed=True, cleaned_text=cleaned, fixed_site_typo=fixed)

    pol = policy or load_sanitizer_policy()
    cat, reason = _scan_text_against_policy(cleaned, pol)
    if cat is not None:
        return SanitizeDecision(
            allowed=False,
            category=cat,
            reason=reason,
            cleaned_text="",
            fixed_site_typo=fixed,
        )
    return SanitizeDecision(allowed=True, cleaned_text=cleaned, fixed_site_typo=fixed)


def check_url_privacy(
    url: str,
    ctx: WorkContext,
    policy: SanitizerPolicy | None = None,
) -> SanitizeDecision:
    """Validate URL for work-profile safety. Blocks internal URLs, IPs, credentials, and r.jina.ai."""
    if not ctx.is_work:
        return SanitizeDecision(allowed=True, cleaned_text=url)

    pol = policy or load_sanitizer_policy()
    parsed = urlsplit(url if "://" in url else f"https://{url}")
    host = (parsed.hostname or "").lower()

    if not host:
        return SanitizeDecision(
            allowed=False,
            category="invalid_url",
            reason=f"Blocked in work profile (category: invalid_url). {pol.allow_public_oss_hint}",
        )

    if parsed.username or parsed.password:
        return SanitizeDecision(
            allowed=False,
            category="url_credentials",
            reason=f"Blocked in work profile (category: url_credentials). {pol.allow_public_oss_hint}",
        )

    if host in {"r.jina.ai", "s.jina.ai"}:
        return SanitizeDecision(
            allowed=False,
            category="blocked_proxy_service",
            reason="Blocked in work profile (category: blocked_proxy_service): r.jina.ai is hard-disabled in work repos.",
        )

    ip_cat = is_private_or_internal_ip(host)
    if ip_cat:
        return SanitizeDecision(
            allowed=False,
            category=ip_cat,
            reason=f"Blocked in work profile (category: {ip_cat}). {pol.allow_public_oss_hint}",
        )

    for host_pat in pol.blocked_hosts:
        if _host_matches_pattern(host, host_pat):
            return SanitizeDecision(
                allowed=False,
                category="blocked_host",
                reason=f"Blocked in work profile (category: blocked_host). {pol.allow_public_oss_hint}",
            )

    cat, reason = _scan_text_against_policy(url, pol)
    if cat is not None:
        return SanitizeDecision(allowed=False, category=cat, reason=reason)

    return SanitizeDecision(allowed=True, cleaned_text=url)


def enforce_query(query: str, ctx: WorkContext, policy: SanitizerPolicy | None = None) -> tuple[str, bool]:
    """Validate query and raise PrivacyViolationError if blocked. Returns (cleaned_query, fixed_site_typo)."""
    dec = sanitize_query(query, ctx, policy)
    if not dec.allowed:
        raise PrivacyViolationError(dec.category or "privacy_blocked", dec.reason or "Blocked in work profile.")
    return dec.cleaned_text, dec.fixed_site_typo


def enforce_url(url: str, ctx: WorkContext, policy: SanitizerPolicy | None = None) -> str:
    """Validate URL and raise PrivacyViolationError if blocked."""
    dec = check_url_privacy(url, ctx, policy)
    if not dec.allowed:
        raise PrivacyViolationError(dec.category or "privacy_blocked", dec.reason or "Blocked in work profile.")
    return url
