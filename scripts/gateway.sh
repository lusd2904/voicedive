#!/bin/sh
# 启动/管理 VoiceDive 本机智能体 OpenAI 兼容网关（127.0.0.1:8000/v1）
# 用法：
#   scripts/gateway.sh start                # 后台启动网关
#   scripts/gateway.sh stop                 # 停止后台网关
#   scripts/gateway.sh status               # 查看运行状态与可用模型
#   scripts/gateway.sh run                  # 前台运行
#   scripts/gateway.sh install-autostart    # 配置 macOS LaunchAgent 开机自启
#   scripts/gateway.sh uninstall-autostart  # 移除开机自启
set -eu
DIR="$(cd "$(dirname "$0")" && pwd)"
PY="$DIR/agent_gateway.py"
PORT="${VOICEDIVE_GATEWAY_PORT:-8000}"
HOST="${VOICEDIVE_GATEWAY_HOST:-127.0.0.1}"
PIDFILE="${TMPDIR:-/tmp}/voicedive-agent-gateway.pid"
LOGFILE="$HOME/Library/Logs/VoiceDive-Gateway.log"
LABEL="com.local.voicedive.gateway"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
PYBIN="$(command -v python3 || echo /usr/bin/python3)"

is_running() {
  if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
    return 0
  fi
  curl -fsS --noproxy '*' --max-time 1 "http://$HOST:$PORT/health" >/dev/null 2>&1
}

case "${1:-status}" in
  run)
    exec "$PYBIN" "$PY" --host "$HOST" --port "$PORT"
    ;;
  start)
    if is_running; then
      echo "VoiceDive Agent Gateway already running at http://$HOST:$PORT/v1"
      exit 0
    fi
    mkdir -p "$(dirname "$LOGFILE")"
    nohup "$PYBIN" "$PY" --host "$HOST" --port "$PORT" >> "$LOGFILE" 2>&1 &
    echo $! > "$PIDFILE"
    sleep 0.6
    if is_running; then
      echo "Started VoiceDive Agent Gateway (pid $(cat "$PIDFILE")) at http://$HOST:$PORT/v1"
      echo "Log: $LOGFILE"
    else
      echo "Failed to start gateway. Check $LOGFILE" >&2
      tail -n 20 "$LOGFILE" >&2 || true
      exit 1
    fi
    ;;
  stop)
    if [ -f "$PIDFILE" ]; then
      kill "$(cat "$PIDFILE")" 2>/dev/null || true
      rm -f "$PIDFILE"
    fi
    pkill -f "agent_gateway\.py.*--port $PORT" 2>/dev/null || true
    echo "Stopped VoiceDive Agent Gateway."
    ;;
  restart)
    "$0" stop
    "$0" start
    ;;
  status)
    if is_running; then
      echo "Running at http://$HOST:$PORT/v1"
      curl -fsS --noproxy '*' "http://$HOST:$PORT/v1/models" 2>/dev/null || true
      echo ""
    else
      echo "Not running."
      exit 1
    fi
    ;;
  install-autostart)
    "$0" stop >/dev/null 2>&1 || true
    mkdir -p "$(dirname "$PLIST")" "$(dirname "$LOGFILE")"
    cat > "$PLIST" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$LABEL</string>
<key>ProgramArguments</key><array>
  <string>$PYBIN</string><string>$PY</string><string>--host</string><string>$HOST</string><string>--port</string><string>$PORT</string>
</array>
<key>EnvironmentVariables</key><dict>
  <key>PATH</key><string>$HOME/.local/bin:$HOME/.grok/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
</dict>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>$LOGFILE</string>
<key>StandardErrorPath</key><string>$LOGFILE</string>
</dict></plist>
P
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    echo "Installed LaunchAgent: $PLIST"
    ;;
  uninstall-autostart)
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    rm -f "$PLIST"
    echo "Removed LaunchAgent: $PLIST"
    ;;
  *)
    echo "Usage: $0 {start|stop|restart|status|run|install-autostart|uninstall-autostart}" >&2
    exit 2
    ;;
esac
