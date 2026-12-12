import Foundation

/// 导出到 X Island 的准备目录，安装和启用由 Hermes 用户自行确认。
enum HermesPluginConfiguration {
    static let enableCommand = "hermes plugins enable xisland"

    static func files(bridgePath: String) throws -> [String: Data] {
        guard bridgePath.hasPrefix("/"),
              !bridgePath.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw IntegrationSetupArtifacts.PreparationError.invalidPath
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let literal = String(decoding: try encoder.encode(bridgePath), as: UTF8.self)
        let manifest = """
        name: xisland
        version: "1.0.0"
        description: Observe local Hermes turns and tool activity in X Island.
        provides_hooks:
          - pre_llm_call
          - on_tool_start
          - post_tool_call
          - on_session_end
        """
        let plugin = #"""
        """Local activity observer. Each callback returns None, including on bridge failure."""
        import atexit
        import json
        import queue
        import subprocess
        import threading

        BRIDGE = \#(literal)
        _pending = queue.Queue(maxsize=64)
        _start_lock = threading.Lock()
        _worker = None


        def _deliver():
            while True:
                payload = _pending.get()
                try:
                    if payload is None:
                        return
                    subprocess.run(
                        [BRIDGE, "--agent", "hermes", "--adapter", "hermes_plugin", "--hook", payload["event"]],
                        input=json.dumps(payload).encode("utf-8"),
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5, check=False,
                    )
                except (OSError, subprocess.TimeoutExpired):
                    pass
                finally:
                    _pending.task_done()


        def _stop():
            try:
                _pending.put_nowait(None)
            except queue.Full:
                pass
            _worker.join(timeout=5)


        def _enqueue(payload):
            # Keep bridge startup off the agent's hook thread. Preserve event order.
            global _worker
            try:
                with _start_lock:
                    if _worker is None:
                        worker = threading.Thread(target=_deliver, daemon=True, name="xisland-observer")
                        worker.start()
                        _worker = worker
                        atexit.register(_stop)
                    _pending.put_nowait(payload)
            except (RuntimeError, queue.Full):
                return


        def _observe(event, fields):
            session_id = fields.get("session_id")
            if not isinstance(session_id, str) or not session_id.strip():
                return
            payload = {"event": event, "session_id": session_id}
            for key in ("turn_id", "model"):
                if isinstance(fields.get(key), str):
                    payload[key] = fields[key]
            if event == "pre_llm_call":
                message = fields.get("user_message")
                if isinstance(message, str):
                    payload["prompt"] = message[:512]
            elif event in ("on_tool_start", "post_tool_call"):
                for key in ("tool_name", "tool_call_id"):
                    if not isinstance(fields.get(key), str) or not fields[key].strip():
                        return
                    payload[key] = fields[key]
                if event == "post_tool_call" and fields.get("status") in ("error", "failed", "blocked"):
                    payload["status"] = fields["status"]
            elif event == "on_session_end":
                for key in ("completed", "failed", "interrupted"):
                    if isinstance(fields.get(key), bool):
                        payload[key] = fields[key]
            _enqueue(payload)


        def _handler(event):
            return lambda **fields: _observe(event, fields)


        def register(ctx):
            for name in ("pre_llm_call", "on_tool_start", "post_tool_call", "on_session_end"):
                ctx.register_hook(name, _handler(name))
        """#
        let readme = """
        Hermes Agent → X Island

        1. 检查 xisland 目录中的 plugin.yaml、__init__.py 和桥接路径。
        2. 把整个 xisland 目录放入当前 Hermes 配置的 plugins 目录，默认为 ~/.hermes/plugins/。
           如已有同名目录，先核对来源并备份，保留你的修改。
        3. 在对应配置中运行 \(enableCommand)，按 Hermes 的提示完成审核，重启会话。
        4. 新建任务，核对 X Island 的 Hermes 活动。停用可运行 hermes plugins disable xisland。

        上报会话、轮次、模型、前 512 个提示字符、工具名、调用标识及结果状态。审批留在 Hermes。
        Review the files, copy the xisland folder into the active profile's plugins directory,
        run \(enableCommand), review the prompt and restart Hermes.
        The local observer reports IDs, model, up to 512 prompt characters, tool names and outcomes.
        Approvals stay in Hermes. To disable it, run hermes plugins disable xisland.
        """
        return ["xisland/plugin.yaml": Data(manifest.utf8),
                "xisland/__init__.py": Data(plugin.utf8),
                "README.txt": Data(readme.utf8)]
    }
}
