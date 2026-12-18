#!/bin/bash
# XIsland Companion 48h — 晨间演示一键启动（macOS）
#
# 一键起 signaling + mac-host（同源托管 PWA），建一次性配对，
# 打印局域网扫码/打开入口。Ctrl-C 清理全部子进程与临时状态文件。
#
# 约束（刻意如此，勿改）：
#   - 静音：不播放任何声音；不打开浏览器、不触发访达（Finder）；
#   - 不代点 TCC：屏幕录制/辅助功能弹窗只由你本人确认；
#   - 明文 HTTP 仅限局域网演示，不要做端口映射到公网。
#
# 用法：
#   ./start-demo.sh                 启动演示（前台运行，Ctrl-C 停止）
#   ./start-demo.sh approval        另开终端：发一条模拟审批并等回执
#   ./start-demo.sh approval --no-wait [标题]
#   ./start-demo.sh status <id>     查一条审批的当前状态/回执
#   ./start-demo.sh help
#
# 可选环境变量：
#   XISLAND_DEMO_HOST_PORT        mac-host 端口（默认 48765，
#                                 与主应用适配器默认 URL 一致）
#   XISLAND_DEMO_SIGNALING_PORT   signaling 端口（默认 48720）
#   XISLAND_DEMO_LAN_IP           手动指定局域网 IP（自动探测失败时）
#   XISLAND_DEMO_PAIRING_TTL_MS   一次性配对码有效期（默认 900000 = 15 分钟；
#                                 signaling 自身默认 5 分钟，演示放宽并明示）
#   XISLAND_DEMO_BUILD_CONFIG     debug|release（默认：有现成二进制就用，
#                                 源码更新则按原配置重编；都没有则编 debug）
#   XISLAND_DEMO_SKIP_BUILD=1     跳过构建检查（自担二进制过期风险）
#
# 兼容 macOS 自带 bash 3.2。依赖：node >= 18、curl；首次构建需 swift。

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
COMPANION_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
MAC_HOST_DIR="$COMPANION_DIR/mac-host"
PWA_DIR="$COMPANION_DIR/pwa"
SIGNALING_DIR="$COMPANION_DIR/signaling"

HOST_PORT="${XISLAND_DEMO_HOST_PORT:-48765}"
SIGNALING_PORT="${XISLAND_DEMO_SIGNALING_PORT:-48720}"
PAIRING_TTL_MS="${XISLAND_DEMO_PAIRING_TTL_MS:-900000}"
STATE_FILE="${XISLAND_DEMO_STATE_FILE:-${TMPDIR:-/tmp}/xisland-companion-demo.env}"
SIGNALING_LOG="${TMPDIR:-/tmp}/xisland-companion-demo-signaling.log"
RECEIPTS_FILE="${TMPDIR:-/tmp}/xisland-companion-demo-receipts.jsonl"

SIGNALING_PID=""
HOST_PID=""
CLEANED=0

die() {
  echo "错误：$*" >&2
  exit 1
}

usage() {
  sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
}

# 从状态文件读一个键（不 source，避免执行 /tmp 里的内容）
state_get() {
  [ -f "$STATE_FILE" ] || return 1
  sed -n "s/^$1=//p" "$STATE_FILE" | head -n 1
}

cleanup() {
  [ "$CLEANED" = "1" ] && return 0
  CLEANED=1
  echo ""
  echo "正在停止演示…"
  if [ -n "$HOST_PID" ] && kill -0 "$HOST_PID" 2>/dev/null; then
    kill "$HOST_PID" 2>/dev/null
  fi
  if [ -n "$SIGNALING_PID" ] && kill -0 "$SIGNALING_PID" 2>/dev/null; then
    kill "$SIGNALING_PID" 2>/dev/null
  fi
  # 给子进程一点时间自己退出，超时再强杀（只杀本脚本起的 PID）
  local i=0
  while [ "$i" -lt 20 ]; do
    local alive=0
    [ -n "$HOST_PID" ] && kill -0 "$HOST_PID" 2>/dev/null && alive=1
    [ -n "$SIGNALING_PID" ] && kill -0 "$SIGNALING_PID" 2>/dev/null && alive=1
    [ "$alive" = "0" ] && break
    sleep 0.25
    i=$((i + 1))
  done
  [ -n "$HOST_PID" ] && kill -9 "$HOST_PID" 2>/dev/null
  [ -n "$SIGNALING_PID" ] && kill -9 "$SIGNALING_PID" 2>/dev/null
  rm -f "$STATE_FILE"
  echo "已停止。审批回执文件保留在：$RECEIPTS_FILE"
  echo "signaling 日志保留在：$SIGNALING_LOG"
}

