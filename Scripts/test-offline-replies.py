#!/usr/bin/env python3
"""macOS 本机客户端续聊验收。只读测试夹具，客户端无外网，正式身份校验不降级。"""

from __future__ import annotations

import argparse
import base64
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from typing import Any
import uuid

REPO = Path(__file__).resolve().parents[1]
WORKBUDDY = Path("/Applications/WorkBuddy.app/Contents/Resources/app.asar.unpacked/cli/dist/codebuddy-lite-wb.mjs")
IMAGE = REPO / "windows/src-tauri/icons/32x32.png"
PATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
TEXT = "Fixed local marker response."
KEY = "local-test-only"
CLIENTS = ("codex", "claude_code", "workbuddy")
Frame = dict[str, Any]


def check(ok: object, reason: str) -> None:
    if not ok:
        raise RuntimeError(reason)


def configure(agent: str, root: Path, base: str) -> tuple[dict[str, str], list[str], list[str]]:
    env = dict(PATH=PATH, HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root),
               XDG_CONFIG_HOME=str(root / "config"), XDG_CACHE_HOME=str(root / "cache"),
               XDG_DATA_HOME=str(root / "data"), XDG_STATE_HOME=str(root / "state"),
               X_ISLAND_TEST_MODE="1", X_ISLAND_TEST_RUNTIME_DIR=str(root), X_ISLAND_TEST_ENFORCE_PEER_AUTH="1",
               DISABLE_TELEMETRY="1", DISABLE_AUTOUPDATER="1", DISABLE_ERROR_REPORTING="1",
               NO_OPEN_BROWSER="1", NO_COLOR="1", TERM="dumb", DO_NOT_TRACK="1")
    name = {"codex": "codex", "claude_code": "claude", "workbuddy": "node"}[agent]
    binary = shutil.which(name)
    check(binary, f"没有找到本机 {name}，未尝试安装")
    client = [str(binary)]
    if agent == "codex":
        profile = root / "codex-profile"
        profile.mkdir()
        env.update(CODEX_HOME=str(profile), NO_PROXY="127.0.0.1,localhost")
        (profile / "config.toml").write_text(f'''model_provider = "xi_local"
model = "gpt-5.4"
[model_providers.xi_local]
name = "Local Test"
base_url = "{base}/v1"
wire_api = "responses"
requires_openai_auth = false
request_max_retries = 0
stream_max_retries = 0
''')
        return env, client, ["exec", "--json", "--skip-git-repo-check", "--sandbox", "read-only"]

    if agent == "claude_code":
        (root / "claude").mkdir()
        env.update(CLAUDE_CONFIG_DIR=str(root / "claude"), ANTHROPIC_BASE_URL=base,
                   ANTHROPIC_API_KEY=KEY, CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY="1",
                   CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1")
        model = "claude-sonnet-4-5"
    else:
        check(WORKBUDDY.is_file(), "找不到 WorkBuddy.app 随包 CLI")
        client.append(str(WORKBUDDY))
        profile = root / ".workbuddy"
        profile.mkdir()
        url = base + "/v1/chat/completions"
        env.update(CODEBUDDY_CONFIG_DIR=str(profile), CODEBUDDY_BASE_URL=url,
                   CODEBUDDY_API_KEY=KEY, CODEBUDDY_DISABLE_TELEMETRY="1")
        model = "xi-fixture"
        (profile / "models.json").write_text(json.dumps({
            "models": [{"id": model, "name": "fixture", "vendor": "openai", "apiKey": KEY, "url": url,
                        "maxInputTokens": 128000, "maxOutputTokens": 4096, "supportsToolCall": True}],
            "availableModels": [model],
        }))
        client.extend(["--plugin-dir", str(root / "plugin")])
    client.extend(["--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}', "--model", model,
                   "--setting-sources", "user"])
    return env, client, ["-p", "--tools", "Read", "--output-format", "stream-json", "--verbose"]


def claude_events(model: str, file: Path | None) -> list[tuple[str, Frame]]:
    start = {"id": "msg_" + uuid.uuid4().hex, "type": "message", "role": "assistant",
             "content": [], "model": model, "stop_reason": None, "stop_sequence": None,
             "usage": {"input_tokens": 10, "output_tokens": 1}}
    if file:
        block = {"type": "tool_use", "name": "Read", "id": "toolu_xi_read", "input": {}}
        delta = {"type": "input_json_delta", "partial_json": json.dumps({"file_path": str(file)})}
    else:
        block = {"type": "text", "text": ""}
        delta = {"type": "text_delta", "text": TEXT}
    reason = "tool_use" if file else "end_turn"
    rows = [("message_start", {"message": start}), ("content_block_start", {"index": 0, "content_block": block}),
            ("content_block_delta", {"index": 0, "delta": delta}), ("content_block_stop", {"index": 0}),
            ("message_delta", {"delta": {"stop_reason": reason, "stop_sequence": None}, "usage": {"output_tokens": 7}}),
            ("message_stop", {})]
    return [(name, {"type": name, **fields}) for name, fields in rows]


def workbuddy_events(model: str, file: Path | None) -> list[tuple[str, Frame | str]]:
    delta: Frame = {"role": "assistant", "content": TEXT}
    if file:
        call = {"name": "Read", "arguments": json.dumps({"file_path": str(file)})}
        delta = {"role": "assistant", "content": None, "tool_calls": [
            {"index": 0, "id": "call_xi_read", "type": "function", "function": call}]}
    start = {"id": "chatcmpl_" + uuid.uuid4().hex, "object": "chat.completion.chunk",
             "model": model, "created": int(time.time())}
    return [("", {**start, "choices": [{"index": 0, "delta": delta, "finish_reason": None}]}),
            ("", {**start, "choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls" if file else "stop"}]}),
            ("", "[DONE]")]


