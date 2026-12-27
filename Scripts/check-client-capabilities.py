#!/usr/bin/env python3
"""校验客户端的证据与可读矩阵。实际的 AgentType 和写入事件由 Swift 测试核对。"""
import argparse
import json
from pathlib import Path
import re
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
DOCS = ROOT / "docs/compatibility"
INDEX = DOCS / "client-capabilities.json"
REPORT = INDEX.with_suffix(".md")
FOLLOW_UP = {"session": "原会话发送", "handoff": "复制并打开", "copy": "复制"}
ACTIONS = {
    "allow": "允许", "deny": "拒绝", "reason": "拒绝理由", "defer": "交回原生",
    "edit": "修改参数", "sessionRule": "本会话规则", "interrupt": "结束本轮",
    "question": "问答", "plan": "计划审查",
}
CHANNELS = {"hook": "原生 hooks", "plugin": "插件", "extension": "扩展", "connector": "MCP 连接器",
            "notify": "进程通知", "jsonrpc": "JSON-RPC 代理", "acp": "ACP 代理",
            "file_report": "本机文件上报"}
SCOPE = {"direct": "直接", "partial": "部分", "indirect": "间接"}
NATIVE = {"not_run": "待实测", "discovery": "仅发现", "lifecycle": "仅生命周期",
          "app_detected": "仅识别应用", "bundled_read": "随包 CLI 实读",
          "local_read": "本地实读", "version_only": "仅版本", "trust_required": "待信任", "timeout": "超时"}


def check(ok, message):
    if not ok:
        raise SystemExit(message)


def validate(rows, test_log):
    check(len(rows) == len({row["id"] for row in rows}) == 32, "客户端缺失或重复")
    declarations = set()
    for source in (ROOT / "Tests/TowerIslandTests").glob("*.swift"):
        declarations.update(re.findall(r"\bclass\s+(\w+)\s*:\s*XCTestCase\b", source.read_text()))
    passed = None
    if test_log:
        log = test_log.read_text()
        passed = set(re.findall(r"Test Case '-\[(?:\w+\.)?(\w+) test\w+\]' passed", log))
        check(passed and not re.search(r"Test Suite .* failed at", log), "请提供本轮完整通过的 XCTest 日志")
    for row in rows:
        name = row["id"]
        for key in ("client", "route", "official", "evidence", "limitations", "nextCheck"):
            check(row[key].strip() and "|" not in row[key], f"{name} 缺少或无法显示 {key}")
        check(row["sources"] and all(urlsplit(u).scheme == "https" and urlsplit(u).hostname
                                     for u in row["sources"]), f"{name} 缺少公开资料")
        check(row["channel"] in CHANNELS, f"{name} 缺少接入通道")
        check(row.get("followUp") in FOLLOW_UP, f"{name} 缺少快捷回复能力")
        check(row["signals"] and (DOCS / row["guide"]).is_file(), f"{name} 缺事件或独立指南")
        check(row["complete"] is False and row["currentNative"] in NATIVE, f"{name} 验收范围不明确")
        check(row["sourceScope"] in SCOPE and set(row["decisions"]) <= ACTIONS.keys(), f"{name} 协议不明确")
        suites = set(row["suites"])
        check(suites and suites <= declarations, f"{name} 缺回归类 {suites - declarations}")
        if passed is not None:
            check(suites <= passed, f"{name} 有未实际通过的测试类 {suites - passed}")


def render(data):
    rows = data["clients"]
    lines = [
        "# X Island 客户端能力矩阵",
        "",
        f'核对日期 {data["checkedAt"]}。适用平台 {data["platform"]}。{data["scope"]}',
        "",
        "## 如何读这张表",
        "",
        "- **公开依据**按覆盖程度区分。直接表示官方文档或源码说明了使用的接口。部分表示只覆盖某版、某一端或部分字段。间接表示只找到平台或标准协议，缺少客户端专属事件合同。",
        "- **本轮原生**记录当前证据。仅版本表示只调用版本或帮助命令。仅发现表示客户端已列出配置。仅生命周期表示收到了真实的开始、结束事件。本地实读表示客户端用本机固定响应执行了真实文件读取。随包 CLI 实读不证明桌面窗口已同步。待信任、超时、待实测都没有通过本轮活动验收。",
        "- **岛上操作**表示已有代码和回归用例。原客户端仍可能要求确认。仅观察包括只显示等待状态的入口。",
        "- **[快捷回复](quick-reply.md)** 列出当前源码支持的最高能力。直发需要当前会话的有效回执通道。缺少通道时只提供复制或精确跳转。本轮原生一栏仍指活动验收，续聊证据见快捷回复说明。",
        "- 「已接入」要求收到匹配当前接入定义的活动。安装、写文件、导出插件、信任命令各自只证明一个步骤。没有一项据此认定为全版本、全功能兼容。",
        "",
        "[12 月 26 日离线验证](offline-acceptance-2026-12-26.md) · [早期验证记录](validation-2026-12-13.md) · [机器可读清单](client-capabilities.json) · [历史接入记录](README.md)",
        "",
        "| 客户端与指南 | 接入方式 | 岛上操作 | 快捷回复 | 公开依据 | 本轮原生 |",
        "| --- | --- | --- | --- | --- | --- |",
    ]
    for row in rows:
        actions = "、".join(ACTIONS[action] for action in row["decisions"]) or "仅观察"
        lines.append(f'| [{row["client"]}]({row["guide"]}) | {CHANNELS[row["channel"]]} · {row["route"]} | {actions} | '
                     f'{FOLLOW_UP[row["followUp"]]} | {SCOPE[row["sourceScope"]]} | {NATIVE[row["currentNative"]]} |')
    lines += ["", "## 逐项依据与验收", "",
              "信号列出 X Island 实际配置的事件或插件与包装器的代表性消息。多运行时按各自的指南拆分。", ""]
    for row in rows:
        sources = " · ".join(f"[{urlsplit(link).hostname}]({link})" for link in row["sources"])
        signals = "、".join(f"`{x}`" for x in row["signals"])
        suites = "、".join(f"`{x}`" for x in row["suites"])
        lines += [
            f'### {row["client"]}', "",
            f'{row["official"]} {sources}', "",
            f'- **信号**　{signals}',
            f'- **已有证据**　{row["evidence"]}',
            f'- **限制**　{row["limitations"]}',
            f'- **下一步**　{row["nextCheck"]}',
            f'- **回归**　{suites}', "",
        ]
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write", action="store_true", help="从 JSON 更新 Markdown")
    parser.add_argument("--swift-log", type=Path, help="进一步核对每个测试类至少实际通过一项")
    args = parser.parse_args()
    data = json.loads(INDEX.read_text())
    validate(data["clients"], args.swift_log)
    expected = render(data)
    if args.write:
        REPORT.write_text(expected)
    check(REPORT.is_file() and REPORT.read_text() == expected,
          "能力矩阵已过期，请执行 python3 -B Scripts/check-client-capabilities.py --write")
    print(f'客户端矩阵通过，共 {len(data["clients"])} 款。')


if __name__ == "__main__":
    main()
