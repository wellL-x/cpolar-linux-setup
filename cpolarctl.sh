#!/usr/bin/env bash
# cpolar 服务管理 + 配置生效脚本
# 职责：读取 cpolar.env 生成 cpolar.yml、备份、重启服务、日常运维
# 用法: sudo bash cpolarctl.sh [start|stop|restart|apply|status|logs|enable|disable|config|config-env|url]

set -euo pipefail

SERVICE="cpolar"
CONFIG_FILE="/usr/local/etc/cpolar/cpolar.yml"
STATUS_URL="https://dashboard.cpolar.com/status"
RESERVE_URL="https://dashboard.cpolar.com/reserved"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_PATH="$SCRIPT_DIR/$(basename -- "${BASH_SOURCE[0]}")"
ENV_FILE="$SCRIPT_DIR/cpolar.env"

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
用法: sudo bash cpolarctl.sh <命令> [选项]

命令:
  start       启动服务并设为开机自启
  stop        停止服务
  restart     重启服务；若存在 cpolar.env，会先按它重新生成配置再重启
  apply [FILE] 按配置文件重新生成 cpolar.yml 并重启（FILE 默认 cpolar.env）
              选项: --no-restart 只生成配置不重启
  status      查看服务状态
  tunnels     查询并打印当前在线隧道的公网地址（本地 4040 接口）
  logs        实时查看服务日志（Ctrl+C 退出）
  enable      仅设置开机自启
  disable     仅取消开机自启
  config      编辑 /usr/local/etc/cpolar/cpolar.yml（自动选择可用编辑器）
  config-env  编辑 cpolar.env（自动选择可用编辑器）
  url         打印在线隧道状态页地址与本地 Web UI 地址
  -h,--help   显示帮助

典型用法:
  改完 cpolar.env 后直接:  sudo bash cpolarctl.sh restart
  只生成配置不重启:        sudo bash cpolarctl.sh apply --no-restart

说明: 隧道的公网地址请在状态页查看；本脚本不缓存地址，因为它们可能变化。
EOF
}

# ---------- 通用：选择可用编辑器 ----------
pick_editor() {
  if [[ -n "${EDITOR:-}" ]] && command -v "$EDITOR" >/dev/null 2>&1; then
    printf '%s' "$EDITOR"
    return 0
  fi
  local candidate
  for candidate in nano vim vi; do
    if command -v "$candidate" >/dev/null 2>&1; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  return 1
}

edit_file() {
  local target="$1"
  [[ -f "$target" ]] || die "文件不存在: $target"
  local ed
  ed="$(pick_editor)" || die "未找到可用编辑器（nano/vim/vi）。请设置 EDITOR，或手动执行: vi $target"
  "$ed" "$target"
}