def codex_events(model: str, file: Path | None) -> list[tuple[str, Frame]]:
    # 使用客户端内置的只读工具，保留 macOS 外层网络隔离和 Codex 自身的只读沙箱。
    if file:
        item = {"type": "function_call", "id": "fc_read", "call_id": "call_read", "name": "view_image",
                "arguments": json.dumps({"path": str(file)})}
        empty = {**item, "arguments": ""}
        delta = ("response.function_call_arguments.delta", {"delta": item["arguments"]})
    else:
        item = {"type": "message", "id": "msg_" + uuid.uuid4().hex, "role": "assistant",
                "content": [{"type": "output_text", "text": TEXT}], "phase": "final_answer"}
        empty = {**item, "content": []}
        delta = ("response.output_text.delta", {"delta": TEXT, "content_index": 0})
    response = {"id": "resp_" + uuid.uuid4().hex, "object": "response", "model": model,
                "output": [item], "status": "completed", "usage": {"input_tokens": 8, "output_tokens": 5, "total_tokens": 13}}
    rows = [("response.created", {"response": {**response, "status": "in_progress", "output": []}}),
            ("response.output_item.added", {"output_index": 0, "item": empty}),
            (delta[0], {**delta[1], "item_id": item["id"], "output_index": 0}),
            ("response.output_item.done", {"output_index": 0, "item": item}),
            ("response.completed", {"response": response})]
    return [(name, {"type": name, **fields}) for name, fields in rows]


def responder(agent: str, fixture: Path, requests: list[str]) -> type[BaseHTTPRequestHandler]:
    endpoint = {"workbuddy": "/chat/completions", "codex": "/responses", "claude_code": "/messages"}[agent]
    events = {"workbuddy": workbuddy_events, "codex": codex_events, "claude_code": claude_events}[agent]

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args: object) -> None:
            pass

        def do_POST(self) -> None:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 8_388_608 or not self.path.split("?")[0].endswith(endpoint) or len(requests) >= 6:
                return self.send_error(400)
            body = json.loads(self.rfile.read(length))
            inputs = json.dumps(body.get("messages") or body.get("input") or [])
            if "XI_TEST_" not in inputs or not body.get("stream"):
                return self.send_error(400)
            first = not requests and "XI_TEST_A" in inputs
            requests.append(inputs)
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for event, frame in events(body["model"], fixture if first else None):
                prefix = f"event: {event}\n" if event else ""
                data = frame if isinstance(frame, str) else json.dumps(frame)
                self.wfile.write(f"{prefix}data: {data}\n\n".encode())

    return Handler

