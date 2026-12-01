#!/usr/bin/env bash
# cpolar Linux 安装与配置脚本（专业版/自定义域名/固定 TCP 地址）
# 流程：安装客户端 -> authtoken 认证 -> 写入 cpolar.yml -> 开机自启 -> 启动服务 -> 验证状态
# 官方文档：https://www.cpolar.com/docs#configuration-file
# 参数文件：同目录 cpolar.env（由 cpolar.env.example 复制而来，可自动读取）
#
# 用法示例：
#   sudo bash install_cpolar.sh                                    # 默认：仅 SSH(22)，不创建 Website
#   cp cpolar.env.example cpolar.env && sudo bash install_cpolar.sh  # 推荐：填好参数文件后一键安装
#   CPOLAR_TOKEN=xxxx sudo -E bash install_cpolar.sh                # 非交互传入 token
#   sudo bash install_cpolar.sh --ssh-remote-addr 1.tcp.vip.cpolar.cn:20050
#   sudo bash install_cpolar.sh --domain demo.example.com --crt /etc/ssl/a.crt --key /etc/ssl/a.key
#   sudo bash install_cpolar.sh --uninstall

set -euo pipefail

CN_INSTALLER="https://www.cpolar.com/static/downloads/install-release-cpolar.sh"
GLOBAL_INSTALLER="https://git.io/cpolar"
TOKEN_URL="https://dashboard.cpolar.com/auth"
RESERVE_URL="https://dashboard.cpolar.com/reserved"
STATUS_URL="https://dashboard.cpolar.com/status"
CONFIG_FILE="/usr/local/etc/cpolar/cpolar.yml"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_PATH="$SCRIPT_DIR/$(basename -- "${BASH_SOURCE[0]}")"

if [[ -t 1 ]]; then
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_RESET=$'\033[0m'
else
  C_RED=''; C_GREEN=''; C_YELLOW=''; C_RESET=''
fi

