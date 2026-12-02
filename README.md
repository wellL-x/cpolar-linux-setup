# cpolar Linux 安装与配置

一套用于 Linux（含 Jetson / ARM 设备）的 cpolar 内网穿透安装与运维脚本。默认只启用 SSH 隧道，Website 隧道按需开启；支持专业版的自定义域名、固定 TCP 地址、端到端 TLS 等配置。

## 文件说明

| 文件 | 用途 |
|---|---|
| `install_cpolar.sh` | 仅负责安装：下载客户端、写入 authtoken、装 systemd 服务，最后调用 `cpolarctl.sh` 完成首次配置 |
| `cpolarctl.sh` | 配置与运维：读取 `cpolar.env` 生成 `cpolar.yml`、备份、启动/停止/重启、状态、日志 |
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

安装脚本会：下载官方客户端 → 写入 authtoken → 调用 `cpolarctl.sh` 生成 `/usr/local/etc/cpolar/cpolar.yml` 并启动服务 → 打印结果。覆盖已有配置时会自动备份为 `cpolar.yml.bak.<时间戳>`。

**职责划分**：`install_cpolar.sh` 只管安装；所有配置相关操作（读取 `cpolar.env`、生成 `cpolar.yml`、重启生效）都在 `cpolarctl.sh`。因此改完配置**不需要重跑安装脚本**，只需 `cpolarctl.sh restart`。

### 用配置文件一次性指定所有参数（推荐）

如果不想每次敲一长串命令行参数，把参数写进 `cpolar.env` 即可。脚本默认自动读取同目录的该文件：

```bash
cp cpolar.env.example cpolar.env
chmod 600 cpolar.env
nano cpolar.env          # 填入 token、固定 TCP 地址、域名等
sudo bash install_cpolar.sh
```

也可显式指定：`sudo bash install_cpolar.sh --env-file ./my.env`；临时忽略：`--no-env`。命令行参数优先级高于配置文件。

## 开通后如何使用（完整流程）

开通 cpolar 账号并预留好资源后，按下面六步即可从零用到实际连接。

### 第 1 步：在控制台开通 / 预留资源

1. 登录 https://dashboard.cpolar.com
2. 左侧「验证」页复制 **authtoken**。
3. 左侧「预留」页创建需要的资源：
   - **保留 TCP 地址**：拿到一个固定公网地址，如 `1.tcp.vip.cpolar.cn:20050`。SSH 用它后地址不再变化。
   - **保留自定义域名**：填入你自己的域名（如 `demo.example.com`），控制台会给出一条 CNAME 记录值。
4. 若用自定义域名，到你的 DNS 服务商处添加一条 CNAME 记录，把域名指向第 3 步拿到的 CNAME 值，等待解析生效（可用 `ping demo.example.com` 验证）。

### 第 2 步：把开通的信息填入配置文件

```bash
cd cpolar-linux-setup
cp cpolar.env.example cpolar.env
chmod 600 cpolar.env
nano cpolar.env
```

按需填写：

```bash
CPOLAR_TOKEN=你的authtoken
CPOLAR_SSH_REMOTE_ADDR=1.tcp.vip.cpolar.cn:20050   # 第 1 步预留的固定 TCP 地址
CPOLAR_DOMAIN=demo.example.com                     # 若开通了自定义域名（Website 用）
CPOLAR_WEB_PORT=8080                               # 需要 Website 隧道时才填，默认 0 不启用
```

**注意**：固定 TCP 地址和域名是 cpolar 服务端分配的资源，必须先在第 1 步预留才会得到具体值。配置文件只负责填写已获取的值，脚本不会代为申请。

### 第 3 步：应用配置

- **尚未安装 cpolar**：运行 `sudo bash install_cpolar.sh`，它只负责安装客户端和认证，并调用 `cpolarctl.sh` 按 `cpolar.env` 完成首次配置与启动。
- **已安装，只是改了参数**：只需执行 `sudo bash cpolarctl.sh restart`——它会读取 `cpolar.env` 重新生成 `cpolar.yml`（自动备份原文件）并重启服务。**不需要重跑安装脚本。**

只改 `cpolar.env` 文件本身不会立即生效，必须执行 `cpolarctl.sh restart`（或 `cpolarctl.sh apply --no-restart` 只生成配置、稍后再重启）。

### 第 4 步：验证隧道在线

```bash
systemctl is-active cpolar          # 应返回 active
sudo bash cpolarctl.sh status       # 查看服务状态
sudo bash cpolarctl.sh url          # 打印状态页与本地 Web UI 地址
```

再到 https://dashboard.cpolar.com/status 查看「在线隧道列表」，确认 ssh（以及可选的 website）显示为在线。

### 第 5 步：实际连接使用

**SSH 远程登录**（用户名是设备上的系统用户，不是 cpolar 账号）：

仅开通固定 TCP 地址时：