def sandbox(root: Path, port: int, agent: str) -> list[str]:
    profile = root / "client.sb"
    # WorkBuddy 和 Codex 还会在本地启动临时监听器。模型服务端口由本次测试分配。
    local = "*" if agent in ("codex", "workbuddy") else str(port)
    home = Path.home()
    protected = [home / item for item in (".codex", ".claude", ".cursor", ".gemini", ".codebuddy",
                                            ".workbuddy", ".xisland", ".ssh", "Library/Keychains")]
    excluded = " ".join(f"(subpath {json.dumps(str(path))})" for path in protected)
    profile.write_text(f"""(version 1)
(allow default)
(deny network*)
(allow network-bind network-inbound (local tcp "localhost:*"))
(allow network-bind network-inbound (local unix-socket (subpath "{root}")))
(allow network-outbound (remote tcp "localhost:{local}"))
(allow network-outbound (remote unix-socket (path "{root}/di.sock")))
(deny file-write* (subpath "/Applications") (subpath "/Users") (subpath "/Volumes"))
(deny file-read* {excluded})
""")
    return ["/usr/bin/sandbox-exec", "-f", str(profile)]


def start_session(root: Path, command: list[str], env: dict[str, str], agent: str, name: str) -> str:
    prompt = ("XI_TEST_A read " + ("fixture.png" if agent == "codex" else "fixture.txt") + " once."
              if name == "A" else f"XI_TEST_{name} reply briefly without a tool.")
    with (root / f"{name}.err").open("wb") as log:
        result = subprocess.run(command + [prompt], cwd=root / "project", env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=log, timeout=35)
    check(result.returncode == 0 and TEXT.encode() in result.stdout, f"会话 {name} 未收到固定响应")
    key = "thread_id" if agent == "codex" else "session_id"
    ids = set()
    for line in result.stdout.splitlines():
        if line.startswith(b"{"):
            frame = json.loads(line)
            if key in frame:
                ids.add(str(uuid.UUID(frame[key])))
    check(len(ids) == 1, "没有得到唯一的原生会话标识")
    return ids.pop()


def codex_turn(profile: Path, session: str) -> str:
    files = list((profile / "sessions").glob(f"**/*{session}.jsonl"))
    check(len(files) == 1, "未找到独立的 Codex 线程记录")
    frames = [json.loads(line) for line in files[0].read_text().splitlines()]
    turns = [row["payload"]["turn_id"] for row in frames
             if row["type"] == "event_msg" and row["payload"].get("type") == "task_complete"]
    check(len(turns) == 1, "Codex 线程没有唯一完成回合")
    return turns[0]