log()  { printf '%s[INFO]%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
die()  { printf '%s[ERROR]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; exit 1; }
need_arg() { (($# >= 2)) || die "$1 缺少参数"; }

usage() {
  cat <<'EOF'
用法: sudo bash install_cpolar.sh [选项]

基础选项:
  --token TOKEN         指定 authtoken（建议用 CPOLAR_TOKEN 环境变量，避免进入命令行历史）
  --source cn|global    安装源，默认 cn；global 失败时自动回退到 cn
  --version VERSION     安装指定版本，例如 --version v3.2.1
  --test-port PORT      启动服务前临时测试隧道 cpolar http PORT（15 秒后退出）
  --no-start            只安装并配置，不启用/启动 systemd 服务
  --uninstall           卸载 cpolar（调用官方脚本 --remove）
  -h, --help            显示帮助

隧道配置选项（默认已启用 SSH，服务以 start-all 加载全部隧道）:
  --region REGION       服务器地区，默认 cn_vip；可选 us/cn/cn_vip/hk/eu/ap/au
  --ssh-port PORT       SSH 本地端口，默认 22
  --ssh-remote-addr ADDR 保留的公网 TCP 地址，如 1.tcp.vip.cpolar.cn:20050
  --no-ssh              禁用 SSH 隧道（不推荐）
  --web-port PORT       Website 本地端口，默认 0（不创建）；设为 8080 表示启用 Website 隧道
  --domain DOMAIN       自定义域名（需先在控制台预留并配置 CNAME），如 demo.example.com
  --subdomain NAME      保留子域名，如 dev（与 --domain 二选一）
  --crt PATH            端到端 TLS 证书 PEM 路径（需与 --key 同时提供）
  --key PATH            端到端 TLS 私钥 PEM 路径（需与 --crt 同时提供）
  --bind-tls true|false|both  HTTP 隧道是否绑定 TLS 端点
  --web-auth USER:PASS  为 Website 隧道启用 HTTP Basic Auth
  --redirect-https      将 HTTP 请求 301 到 HTTPS
  --config FILE         使用现成 YAML 配置文件（支持 REPLACE_WITH_YOUR_TOKEN 占位符）
  --force-config        允许覆盖已有配置（覆盖前自动备份）
  --env-file FILE       读取参数配置文件（默认自动读取脚本同目录的 cpolar.env）
  --no-env              不使用 cpolar.env

配置文件 cpolar.env（CLI 参数优先级高于它）可包含:
  CPOLAR_TOKEN / CPOLAR_REGION / CPOLAR_SSH_PORT / CPOLAR_SSH_REMOTE_ADDR
  CPOLAR_NO_SSH / CPOLAR_WEB_PORT / CPOLAR_DOMAIN / CPOLAR_SUBDOMAIN
  CPOLAR_CRT / CPOLAR_KEY / CPOLAR_BIND_TLS / CPOLAR_WEB_AUTH / CPOLAR_REDIRECT_HTTPS

环境变量:
  CPOLAR_TOKEN          非交互场景下提供 authtoken

获取 token / 预留资源:
  token: https://dashboard.cpolar.com/auth
  预留域名与 TCP: https://dashboard.cpolar.com/reserved
  在线状态: https://dashboard.cpolar.com/status

注意: IP 白名单由 cpolar 服务端执行，只能在控制台“验证”页维护，不属于 cpolar.yml 配置项。
EOF
}

# ---------- 预扫描：确定配置文件路径 ----------
ENV_FILE=""
ENV_FILE_SET=0
PRE_ARGS=("$@")
i=0
while (( i < ${#PRE_ARGS[@]} )); do
  case "${PRE_ARGS[$i]}" in
    --env-file)
      (( i+1 < ${#PRE_ARGS[@]} )) || die "--env-file 缺少参数"
      ENV_FILE="${PRE_ARGS[$((i+1))]}"
      ENV_FILE_SET=1
      i=$((i+2))
      ;;
    --env-file=*)
      ENV_FILE="${PRE_ARGS[$i]#*=}"
      ENV_FILE_SET=1
      i=$((i+1))
      ;;
    --no-env)
      ENV_FILE=""
      ENV_FILE_SET=1
      i=$((i+1))
      ;;
    *) i=$((i+1)) ;;
  esac
done
if (( ! ENV_FILE_SET )) && [[ -f "$SCRIPT_DIR/cpolar.env" ]]; then
  ENV_FILE="$SCRIPT_DIR/cpolar.env"
fi

# ---------- 参数解析 ----------
TOKEN="${CPOLAR_TOKEN:-}"
SOURCE="cn"
VERSION=""
TEST_PORT=""
START_SERVICE=1
UNINSTALL=0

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
CUSTOM_CONFIG=""
GEN_FLAGS_USED=0

# ---------- 加载配置文件（CLI 参数随后覆盖） ----------
if [[ -n "$ENV_FILE" ]]; then
  if [[ ! -f "$ENV_FILE" ]]; then
    die "配置文件不存在: $ENV_FILE"
  fi
  log "加载配置文件: $ENV_FILE"
  # 只接受白名单变量，避免配置文件执行任意代码
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%%#*}"                       # 去掉行尾注释
    line="${line#"${line%%[![:space:]]*}"}"  # 去前导空格
    line="${line%"${line##*[![:space:]]}"}"  # 去尾部空格
    [[ -z "$line" || "$line" != *=* ]] && continue
    key="${line%%=*}"
    key="${key%"${key##*[![:space:]]}"}"
    val="${line#*=}"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    # 去掉成对引号
    if [[ "$val" == \"*\" || "$val" == \'*\' ]]; then
      val="${val:1:${#val}-2}"
    fi
    case "$key" in
      CPOLAR_TOKEN)         TOKEN="$val" ;;
      CPOLAR_SOURCE)        SOURCE="$val" ;;
      CPOLAR_VERSION)       VERSION="$val" ;;
      CPOLAR_REGION)        REGION="$val"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)) ;;
      CPOLAR_SSH_PORT)      SSH_PORT="$val"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)) ;;
      CPOLAR_SSH_REMOTE_ADDR) SSH_REMOTE_ADDR="$val"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)) ;;
      CPOLAR_NO_SSH)        [[ "$val" == "1" || "$val" == "true" ]] && ENABLE_SSH=0 ;;
      CPOLAR_WEB_PORT)      WEB_PORT="$val"; WEB_PORT_SET=1; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)) ;;
      CPOLAR_DOMAIN)        WEB_DOMAIN="$val"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)) ;;
      CPOLAR_SUBDOMAIN)     WEB_SUBDOMAIN="$val"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)) ;;
      CPOLAR_CRT)           CRT_PATH="$val"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)) ;;
      CPOLAR_KEY)           KEY_PATH="$val"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)) ;;
      CPOLAR_BIND_TLS)      BIND_TLS="$val"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)) ;;
      CPOLAR_WEB_AUTH)      WEB_AUTH="$val"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)) ;;
      CPOLAR_REDIRECT_HTTPS) [[ "$val" == "1" || "$val" == "true" ]] && REDIRECT_HTTPS=1 ;;
      *) warn "配置文件中的未知键，已忽略: $key" ;;
    esac
  done < "$ENV_FILE"