port_in_use() {
  # macOS 自带 lsof；查不到 lsof 时退化为不预检（启动失败会如实报错）
  command -v lsof >/dev/null 2>&1 || return 1
  lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1
}

detect_lan_ip() {
  if [ -n "${XISLAND_DEMO_LAN_IP:-}" ]; then
    echo "$XISLAND_DEMO_LAN_IP"
    return 0
  fi
  local iface ip
  for iface in en0 en1; do
    ip="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
    if [ -n "$ip" ]; then
      echo "$ip"
      return 0
    fi
  done
  iface="$(route -n get default 2>/dev/null | sed -n 's/.*interface: //p' | head -n 1)"
  if [ -n "$iface" ]; then
    ip="$(ipconfig getifaddr "$iface" 2>/dev/null || true)"
    if [ -n "$ip" ]; then
      echo "$ip"
      return 0
    fi
  fi
  return 1
}

random_hex() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 24
  else
    node -e 'process.stdout.write(require("node:crypto").randomBytes(24).toString("hex"))'
  fi
}

wait_http_ok() {
  # $1=url $2=pid $3=名称 $4=日志文件（可空）
  local url="$1" pid="$2" name="$3" log="${4:-}" i=0
  while [ "$i" -lt 40 ]; do
    if curl -fsS --max-time 2 "$url" >/dev/null 2>&1; then
      return 0
    fi
    if ! kill -0 "$pid" 2>/dev/null; then
      echo "错误：$name 进程已退出。" >&2
      [ -n "$log" ] && [ -f "$log" ] && tail -n 20 "$log" >&2
      return 1
    fi
    sleep 0.25
    i=$((i + 1))
  done
  echo "错误：等 $name 健康检查超时（$url）。" >&2
  [ -n "$log" ] && [ -f "$log" ] && tail -n 20 "$log" >&2
  return 1
}

ensure_host_binary() {
  local config="${XISLAND_DEMO_BUILD_CONFIG:-}"
  local bin=""
  if [ -n "$config" ]; then
    case "$config" in
      debug|release) ;;
      *) die "XISLAND_DEMO_BUILD_CONFIG 只接受 debug 或 release" ;;
    esac
    bin="$MAC_HOST_DIR/.build/$config/XIslandMacHost"
  elif [ -x "$MAC_HOST_DIR/.build/release/XIslandMacHost" ]; then
    config="release"
    bin="$MAC_HOST_DIR/.build/release/XIslandMacHost"
  elif [ -x "$MAC_HOST_DIR/.build/debug/XIslandMacHost" ]; then
    config="debug"
    bin="$MAC_HOST_DIR/.build/debug/XIslandMacHost"
  else
    config="debug"
    bin="$MAC_HOST_DIR/.build/debug/XIslandMacHost"
  fi

  if [ "${XISLAND_DEMO_SKIP_BUILD:-}" = "1" ]; then
    [ -x "$bin" ] || die "XISLAND_DEMO_SKIP_BUILD=1 但二进制不存在：$bin"
    echo "$bin"
    return 0
  fi

  local need_build=0
  if [ ! -x "$bin" ]; then
    need_build=1
  elif [ -n "$(find "$MAC_HOST_DIR/Sources" "$MAC_HOST_DIR/Package.swift" -newer "$bin" -print -quit 2>/dev/null)" ]; then
    echo "mac-host 源码比二进制新，重新构建（$config）…" >&2
    need_build=1
  fi
  if [ "$need_build" = "1" ]; then
    command -v swift >/dev/null 2>&1 || die "找不到 swift，无法构建 mac-host（需 Xcode 工具链）"
    echo "构建 mac-host（swift build -c $config，首次可能要几分钟）…" >&2
    (cd "$MAC_HOST_DIR" && swift build -c "$config") >&2 || die "swift build 失败，见上方输出"
  fi
  [ -x "$bin" ] || die "构建后仍找不到二进制：$bin"
  echo "$bin"
}