def check_read(root: Path, entry: list[str], env: dict[str, str], requests: list[str], decision: str) -> Frame:
    # 仅允许测试目录的单次 Read，不授予会话级或全局权限。
    command = entry + ["-p", "--tools", "Read", "--permission-mode", "manual", "--permission-prompt-tool", "stdio",
                       "--max-turns", "2", "--verbose", "--input-format", "stream-json", "--output-format", "stream-json"]
    packets = [{"type": "control_request", "request_id": "xi-init", "request": {"subtype": "initialize"}},
               {"type": "user", "message": {"role": "user", "content": "XI_TEST_A read fixture.txt once."},
                "parent_tool_use_id": None, "session_id": ""}]
    # SDK 的输入流必须保持到原生请求被处理。提前关闭 stdin 只会触发本地取消。
    output = root / "decision.out"
    with (root / "decision.err").open("wb") as log, output.open("wb") as stream:
        task = subprocess.Popen(command, cwd=root / "project", env=env, stdin=subprocess.PIPE, stdout=stream, stderr=log)
        try:
            for packet, marker in zip(packets, (b'"control_response"', b'"result"')):
                task.stdin.write(json.dumps(packet).encode() + b"\n")
                task.stdin.flush()
                for _ in range(420):
                    if task.poll() is not None or (b'"type":' + marker) in output.read_bytes():
                        break
                    time.sleep(0.05)
            task.stdin.close()
            check(task.wait(timeout=8) == 0 and TEXT.encode() in output.read_bytes(), "客户端未完成本地审批测试")
        finally:
            if task.poll() is None:
                task.terminate()
                task.wait(timeout=8)
    frames = [json.loads(line) for line in output.read_text().splitlines()]
    asks = [f for f in frames if f.get("type") == "control_request" and f["request"].get("tool_name") == "Read"]
    check(len(asks) == 1 and asks[0]["request"]["input"] == {"file_path": str(root / "project/fixture.txt")},
          "没有收到唯一且匹配的读取请求")
    check(any(f.get("type") == "control_cancel_request" and f["request_id"] == asks[0]["request_id"]
              for f in frames), "客户端没有撤销备用确认")
    check(len(requests) == 2, "测试轮请求数不符")
    allowed = decision == "allow"
    check(("XI_OFFLINE_FILE" in requests[1]) == allowed and ("XI_TEST_DENIED" in requests[1]) != allowed,
          "缺少原客户端的预期结果")
    return {"agent": "claude_code", "modelRequests": 2, "nativeReadDecision": decision,
            "fileContentReturned": allowed, "nativeFallbackDismissed": True}


def wait_for_receiver(process: subprocess.Popen, root: Path, signal: str) -> None:
    for _ in range(200):
        if (root / signal).is_file() or process.poll() is not None:
            break
        time.sleep(0.05)
    check((root / signal).is_file() and (root / "di.sock").is_socket(), "隔离的 X Island 接收器未就绪")


