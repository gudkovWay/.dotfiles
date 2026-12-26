"""Scoped ephemeral auth-gateway + host-side bounded HTTP/1.1 metering proxy + socat UDS bridge."""

from __future__ import annotations

from collections.abc import Callable
import hashlib
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import socket
import stat
import subprocess
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

from .paths import LabConfigError, resolve_omp_runtime, resolve_socat

CONTROL_RE = re.compile(r"[\x00-\x1f\x7f]")
GUEST_LOOPBACK_PORT = 18080

DEFAULT_MAX_INFLIGHT = 1
DEFAULT_MAX_REQUESTS = 60
DEFAULT_MAX_REQUEST_BYTES = 2 * 1024 * 1024  # 2 MiB
MAX_RESPONSE_BODY_BYTES = 16 * 1024 * 1024   # 16 MiB safety cap for non-SSE responses

# Conservative worst-case pricing for pre-flight cost reservation (USD per 1M tokens).
DEFAULT_INPUT_USD_PER_M = 15.0
DEFAULT_OUTPUT_USD_PER_M = 60.0
DEFAULT_FALLBACK_OUTPUT_TOKENS = 4096
DEFAULT_MIN_RESERVATION_USD = 0.001

ALLOWED_GET_PATHS = frozenset({
    "/healthz",
    "/v1/models",
    "/v1/pi/models",
})

ALLOWED_POST_PATHS = frozenset({
    "/v1/pi/stream",
    "/v1/chat/completions",
    "/v1/messages",
    "/v1/responses",
})

DANGEROUS_SERVER_TOOL_KEYS = frozenset({
    "web_search",
    "web_search_options",
    "google_search",
    "google_search_retrieval",
    "code_execution",
})

DANGEROUS_TOOL_TYPE_PREFIXES = (
    "web_search",
    "google_search",
    "code_execution",
    "code_interpreter",
)

_HOP_BY_HOP_HEADERS = frozenset({
    "connection",
    "keep-alive",
    "proxy-authenticate",
    "proxy-authorization",
    "te",
    "trailers",
    "transfer-encoding",
    "upgrade",
})


def validate_allowed_models(models: list[str]) -> list[str]:
    """Validate scoped client model grants (fail-closed, mirroring omp auth-gateway clients.ts)."""
    if not models:
        raise LabConfigError(
            "LLM mode requires at least one explicit scoped model grant ('provider/model-id' or 'provider/*')"
        )
    validated: list[str] = []
    for raw in models:
        if CONTROL_RE.search(raw):
            raise LabConfigError(f"Invalid model grant: {raw!r}")
        grant = raw.strip()
        if not grant:
            raise LabConfigError(f"Invalid model grant: {raw!r}")
        if "/" not in grant:
            raise LabConfigError(
                f"Scoped model grant must be qualified 'provider/id' or 'provider/*', got: {grant!r}"
            )
        provider, model_id = grant.split("/", 1)
        if (
            not provider
            or not model_id
            or "*" in provider
            or provider.strip() != provider
            or model_id.strip() != model_id
            or ("*" in model_id and model_id != "*")
        ):
            raise LabConfigError(
                f"Invalid scoped model grant {grant!r}; expected 'provider/id' or 'provider/*'"
            )
        if grant not in validated:
            validated.append(grant)
    return validated


def is_allowed_endpoint(method: str, raw_target: str) -> tuple[bool, str]:
    """Check HTTP method and path against the closed inference allowlist."""
    if CONTROL_RE.search(raw_target):
        return False, ""
    parsed = urllib.parse.urlsplit(raw_target)
    path = parsed.path
    if not path.startswith("/") or "//" in path or "/.." in path or "../" in path or "\\" in path:
        return False, path
    m = method.upper()
    if m == "GET" and path in ALLOWED_GET_PATHS:
        return True, path
    if m == "POST" and path in ALLOWED_POST_PATHS:
        return True, path
    return False, path


def _is_dangerous_tool_entry(entry: object) -> bool:
    if not isinstance(entry, dict):
        return False
    for k in entry:
        if isinstance(k, str) and k.lower() in DANGEROUS_SERVER_TOOL_KEYS:
            return True
    raw_type = entry.get("type")
    if isinstance(raw_type, str) and raw_type.lower().startswith(DANGEROUS_TOOL_TYPE_PREFIXES):
        return True
    raw_name = entry.get("name")
    if (
        isinstance(raw_name, str)
        and str(raw_type or "").lower() != "function"
        and raw_name.lower().startswith(DANGEROUS_TOOL_TYPE_PREFIXES)
    ):
        return True
    return False