cmd_start() {
  [ "$(uname -s)" = "Darwin" ] || die "本脚本只在 macOS 上运行（mac-host 依赖 ScreenCaptureKit）"
  command -v node >/dev/null 2>&1 || die "找不到 node（signaling 需要 Node.js >= 18）"
  command -v curl >/dev/null 2>&1 || die "找不到 curl"

  local lan_ip
  lan_ip="$(detect_lan_ip)" || die "探测不到局域网 IP：确认已连 Wi-Fi，或用 XISLAND_DEMO_LAN_IP=<IP> 手动指定"

  if port_in_use "$SIGNALING_PORT"; then
    die "端口 $SIGNALING_PORT 已被占用（signaling）。换端口：XISLAND_DEMO_SIGNALING_PORT=<端口> $0"
  fi
  if port_in_use "$HOST_PORT"; then
    die "端口 $HOST_PORT 已被占用（mac-host）。换端口：XISLAND_DEMO_HOST_PORT=<端口> $0（注意主应用适配器默认 URL 是 48765，换端口后要同步改 XISLAND_COMPANION_APPROVAL_URL）"
  fi
  if [ -f "$STATE_FILE" ]; then
    die "状态文件已存在（$STATE_FILE），可能已有演示在跑。先停掉它（在那个终端 Ctrl-C）；确认没有在跑再删掉该文件"
  fi

  local host_bin
  host_bin="$(ensure_host_binary)" || exit 1

  local host_token
  host_token="$(random_hex | tr -d ' \n')"
  [ -n "$host_token" ] || die "生成 host token 失败"

  # host 公钥：真生成一把 Ed25519，只登记公钥（私钥不落盘、不打印，
  # 本演示的审批签名由手机侧完成，host 公钥仅供配对登记与指纹核对）
  local host_public_key
  host_public_key="$(node -e '
    const { generateKeyPairSync } = require("node:crypto");
    const { publicKey } = generateKeyPairSync("ed25519");
    process.stdout.write(publicKey.export({ type: "spki", format: "der" }).toString("base64"));
  ')" || die "生成 host 公钥失败"

  trap 'cleanup; exit 130' INT
  trap 'cleanup; exit 143' TERM
  trap 'cleanup' EXIT

  : > "$RECEIPTS_FILE"
  echo "启动 signaling（0.0.0.0:$SIGNALING_PORT，日志 $SIGNALING_LOG）…"
  (cd "$SIGNALING_DIR" && \
    PORT="$SIGNALING_PORT" HOST="0.0.0.0" \
    PUBLIC_BASE_URL="http://$lan_ip:$SIGNALING_PORT" \
    PAIRING_TTL_MS="$PAIRING_TTL_MS" \
    exec node server.mjs) > "$SIGNALING_LOG" 2>&1 &
  SIGNALING_PID=$!
  wait_http_ok "http://127.0.0.1:$SIGNALING_PORT/healthz" "$SIGNALING_PID" "signaling" "$SIGNALING_LOG" || exit 1

  echo "创建一次性配对…"
  local pairing_lines
  pairing_lines="$(HOST_PUBLIC_KEY="$host_public_key" \
    SIGNALING_PORT="$SIGNALING_PORT" node -e '
    (async () => {
      const res = await fetch(`http://127.0.0.1:${process.env.SIGNALING_PORT}/v1/pairings`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          hostName: require("node:os").hostname(),
          hostPublicKey: process.env.HOST_PUBLIC_KEY,
          // v2.1 scope: demo 全链路显式授权（缺省只降级 view）
          guestScopes: ["view", "approve", "inject"],
        }),
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) {
        console.error("创建配对失败", res.status, JSON.stringify(data));
        process.exit(1);
      }
      // 固定顺序逐行输出，值均为 base64url/ISO 时间，无空格，可安全逐行读
      for (const k of ["pairingId", "roomId", "token", "hostToken", "expiresAt"]) {
        console.log(String(data[k] || ""));
      }
      console.log(JSON.stringify(data.qrPayload || {}));
    })().catch((e) => { console.error(String(e)); process.exit(1); });
  ')" || die "创建配对失败（signaling 日志：$SIGNALING_LOG）"

  local pairing_id room_id pairing_token room_host_token expires_at qr_text
  pairing_id="$(printf '%s\n' "$pairing_lines" | sed -n '1p')"
  room_id="$(printf '%s\n' "$pairing_lines" | sed -n '2p')"
  pairing_token="$(printf '%s\n' "$pairing_lines" | sed -n '3p')"
  room_host_token="$(printf '%s\n' "$pairing_lines" | sed -n '4p')"
  expires_at="$(printf '%s\n' "$pairing_lines" | sed -n '5p')"
  qr_text="$(printf '%s\n' "$pairing_lines" | sed -n '6p')"
  [ -n "$pairing_id" ] && [ -n "$room_id" ] && [ -n "$pairing_token" ] && [ -n "$room_host_token" ] \
    || die "配对响应不完整"

  echo "启动 mac-host（局域网 $lan_ip:$HOST_PORT，同源托管 PWA）…"
  echo "提示：若系统弹出屏幕录制/辅助功能授权，请你本人确认；脚本不会代点。"
  XISLAND_PAIRING_TOKEN="$pairing_token" \
  XISLAND_APPROVAL_RECEIPTS="$RECEIPTS_FILE" \
    "$host_bin" --lan --port "$HOST_PORT" --token "$host_token" \
      --pwa-dir "$PWA_DIR" \
      --signaling "http://127.0.0.1:$SIGNALING_PORT" \
      --room "$room_id" --host-token "$room_host_token" \
      --pairing-id "$pairing_id" &
  HOST_PID=$!
  wait_http_ok "http://127.0.0.1:$HOST_PORT/health" "$HOST_PID" "mac-host" "" || exit 1

  local health
  health="$(curl -fsS --max-time 2 "http://127.0.0.1:$HOST_PORT/health" || echo '{}')"

  # 状态文件只存 approval/status 子命令需要的两项，权限 600，Ctrl-C 时删除
  (umask 077 && printf 'HOST_PORT=%s\nHOST_TOKEN=%s\n' "$HOST_PORT" "$host_token" > "$STATE_FILE")

  # 手机入口：PWA 链接配对要求 hash 里同时有 room 与 token 才会自动连接；
  # server 指向局域网 signaling（手机可达），mac-host 自己走回环进房。
  local server_enc="http%3A%2F%2F${lan_ip}%3A${SIGNALING_PORT}"
  local pair_link="http://${lan_ip}:${HOST_PORT}/#room=${room_id}&pairingId=${pairing_id}&token=${pairing_token}&server=${server_enc}"
  local ttl_min=$((PAIRING_TTL_MS / 60000))

  echo ""
  echo "================ 晨间演示已就绪 ================"
  echo "mac-host 健康检查：$health"
  echo "（screenRecording/accessibility 若为 false：去系统设置给启动本脚本的"
  echo "  终端授权，授权屏幕录制后必须 Ctrl-C 重跑本脚本才生效）"
  echo ""
  echo "手机与 Mac 连同一 Wi-Fi，在 ${ttl_min} 分钟内打开下面入口"
  echo "（一次性配对码，过期时间 $expires_at；不要转发这个链接）："
  echo ""
  if command -v qrencode >/dev/null 2>&1; then
    qrencode -t ANSIUTF8 "$pair_link" || true
    echo "用手机系统相机扫上方二维码，或手动打开："
  else
    echo "（本机没有 qrencode，无法在终端画二维码；手动打开下面链接，"
    echo "  或 brew install qrencode 后重跑即可扫码）"
  fi
  echo "$pair_link"
  echo ""
  echo "兜底：先打开 http://${lan_ip}:${HOST_PORT}/ 再在配对区粘贴这串 qrText："
  echo "$qr_text"
  echo ""
  echo "审批演示（另开一个终端）："
  echo "  $SCRIPT_DIR/start-demo.sh approval"
  echo ""
  echo "真实 PendingPermission 回岛（主应用适配器，默认关）："
  echo "  从带下面两个环境变量的终端启动主应用，触发真实权限请求后在手机批准："
  echo "  XISLAND_COMPANION_APPROVAL_TOKEN=$host_token"
  echo "  XISLAND_COMPANION_APPROVAL_URL=http://127.0.0.1:$HOST_PORT"
  echo "  （环境变量只对从该终端启动的进程生效；已在运行的 GUI 主应用读不到，"
  echo "    改完需重启主应用。此项尚未真机验证，见演示说明「诚实未验项」。）"
  echo ""
  echo "审批回执会打印在本终端，并追加到：$RECEIPTS_FILE"
  echo "按 Ctrl-C 停止并清理子进程。"
  echo "================================================"

  # 前台守候：任一子进程退出就报错并清理（bash 3.2 无 wait -n，用轮询）
  while :; do
    if ! kill -0 "$SIGNALING_PID" 2>/dev/null; then
      echo "错误：signaling 已退出，日志：$SIGNALING_LOG" >&2
      tail -n 20 "$SIGNALING_LOG" >&2 || true
      exit 1
    fi
    if ! kill -0 "$HOST_PID" 2>/dev/null; then
      echo "错误：mac-host 已退出（见上方输出）。" >&2
      exit 1
    fi
    sleep 1
  done
}