```bash
ssh run@1.tcp.vip.cpolar.cn -p 20050
```

想免输 `-p`，在**你自己的客户端机器**上写 `~/.ssh/config`：

```text
Host myserver
    HostName 1.tcp.vip.cpolar.cn
    Port 20050
    User run
    IdentityFile ~/.ssh/id_ed25519
```

之后执行 `ssh myserver` 即可。若还想用自己的域名代替长地址，把域名 CNAME 指向 `1.tcp.vip.cpolar.cn`，并将 `HostName` 改为你的域名（`Port` 仍需保留，因为 SSH 默认连 22）。

**Website 访问**（若第 2 步启用了 `CPOLAR_WEB_PORT`）：

浏览器访问状态页中 website 隧道给出的地址；若配了自定义域名则访问 `https://demo.example.com`。注意它转发到本地 8080，需确保该端口上有服务在运行。

### 第 6 步：确认开机自启

```bash
systemctl is-enabled cpolar         # 返回 enabled 表示会开机自启
```

若返回 `disabled`，执行 `sudo systemctl enable cpolar`。用 `sudo bash cpolarctl.sh start` 启动也是同样效果（`enable --now`）。

## 默认行为

默认配置**只有 SSH 隧道**（本地 22/tcp），不会创建 Website 隧道。原因：大多数使用场景只需要远程登录，多余的隧道会占用配额并暴露端口。

如需 Website 隧道，显式指定端口：

```bash
sudo bash install_cpolar.sh --web-port 8080
```

使用 `--domain`、`--subdomain`、`--crt`、`--key`、`--bind-tls`、`--web-auth`、`--redirect-https` 等 Website 专属参数时，脚本会自动启用 8080，无需再加 `--web-port`。

## 服务管理命令

```bash
sudo bash cpolarctl.sh start        # 启动并设置开机自启
sudo bash cpolarctl.sh stop         # 停止服务
sudo bash cpolarctl.sh restart      # 按 cpolar.env 重新生成配置并重启（改配置后用这个）
sudo bash cpolarctl.sh apply        # 同上，显式应用配置
sudo bash cpolarctl.sh apply --no-restart  # 只生成配置，不重启
sudo bash cpolarctl.sh status       # 查看状态
sudo bash cpolarctl.sh tunnels      # 打印当前在线隧道的公网地址与端口
sudo bash cpolarctl.sh logs         # 实时日志
sudo bash cpolarctl.sh config-env   # 编辑 cpolar.env（参数文件）
sudo bash cpolarctl.sh config       # 直接编辑 cpolar.yml（若有 cpolar.env，restart 会覆盖）
sudo bash cpolarctl.sh url          # 打印状态页与本地 Web UI 地址
```

- 在线隧道列表：https://dashboard.cpolar.com/status
- 本地管理界面：`http://<设备IP>:9200`，用 cpolar 账号登录

`start` / `restart` / `apply` 成功后会等待 3 秒并自动尝试打印在线地址；也可随时用 `cpolarctl.sh tunnels` 单独查询。该查询读取本地 4040 inspect 接口（cpolar/ngrok 提供，官方文档未公开），输出示例：

```text
当前在线隧道:
  ssh          tcp   tcp://6.tcp.cpolar.cn:12325 -> 22
```

若 4040 接口未启用或查询失败，脚本会降级提示到状态页查看，不影响服务运行。这是获取**随机地址**的自动方式；固定地址则直接来自 `cpolar.env`。

## 专业版配置要点

所有隧道配置都通过 `cpolar.env` 填写，再由 `cpolarctl.sh` 生成 `cpolar.yml`。若直接编辑 `cpolar.yml`，注意存在 `cpolar.env` 时 `restart` 会用后者覆盖手动修改。生成后的配置结构如下：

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
这是新版 systemd 对 cpolar 官方 unit 使用 `User=nobody` 的安全提醒，不影响运行。如需消除，可用 systemd drop-in 改为专用用户：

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
依次检查：服务是否 `active` → 状态页隧道是否在线 → 设备本机 `ssh localhost` 是否通 → 用户名是否为系统用户 → 端口是否为状态页显示的公网端口。

**改了 cpolar.env 没生效**
`cpolar.env` 由 `cpolarctl.sh` 读取，执行 `sudo bash cpolarctl.sh restart` 即可重新生成配置并生效。只改文件不重启不会生效。

**卸载**

```bash
sudo bash install_cpolar.sh --uninstall
```

## 安全建议

- SSH 暴露公网后，改用密钥登录并禁用密码认证。
- 在控制台配置 IP 白名单，只允许自己的出口 IP。
- 定期轮换 authtoken。
- `cpolar.env` 含 token，权限设为 600，且不要提交到公开仓库（仓库中只保留 `.example`）。

## 官方资料

- 文档：https://www.cpolar.com/docs
- 控制台：https://dashboard.cpolar.com
