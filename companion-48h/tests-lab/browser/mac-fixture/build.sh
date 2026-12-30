#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="${1:?需要指定测试可执行文件路径}"
test ! -e "$out" || { echo "请使用新的输出路径" >&2; exit 1; }
cd "$here/../../../mac-host/Sources/XIslandMacHost"
# 可选的二进制框架只从调用方已经构建出的 SwiftPM 产品目录读取。
if [[ -n "${XI_RTC_FRAMEWORK_DIR:-}" ]]; then
  test -d "$XI_RTC_FRAMEWORK_DIR/WebRTC.framework" || exit 1
  set -- -F "$XI_RTC_FRAMEWORK_DIR" -framework WebRTC -Xlinker -rpath -Xlinker "$XI_RTC_FRAMEWORK_DIR"
else
  set --
fi
swiftc "$@" -parse-as-library -swift-version 5 -j 3 -o "$out" \
  "$here"/Loopback.swift AdaptiveController.swift CapturedFrame.swift AckPacer.swift \
  ApprovalRouter.swift ApprovalVerifier.swift HostCore.swift CompanionFeatures.swift \
  Config.swift GuestScopes.swift SignalingClient.swift WebRTCSupport.swift WebRTCSession.swift \
  TextInjector.swift InputInjector.swift PathProbe.swift WebSocket.swift HTTPServer.swift EmbeddedPage.swift