# approval/status 共用：从状态文件拿端口与 token
load_state() {
  STATE_HOST_PORT="$(state_get HOST_PORT || true)"
  STATE_HOST_TOKEN="$(state_get HOST_TOKEN || true)"
  if [ -z "${STATE_HOST_PORT:-}" ] || [ -z "${STATE_HOST_TOKEN:-}" ]; then
    die "读不到演示状态（$STATE_FILE）：先在另一个终端运行 $0 启动演示"
  fi
}

approval_status_once() {
  # $1=request id；打印原始 JSON，返回 curl 退出码
  curl -fsS --max-time 5 \
    -H "Authorization: Bearer $STATE_HOST_TOKEN" \
    "http://127.0.0.1:$STATE_HOST_PORT/api/approval-requests/$1"
}

cmd_approval() {
  local wait_for_receipt=1
  if [ "${1:-}" = "--no-wait" ]; then
    wait_for_receipt=0
    shift
  fi
  local title="${*:-（演示）允许执行这一步吗？}"
  load_state
  command -v node >/dev/null 2>&1 || die "找不到 node"

  local request_id session_id body
  request_id="$(node -e 'process.stdout.write(require("node:crypto").randomUUID())')"
  [ -n "$request_id" ] || die "生成 requestId 失败"
  session_id="demo-session-$(date +%H%M%S)"
  # 形状与主应用 CompanionApprovalAdapter 转发 PendingPermission 时一致；
  # 这是模拟请求，批准后只产生回执，不执行任何真实命令。
  body="$(REQUEST_ID="$request_id" SESSION_ID="$session_id" TITLE="$title" node -e '
    console.log(JSON.stringify({
      id: process.env.REQUEST_ID,
      sessionId: process.env.SESSION_ID,
      agent: "demo",
      title: process.env.TITLE,
      category: "approval",
      risk: "medium",
      action: "模拟 PendingPermission：手机批准后回执 approved，不执行任何真实命令",
      params: { tool: "DemoTool", filePath: "", canApprove: "true" },
      ttlMs: 290000,
    }));
  ')" || die "生成审批请求体失败"

  echo "提交模拟审批（POST /api/approval-request）…"
  local response
  response="$(curl -fsS --max-time 5 -X POST \
    -H "Authorization: Bearer $STATE_HOST_TOKEN" \
    -H "Content-Type: application/json" \
    --data "$body" \
    "http://127.0.0.1:$STATE_HOST_PORT/api/approval-request")" \
    || die "提交失败：确认演示还在运行（mac-host 端口 $STATE_HOST_PORT）"
  echo "$response"
  echo "requestId=$request_id"
  echo "现在去手机上点「批准」或「拒绝」。"

  if [ "$wait_for_receipt" = "0" ]; then
    echo "查回执：$0 status $request_id"
    return 0
  fi

  echo "等待回执（最长 180 秒，Ctrl-C 只停止等待、不影响演示）…"
  local i=0 status_json status decision
  while [ "$i" -lt 90 ]; do
    sleep 2
    status_json="$(approval_status_once "$request_id" || true)"
    if [ -n "$status_json" ]; then
      status="$(printf '%s' "$status_json" | node -e '
        let s = ""; process.stdin.on("data", (d) => s += d).on("end", () => {
          try { console.log(JSON.parse(s).request.status || ""); }
          catch { console.log(""); }
        });')"
      if [ -n "$status" ] && [ "$status" != "pending" ]; then
        decision="$(printf '%s' "$status_json" | node -e '
          let s = ""; process.stdin.on("data", (d) => s += d).on("end", () => {
            try { console.log(JSON.parse(s).request.decision || ""); }
            catch { console.log(""); }
          });')"
        echo "回执：status=$status decision=$decision"
        echo "$status_json"
        return 0
      fi
    fi
    i=$((i + 1))
  done
  echo "等了 180 秒仍是 pending。查回执：$0 status $request_id" >&2
  return 1
}

cmd_status() {
  [ -n "${1:-}" ] || die "用法：$0 status <requestId>"
  load_state
  approval_status_once "$1" || die "查询失败：id 不存在，或演示已停止"
  echo ""
}

case "${1:-start}" in
  start) cmd_start ;;
  approval) shift; cmd_approval "$@" ;;
  status) shift; cmd_status "$@" ;;
  help|-h|--help) usage ;;
  *) echo "未知子命令：$1" >&2; usage >&2; exit 64 ;;
esac