fi

while (($#)); do
  case "$1" in
    --token) need_arg "$@"; TOKEN="$2"; shift 2 ;;
    --token=*) TOKEN="${1#*=}"; shift ;;
    --source) need_arg "$@"; SOURCE="$2"; shift 2 ;;
    --source=*) SOURCE="${1#*=}"; shift ;;
    --version) need_arg "$@"; VERSION="$2"; shift 2 ;;
    --version=*) VERSION="${1#*=}"; shift ;;
    --test-port) need_arg "$@"; TEST_PORT="$2"; shift 2 ;;
    --test-port=*) TEST_PORT="${1#*=}"; shift ;;
    --no-start) START_SERVICE=0; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    --region) need_arg "$@"; REGION="$2"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift 2 ;;
    --region=*) REGION="${1#*=}"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift ;;
    --ssh-port) need_arg "$@"; SSH_PORT="$2"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift 2 ;;
    --ssh-port=*) SSH_PORT="${1#*=}"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift ;;
    --ssh-remote-addr) need_arg "$@"; SSH_REMOTE_ADDR="$2"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift 2 ;;
    --ssh-remote-addr=*) SSH_REMOTE_ADDR="${1#*=}"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift ;;
    --no-ssh) ENABLE_SSH=0; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift ;;
    --web-port) need_arg "$@"; WEB_PORT="$2"; WEB_PORT_SET=1; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift 2 ;;
    --web-port=*) WEB_PORT="${1#*=}"; WEB_PORT_SET=1; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift ;;
    --domain) need_arg "$@"; WEB_DOMAIN="$2"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift 2 ;;
    --domain=*) WEB_DOMAIN="${1#*=}"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift ;;
    --subdomain) need_arg "$@"; WEB_SUBDOMAIN="$2"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift 2 ;;
    --subdomain=*) WEB_SUBDOMAIN="${1#*=}"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift ;;
    --crt) need_arg "$@"; CRT_PATH="$2"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift 2 ;;
    --crt=*) CRT_PATH="${1#*=}"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift ;;
    --key) need_arg "$@"; KEY_PATH="$2"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift 2 ;;
    --key=*) KEY_PATH="${1#*=}"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift ;;
    --bind-tls) need_arg "$@"; BIND_TLS="$2"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift 2 ;;
    --bind-tls=*) BIND_TLS="${1#*=}"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift ;;
    --web-auth) need_arg "$@"; WEB_AUTH="$2"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift 2 ;;
    --web-auth=*) WEB_AUTH="${1#*=}"; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift ;;
    --redirect-https) REDIRECT_HTTPS=1; GEN_FLAGS_USED=$((GEN_FLAGS_USED+1)); shift ;;
    --config) need_arg "$@"; CUSTOM_CONFIG="$2"; shift 2 ;;
    --config=*) CUSTOM_CONFIG="${1#*=}"; shift ;;
    --force-config) FORCE_CONFIG=1; shift ;;
    --env-file) need_arg "$@"; shift 2 ;;   # 已在预扫描处理
    --env-file=*) shift ;;                  # 已在预扫描处理
    --no-env) shift ;;                      # 已在预扫描处理（见下方清空逻辑）
    -h|--help) usage; exit 0 ;;
    *) die "未知参数: $1（使用 --help 查看用法）" ;;
  esac
done

# ---------- 参数校验 ----------
[[ "$SOURCE" == "cn" || "$SOURCE" == "global" ]] || die "--source 只能是 cn 或 global"
[[ -n "$CUSTOM_CONFIG" && $GEN_FLAGS_USED -gt 0 ]] && die "--config 与隧道生成选项不能同时使用"
[[ -n "$CUSTOM_CONFIG" && ! -f "$CUSTOM_CONFIG" ]] && die "配置文件不存在: $CUSTOM_CONFIG"