def sanitize_inference_payload(payload: object) -> tuple[object, list[str]]:
    """Strip dangerous server-side provider tool parameters (web_search, google_search, code_execution)."""
    stripped: list[str] = []

    def _walk(obj: object) -> object:
        if isinstance(obj, dict):
            out: dict[str, object] = {}
            for k, v in obj.items():
                low = k.lower() if isinstance(k, str) else ""
                if low in DANGEROUS_SERVER_TOOL_KEYS:
                    stripped.append(str(k))
                    continue
                if low == "tools" and isinstance(v, list):
                    kept_tools = []
                    for item in v:
                        if _is_dangerous_tool_entry(item):
                            label = (
                                item.get("type")
                                or item.get("name")
                                or next((ik for ik in item if isinstance(ik, str) and ik.lower() in DANGEROUS_SERVER_TOOL_KEYS), "server_tool")
                            ) if isinstance(item, dict) else "server_tool"
                            stripped.append(f"tools:{label}")
                            continue
                        kept_tools.append(_walk(item))
                    out[k] = kept_tools
                    continue
                if low == "tool_choice" and isinstance(v, dict):
                    tc_type = v.get("type")
                    if isinstance(tc_type, str) and tc_type.lower().startswith(DANGEROUS_TOOL_TYPE_PREFIXES):
                        stripped.append(f"tool_choice:{tc_type}")
                        continue
                out[k] = _walk(v)
            return out
        if isinstance(obj, list):
            return [_walk(item) for item in obj]
        return obj

    return _walk(payload), stripped


def _positive_int(val: object) -> int | None:
    if isinstance(val, int) and not isinstance(val, bool) and val > 0:
        return val
    return None


def _extract_max_output_tokens(payload: object, default_tokens: int) -> int:
    """Return the worst-case max output tokens across all provider fields (never clamping downward)."""
    if not isinstance(payload, dict):
        return default_tokens
    found: list[int] = []
    for key in ("max_output_tokens", "max_completion_tokens", "max_tokens"):
        v = _positive_int(payload.get(key))
        if v is not None:
            found.append(v)
    gen_cfg = payload.get("generationConfig")
    if isinstance(gen_cfg, dict):
        v = _positive_int(gen_cfg.get("maxOutputTokens"))
        if v is not None:
            found.append(v)
    opts = payload.get("options")
    if isinstance(opts, dict):
        v = _positive_int(opts.get("maxTokens"))
        if v is not None:
            found.append(v)
    return max(found) if found else default_tokens


def _extract_thinking_budget_tokens(payload: object, default_tokens: int) -> int:
    """Return worst-case thinking/reasoning token budget across Anthropic, OpenAI, and Gemini fields."""
    if not isinstance(payload, dict):
        return 0
    budgets: list[int] = []

    thinking = payload.get("thinking")
    if isinstance(thinking, dict):
        v = _positive_int(thinking.get("budget_tokens"))
        if v is not None:
            budgets.append(v)
        elif str(thinking.get("type", "")).lower() == "enabled":
            budgets.append(default_tokens)

    reasoning = payload.get("reasoning")
    if isinstance(reasoning, dict):
        v = _positive_int(reasoning.get("max_tokens"))
        if v is not None:
            budgets.append(v)
        else:
            eff = str(reasoning.get("effort", "")).lower()
            if eff in ("high", "xhigh"):
                budgets.append(max(default_tokens, 16384))
            elif eff == "medium":
                budgets.append(max(default_tokens, 8192))
            elif eff in ("low", "minimal"):
                budgets.append(default_tokens)

    eff_top = payload.get("reasoning_effort")
    if isinstance(eff_top, str):
        eff = eff_top.lower()
        if eff in ("high", "xhigh"):
            budgets.append(max(default_tokens, 16384))
        elif eff == "medium":
            budgets.append(max(default_tokens, 8192))
        elif eff in ("low", "minimal"):
            budgets.append(default_tokens)

    gen_cfg = payload.get("generationConfig")
    if isinstance(gen_cfg, dict):
        t_cfg = gen_cfg.get("thinkingConfig")
        if isinstance(t_cfg, dict):
            v = _positive_int(t_cfg.get("thinkingBudget"))
            if v is not None:
                budgets.append(v)

    opts = payload.get("options")
    if isinstance(opts, dict):
        for k in ("thinkingBudget", "thinking_budget"):
            v = _positive_int(opts.get(k))
            if v is not None:
                budgets.append(v)

    v_top = _positive_int(payload.get("thinking_budget"))
    if v_top is not None:
        budgets.append(v_top)

    return max(budgets) if budgets else 0


def _extract_completion_multiplier(payload: object) -> int:
    """Return multi-completion multiplier (`n`, `best_of`, `generationConfig.candidateCount`)."""
    if not isinstance(payload, dict):
        return 1
    mult = 1
    for key in ("n", "best_of"):
        v = _positive_int(payload.get(key))
        if v is not None and v > mult:
            mult = v
    gen_cfg = payload.get("generationConfig")
    if isinstance(gen_cfg, dict):
        v = _positive_int(gen_cfg.get("candidateCount"))
        if v is not None and v > mult:
            mult = v
    return mult