# ---------- 配置读取与生成 ----------
load_env_file() {
  local file="$1"
  [[ -f "$file" ]] || die "配置文件不存在: $file"
  log "读取配置: $file"

  # 默认值
  TOKEN="${CPOLAR_TOKEN:-}"
  REGION="cn_vip"
  SSH_PORT="22"
  SSH_REMOTE_ADDR=""
  ENABLE_SSH=1
  WEB_PORT="0"
  WEB_PORT_SET=0
  WEB_DOMAIN=""
  WEB_SUBDOMAIN=""
  CRT_PATH=""
  KEY_PATH=""
  BIND_TLS=""
  WEB_AUTH=""
  REDIRECT_HTTPS=0

  local line key val
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" || "$line" != *=* ]] && continue
    key="${line%%=*}"
    key="${key%"${key##*[![:space:]]}"}"
    val="${line#*=}"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    if [[ "$val" == \"*\" || "$val" == \'*\' ]]; then
      val="${val:1:${#val}-2}"
    fi
    case "$key" in
      CPOLAR_TOKEN)           TOKEN="$val" ;;
      CPOLAR_REGION)          REGION="$val" ;;
      CPOLAR_SSH_PORT)        SSH_PORT="$val" ;;
      CPOLAR_SSH_REMOTE_ADDR) SSH_REMOTE_ADDR="$val" ;;
      CPOLAR_NO_SSH)          [[ "$val" == "1" || "$val" == "true" ]] && ENABLE_SSH=0 ;;
      CPOLAR_WEB_PORT)        WEB_PORT="$val"; WEB_PORT_SET=1 ;;
      CPOLAR_DOMAIN)          WEB_DOMAIN="$val" ;;
      CPOLAR_SUBDOMAIN)       WEB_SUBDOMAIN="$val" ;;
      CPOLAR_CRT)             CRT_PATH="$val" ;;
      CPOLAR_KEY)             KEY_PATH="$val" ;;
      CPOLAR_BIND_TLS)        BIND_TLS="$val" ;;
      CPOLAR_WEB_AUTH)        WEB_AUTH="$val" ;;
      CPOLAR_REDIRECT_HTTPS)  [[ "$val" == "1" || "$val" == "true" ]] && REDIRECT_HTTPS=1 ;;
      *) warn "配置中的未知键，已忽略: $key" ;;
    esac
  done < "$file"

  # 使用 website 专属参数但未显式设端口时，自动启用 8080
  if (( ! WEB_PORT_SET )) && { [[ -n "$WEB_DOMAIN" || -n "$WEB_SUBDOMAIN" || -n "$CRT_PATH" || -n "$KEY_PATH" || -n "$BIND_TLS" || -n "$WEB_AUTH" ]] || (( REDIRECT_HTTPS )); }; then
    WEB_PORT="8080"
    log "检测到 Website 相关参数，自动启用 website 隧道（本地 8080）"
  fi
}

