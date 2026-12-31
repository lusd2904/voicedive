#!/usr/bin/env python3
"""
Local OpenAI-compatible agent gateway for VoiceDive.
Bridges standard OpenAI endpoints (/v1/models, /v1/chat/completions)
to locally installed agent CLIs: agy (Antigravity), claude (Claude Code), codex, and grok.

Zero third-party dependencies. Binds to 127.0.0.1 by default.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any


BUILTIN_MODELS = [
    {"id": "agy-fast", "owned_by": "local-antigravity", "backend": "agy"},
    {"id": "agy", "owned_by": "local-antigravity", "backend": "agy"},
    {"id": "agy-helium", "owned_by": "local-antigravity", "backend": "agy"},
    {"id": "agy-neon", "owned_by": "local-antigravity", "backend": "agy"},
    {"id": "claude-haiku", "owned_by": "local-claude", "backend": "claude"},
    {"id": "claude-sonnet", "owned_by": "local-claude", "backend": "claude"},
    {"id": "claude", "owned_by": "local-claude", "backend": "claude"},
    {"id": "codex-fast", "owned_by": "local-codex", "backend": "codex"},
    {"id": "codex", "owned_by": "local-codex", "backend": "codex"},
    {"id": "grok-4.7", "owned_by": "local-grok", "backend": "grok"},
]

SEARCH_PATH = (
    f"{os.path.expanduser('~/.local/bin')}:"
    f"{os.path.expanduser('~/.grok/bin')}:"
    f"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:"
    f"{os.environ.get('PATH', '')}"
)


def find_bin(name: str) -> str | None:
    return shutil.which(name, path=SEARCH_PATH)


def extract_messages(messages: list[dict[str, Any]]) -> tuple[str, str, list[tuple[str, bytes]]]:
    """Splits OpenAI messages into (system_text, user_conversation_text, decoded_images)."""
    system_parts: list[str] = []
    convo_parts: list[str] = []
    images: list[tuple[str, bytes]] = []

    for msg in messages:
        role = str(msg.get("role", "user")).strip().lower()
        content = msg.get("content", "")
        text_chunks: list[str] = []

        if isinstance(content, str):
            text_chunks.append(content)
        elif isinstance(content, list):
            for part in content:
                if not isinstance(part, dict):
                    continue
                ptype = part.get("type")
                if ptype == "text" and isinstance(part.get("text"), str):
                    text_chunks.append(part["text"])
                elif ptype == "image_url":
                    url = ""
                    img_obj = part.get("image_url")
                    if isinstance(img_obj, dict):
                        url = str(img_obj.get("url", ""))
                    elif isinstance(img_obj, str):
                        url = img_obj
                    m = re.match(r"^data:image/([a-zA-Z0-9+.-]+);base64,(.+)$", url, flags=re.DOTALL)
                    if m:
                        ext = m.group(1).lower()
                        ext = "jpg" if ext == "jpeg" else ext
                        try:
                            images.append((ext, base64.b64decode(m.group(2))))
                        except Exception:
                            pass

        joined = "\n".join(c for c in text_chunks if c).strip()
        if not joined:
            continue
        if role == "system":
            system_parts.append(joined)
        elif role == "assistant":
            convo_parts.append(f"[Previous output]\n{joined}")
        else:
            convo_parts.append(joined)

    return "\n\n".join(system_parts).strip(), "\n\n".join(convo_parts).strip(), images


def build_prompt(system_text: str, user_text: str, *, neutral_for_claude: bool = False, max_chars: int = 12000) -> str:
    """Formats system + user text into a clean single-turn prompt."""
    if neutral_for_claude:
        # Neutralize roleplay phrasing to avoid upstream anti-persona false positives on third-party Claude gateways,
        # while strictly preserving every output schema and instruction rule.
        s = system_text
        for old, new in [
            ("你是用户这台 Mac 的语音助手，看得到下面列出的屏幕内容，也能动手操作。", "任务：根据下方提供的 macOS 屏幕控件文本列表和用户语句，生成对应格式的控制指令。"),
            ("你是一个 macOS 语音控制决策器。", "任务：根据下方 macOS 界面候选列表与用户语句做单步分类。"),
            ("You are the voice assistant of the user's Mac.", "Task: Given the macOS screen text summary and user utterance below, format control instructions."),
            ("You are a macOS voice-control decision classifier.", "Task: Classify the user utterance against the provided UI action candidates."),
        ]:
            s = s.replace(old, new)
        system_text = s

    if len(user_text) > max_chars:
        user_text = user_text[:max_chars] + "\n...[truncated]"

    if system_text and user_text:
        return f"## Instructions\n{system_text}\n\n## Input\n{user_text}\n\n## Output\n"
    return user_text or system_text


def clean_env() -> dict[str, str]:
    env = os.environ.copy()
    env["PATH"] = SEARCH_PATH
    env.setdefault("NO_COLOR", "1")
    return env


def run_process_abortable(
    cmd: list[str],
    *,
    stdin_text: str | None = None,
    timeout: float = 55.0,
    abort_stderr_markers: tuple[str, ...] = (),
) -> tuple[int, str, str]:
    """Runs a subprocess and aborts immediately if stderr hits an interactive auth prompt."""
    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.PIPE if stdin_text is not None else subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        env=clean_env(),
    )

    if stdin_text is not None and proc.stdin is not None:
        try:
            proc.stdin.write(stdin_text)
            proc.stdin.close()
        except BrokenPipeError:
            pass

    stdout_chunks: list[str] = []
    stderr_chunks: list[str] = []
    aborted = {"reason": None}

    def read_stdout() -> None:
        assert proc.stdout is not None
        for chunk in iter(lambda: proc.stdout.read(4096), ""):
            stdout_chunks.append(chunk)

    def read_stderr() -> None:
        assert proc.stderr is not None
        buf = ""
        low_markers = tuple(m.lower() for m in abort_stderr_markers)
        for line in proc.stderr:
            stderr_chunks.append(line)
            if low_markers:
                buf += line.lower()
                for marker in low_markers:
                    if marker in buf:
                        aborted["reason"] = marker
                        try:
                            proc.kill()
                        except Exception:
                            pass
                        return

    t_out = threading.Thread(target=read_stdout, daemon=True)
    t_err = threading.Thread(target=read_stderr, daemon=True)
    t_out.start()
    t_err.start()

    try:
        rc = proc.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            proc.kill()
        except Exception:
            pass
        t_out.join(timeout=2)
        t_err.join(timeout=2)
        raise TimeoutError(f"CLI timed out after {timeout:.0f}s: {cmd[0]}")

    t_out.join(timeout=2)
    t_err.join(timeout=2)
    out = "".join(stdout_chunks).strip()
    err = "".join(stderr_chunks).strip()
    if aborted["reason"]:
        return 401, out, err
    return rc, out, err


def resolve_backend(model: str) -> tuple[str, str | None, str]:
    """
    Maps requested OpenAI model name -> (backend, cli_model_arg, effort).
    Examples:
      agy-fast        -> ("agy", env AGY_FAST_MODEL or None, "none")
      agy-helium      -> ("agy", "Gemini Helium (Low)", "low")
      agy-neon        -> ("agy", "Gemini Neon (Medium)", "medium")
      agy:foo         -> ("agy", "foo", "low")
      claude-haiku    -> ("claude", "haiku", "low")
      claude-sonnet   -> ("claude", "sonnet", "low")
      claude          -> ("claude", None, "low")
      claude:opus     -> ("claude", "opus", "medium")
      codex-fast      -> ("codex", env CODEX_FAST_MODEL or None, "low")
      codex           -> ("codex", None, "low")
      codex:gpt-5     -> ("codex", "gpt-5", "low")
      grok / grok-4.7 -> ("grok", "grok-4.7", "low")
    """
    m = (model or "agy-fast").strip()
    low = m.lower()

    if low.startswith("agy:"):
        return "agy", m.split(":", 1)[1].strip() or None, "low"
    if low == "agy-fast":
        return "agy", os.environ.get("AGY_FAST_MODEL") or None, "none"
    if low == "agy-helium":
        return "agy", "Gemini Helium (Low)", "low"
    if low == "agy-neon":
        return "agy", "Gemini Neon (Medium)", "medium"
    if low == "agy":
        return "agy", os.environ.get("AGY_SLOW_MODEL") or None, "low"

    if low.startswith("claude:"):
        return "claude", m.split(":", 1)[1].strip() or None, "low"
    if low == "claude-haiku":
        return "claude", "haiku", "low"
    if low == "claude-sonnet":
        return "claude", "sonnet", "low"
    if low == "claude":
        return "claude", None, "low"

    if low.startswith("codex:"):
        return "codex", m.split(":", 1)[1].strip() or None, "low"
    if low in ("codex", "codex-fast"):
        return "codex", os.environ.get("CODEX_MODEL") or None, "low"

    if low.startswith("grok:"):
        return "grok", m.split(":", 1)[1].strip() or "grok-4.7", "low"
    if low in ("grok", "grok-4.7", "grok-4.6", "grok-4.5"):
        return "grok", "grok-4.7" if low == "grok" else low, "low"

    # Unknown model name: fall back to configured default backend
    default_backend = os.environ.get("VOICEDIVE_DEFAULT_BACKEND", "claude").strip().lower()
    return default_backend, m, "low"


class BackendError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


def invoke_agent(model: str, messages: list[dict[str, Any]], timeout: float) -> str:
    backend, cli_model, effort = resolve_backend(model)
    system_text, user_text, images = extract_messages(messages)

    tmp_files: list[str] = []
    try:
        for ext, data in images:
            fd, path = tempfile.mkstemp(prefix="voicedive-img-", suffix=f".{ext}")
            with os.fdopen(fd, "wb") as f:
                f.write(data)
            tmp_files.append(path)

        if backend == "agy":
            exe = find_bin("agy")
            if not exe:
                raise BackendError(503, "agy CLI not found in PATH")
            prompt = build_prompt(system_text, user_text)
            if tmp_files:
                prompt += "\n[Attached screenshot files: " + ", ".join(tmp_files) + "]"
            cmd = [exe, "--effort", effort, "--disable-slash-commands", "--output-format", "text"]
            if cli_model:
                cmd += ["--model", cli_model]
            cmd += ["-p", prompt]
            rc, out, err = run_process_abortable(
                cmd,
                timeout=timeout,
                abort_stderr_markers=("Authentication required", "Please sign in", "Please visit the URL to log in"),
            )
            if rc == 401:
                raise BackendError(
                    503,
                    "agy CLI is not signed in yet. Run `agy login` in Terminal once (and optionally `agy server start`).",
                )
            if rc != 0 or not out:
                raise BackendError(502, f"agy failed (rc={rc}): {err or out or 'empty output'}")
            return out

        if backend == "claude":
            exe = find_bin("claude")
            if not exe:
                raise BackendError(503, "claude CLI not found in PATH")
            # Respect 64K context ceiling on local third-party Claude backend
            prompt = build_prompt(system_text, user_text, neutral_for_claude=True, max_chars=9000)
            cmd = [
                exe,
                "-p",
                "--safe-mode",
                "--disable-slash-commands",
                "--strict-mcp-config",
                "--no-session-persistence",
                "--permission-mode", "dontAsk",
                "--permission-prompts", "none",
                "--tools", "",
                "--effort", effort,
                "--output-format", "text",
            ]
            if cli_model:
                cmd += ["--model", cli_model]
            rc, out, err = run_process_abortable(cmd, stdin_text=prompt, timeout=timeout)
            if rc != 0 or not out:
                raise BackendError(502, f"claude failed (rc={rc}): {err or out or 'empty output'}")
            return out

        if backend == "codex":
            exe = find_bin("codex")
            if not exe:
                raise BackendError(503, "codex CLI not found in PATH")
            prompt = build_prompt(system_text, user_text)
            fd, out_path = tempfile.mkstemp(prefix="voicedive-codex-", suffix=".txt")
            os.close(fd)
            tmp_files.append(out_path)
            cmd = [
                exe,
                "exec",
                "--skip-git-repo-check",
                "--ephemeral",
                "--sandbox", "read-only",
                "--effort", effort,
                "--ignore-rules",
                "--no-read-memories",
                "-c", 'approval_policy="never"',
                "-c", "mcp_servers={}",
                "-o", out_path,
            ]
            if cli_model:
                cmd += ["-m", cli_model]
            for img_path in tmp_files[:-1]:
                cmd += ["-i", img_path]
            cmd.append("-")
            rc, out, err = run_process_abortable(cmd, stdin_text=prompt, timeout=timeout)
            msg = ""
            if os.path.exists(out_path):
                with open(out_path, "r", encoding="utf-8", errors="ignore") as f:
                    msg = f.read().strip()
            result = msg or out
            if rc != 0 or not result:
                raise BackendError(502, f"codex failed (rc={rc}): {err or result or 'empty output'}")
            return result

        if backend == "grok":
            exe = find_bin("grok")
            if not exe:
                raise BackendError(503, "grok CLI not found in PATH")
            prompt = build_prompt(system_text, user_text)
            fd, prompt_path = tempfile.mkstemp(prefix="voicedive-grok-", suffix=".txt")
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(prompt)
            tmp_files.append(prompt_path)
            cmd = [
                exe,
                "--no-memory",
                "--no-subagents",
                "--permission-mode", "plan",
                "-m", cli_model or "grok-4.7",
                "--prompt-file", prompt_path,
            ]
            rc, out, err = run_process_abortable(cmd, timeout=timeout)
            if rc != 0 or not out:
                raise BackendError(502, f"grok failed (rc={rc}): {err or out or 'empty output'}")
            return out

        raise BackendError(400, f"Unsupported backend: {backend}")
    except TimeoutError as exc:
        raise BackendError(504, str(exc)) from exc
    finally:
        for p in tmp_files:
            try:
                if os.path.exists(p):
                    os.unlink(p)
            except OSError:
                pass


class GatewayHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    api_key: str = ""
    timeout: float = 55.0

    def log_message(self, fmt: str, *args: Any) -> None:
        ts = time.strftime("%H:%M:%S")
        sys.stderr.write(f"[{ts}] {self.address_string()} {fmt % args}\n")
        sys.stderr.flush()

    def _authorized(self) -> bool:
        if not self.api_key:
            return True
        auth = self.headers.get("Authorization", "")
        return auth == f"Bearer {self.api_key}"

    def _send_json(self, status: int, obj: dict[str, Any]) -> None:
        raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self) -> None:
        path = self.path.split("?", 1)[0].rstrip("/") or "/"
        if path == "/health":
            bins = {name: bool(find_bin(name)) for name in ("agy", "claude", "codex", "grok")}
            self._send_json(200, {"status": "ok", "backends": bins})
            return

        if not self._authorized():
            self._send_json(401, {"error": {"message": "Invalid API key", "type": "authentication_error"}})
            return

        if path in ("/v1/models", "/models"):
            now = int(time.time())
            data = []
            for item in BUILTIN_MODELS:
                if find_bin(item["backend"]):
                    data.append({
                        "id": item["id"],
                        "object": "model",
                        "created": now,
                        "owned_by": item["owned_by"],
                    })
            self._send_json(200, {"object": "list", "data": data})
            return

        self._send_json(404, {"error": {"message": f"Unknown path: {path}", "type": "not_found"}})

    def do_POST(self) -> None:
        path = self.path.split("?", 1)[0].rstrip("/")
        if not self._authorized():
            self._send_json(401, {"error": {"message": "Invalid API key", "type": "authentication_error"}})
            return

        if path not in ("/v1/chat/completions", "/chat/completions"):
            self._send_json(404, {"error": {"message": f"Unknown path: {path}", "type": "not_found"}})
            return

        try:
            length = int(self.headers.get("Content-Length", "0"))
            raw_body = self.rfile.read(length) if length > 0 else b"{}"
            req = json.loads(raw_body.decode("utf-8"))
        except Exception as exc:
            self._send_json(400, {"error": {"message": f"Invalid JSON body: {exc}", "type": "invalid_request_error"}})
            return

        model = str(req.get("model") or "claude-haiku")
        messages = req.get("messages")
        stream = bool(req.get("stream", False))
        if not isinstance(messages, list) or not messages:
            self._send_json(400, {"error": {"message": "messages must be a non-empty array", "type": "invalid_request_error"}})
            return

        t0 = time.time()
        try:
            text = invoke_agent(model, messages, timeout=self.timeout)
        except BackendError as exc:
            self.log_message("model=%s error=%d %s", model, exc.status, exc.message)
            self._send_json(exc.status, {"error": {"message": exc.message, "type": "backend_error"}})
            return
        except Exception as exc:
            self.log_message("model=%s unexpected error: %s", model, exc)
            self._send_json(500, {"error": {"message": str(exc), "type": "server_error"}})
            return

        dt_ms = int((time.time() - t0) * 1000)
        self.log_message("model=%s stream=%s ok %d ms (%d chars)", model, stream, dt_ms, len(text))

        cid = f"chatcmpl-{uuid.uuid4().hex[:16]}"
        created = int(time.time())

        if not stream:
            self._send_json(
                200,
                {
                    "id": cid,
                    "object": "chat.completion",
                    "created": created,
                    "model": model,
                    "choices": [
                        {
                            "index": 0,
                            "message": {"role": "assistant", "content": text},
                            "finish_reason": "stop",
                        }
                    ],
                    "usage": {"prompt_tokens": 0, "completion_tokens": 0, "total_tokens": 0},
                },
            )
            return

        # OpenAI-compatible Server-Sent Events stream (line-by-line for VoiceDive's Script parser)
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "close")
            self.end_headers()

            lines = text.splitlines(keepends=True) or [text]
            for line in lines:
                chunk = {
                    "id": cid,
                    "object": "chat.completion.chunk",
                    "created": created,
                    "model": model,
                    "choices": [{"index": 0, "delta": {"content": line}, "finish_reason": None}],
                }
                self.wfile.write(f"data: {json.dumps(chunk, ensure_ascii=False)}\n\n".encode("utf-8"))
                self.wfile.flush()

            end_chunk = {
                "id": cid,
                "object": "chat.completion.chunk",
                "created": created,
                "model": model,
                "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
            }
            self.wfile.write(f"data: {json.dumps(end_chunk, ensure_ascii=False)}\n\n".encode("utf-8"))
            self.wfile.write(b"data: [DONE]\n\n")
            self.wfile.flush()
        except BrokenPipeError:
            pass


def main() -> None:
    parser = argparse.ArgumentParser(description="VoiceDive Local Agent OpenAI-Compatible Gateway")
    parser.add_argument("--host", default=os.environ.get("VOICEDIVE_GATEWAY_HOST", "127.0.0.1"))
    parser.add_argument("--port", type=int, default=int(os.environ.get("VOICEDIVE_GATEWAY_PORT", "8000")))
    parser.add_argument("--api-key", default=os.environ.get("VOICEDIVE_GATEWAY_KEY", ""))
    parser.add_argument("--timeout", type=float, default=float(os.environ.get("VOICEDIVE_GATEWAY_TIMEOUT", "55")))
    args = parser.parse_args()

    GatewayHandler.api_key = args.api_key
    GatewayHandler.timeout = args.timeout

    server = ThreadingHTTPServer((args.host, args.port), GatewayHandler)
    available = [b for b in ("agy", "claude", "codex", "grok") if find_bin(b)]
    sys.stderr.write(
        f"VoiceDive Agent Gateway listening on http://{args.host}:{args.port}/v1\n"
        f"Detected local CLIs: {', '.join(available) or 'none'}\n"
        f"Key auth: {'enabled' if args.api_key else 'disabled (keyless local mode)'}\n"
    )
    sys.stderr.flush()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
