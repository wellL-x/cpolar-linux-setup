# cpolar Linux 安装与配置

一套用于 Linux（含 Jetson / ARM 设备）的 cpolar 内网穿透安装与运维脚本。默认只启用 SSH 隧道，Website 隧道按需开启；支持专业版的自定义域名、固定 TCP 地址、端到端 TLS 等配置。

## 文件说明

| 文件 | 用途 |
|---|---|
| `install_cpolar.sh` | 一键安装 cpolar、写入 authtoken、生成 `cpolar.yml`、配置 systemd 开机自启 |
| `cpolarctl.sh` | 日常运维：启动、停止、重启、状态、日志、编辑配置 |
| `cpolar-pro.yml` | 配置模板，含专业版全部可选项与注释 |
| `cpolar.env.example` | 参数配置文件示例，复制为 `cpolar.env` 填写 |

## 前置条件

- cpolar 账号（专业版可用自定义域名、固定 TCP 地址等高级功能）
- authtoken：登录后从 https://dashboard.cpolar.com/auth 左侧「验证」获取
- 预留资源：https://dashboard.cpolar.com/reserved （固定 TCP 地址 / 自定义域名）

## 安装

```bash
git clone git@github.com:wellL-x/cpolar-linux-setup.git
cd cpolar-linux-setup

# 交互输入 token（推荐，token 不进入命令行历史）
sudo bash install_cpolar.sh

# 或用环境变量（自动化场景）
CPOLAR_TOKEN=你的token sudo -E bash install_cpolar.sh
```

安装脚本会：下载官方客户端 → 写入 authtoken → 生成 `/usr/local/etc/cpolar/cpolar.yml` → `systemctl enable cpolar` → 启动服务 → 打印结果。覆盖已有配置时会自动备份为 `cpolar.yml.bak.<时间戳>`。

### 用配置文件一次性指定所有参数（推荐）

如果不想每次敲一长串命令行参数，把参数写进 `cpolar.env` 即可。脚本默认自动读取同目录的该文件：

```bash
cp cpolar.env.example cpolar.env
chmod 600 cpolar.env
nano cpolar.env          # 填入 token、固定 TCP 地址、域名等
sudo bash install_cpolar.sh
```

也可显式指定：`sudo bash install_cpolar.sh --env-file ./my.env`；临时忽略：`--no-env`。命令行参数优先级高于配置文件。

**关于固定 TCP 地址和自定义域名**：这些是 cpolar 服务端分配的资源，必须先在自己的控制台 [预留](https://dashboard.cpolar.com/reserved) 后才会得到具体值。配置文件只负责填写已获取的值（如 `1.tcp.vip.cpolar.cn:20050`），脚本不会代为申请。填好后 SSH 公网地址不再变化，可配合 `~/.ssh/config` 实现免 `-p` 登录。

## 默认行为

默认配置**只有 SSH 隧道**（本地 22/tcp），不会创建 Website 隧道。原因：大多数使用场景只需要远程登录，多余的隧道会占用配额并暴露端口。

如需 Website 隧道，显式指定端口：

```bash
sudo bash install_cpolar.sh --web-port 8080
```

使用 `--domain`、`--subdomain`、`--crt`、`--key`、`--bind-tls`、`--web-auth`、`--redirect-https` 等 Website 专属参数时，脚本会自动启用 8080，无需再加 `--web-port`。

## 使用方法

### 服务管理

```bash
sudo bash cpolarctl.sh start     # 启动并设置开机自启
sudo bash cpolarctl.sh status    # 查看状态
sudo bash cpolarctl.sh restart   # 改完配置后重启
sudo bash cpolarctl.sh logs      # 实时日志
sudo bash cpolarctl.sh config    # 编辑 cpolar.yml
sudo bash cpolarctl.sh url       # 打印状态页与本地 Web UI 地址
```

### 查看公网地址

- 在线隧道列表：https://dashboard.cpolar.com/status
- 本地管理界面：`http://<设备IP>:9200`，用 cpolar 账号登录

### SSH 远程登录

用户名是**设备上的系统用户**，不是 cpolar 账号。假设状态页显示 `tcp://23.tcp.cpolar.top:13098`：

```bash
ssh run@23.tcp.cpolar.top -p 13098
```

若已配置固定 TCP 地址（如 `1.tcp.vip.cpolar.cn:20050`），地址将不再变化，可直接写进 `~/.ssh/config` 实现免 `-p` 登录：

```text
Host myserver
    HostName 1.tcp.vip.cpolar.cn
    Port 20050
    User run
    IdentityFile ~/.ssh/id_ed25519
```

之后执行 `ssh myserver` 即可。注意：`hostname` 字段在 cpolar 中只对 HTTP/TLS 隧道有效，TCP 隧道用 `remote_addr`。

### 用配置模板

```bash
sudo bash install_cpolar.sh --config ./cpolar-pro.yml
```

模板中的 `REPLACE_WITH_YOUR_TOKEN` 会被自动替换成真实 token。取消注释对应段落即可启用自定义域名、端到端 TLS、Web UI 远程访问等隧道。

## 专业版配置要点

编辑 `/usr/local/etc/cpolar/cpolar.yml` 后必须 `sudo bash cpolarctl.sh restart`。

```yaml
authtoken: xxxxxxxx
region: cn_vip
tunnels:
  ssh:
    proto: tcp
    addr: 22
    remote_addr: 1.tcp.vip.cpolar.cn:20050   # 控制台预留的固定 TCP 地址
    region: cn_vip
  website:                                    # 按需启用
    proto: http
    addr: 8080
    hostname: demo.example.com                # 自定义域名（需预留 + CNAME）
    crt: /etc/ssl/certs/demo.crt              # 端到端 TLS 证书
    key: /etc/ssl/private/demo.key
    bind_tls: both
```

**IP 白名单**由 cpolar 服务端强制执行，只能在 https://dashboard.cpolar.com/auth 的「IP白名单」区维护，不属于 `cpolar.yml` 配置项。

## 常见问题

**systemd 提示 `Special user nobody configured, this is not safe!`**
这是新版 systemd 对 cpolar 官方 unit 使用 `User=nobody` 的安全提醒，不影响运行。如需消除，可用 systemd drop-in 改为专用用户（见下方命令）。

```bash
sudo useradd --system --no-create-home --shell /usr/sbin/nologin cpolar
sudo mkdir -p /etc/systemd/system/cpolar.service.d
sudo tee /etc/systemd/system/cpolar.service.d/user.conf >/dev/null <<'EOF'
[Service]
User=cpolar
Group=cpolar
EOF
sudo chown -R cpolar:cpolar /var/log/cpolar
sudo chown root:cpolar /usr/local/etc/cpolar/cpolar.yml
sudo systemctl daemon-reload
sudo systemctl restart cpolar
```

**SSH 连不上**
依次检查：服务是否 `active` → 状态页隧道是否在线 → 设备本机 `ssh localhost` 是否通 → 用户名是否为系统用户。

**卸载**

```bash
sudo bash install_cpolar.sh --uninstall
```

## 安全建议

- SSH 暴露公网后，改用密钥登录并禁用密码认证。
- 在控制台配置 IP 白名单，只允许自己的出口 IP。
- 定期轮换 authtoken。

## 官方资料

- 文档：https://www.cpolar.com/docs
- 控制台：https://dashboard.cpolar.com