validate_config() {
  [[ -n "${TOKEN//[[:space:]]/}" ]] || die "authtoken 为空，请在 $ENV_FILE 填写 CPOLAR_TOKEN"
  [[ "$TOKEN" != "REPLACE_WITH_YOUR_TOKEN" ]] || die "CPOLAR_TOKEN 仍是占位符，请填写真实 token"
  [[ "$TOKEN" =~ ^[A-Za-z0-9_-]+$ ]] || die "authtoken 含非法字符"
  case "$REGION" in us|cn|cn_vip|cn_top|cn_vip_top|hk|eu|ap|au) ;; *) die "不支持的地区: $REGION" ;; esac
  [[ "$SSH_PORT" =~ ^[0-9]+$ ]] && (( 10#$SSH_PORT >= 1 && 10#$SSH_PORT <= 65535 )) || die "SSH_PORT 必须是 1-65535"
  [[ "$WEB_PORT" == "0" ]] || { [[ "$WEB_PORT" =~ ^[0-9]+$ ]] && (( 10#$WEB_PORT >= 1 && 10#$WEB_PORT <= 65535 )) || die "WEB_PORT 必须是 0 或 1-65535"; }
  if [[ -n "$SSH_REMOTE_ADDR" ]]; then
    [[ "$SSH_REMOTE_ADDR" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*:[0-9]+$ ]] || die "SSH_REMOTE_ADDR 格式应为 域名:端口"
  fi
  if [[ -n "$WEB_DOMAIN" ]]; then
    [[ "$WEB_DOMAIN" =~ ^(\*\.)?[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$ ]] || die "DOMAIN 不是合法域名"
  fi
  [[ -z "$WEB_DOMAIN" || -z "$WEB_SUBDOMAIN" ]] || die "DOMAIN 与 SUBDOMAIN 二选一"
  if [[ -n "$CRT_PATH" || -n "$KEY_PATH" ]]; then
    [[ -n "$CRT_PATH" && -n "$KEY_PATH" ]] || die "CRT 与 KEY 必须同时提供"
  fi
}

generate_config() {
  local target="$1"
  {
    printf '# cpolar 配置文件（由 cpolarctl.sh 生成，请勿直接修改；改 cpolar.env 后 restart）\n'
    printf '# 配置参考: https://www.cpolar.com/docs#configuration-file\n\n'
    printf 'authtoken: %s\n' "$TOKEN"
    printf 'region: %s\n\n' "$REGION"
    printf 'tunnels:\n'

    if (( ENABLE_SSH )); then
      printf '  ssh:\n'
      printf '    proto: tcp\n'
      printf '    addr: %s\n' "$SSH_PORT"
      printf '    region: %s\n' "$REGION"
      [[ -n "$SSH_REMOTE_ADDR" ]] && printf '    remote_addr: %s\n' "$SSH_REMOTE_ADDR"
      printf '\n'
    fi

    if (( WEB_PORT > 0 )); then
      printf '  website:\n'
      printf '    proto: http\n'
      printf '    addr: %s\n' "$WEB_PORT"
      printf '    region: %s\n' "$REGION"
      [[ -n "$WEB_DOMAIN" ]] && printf '    hostname: %s\n' "$WEB_DOMAIN"
      [[ -n "$WEB_SUBDOMAIN" ]] && printf '    subdomain: %s\n' "$WEB_SUBDOMAIN"
      if [[ -n "$CRT_PATH" ]]; then
        printf '    crt: %s\n' "$CRT_PATH"
        printf '    key: %s\n' "$KEY_PATH"
      fi
      [[ -n "$BIND_TLS" ]] && printf '    bind_tls: %s\n' "$BIND_TLS"
      [[ -n "$WEB_AUTH" ]] && printf '    auth: "%s"\n' "$WEB_AUTH"
      (( REDIRECT_HTTPS )) && printf '    redirect_https: true\n'
      printf '\n'
    fi
  } > "$target"
}

apply_config() {
  local env_file="$1"
  local do_restart="$2"

  load_env_file "$env_file"
  validate_config

  local new_config
  new_config="$(mktemp)"
  generate_config "$new_config"

  if [[ -f "$CONFIG_FILE" ]]; then
    local backup="${CONFIG_FILE}.bak.$(date +%Y%m%d%H%M%S)"
    cp -p "$CONFIG_FILE" "$backup"
    warn "已备份原配置: $backup"
  fi
  install -d -m 755 "$(dirname "$CONFIG_FILE")"
  install -m 644 -o root -g root "$new_config" "$CONFIG_FILE"
  rm -f "$new_config"
  log "配置已生成: $CONFIG_FILE（地区 $REGION）"
  if (( ENABLE_SSH )) && [[ -n "$SSH_REMOTE_ADDR" ]]; then
    log "SSH 固定地址: $SSH_REMOTE_ADDR"
  fi

  if (( do_restart )); then
    if systemctl is-active --quiet "$SERVICE" 2>/dev/null; then
      systemctl restart "$SERVICE"
    else
      systemctl enable --now "$SERVICE"
    fi
    log "服务已重启"
    # 等待隧道建立，再查询在线公网地址
    sleep 3
    show_tunnel_urls
  else
    warn "未重启服务，配置改动尚未生效；执行: sudo bash $SCRIPT_PATH restart"
  fi
}

# ---------- 查询在线隧道公网地址（本地 4040 inspect API）----------
# 注意: 该接口来自 cpolar/ngrok 的本地检查服务，官方文档未公开；
#       若 4040 未启用或接口变更，本函数会降级提示到状态页查看，不影响主流程。
show_tunnel_urls() {
  command -v curl >/dev/null 2>&1 || {
    warn "未安装 curl，无法查询在线地址；请到 $STATUS_URL 查看"
    return 0
  }
  local body
  body="$(curl -fsS --max-time 5 http://127.0.0.1:4040/api/tunnels 2>/dev/null)" || {
    warn "本地 4040 接口不可用（inspect 可能未启用），无法自动获取在线地址"
    warn "请到 $STATUS_URL 或 http://127.0.0.1:9200 查看在线隧道列表"
    return 0
  }
  [[ -n "$body" ]] || {
    warn "4040 接口返回为空，请到 $STATUS_URL 查看"
    return 0
  }

  local printed=0
  local parsed
  # 用 python3 解析 JSON；脚本写入临时文件，避免内联多行字符串在 $( ) 中的解析问题
  if command -v python3 >/dev/null 2>&1; then
    local py_script
    py_script="$(mktemp)"
    cat > "$py_script" <<'PYEOF'
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
for t in (d.get("tunnels") or []):
    if not isinstance(t, dict):
        continue
    name = t.get("name") or "?"
    proto = t.get("proto") or "?"
    url = t.get("public_url") or ""
    addr = (t.get("config") or {}).get("addr") or ""
    if url:
        print("%s|%s|%s|%s" % (name, proto, url, addr))
PYEOF
    parsed="$(printf '%s' "$body" | python3 "$py_script" 2>/dev/null)" || parsed=""
    rm -f "$py_script"
    if [[ -n "$parsed" ]]; then
      printf '\n当前在线隧道:\n'
      while IFS='|' read -r name proto url addr; do
        printf '  %-12s %-5s %s -> %s\n' "$name" "$proto" "$url" "$addr"
      done <<< "$parsed"
      printed=1
    fi
  fi

  if (( ! printed )); then
    # 无 python3 或解析失败：用 grep 兜底提取 public_url
    local urls
    urls="$(printf '%s' "$body" | grep -o '"public_url"[[:space:]]*:[[:space:]]*"[^"]*"' | sed 's/.*"\(http[^"]*\)"/\1/')"
    if [[ -n "$urls" ]]; then
      printf '\n当前在线隧道公网地址:\n'
      while IFS= read -r url; do
        [[ -n "$url" ]] && printf '  %s\n' "$url"
      done <<< "$urls"
      printed=1
    fi
  fi

  if (( ! printed )); then
    warn "无法解析 4040 接口返回内容，请到 $STATUS_URL 查看"
  fi
}

# ---------- 命令解析 ----------
ACTION="${1:-status}"
(($#)) && shift

APPLY_ENV=""
NO_RESTART=0
while (($#)); do
  case "$1" in
    --env-file) (($# >= 2)) || die "--env-file 缺少参数"; APPLY_ENV="$2"; shift 2 ;;
    --env-file=*) APPLY_ENV="${1#*=}"; shift ;;
    --no-restart) NO_RESTART=1; shift ;;
    *) die "未知选项: $1（使用 --help 查看用法）" ;;
  esac
done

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
    sleep 3
    show_tunnel_urls
    ;;
  stop)
    log "停止 $SERVICE"
    systemctl stop "$SERVICE"
    ;;
  restart)
    if [[ -f "$ENV_FILE" ]]; then
      log "检测到 $ENV_FILE，先应用配置再重启"
      apply_config "$ENV_FILE" 1
    else
      log "未找到 $ENV_FILE，仅重启服务（保留现有 cpolar.yml）"
      systemctl restart "$SERVICE"
      systemctl --no-pager status "$SERVICE" || true
      sleep 3
      show_tunnel_urls
    fi
    ;;
  apply)
    env_target="${APPLY_ENV:-$ENV_FILE}"
    [[ -f "$env_target" ]] || die "配置文件不存在: $env_target"
    restart_flag=1
    (( NO_RESTART )) && restart_flag=0
    apply_config "$env_target" "$restart_flag"
    ;;
  status)
    systemctl --no-pager status "$SERVICE" || true
    ;;
  tunnels)
    show_tunnel_urls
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
    edit_file "$CONFIG_FILE"
    if [[ -f "$ENV_FILE" ]]; then
      warn "注意：存在 $ENV_FILE，下次 restart 会按它重新生成配置并覆盖你的手动修改"
    else
      warn "修改配置后请执行: sudo bash $SCRIPT_PATH restart"
    fi
    ;;
  config-env)
    [[ -f "$ENV_FILE" ]] || cp "$SCRIPT_DIR/cpolar.env.example" "$ENV_FILE"
    chmod 600 "$ENV_FILE"
    edit_file "$ENV_FILE"
    warn "改完后请执行: sudo bash $SCRIPT_PATH restart"
    ;;
  url)
    LAN_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
    cat <<EOF

在线隧道状态页 : $STATUS_URL
预留资源       : $RESERVE_URL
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