def estimate_worst_case_cost_usd(
    body_bytes: bytes,
    parsed_json: object,
    *,
    input_usd_per_m: float = DEFAULT_INPUT_USD_PER_M,
    output_usd_per_m: float = DEFAULT_OUTPUT_USD_PER_M,
    default_output_tokens: int = DEFAULT_FALLBACK_OUTPUT_TOKENS,
    min_reservation_usd: float = DEFAULT_MIN_RESERVATION_USD,
) -> float:
    est_in = max(1, len(body_bytes) // 3)
    est_out = _extract_max_output_tokens(parsed_json, default_output_tokens)
    est_thinking = _extract_thinking_budget_tokens(parsed_json, default_output_tokens)
    multiplier = _extract_completion_multiplier(parsed_json)
    total_est_out = (est_out + est_thinking) * multiplier
    cost = (est_in * input_usd_per_m + total_est_out * output_usd_per_m) / 1_000_000.0
    return max(cost, min_reservation_usd)


def extract_verified_usage(obj: object) -> dict[str, object] | None:
    """Extract a verified token/cost usage dict from JSON response or SSE event."""
    if not isinstance(obj, dict):
        return None
    candidates: list[object] = [
        obj.get("usage"),
        obj.get("usageMetadata"),
    ]
    msg = obj.get("message")
    if isinstance(msg, dict):
        candidates.append(msg.get("usage"))
    resp = obj.get("response")
    if isinstance(resp, dict):
        candidates.append(resp.get("usage"))

    for cand in candidates:
        if not isinstance(cand, dict):
            continue
        has_tokens = any(
            isinstance(cand.get(k), (int, float)) and not isinstance(cand.get(k), bool)
            for k in (
                "prompt_tokens",
                "completion_tokens",
                "input_tokens",
                "output_tokens",
                "total_tokens",
                "input",
                "output",
                "promptTokenCount",
                "candidatesTokenCount",
                "thoughtsTokenCount",
            )
        )
        cost_obj = cand.get("cost")
        has_cost = isinstance(cost_obj, dict) and isinstance(cost_obj.get("total"), (int, float)) and not isinstance(cost_obj.get("total"), bool)
        if has_tokens or has_cost:
            return cand
    return None


def compute_usage_cost_usd(
    usage: dict[str, object],
    *,
    input_usd_per_m: float = DEFAULT_INPUT_USD_PER_M,
    output_usd_per_m: float = DEFAULT_OUTPUT_USD_PER_M,
) -> float:
    cost_obj = usage.get("cost")
    if isinstance(cost_obj, dict):
        total = cost_obj.get("total")
        if isinstance(total, (int, float)) and not isinstance(total, bool) and total >= 0:
            return float(total)

    in_tok = 0
    for k in ("prompt_tokens", "input_tokens", "input", "promptTokenCount"):
        v = usage.get(k)
        if isinstance(v, (int, float)) and not isinstance(v, bool) and v >= 0:
            in_tok = int(v)
            break

    out_tok = 0
    for k in ("completion_tokens", "output_tokens", "output", "candidatesTokenCount"):
        v = usage.get(k)
        if isinstance(v, (int, float)) and not isinstance(v, bool) and v >= 0:
            out_tok = int(v)
            break

    # Gemini reports thoughtsTokenCount separately from candidatesTokenCount.
    thoughts_tok = usage.get("thoughtsTokenCount")
    if isinstance(thoughts_tok, (int, float)) and not isinstance(thoughts_tok, bool) and thoughts_tok > 0:
        out_tok += int(thoughts_tok)

    return (in_tok * input_usd_per_m + out_tok * output_usd_per_m) / 1_000_000.0


class _LabMeteringHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True


class MeteringProxy:
    """Host-side stdlib threaded HTTP/1.1 metering & policy proxy.

    Enforces:
    - `max_inflight` (atomic lock -> HTTP 429 on concurrent race)
    - `max_requests` hard cap (triggers breach + HTTP 429)
    - `max_request_bytes` request payload cap (HTTP 413)
    - Closed HTTP method/path allowlist (HTTP 403/405)
    - Stripping dangerous server-side provider tool keys (`web_search`, `google_search`, `code_execution`)
    - Pre-flight worst-case cost reservation when `max_cost` is set (only reconciles/refunds
      when a verified `usage` object is parsed from a cleanly completed response/SSE; early
      SSE disconnect keeps the reservation permanently charged)
    - Breach callback invoked immediately on budget breach (so token revocation & kill happen first)
    """

    def __init__(
        self,
        *,
        upstream_host: str = "127.0.0.1",
        upstream_port: int,
        max_inflight: int = DEFAULT_MAX_INFLIGHT,
        max_requests: int = DEFAULT_MAX_REQUESTS,
        max_request_bytes: int = DEFAULT_MAX_REQUEST_BYTES,
        max_cost: float | None = None,
        input_usd_per_m: float = DEFAULT_INPUT_USD_PER_M,
        output_usd_per_m: float = DEFAULT_OUTPUT_USD_PER_M,
        default_output_tokens: int = DEFAULT_FALLBACK_OUTPUT_TOKENS,
        min_reservation_usd: float = DEFAULT_MIN_RESERVATION_USD,
        on_breach: Callable[[str], None] | None = None,
        upstream_timeout_s: float = 120.0,
    ) -> None:
        if max_inflight < 1:
            raise LabConfigError(f"max_inflight must be >= 1, got {max_inflight}")
        if max_requests < 1:
            raise LabConfigError(f"max_requests must be >= 1, got {max_requests}")
        if max_request_bytes < 1024:
            raise LabConfigError(f"max_request_bytes must be >= 1024, got {max_request_bytes}")
        if max_cost is not None and max_cost <= 0:
            raise LabConfigError(f"max_cost must be > 0, got {max_cost}")

        self.upstream_host = upstream_host
        self.upstream_port = upstream_port
        self.max_inflight = max_inflight
        self.max_requests = max_requests
        self.max_request_bytes = max_request_bytes
        self.max_cost = max_cost
        self.input_usd_per_m = input_usd_per_m
        self.output_usd_per_m = output_usd_per_m
        self.default_output_tokens = default_output_tokens
        self.min_reservation_usd = min_reservation_usd
        self._on_breach = on_breach
        self.upstream_timeout_s = upstream_timeout_s

        self._lock = threading.Lock()
        self._inflight = 0
        self._request_count = 0
        self._committed_usd = 0.0
        self._reserved_usd = 0.0
        self._stripped_tools: list[str] = []
        self._breached = False
        self._breach_reason: str | None = None
        self.breach_event = threading.Event()

        self._server: _LabMeteringHTTPServer | None = None
        self._thread: threading.Thread | None = None
        self.port: int | None = None

    @property
    def breached(self) -> bool:
        with self._lock:
            return self._breached

    @property
    def breach_reason(self) -> str | None:
        with self._lock:
            return self._breach_reason

    def stats(self) -> dict[str, object]:
        with self._lock:
            return {
                "requests": self._request_count,
                "inflight": self._inflight,
                "committed_usd": round(self._committed_usd, 6),
                "reserved_usd": round(self._reserved_usd, 6),
                "stripped_tools": list(self._stripped_tools),
                "breached": self._breached,
                "breach_reason": self._breach_reason,
                "max_requests": self.max_requests,
                "max_inflight": self.max_inflight,
                "max_cost": self.max_cost,
            }

    def _trigger_breach(self, reason: str) -> None:
        should_notify = False
        with self._lock:
            if not self._breached:
                self._breached = True
                self._breach_reason = reason
                should_notify = True
        if should_notify:
            self.breach_event.set()
            if self._on_breach is not None:
                try:
                    self._on_breach(reason)
                except Exception:
                    pass

    def _make_handler_cls(self) -> type[BaseHTTPRequestHandler]:
        proxy = self

        class _Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, format: str, *args) -> None:
                return

            def _send_json(self, status: int, payload: dict[str, object]) -> None:
                body = json.dumps(payload).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Connection", "close")
                self.end_headers()
                try:
                    self.wfile.write(body)
                    self.wfile.flush()
                except OSError:
                    pass
                self.close_connection = True

            def _read_bounded_body(self) -> tuple[bytes | None, int | None, str | None]:
                te = (self.headers.get("Transfer-Encoding") or "").lower()
                if "chunked" in te:
                    buf = bytearray()
                    while True:
                        size_line = self.rfile.readline(128)
                        if not size_line:
                            return None, 400, "malformed_chunked_body"
                        try:
                            chunk_len = int(size_line.split(b";", 1)[0].strip(), 16)
                        except ValueError:
                            return None, 400, "malformed_chunk_size"
                        if chunk_len < 0:
                            return None, 400, "malformed_chunk_size"
                        if chunk_len == 0:
                            # Consume trailing headers/CRLF
                            while True:
                                trailer = self.rfile.readline(4096)
                                if not trailer or trailer in (b"\r\n", b"\n"):
                                    break
                            break
                        if len(buf) + chunk_len > proxy.max_request_bytes:
                            return None, 413, "request_too_large"
                        data = self.rfile.read(chunk_len)
                        if len(data) != chunk_len:
                            return None, 400, "truncated_chunk"
                        buf.extend(data)
                        self.rfile.read(2)  # trailing CRLF
                    return bytes(buf), None, None

                cl_raw = self.headers.get("Content-Length")
                if cl_raw is None:
                    return b"", None, None
                try:
                    cl = int(cl_raw.strip())
                except ValueError:
                    return None, 400, "invalid_content_length"
                if cl < 0:
                    return None, 400, "invalid_content_length"
                if cl > proxy.max_request_bytes:
                    return None, 413, "request_too_large"
                if cl == 0:
                    return b"", None, None
                body = self.rfile.read(cl)
                return body, None, None

            def _handle_all(self) -> None:
                self.close_connection = True
                method = self.command.upper()
                allowed, norm_path = is_allowed_endpoint(method, self.path)
                if not allowed:
                    if method not in ("GET", "POST"):
                        self._send_json(405, {"error": "method_not_allowed", "method": method})
                    else:
                        self._send_json(403, {"error": "endpoint_not_allowed", "path": norm_path})
                    return

                # Health check does not consume guest request/concurrency/cost budget.
                if method == "GET" and norm_path == "/healthz":
                    self._forward_healthz()
                    return

                # Read & validate body BEFORE acquiring inflight slot for POST requests.
                raw_body = b""
                parsed_json: object = None
                stripped_here: list[str] = []
                if method == "POST":
                    body, err_status, err_code = self._read_bounded_body()
                    if err_status is not None or body is None:
                        self._send_json(err_status or 400, {"error": err_code or "bad_request"})
                        return
                    raw_body = body
                    if raw_body:
                        try:
                            parsed_json = json.loads(raw_body.decode("utf-8"))
                        except (UnicodeDecodeError, ValueError):
                            self._send_json(400, {"error": "invalid_json_body"})
                            return
                        sanitized, stripped_here = sanitize_inference_payload(parsed_json)
                        if stripped_here:
                            parsed_json = sanitized
                            raw_body = json.dumps(sanitized, separators=(",", ":")).encode("utf-8")

                req_reserve = 0.0
                if method == "POST" and proxy.max_cost is not None:
                    req_reserve = estimate_worst_case_cost_usd(
                        raw_body,
                        parsed_json,
                        input_usd_per_m=proxy.input_usd_per_m,
                        output_usd_per_m=proxy.output_usd_per_m,
                        default_output_tokens=proxy.default_output_tokens,
                        min_reservation_usd=proxy.min_reservation_usd,
                    )

                breach_to_trigger: str | None = None
                reject_error: str | None = None

                with proxy._lock:
                    if stripped_here:
                        proxy._stripped_tools.extend(stripped_here)
                    if proxy._breached:
                        reject_error = proxy._breach_reason or "sandbox_budget_breached"
                    elif proxy._inflight >= proxy.max_inflight:
                        reject_error = "max_inflight_exceeded"
                    elif proxy._request_count >= proxy.max_requests:
                        reject_error = "max_requests_exceeded"
                        breach_to_trigger = "max_requests_exceeded"
                    elif proxy.max_cost is not None and (
                        proxy._committed_usd + proxy._reserved_usd + req_reserve > proxy.max_cost + 1e-12
                    ):
                        reject_error = "max_cost_exceeded"
                        breach_to_trigger = "max_cost_exceeded"
                    else:
                        proxy._inflight += 1
                        proxy._request_count += 1
                        if req_reserve > 0.0:
                            proxy._reserved_usd += req_reserve

                if breach_to_trigger is not None:
                    proxy._trigger_breach(breach_to_trigger)
                if reject_error is not None:
                    self._send_json(429, {"error": reject_error})
                    return

                reconciled = False
                post_breach: str | None = None
                try:
                    status, verified_usage, completed_cleanly = self._forward_upstream(method, self.path, raw_body)
                    if req_reserve > 0.0:
                        with proxy._lock:
                            proxy._reserved_usd = max(0.0, proxy._reserved_usd - req_reserve)
                            if status in (401, 403):
                                # Auth/scope rejection before inference: refund reservation.
                                pass
                            elif completed_cleanly and verified_usage is not None:
                                actual = compute_usage_cost_usd(
                                    verified_usage,
                                    input_usd_per_m=proxy.input_usd_per_m,
                                    output_usd_per_m=proxy.output_usd_per_m,
                                )
                                proxy._committed_usd += actual
                            else:
                                # Early SSE disconnect or missing verified usage: keep pre-flight reserve charged!
                                proxy._committed_usd += req_reserve
                            if proxy.max_cost is not None and proxy._committed_usd > proxy.max_cost + 1e-12:
                                post_breach = "max_cost_exceeded"
                        reconciled = True
                finally:
                    with proxy._lock:
                        proxy._inflight = max(0, proxy._inflight - 1)
                        if req_reserve > 0.0 and not reconciled:
                            # Unexpected error mid-flight: fail-closed, keep reservation charged.
                            proxy._reserved_usd = max(0.0, proxy._reserved_usd - req_reserve)
                            proxy._committed_usd += req_reserve
                    if post_breach is not None:
                        proxy._trigger_breach(post_breach)

            def _forward_healthz(self) -> None:
                conn = http.client.HTTPConnection(proxy.upstream_host, proxy.upstream_port, timeout=5.0)
                try:
                    conn.request("GET", "/healthz")
                    resp = conn.getresponse()
                    body = resp.read(65536)
                    self.send_response(resp.status, resp.reason)
                    ct = resp.getheader("Content-Type")
                    if ct:
                        self.send_header("Content-Type", ct)
                    self.send_header("Content-Length", str(len(body)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(body)
                    self.wfile.flush()
                except OSError as exc:
                    self._send_json(502, {"error": "upstream_unreachable", "detail": str(exc)})
                finally:
                    conn.close()

            def _forward_upstream(
                self,
                method: str,
                target: str,
                body: bytes,
            ) -> tuple[int, dict[str, object] | None, bool]:
                fwd_headers: dict[str, str] = {}
                for k, v in self.headers.items():
                    low = k.lower()
                    if low in _HOP_BY_HOP_HEADERS or low in ("host", "content-length"):
                        continue
                    fwd_headers[k] = v
                fwd_headers["Host"] = f"{proxy.upstream_host}:{proxy.upstream_port}"
                fwd_headers["Connection"] = "close"
                if method == "POST":
                    fwd_headers["Content-Length"] = str(len(body))

                conn = http.client.HTTPConnection(
                    proxy.upstream_host,
                    proxy.upstream_port,
                    timeout=proxy.upstream_timeout_s,
                )
                try:
                    conn.request(method, target, body=body if method == "POST" else None, headers=fwd_headers)
                    resp = conn.getresponse()
                    status = resp.status
                    content_type = (resp.getheader("Content-Type") or "").lower()
                    is_sse = "text/event-stream" in content_type

                    if is_sse:
                        self.send_response(status, resp.reason)
                        for hk, hv in resp.getheaders():
                            low = hk.lower()
                            if low in _HOP_BY_HOP_HEADERS or low == "content-length":
                                continue
                            self.send_header(hk, hv)
                        self.send_header("Transfer-Encoding", "chunked")
                        self.send_header("Connection", "close")
                        self.end_headers()

                        verified_usage: dict[str, object] | None = None
                        client_disconnected = False
                        eof_clean = False
                        try:
                            while True:
                                line = resp.readline()
                                if not line:
                                    eof_clean = True
                                    break
                                if line.startswith(b"data:"):
                                    raw_data = line[5:].strip()
                                    if raw_data and raw_data != b"[DONE]":
                                        try:
                                            ev = json.loads(raw_data.decode("utf-8"))
                                            u = extract_verified_usage(ev)
                                            if u is not None:
                                                verified_usage = u
                                        except (UnicodeDecodeError, ValueError):
                                            pass
                                try:
                                    self.wfile.write(f"{len(line):x}\r\n".encode("ascii") + line + b"\r\n")
                                    self.wfile.flush()
                                except (BrokenPipeError, ConnectionResetError, OSError):
                                    client_disconnected = True
                                    break
                            if not client_disconnected:
                                try:
                                    self.wfile.write(b"0\r\n\r\n")
                                    self.wfile.flush()
                                except OSError:
                                    client_disconnected = True
                        except OSError:
                            eof_clean = False
                        return status, verified_usage, (eof_clean and not client_disconnected)

                    # Non-SSE response: read bounded body and relay with exact Content-Length.
                    resp_body = resp.read(MAX_RESPONSE_BODY_BYTES + 1)
                    if len(resp_body) > MAX_RESPONSE_BODY_BYTES:
                        self._send_json(502, {"error": "upstream_response_too_large"})
                        return 502, None, False

                    verified_usage = None
                    if 200 <= status < 300 and resp_body:
                        try:
                            parsed_resp = json.loads(resp_body.decode("utf-8"))
                            verified_usage = extract_verified_usage(parsed_resp)
                        except (UnicodeDecodeError, ValueError):
                            pass

                    self.send_response(status, resp.reason)
                    for hk, hv in resp.getheaders():
                        low = hk.lower()
                        if low in _HOP_BY_HOP_HEADERS or low == "content-length":
                            continue
                        self.send_header(hk, hv)
                    self.send_header("Content-Length", str(len(resp_body)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    try:
                        if resp_body:
                            self.wfile.write(resp_body)
                        self.wfile.flush()
                        return status, verified_usage, True
                    except OSError:
                        return status, verified_usage, False
                except OSError as exc:
                    self._send_json(502, {"error": "upstream_error", "detail": str(exc)})
                    return 502, None, False
                finally:
                    conn.close()

            def do_GET(self) -> None:
                self._handle_all()

            def do_POST(self) -> None:
                self._handle_all()

            def do_PUT(self) -> None:
                self._handle_all()

            def do_DELETE(self) -> None:
                self._handle_all()

            def do_PATCH(self) -> None:
                self._handle_all()

            def do_HEAD(self) -> None:
                self._handle_all()

            def do_OPTIONS(self) -> None:
                self._handle_all()

        return _Handler

    def start(self) -> int:
        handler_cls = self._make_handler_cls()
        self._server = _LabMeteringHTTPServer(("127.0.0.1", 0), handler_cls)
        self.port = int(self._server.server_address[1])
        self._thread = threading.Thread(
            target=self._server.serve_forever,
            kwargs={"poll_interval": 0.05},
            daemon=True,
        )
        self._thread.start()
        return self.port

    def close(self) -> None:
        if self._server is not None:
            try:
                self._server.shutdown()
            except OSError:
                pass
            try:
                self._server.server_close()
            except OSError:
                pass
            self._server = None
        if self._thread is not None:
            self._thread.join(timeout=3.0)
            self._thread = None

    def __enter__(self) -> MeteringProxy:
        self.start()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()


def _free_loopback_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", 0))
        return int(sock.getsockname()[1])


def _wait_http_healthz(
    port: int,
    proc: subprocess.Popen[str],
    label: str,
    *,
    path: str = "/healthz",
    timeout_s: float = 12.0,
) -> None:
    url = f"http://127.0.0.1:{port}{path}"
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            raise LabConfigError(f"{label} exited prematurely with code {proc.returncode}")
        try:
            with urllib.request.urlopen(url, timeout=1.0) as resp:
                if resp.status == 200:
                    return
        except urllib.error.HTTPError as exc:
            exc.close()
        except (OSError, urllib.error.URLError):
            pass
        time.sleep(0.05)
    raise LabConfigError(f"{label} failed to become healthy at {url} within {timeout_s}s")


def _terminate_proc(proc: subprocess.Popen | None) -> None:
    if proc is None or proc.poll() is not None:
        return
    try:
        proc.terminate()
        proc.wait(timeout=3.0)
    except subprocess.TimeoutExpired:
        proc.kill()
        try:
            proc.wait(timeout=2.0)
        except subprocess.TimeoutExpired:
            pass
    except OSError:
        pass


def _configured_standing_broker(omp_runtime: Path, env: dict[str, str]) -> bool:
    if env.get("OMP_AUTH_BROKER_URL"):
        return True
    try:
        res = subprocess.run(
            [str(omp_runtime), "auth-broker", "status", "--json"],
            env=env,
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
        if res.returncode == 0 and res.stdout.strip():
            data = json.loads(res.stdout)
            return bool(data.get("ok"))
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    return False


class GatewayBridge:
    """Host-side scoped auth-gateway + bounded HTTP metering proxy + UDS socat bridge."""

    def __init__(
        self,
        *,
        run_id: str,
        host_dir: Path,
        bridge_dir: Path,
        allowed_models: list[str],
        isolated_home: Path | None = None,
        max_inflight: int = DEFAULT_MAX_INFLIGHT,
        max_requests: int = DEFAULT_MAX_REQUESTS,
        max_request_bytes: int = DEFAULT_MAX_REQUEST_BYTES,
        max_cost: float | None = None,
        on_breach: Callable[[str], None] | None = None,
    ) -> None:
        self.run_id = run_id
        self.host_dir = host_dir
        self.bridge_dir = bridge_dir
        self.allowed_models = validate_allowed_models(allowed_models)
        self.isolated_home = isolated_home
        self.max_inflight = max_inflight
        self.max_requests = max_requests
        self.max_request_bytes = max_request_bytes
        self.max_cost = max_cost
        self._external_on_breach = on_breach

        self.clients_path = self.host_dir / "clients.json"
        self.guest_models_yml = self.host_dir / "guest-models.yml"
        self.socket_path = self.bridge_dir / "gateway.sock"
        self.broker_log_path = self.host_dir / "auth-broker.log"
        self.gateway_log_path = self.host_dir / "auth-gateway.log"
        self.socat_log_path = self.host_dir / "socat-host.log"

        self._client_token: str = ""
        self._broker_proc: subprocess.Popen[str] | None = None
        self._gateway_proc: subprocess.Popen[str] | None = None
        self._proxy: MeteringProxy | None = None
        self._socat_proc: subprocess.Popen[str] | None = None
        self._log_files: list = []
        self.gateway_port: int | None = None
        self.proxy_port: int | None = None
        self.ephemeral_broker_started: bool = False
        self.breach_event = threading.Event()
        self.breach_reason: str | None = None

    def revoke_client_token(self) -> None:
        """Immediately revoke the scoped client token in clients.json."""
        try:
            if self.clients_path.exists():
                self.clients_path.write_text("{}\n", encoding="utf-8")
                self.clients_path.unlink(missing_ok=True)
        except OSError:
            pass
        self._client_token = ""

    def _handle_proxy_breach(self, reason: str) -> None:
        # Revoke clients.json token FIRST on breach, then signal sandbox termination.
        self.revoke_client_token()
        self.breach_reason = reason
        self.breach_event.set()
        if self._external_on_breach is not None:
            try:
                self._external_on_breach(reason)
            except Exception:
                pass

    def stats(self) -> dict[str, object]:
        if self._proxy is not None:
            return self._proxy.stats()
        return {
            "requests": 0,
            "inflight": 0,
            "committed_usd": 0.0,
            "reserved_usd": 0.0,
            "stripped_tools": [],
            "breached": self.breach_event.is_set(),
            "breach_reason": self.breach_reason,
            "max_requests": self.max_requests,
            "max_inflight": self.max_inflight,
            "max_cost": self.max_cost,
        }

    def start(self) -> None:
        _, omp_runtime = resolve_omp_runtime()
        socat_bin = resolve_socat()

        self.host_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.bridge_dir.mkdir(mode=0o700, parents=True, exist_ok=True)

        base_env = os.environ.copy()
        if self.isolated_home is not None:
            self.isolated_home.mkdir(mode=0o700, parents=True, exist_ok=True)
            base_env["HOME"] = str(self.isolated_home)
            base_env["XDG_CONFIG_HOME"] = str(self.isolated_home / ".config")
            base_env["XDG_DATA_HOME"] = str(self.isolated_home / ".local" / "share")
            base_env["XDG_STATE_HOME"] = str(self.isolated_home / ".local" / "state")
            base_env["XDG_CACHE_HOME"] = str(self.isolated_home / ".cache")
            for key in list(base_env):
                if key.startswith(("OMP_", "PI_", "OPENAI_", "ANTHROPIC_", "GEMINI_", "OPENROUTER_")):
                    base_env.pop(key, None)

        gw_env = base_env.copy()
        try:
            # `omp auth-gateway serve` is itself an auth-broker client.
            # If no standing broker is configured, spin up a per-run ephemeral loopback broker
            # and kill it on exit (zero standing daemons!).
            if self.isolated_home is not None or not _configured_standing_broker(omp_runtime, base_env):
                broker_port = _free_loopback_port()
                broker_log = open(self.broker_log_path, "w", encoding="utf-8")
                self._log_files.append(broker_log)
                self._broker_proc = subprocess.Popen(
                    [str(omp_runtime), "auth-broker", "serve", f"--bind=127.0.0.1:{broker_port}"],
                    env=base_env,
                    stdout=broker_log,
                    stderr=subprocess.STDOUT,
                    text=True,
                )
                self.ephemeral_broker_started = True
                _wait_http_healthz(
                    broker_port,
                    self._broker_proc,
                    "omp auth-broker",
                    path="/v1/healthz",
                    timeout_s=15.0,
                )
                home_root = self.isolated_home if self.isolated_home is not None else Path.home()
                tok_file = home_root / ".omp" / "auth-broker.token"
                deadline = time.monotonic() + 5.0
                while time.monotonic() < deadline and not tok_file.is_file():
                    time.sleep(0.05)
                if not tok_file.is_file():
                    raise LabConfigError("Ephemeral auth-broker started but token file was not created")
                broker_token = tok_file.read_text(encoding="utf-8").strip()
                if not broker_token:
                    raise LabConfigError("Auth-broker token file is empty")
                gw_env["OMP_AUTH_BROKER_URL"] = f"http://127.0.0.1:{broker_port}"
                gw_env["OMP_AUTH_BROKER_TOKEN"] = broker_token

            # Generate fresh per-run scoped client bearer token (revoked on breach or exit).
            self._client_token = secrets.token_hex(32)
            token_sha256 = hashlib.sha256(self._client_token.encode("utf-8")).hexdigest()
            clients_payload = {
                f"lab-{self.run_id}": {
                    "tokenSha256": token_sha256,
                    "models": self.allowed_models,
                }
            }
            fd = os.open(self.clients_path, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump(clients_payload, fh, indent=2)
                fh.write("\n")

            self.gateway_port = _free_loopback_port()
            gw_log = open(self.gateway_log_path, "w", encoding="utf-8")
            self._log_files.append(gw_log)
            self._gateway_proc = subprocess.Popen(
                [
                    str(omp_runtime),
                    "auth-gateway",
                    "serve",
                    f"--bind=127.0.0.1:{self.gateway_port}",
                    f"--clients={self.clients_path}",
                ],
                env=gw_env,
                stdout=gw_log,
                stderr=subprocess.STDOUT,
                text=True,
            )
            _wait_http_healthz(self.gateway_port, self._gateway_proc, "omp auth-gateway", timeout_s=15.0)

            # Start host-side bounded HTTP/1.1 metering proxy fronting omp auth-gateway.
            self._proxy = MeteringProxy(
                upstream_host="127.0.0.1",
                upstream_port=self.gateway_port,
                max_inflight=self.max_inflight,
                max_requests=self.max_requests,
                max_request_bytes=self.max_request_bytes,
                max_cost=self.max_cost,
                on_breach=self._handle_proxy_breach,
            )
            self.proxy_port = self._proxy.start()

            # Bridge per-run Unix domain socket -> host-side MeteringProxy (never directly to auth-gateway).
            if self.socket_path.exists():
                self.socket_path.unlink()
            socat_log = open(self.socat_log_path, "w", encoding="utf-8")
            self._log_files.append(socat_log)
            self._socat_proc = subprocess.Popen(
                [
                    str(socat_bin),
                    f"UNIX-LISTEN:{self.socket_path},fork,mode=0600",
                    f"TCP:127.0.0.1:{self.proxy_port}",
                ],
                stdout=socat_log,
                stderr=subprocess.STDOUT,
                text=True,
            )
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline:
                if self._socat_proc.poll() is not None:
                    raise LabConfigError(f"Host socat bridge exited prematurely ({self._socat_proc.returncode})")
                try:
                    if stat.S_ISSOCK(self.socket_path.lstat().st_mode):
                        break
                except FileNotFoundError:
                    pass
                time.sleep(0.05)
            else:
                raise LabConfigError(f"Host socat UDS did not appear at {self.socket_path}")

            self._write_guest_models_yml()
        except Exception:
            self.close()
            raise

    def _write_guest_models_yml(self) -> None:
        providers = sorted({grant.split("/", 1)[0] for grant in self.allowed_models})
        lines = ["providers:"]
        for prov in providers:
            lines.append(f"  {prov}:")
            lines.append("    transport: pi-native")
            lines.append(f"    baseUrl: http://127.0.0.1:{GUEST_LOOPBACK_PORT}")
            lines.append(f'    apiKey: "{self._client_token}"')
        fd = os.open(self.guest_models_yml, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")

    def close(self) -> None:
        # Revoke client token file immediately, then tear down bridge, metering proxy, gateway, and ephemeral broker.
        self.revoke_client_token()

        _terminate_proc(self._socat_proc)
        self._socat_proc = None
        if self._proxy is not None:
            self._proxy.close()
            self._proxy = None
        _terminate_proc(self._gateway_proc)
        self._gateway_proc = None
        _terminate_proc(self._broker_proc)
        self._broker_proc = None

        for fh in self._log_files:
            try:
                fh.close()
            except OSError:
                pass
        self._log_files.clear()

        for p in (self.socket_path, self.guest_models_yml):
            try:
                p.unlink(missing_ok=True)
            except OSError:
                pass

    def __enter__(self) -> GatewayBridge:
        self.start()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()