valid_port() { [[ "$1" =~ ^[0-9]+$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }
valid_region() { case "$1" in us|cn|cn_vip|cn_top|cn_vip_top|hk|eu|ap|au) return 0 ;; *) return 1 ;; esac; }
valid_domain() { [[ "$1" =~ ^(\*\.)?[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$ ]]; }
valid_subdomain() { [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]]; }
valid_remote_addr() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*:[0-9]+$ ]]; }

# 使用 website 相关参数但未显式设置端口时，自动启用默认 8080 隧道
if (( ! WEB_PORT_SET )) && { [[ -n "$WEB_DOMAIN" || -n "$WEB_SUBDOMAIN" || -n "$CRT_PATH" || -n "$KEY_PATH" || -n "$BIND_TLS" || -n "$WEB_AUTH" ]] || (( REDIRECT_HTTPS )); }; then
  WEB_PORT="8080"
  log "检测到 Website 相关参数，自动启用 website 隧道（本地 8080）"
fi

valid_region "$REGION" || die "--region 不支持: $REGION"
valid_port "$SSH_PORT" || die "--ssh-port 必须是 1-65535 的数字"
[[ "$WEB_PORT" == "0" ]] || valid_port "$WEB_PORT" || die "--web-port 必须是 0 或 1-65535 的数字"
if [[ -n "$SSH_REMOTE_ADDR" ]]; then
  valid_remote_addr "$SSH_REMOTE_ADDR" || die "--ssh-remote-addr 格式应为 域名:端口"
fi
if [[ -n "$WEB_DOMAIN" ]]; then
  valid_domain "$WEB_DOMAIN" || die "--domain 不是合法域名"
fi
if [[ -n "$WEB_SUBDOMAIN" ]]; then
  valid_subdomain "$WEB_SUBDOMAIN" || die "--subdomain 不是合法子域名"
fi
[[ -n "$WEB_DOMAIN" && -n "$WEB_SUBDOMAIN" ]] && die "--domain 与 --subdomain 二选一"
[[ -n "$CRT_PATH" || -n "$KEY_PATH" ]] && { [[ -n "$CRT_PATH" && -n "$KEY_PATH" ]] || die "--crt 与 --key 必须同时提供"; }
[[ -n "$CRT_PATH" && ! -f "$CRT_PATH" ]] && die "证书文件不存在: $CRT_PATH"
[[ -n "$KEY_PATH" && ! -f "$KEY_PATH" ]] && die "私钥文件不存在: $KEY_PATH"
[[ -z "$BIND_TLS" || "$BIND_TLS" == true || "$BIND_TLS" == false || "$BIND_TLS" == both ]] || die "--bind-tls 只能是 true/false/both"
[[ -z "$WEB_AUTH" || "$WEB_AUTH" =~ ^[A-Za-z0-9._@:+/-]+$ ]] || die "--web-auth 格式应为 USER:PASS，且不含特殊字符"

