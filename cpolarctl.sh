#!/usr/bin/env bash
# cpolar 服务管理脚本：启动 / 停止 / 重启 / 状态 / 日志 / 编辑配置
# 用法: sudo bash cpolarctl.sh [start|stop|restart|status|logs|enable|disable|config|url]

set -euo pipefail

SERVICE="cpolar"
CONFIG_FILE="/usr/local/etc/cpolar/cpolar.yml"
STATUS_URL="https://dashboard.cpolar.com/status"
SCRIPT_PATH="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/$(basename -- "${BASH_SOURCE[0]}")"

if [[ -t 1 ]]; then
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_RESET=$'\033[0m'
else
  C_RED=''; C_GREEN=''; C_YELLOW=''; C_RESET=''
fi

log()  { printf '%s[INFO]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
die()  { printf '%s[ERROR]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
用法: sudo bash cpolarctl.sh <命令>

命令:
  start      启动服务并设为开机自启（systemctl enable --now）
  stop       停止服务
  restart    重启服务（修改配置后必做）
  status     查看服务状态
  logs       实时查看服务日志（Ctrl+C 退出）
  enable     仅设置开机自启
  disable    仅取消开机自启
  config     用 $EDITOR（默认 nano）编辑配置文件
  url        打印在线隧道状态页地址与本地 Web UI 地址
  -h,--help  显示帮助

说明: 隧道的公网地址请在状态页查看；本脚本不缓存地址，因为它们可能变化。
EOF
}

ACTION="${1:-status}"

if [[ $EUID -ne 0 ]]; then
  if [[ "$ACTION" == "-h" || "$ACTION" == "--help" ]]; then
    usage
    exit 0
  fi
  if command -v sudo >/dev/null 2>&1; then
    exec sudo -E bash "$SCRIPT_PATH" "$@"
  fi
  die "请以 root 运行：sudo bash $SCRIPT_PATH $ACTION"
fi

command -v systemctl >/dev/null 2>&1 || die "未检测到 systemd，无法管理服务"

case "$ACTION" in
  start)
    log "启动 $SERVICE 并设置开机自启"
    systemctl enable --now "$SERVICE"
    systemctl --no-pager status "$SERVICE" || true
    ;;
  stop)
    log "停止 $SERVICE"
    systemctl stop "$SERVICE"
    ;;
  restart)
    log "重启 $SERVICE"
    systemctl restart "$SERVICE"
    systemctl --no-pager status "$SERVICE" || true
    ;;
  status)
    systemctl --no-pager status "$SERVICE" || true
    ;;
  logs)
    log "实时日志（Ctrl+C 退出）"
    journalctl -u "$SERVICE" -f
    ;;
  enable)
    systemctl enable "$SERVICE"
    ;;
  disable)
    systemctl disable "$SERVICE"
    ;;
  config)
    [[ -f "$CONFIG_FILE" ]] || die "配置文件不存在: $CONFIG_FILE"
    # 优先用 EDITOR，否则依次探测常见编辑器，避免 nano 未安装时报错
    EDITOR_BIN=""
    if [[ -n "${EDITOR:-}" ]] && command -v "$EDITOR" >/dev/null 2>&1; then
      EDITOR_BIN="$EDITOR"
    else
      for candidate in nano vim vi; do
        if command -v "$candidate" >/dev/null 2>&1; then
          EDITOR_BIN="$candidate"
          break
        fi
      done
    fi
    [[ -n "$EDITOR_BIN" ]] || die "未找到可用编辑器（nano/vim/vi）。请设置 EDITOR，或手动执行: vi $CONFIG_FILE"
    "$EDITOR_BIN" "$CONFIG_FILE"
    warn "修改配置后请执行: sudo bash $SCRIPT_PATH restart"
    ;;
  url)
    LAN_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
    cat <<EOF

在线隧道状态页 : $STATUS_URL
本地 Web UI    : http://127.0.0.1:9200 （或 http://${LAN_IP:-<局域网IP>}:9200）

说明: SSH 隧道的公网地址在状态页的“在线隧道列表”中查看。
EOF
    ;;
  -h|--help)
    usage
    ;;
  *)
    usage
    die "未知命令: $ACTION"
    ;;
esac
