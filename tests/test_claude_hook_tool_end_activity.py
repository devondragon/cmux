#!/usr/bin/env python3
"""Fork: DMX-5. Claude tool-call starts and ends reach cmux with their tool-call ID.

The sidebar "Quiet" badge counts a tool call as open from its PreToolUse to its
PostToolUse or PostToolUseFailure, matched by `tool_use_id`. These checks run
the built CLI against a fake app socket:

1. `claude-hook post-tool-use` journals the event as an observation (no phase,
   no status, no Feed item) with the real event name and the tool-call ID, so a
   failed tool call closes its ID instead of opening one.
2. The Feed telemetry copy of a tool start carries the same ID as
   `request_id`, so a subagent's `agent_id` is never recorded as a tool call.
3. An oversized tool-end payload keeps its `tool_use_id` when the queue
   compacts it.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_cli_hook_enqueue_wall_clock import FakeAppSocket, hook_environment, resolve_cmux_cli  # noqa: E402

WORKSPACE = "11111111-1111-1111-1111-111111111111"
SURFACE = "22222222-2222-2222-2222-222222222222"
CAPABILITY_PREFIX = "_cmux_capability_v1 "


class RecordingApp(FakeAppSocket):
    """Answers v1 text commands too, resolves the hook's surface, and records every line."""

    def __init__(self) -> None:
        super().__init__(enqueue_replies=True)
        self.lines: list[str] = []

    def _reply(self, line: bytes) -> bytes | None:
        text = line.decode(errors="replace")
        if text.startswith(CAPABILITY_PREFIX):
            parts = text.split(" ", 2)
            text = parts[2] if len(parts) == 3 else ""
        with self.lock:
            self.lines.append(text)
        if text.startswith("auth "):
            return b"OK\n"
        try:
            request = json.loads(text)
        except json.JSONDecodeError:
            return b"OK\n"
        if not isinstance(request, dict):
            return b"OK\n"
        with self.lock:
            self.requests.append(request)
        result: dict = {}
        if request.get("method") == "agent.resolve_delivery_target":
            result = {"source": "surface", "workspace_id": WORKSPACE, "surface_id": SURFACE}
        return json.dumps({"id": request.get("id"), "ok": True, "result": result}).encode() + b"\n"

    def journal_drafts(self) -> list[dict]:
        drafts = []
        with self.lock:
            for text in self.lines:
                if text.startswith("agent_journal_append "):
                    drafts.append(json.loads(text[len("agent_journal_append "):]))
        return drafts

    def feed_events(self) -> list[dict]:
        with self.lock:
            return [
                request["params"]["event"]
                for request in self.requests
                if request.get("method") == "feed.push"
            ]

    def status_lines(self) -> list[str]:
        with self.lock:
            return [text for text in self.lines if text.startswith("set_status ")]


def run_cli(cli: str, app: RecordingApp, args: list[str], payload: dict) -> subprocess.CompletedProcess:
    result = subprocess.run(
        [cli, "--socket", app.path, *args],
        input=json.dumps(payload),
        text=True,
        env=hook_environment(app.path),
        capture_output=True,
        timeout=30,
    )
    time.sleep(0.3)
    return result


def test_tool_end_is_journaled_as_an_observation(cli: str, failures: list[str]) -> None:
    with RecordingApp() as app:
        run_cli(cli, app, ["claude-hook", "post-tool-use"], {
            "session_id": "sess-end",
            "hook_event_name": "PostToolUseFailure",
            "tool_name": "Bash",
            "tool_use_id": "toolu_fail",
            "tool_input": {"command": "false"},
            "error": "Exit code 1",
        })
        drafts = app.journal_drafts()
        if len(drafts) != 1:
            failures.append(f"post-tool-use: expected one journal event, got {drafts}")
            return
        draft = drafts[0]
        if draft.get("native_event") != "PostToolUseFailure":
            failures.append(f"post-tool-use: native_event should be PostToolUseFailure, got {draft.get('native_event')}")
        if (draft.get("attention") or {}).get("requestIdentity") != "toolu_fail":
            failures.append(f"post-tool-use: tool-call ID missing, got {draft.get('attention')}")
        if "declared_phase" in draft:
            failures.append(f"post-tool-use: must not assert a phase, got {draft.get('declared_phase')}")
        if draft.get("kind") != "agent.state.changed":
            failures.append(f"post-tool-use: kind should be agent.state.changed, got {draft.get('kind')}")
        if app.feed_events():
            failures.append(f"post-tool-use: must not create Feed items, got {app.feed_events()}")
        if app.status_lines():
            failures.append(f"post-tool-use: must not set status, got {app.status_lines()}")


def test_tool_start_feed_copy_carries_the_tool_call_id(cli: str, failures: list[str]) -> None:
    with RecordingApp() as app:
        run_cli(cli, app, ["claude-hook", "pre-tool-use"], {
            "session_id": "sess-start",
            "hook_event_name": "PreToolUse",
            "tool_name": "Bash",
            "tool_use_id": "toolu_start",
            "agent_id": "agent-sub-1",
            "tool_input": {"command": "ls"},
        })
        starts = [event for event in app.feed_events() if event.get("hook_event_name") == "PreToolUse"]
        if not starts:
            failures.append(f"pre-tool-use: expected a Feed telemetry copy, got {app.feed_events()}")
        elif starts[0].get("request_id") != "toolu_start":
            failures.append(f"pre-tool-use: Feed copy request_id should be toolu_start, got {starts[0].get('request_id')}")


def test_oversized_tool_end_keeps_its_tool_call_id(cli: str, failures: list[str]) -> None:
    with RecordingApp() as app:
        run_cli(cli, app, ["hooks", "enqueue", "claude", "post-tool-use"], {
            "session_id": "sess-big",
            "hook_event_name": "PostToolUse",
            "tool_name": "Bash",
            "tool_use_id": "toolu_big",
            "tool_input": {"command": "cat big.log"},
            "tool_response": {"stdout": "x" * 70_000},
        })
        payloads = app.enqueue_payloads()
        if not payloads:
            failures.append("enqueue: expected an agent.hook.enqueue request")
            return
        try:
            enqueued = json.loads(payloads[0])
        except json.JSONDecodeError:
            failures.append(f"enqueue: payload is not JSON: {payloads[0][:200]}")
            return
        if enqueued.get("tool_use_id") != "toolu_big":
            failures.append(f"enqueue: compacted payload lost tool_use_id, keys {sorted(enqueued)}")


def main() -> int:
    cli = resolve_cmux_cli()
    failures: list[str] = []
    test_tool_end_is_journaled_as_an_observation(cli, failures)
    test_tool_start_feed_copy_carries_the_tool_call_id(cli, failures)
    test_oversized_tool_end_keeps_its_tool_call_id(cli, failures)
    if failures:
        print("FAIL: claude tool-end activity checks failed")
        for failure in failures:
            print(f"- {failure}")
        return 1
    print("PASS: claude tool starts and ends reach cmux with their tool-call ID")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