def run(agent: str, scratch: Path, decision: str | None = None) -> Frame:
    suite = scratch / "debug/XIslandTests.xctest"
    check(suite.is_dir() and (scratch / "debug/DIBridge").is_file(), "请先构建 Swift 测试与桥接程序")
    root = Path(tempfile.mkdtemp(prefix=f"xi-native-{agent}-", dir="/private/tmp"))
    print(f"{agent} 独立验收目录 {root}", flush=True)
    folder = root / "project"
    folder.mkdir()
    fixture = folder / ("fixture.png" if agent == "codex" else "fixture.txt")
    fixture.write_bytes(IMAGE.read_bytes() if agent == "codex" else b"XI_OFFLINE_FILE")
    requests: list[str] = []
    with ThreadingHTTPServer(("127.0.0.1", 0), responder(agent, fixture, requests)) as server:
        env, client, start = configure(agent, root, f"http://127.0.0.1:{server.server_port}")
        entry = sandbox(root, server.server_port, agent) + client
        reply = entry + ([] if agent == "codex" else ["--tools", ""])
        wrapper = root / "offline-client"
        command = ["/usr/bin/env", "-i", *(f"{k}={v}" for k, v in env.items()), *reply]
        wrapper.write_text("#!/bin/sh\nexec " + shlex.join(command) + ' "$@" 2>' + str(root / "reply.err") + "\n")
        wrapper.chmod(0o700)
        xctest = ["/usr/bin/xcrun", "xctest", "-XCTest", "XIslandTests.OfflineReplyClientTests/testOfflineNativePair",
                  str(suite.resolve())]
        test_env = {**env, "X_ISLAND_REPLY_PAIR_ROOT": str(root), "X_ISLAND_REPLY_AGENT": agent,
                    "X_ISLAND_TEST_DEFAULTS_SUITE": "dev.xisland.tests." + root.name}
        if decision:
            test_env["X_ISLAND_REPLY_DECISION"] = decision
        threading.Thread(target=server.serve_forever, daemon=True).start()
        with (root / "swift.log").open("wb") as log:
            process = subprocess.Popen(xctest, env=test_env, stdout=log, stderr=log, cwd=root)
            try:
                wait_for_receiver(process, root, "ready")
                if decision:
                    report = check_read(root, entry, env, requests, decision)
                    check(process.wait(timeout=25) == 0 and (root / "decision.done").is_file(), "审批后未正确结束")
                    return report
                first = start_session(root, entry + start, env, agent, "A")
                second = start_session(root, entry + start, env, agent, "B")
                check(first != second, "客户端复用了第一条会话")
                pair = {"first": first, "second": second}
                if agent == "codex":
                    pair["turn"] = codex_turn(Path(env["CODEX_HOME"]), first)
                tmp = root / "pair.tmp"
                tmp.write_text(json.dumps(pair))
                tmp.rename(root / "pair.json")
                check(process.wait(timeout=62) == 0, "原会话接收或投递未通过，请查阅隔离目录的 swift.log")
                # 重新启动接收进程，沿用上一阶段的临时配置和历史。不要重新生成插件或 hooks。
                test_env["X_ISLAND_REPLY_RESTART"] = "1"
                process = subprocess.Popen(xctest, env=test_env, stdout=log, stderr=log, cwd=root)
                if agent != "codex":
                    wait_for_receiver(process, root, "reopened")
                    fresh = start_session(root, entry + start, env, agent, "C")
                    check(fresh not in (first, second), "重启后复用了原会话")
                check(process.wait(timeout=38) == 0, "重启后未恢复隔离会话或收到新活动")
                if agent != "codex":
                    key = base64.b64encode(fresh.encode()).decode() if agent == "workbuddy" else fresh
                    check((root / "new-session").read_text() == f"{agent}-{key}", "重启后新会话标识错误")
            finally:
                if process.poll() is None:
                    process.terminate()
                    process.wait(timeout=8)
                server.shutdown()

    check(len(requests) == (4 if agent == "codex" else 5), "模型请求次数不符合预期")
    if agent != "codex":
        check("XI_TEST_C" in requests[4] and "XI_TEST_A" not in requests[4], "重启后新会话内容异常")
    marker = base64.b64encode(fixture.read_bytes()).decode() if agent == "codex" else "XI_OFFLINE_FILE"
    check(marker in requests[1], "第二次请求未包含实际测试文件的完整内容")
    check("XI_TEST_B" in requests[2] and "XI_TEST_A" not in requests[2], "会话 B 混入了 A")
    follow = [item for item in requests if "XI_TEST_FOLLOW" in item]
    check(len(follow) == 1 and "XI_TEST_A" in follow[0] and "XI_TEST_B" not in follow[0], "续聊内容不匹配")
    report = json.loads((root / "delivery.json").read_text())
    check(report["agent"] == agent and report["receipt"] is True, "回执与客户端不一致")
    report.update(modelRequests=len(requests), onlyOriginalSession=True, toolRead=True,
                  isolatedHistoryReopened=True, newNativeTaskAfterRestart=agent != "codex",
                  fixtureSHA256=hashlib.sha256(fixture.read_bytes()).hexdigest(),
                  bridgeSHA256=hashlib.sha256((root / "bin/di-bridge").read_bytes()).hexdigest())
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scratch-path", type=Path, required=True)
    parser.add_argument("--client", choices=CLIENTS, action="append")
    parser.add_argument("--claude-decision", choices=("allow", "deny"), help="单独验证测试夹具 Read 的审批回传")
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    check(sys.platform == "darwin" and Path("/usr/bin/sandbox-exec").is_file(), "需要支持本机沙箱的 macOS")
    os.umask(0o077)
    check(not args.report.exists(), "请为本轮验收选择新的报告文件")
    results = []
    check(not (args.client and args.claude_decision), "请单独运行审批回传测试")
    for agent in dict.fromkeys(["claude_code"] if args.claude_decision else args.client or CLIENTS):
        report = run(agent, args.scratch_path.resolve(strict=True), decision=args.claude_decision)
        results.append(report)
        print(json.dumps(report, ensure_ascii=False), flush=True)
    with args.report.open("x") as output:
        json.dump({"mode": "local-fixed-response", "clients": results}, output, indent=2)
        output.write("\n")


if __name__ == "__main__":
    main()