# ---------- 权限与环境检查 ----------
if [[ $EUID -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1; then
    warn "需要 root 权限，正在通过 sudo 重新执行本脚本"
    exec sudo -E bash "$SCRIPT_PATH" "$@"
  fi
  die "请以 root 身份运行：sudo bash $SCRIPT_PATH"
fi

[[ "$(uname -s)" == "Linux" ]] || die "本脚本仅适用于 Linux"
command -v systemctl >/dev/null 2>&1 || warn "未检测到 systemd，官方脚本可能无法配置开机自启"

if ! command -v curl >/dev/null 2>&1; then
  log "未检测到 curl，尝试安装"
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq && apt-get install -y -qq curl
  elif command -v yum >/dev/null 2>&1; then
    yum install -y curl
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y curl
  elif command -v apk >/dev/null 2>&1; then
    apk add --no-cache curl
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Syu --noconfirm curl
  else
    die "无法自动安装 curl，请先手动安装后重试"
  fi
fi

# ---------- 下载官方安装脚本 ----------
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
INSTALLER="$TMP_DIR/install-release-cpolar.sh"

if [[ "$SOURCE" == "global" ]]; then
  log "下载官方安装脚本（国外源）: $GLOBAL_INSTALLER"
  if ! curl -fsSL --retry 3 --connect-timeout 15 "$GLOBAL_INSTALLER" -o "$INSTALLER"; then
    warn "国外源下载失败，回退到国内源"
    SOURCE="cn"
  fi
fi
if [[ "$SOURCE" == "cn" ]]; then
  log "下载官方安装脚本（国内源）: $CN_INSTALLER"
  curl -fsSL --retry 3 --connect-timeout 15 "$CN_INSTALLER" -o "$INSTALLER" \
    || die "安装脚本下载失败，请检查网络或稍后重试"
fi

[[ -s "$INSTALLER" ]] || die "下载的安装脚本为空"
head -n 1 "$INSTALLER" | grep -q 'bash' || die "下载内容不是有效的安装脚本"
chmod +x "$INSTALLER"

# ---------- 卸载 ----------
if (( UNINSTALL )); then
  log "调用官方脚本卸载 cpolar"
  bash "$INSTALLER" --remove
  log "卸载完成"
  exit 0
fi

# ---------- 安装 ----------
INSTALL_ARGS=()
[[ -n "$VERSION" ]] && INSTALL_ARGS+=(--version "$VERSION")

log "执行官方安装脚本（自动识别 CPU 架构并安装 systemd 服务）"
bash "$INSTALLER" "${INSTALL_ARGS[@]}"

command -v cpolar >/dev/null 2>&1 || die "cpolar 未安装成功，请检查上方安装日志"
log "cpolar 安装成功，版本: $(cpolar version)"

# ---------- authtoken 认证 ----------
if [[ -z "$TOKEN" ]]; then
  if [[ -t 0 ]]; then
    printf '请访问 %s 登录后获取 authtoken（左侧“验证”菜单）\n' "$TOKEN_URL"
    read -r -s -p "请输入 authtoken（输入内容不会显示）: " TOKEN
    printf '\n'
  else
    die "非交互环境必须提供 authtoken：使用 --token 或 CPOLAR_TOKEN 环境变量"
  fi
fi
[[ -n "${TOKEN//[[:space:]]/}" ]] || die "authtoken 不能为空"
[[ "$TOKEN" =~ ^[A-Za-z0-9_-]+$ ]] || die "authtoken 含非法字符，请检查是否复制完整"

log "通过官方命令写入 authtoken"
cpolar authtoken "$TOKEN"

# ---------- 生成 / 写入 cpolar.yml ----------
generate_config() {
  local target="$1"
  {
    printf '# cpolar 配置文件（由 install_cpolar.sh 生成）\n'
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

    cat <<'COMMENTS'
  # ---- 专业版可选隧道示例（取消注释并按需修改，然后重启服务）----
  # custom-domain:
  #   proto: http
  #   addr: 8080
  #   hostname: demo.example.com
  #   region: cn_vip
  #   crt: /etc/ssl/certs/example.crt
  #   key: /etc/ssl/private/example.key
  #   bind_tls: both
  #
  # 端到端 TLS（本地服务本身是 HTTPS 时）:
  # secure-app:
  #   proto: http
  #   addr: 443
  #   hostname: secure.example.com
  #   crt: /etc/ssl/certs/example.crt
  #   key: /etc/ssl/private/example.key
  #
  # 说明: IP 白名单由 cpolar 服务端强制执行，只能在控制台“验证”页维护，
  #       不是 cpolar.yml 的配置项: https://dashboard.cpolar.com/auth
COMMENTS
  } > "$target"
}

NEW_CONFIG="$TMP_DIR/cpolar.yml.new"
if [[ -n "$CUSTOM_CONFIG" ]]; then
  log "使用指定配置文件: $CUSTOM_CONFIG"
  cp "$CUSTOM_CONFIG" "$NEW_CONFIG"
  if grep -q '^authtoken:[[:space:]]*REPLACE_WITH_YOUR_TOKEN' "$NEW_CONFIG"; then
    sed -i "s|^authtoken:.*|authtoken: $TOKEN|" "$NEW_CONFIG"
  fi
else
  log "生成 cpolar.yml（SSH 默认开启，地区: $REGION）"
  generate_config "$NEW_CONFIG"
fi

if [[ -f "$CONFIG_FILE" ]]; then
  if (( ! FORCE_CONFIG )); then
    BACKUP="${CONFIG_FILE}.bak.$(date +%Y%m%d%H%M%S)"
    cp -p "$CONFIG_FILE" "$BACKUP"
    warn "已备份原有配置文件: $BACKUP"
  else
    warn "--force-config: 原有配置文件将被覆盖（不备份）"
  fi
fi

install -d -m 755 "$(dirname "$CONFIG_FILE")"
install -m 644 -o root -g root "$NEW_CONFIG" "$CONFIG_FILE"

grep -q '^authtoken:' "$CONFIG_FILE" || die "配置缺少 authtoken"
grep -q '^tunnels:' "$CONFIG_FILE" || die "配置缺少 tunnels 段"
if grep -q $'\t' "$CONFIG_FILE"; then
  warn "配置中包含 TAB 字符，YAML 缩进可能异常"
fi
if command -v python3 >/dev/null 2>&1 && python3 -c 'import yaml' 2>/dev/null; then
  python3 -c 'import sys, yaml; yaml.safe_load(open(sys.argv[1]))' "$CONFIG_FILE" \
    || die "YAML 语法校验失败，请检查: $CONFIG_FILE"
fi
log "配置文件已写入: $CONFIG_FILE（权限 644，避免官方默认的 666 全局可写）"

# ---------- 可选隧道测试 ----------
if [[ -n "$TEST_PORT" ]]; then
  command -v timeout >/dev/null 2>&1 || die "隧道测试需要 timeout 命令（coreutils）"
  log "临时测试隧道 cpolar http $TEST_PORT（15 秒后自动退出）"
  warn "专业版允许 2 个在线进程；测试会在启动服务之前进行，以免占用配额"
  timeout 15 cpolar http "$TEST_PORT" || true
fi

# ---------- systemd 服务 ----------
if (( START_SERVICE )) && command -v systemctl >/dev/null 2>&1; then
  log "设置开机自启: systemctl enable cpolar"
  systemctl enable cpolar
  if systemctl is-active --quiet cpolar; then
    log "服务已在运行，重启以加载新配置"
    systemctl restart cpolar
  else
    log "启动服务: systemctl start cpolar"
    systemctl start cpolar
  fi
  log "服务状态:"
  systemctl --no-pager status cpolar || true
else
  warn "已跳过服务启动，可手动执行: systemctl enable --now cpolar"
fi

# ---------- 完成提示 ----------
LAN_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
if (( ENABLE_SSH )); then
  TUNNEL_SUMMARY="SSH(local $SSH_PORT/tcp)"
else
  TUNNEL_SUMMARY="SSH(未启用)"
fi
if (( WEB_PORT > 0 )); then
  TUNNEL_SUMMARY+=", Website(local $WEB_PORT/http)"
fi
if (( ENABLE_SSH )) && [[ -n "$SSH_REMOTE_ADDR" ]]; then
  SSH_HOST="${SSH_REMOTE_ADDR%:*}"
  SSH_PUB_PORT="${SSH_REMOTE_ADDR##*:}"
  SSH_LINE="ssh <用户名>@$SSH_HOST -p $SSH_PUB_PORT"
elif (( ENABLE_SSH )); then
  SSH_LINE="ssh <用户名>@<状态页显示的TCP地址> -p <状态页显示的端口>"
else
  SSH_LINE="未启用（--no-ssh）"
fi

cat <<EOF

${C_GREEN}cpolar 安装与配置完成${C_RESET}

  配置文件      : $CONFIG_FILE
  地区          : $REGION
  本地 Web UI   : http://127.0.0.1:9200 （或 http://${LAN_IP:-<局域网IP>}:9200 ，用 cpolar 账号登录）
  在线状态查看  : $STATUS_URL
  预留域名/TCP  : $RESERVE_URL
  隧道          : $TUNNEL_SUMMARY
  远程 SSH      : $SSH_LINE

常用命令:
  cpolar version                 查看版本
  cpolar status                  查看隧道状态
  systemctl status cpolar        查看服务状态
  systemctl restart cpolar       修改配置后重启服务
  cpolar start ssh               单独启动 SSH 隧道

安全提示:
  SSH 已暴露到公网，请务必使用密钥登录并禁用密码认证；
  IP 白名单请在控制台“验证”页添加（https://dashboard.cpolar.com/auth），该限制不由 cpolar.yml 控制。

卸载: sudo bash $SCRIPT_PATH --uninstall
EOF
