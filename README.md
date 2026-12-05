# Sing-box-yg 多用户管理 v2（多用户共用主节点端口）

## v2.0.3 更新（2026-12-05）

修复一个 v2.0.0 引入、v2.0.1/2.0.2 没覆盖到的显示问题：**跑 `sb` 菜单时出现
`jq: error (at <stdin>:263): Cannot iterate over null (null)`（有几个用户就出现几次）**。
原因：原脚本的 `sbymfl`（分流域名显示）按下标读 `.route.rules[1..6]`，
但 `sync` 把用户规则（`auth_user`）插在 `rules[0]`（sniff）之后，分流规则整体后移，
下标就指到用户规则上（没有 `domain_suffix`/`geosite`），`join(null)` 报错，
而且分流显示的值也是错位的（读到的是别的组）。注意这只是显示问题，
路由本身是按内容匹配的，节点和分流功能不受影响。
修复：`sbymfl` 改成先滤掉用户规则（`map(select(.auth_user == null))`）再按下标读，
并给 `join` 加 `// []` 兜底（规则缺失时返回空串，不报错）。已装 v2.0.x 的重新运行
`install.sh` 即可，用户库和地址池不受影响。

## v2.0.2 更新（2026-12-05）

修复一个 v2.0.1 引入的回归：**装完/更新后 `sb` 报 `/usr/bin/sb: Permission denied`**。
原因：`install.sh` 第 5 步用 `awk … > "$f.tmp" && mv "$f.tmp" "$f"` 改文件，
重定向生成的新文件默认是 644，`mv` 替换后 `/usr/bin/sb` 丢了可执行位
（v2.0.0 的 1–4 步都用 `sed -i`，`sed -i` 会保留原文件权限，所以没出问题）。
修复：第 5 步 `mv` 之后补 `chmod 755`。已中招的直接在 VPS 上跑
`chmod +x /usr/bin/sb` 就好，不用重装；手动把 `sb.sh` 拷到 `/usr/bin/sb`
的，也记得补这一步（GitHub 网页上传/下载下来的文件默认也是 644）。

## v2.0.1 更新（2026-12-05）

修复一个 v2.0.0 的 bug：**装了多用户之后，sb 菜单里换 Reality 伪装域名、换端口、换 VMess 路径都不生效**。
原因：原脚本这些功能是按行号 sed 改 `sb.json`（比如 Reality 域名在第 23/27 行），
但 `sb-users sync` 用 jq 重排并注入用户后，`sb.json` 的行号变了（sb11 模板光重排就差 2 行，
每注入 1 个用户又往后推 5 行），行号 sed 就改错行或改不上；模板 `sb10/sb11.json` 行号没变，
所以模板被改了、运行中的 `sb.json` 没变，看起来就是“改了也不生效”，菜单 9 和 `sb-users show`
显示的还是旧内容。修复：`changeym`、`changeport`、`changeuuid` 每次重启前，
先把当前模板拷回 `sb.json` 再同步用户（`changewg`/`changef` 等函数本来就是这么做的），
`install.sh` 打补丁时也会自动加上这个修复。已装 v2.0.0 的直接重新运行 `install.sh` 即可，
用户库和地址池不受影响。

给勇哥（yonggekkk）的 sing-box 五合一 VPS 脚本（https://github.com/yonggekkk/sing-box-yg）
加一个多用户管理系统：**多个用户共用主节点的 5 个端口
（VLESS-Reality、VMess-WS、Hysteria2、TUIC、AnyTLS），不同用户只改变 UUID；
每用户的全部 5 个协议流量，都从他那个指定的出口 IP 出去（按用户分出口，不是按协议分）。**

## v2 设计（一句话）

- **共用端口**：不给用户建独立入站、不分配端口。用户直接加进主节点的 5 个入站
  （`vless-sb`、`vmess-sb`、`hy2-sb`、`tuic5-sb`、`anytls-sb`），
  端口与原版脚本设定完全一致；换端口只通过 sb 主菜单的原脚本 4 号换端口功能全局更换，
  换完自动对所有用户生效，不用逐个用户改。
- **每用户一个 UUID**：用作 VLESS/VMess 的 UUID，同时用作 Hysteria2/TUIC/AnyTLS 的密码
  （TUIC 的 uuid 和 password 都是该 UUID），与原版脚本“一个 uuid 管 5 个协议”的惯例一致。
- **出口 IP 只作绑定**：每用户指定一个不同的 IP（可为公网 IP，也可为服务商 NAT 到公网的
  内网/私有 IP，两种情况机制相同：`ip addr add` 配到网卡 + `inet4_bind_address` 绑定）。
  该 IP 只用作出口源地址，**不出现在节点链接里**；链接里的服务器地址、端口、
  Reality 公钥/short_id、VMess WS 路径都与主节点完全相同——
  即不同用户的节点链接除 UUID 外一模一样（末尾 `#` 标签用用户名区分）。
- **auth_user 分流**：路由上用一条 `{"auth_user": ["<用户名>"], "outbound": "direct-u-<用户名>"}`
  规则把该用户指到他的专用 direct 出站。这是 sing-box 官方支持的机制：
  5 个协议的入站用户都支持 `name` 字段，认证后 `metadata.User` 即该用户的 name；
  主用户没有 name，不会命中任何用户规则，仍走最后的 direct 兜底。
  全部用户规则作为一块插在原配置第 1 条规则（`sniff` 动作）之后、
  其它规则与最后的 direct 兜底之前。

## 文件清单

| 文件 | 说明 |
|---|---|
| `sb-users.sh` | 多用户管理 companion 脚本（核心，v2.0.3），安装后放在 `/usr/bin/sb-users` |
| `install.sh` | 安装脚本：装 companion，并给原 `sb` 打补丁；也可单独给一份 sb 脚本打补丁 |
| `sb.sh` | 打好补丁的 sb 脚本（可直接放到 `/usr/bin/sb` 替换原脚本） |
| `sb-original.sh` | 原脚本参考副本（v26.4.11 时期，4468 行），**不要改动**，只用来对照和重新打补丁 |

## 为什么是 companion + 菜单补丁，而不是 fork 一份完整 sb.sh

原脚本 4468 行，上游经常更新。完整 fork 一份改过的 sb.sh，意味着以后每次上游更新
都要重新合并一遍，很容易丢改动或合错。companion 方案把多用户逻辑全部放在独立的
`sb-users.sh` 里，原脚本只打 4 处最小补丁：

1. 主菜单加一行 `17. 多用户管理`；
2. 选择范围 `0-16` 改成 `0-17`；
3. 菜单分发加 `17) sb-users; sb;;`（进管理界面，退出后回主菜单）；
4. 配置重生成点加钩子：原脚本有 6 处会把 `sb.json` 从模板重建
   （`inssbjsonser`、`changewg`、`changef`、`upsbcroe`、`ins`），
   每处后面加一行，配置重建后自动跑 `sb-users sync` 把用户段落恢复回来。

补丁由 `install.sh` 用 sed 打，操作前备份原文件为 `<原文件>.bak.yg-users`，
打完做 `bash -n` 语法检查和关键点验证，失败自动恢复备份；重复打补丁是安全的
（已有的补丁不会重复加）。

## 安装

先确认已经用原脚本装好 sing-box（`/etc/s-box/sb.json` 和 `/etc/s-box/sing-box` 存在），
然后在解压后的目录里以 root 执行：

```bash
bash install.sh
```

安装过程：把 `sb-users.sh` 复制到 `/usr/bin/sb-users` 并加执行权限，
创建数据目录 `/etc/s-box/users/`，给 `/usr/bin/sb` 打补丁。
如果 `/usr/bin/sb` 不存在，会跳过打补丁（可手动把本目录的 `sb.sh` 放到 `/usr/bin/sb`）。

只想生成/验证一份打好补丁的 sb.sh，不安装：

```bash
bash install.sh patch /path/to/sb.sh
```

## 使用

### 交互菜单

```bash
sb-users            # 或在 sb 主菜单选 17
```

菜单：1 添加用户 / 2 删除用户 / 3 用户列表 / 4 查看用户节点链接 / 5 IP 地址池管理 /
6 同步用户配置到 sing-box（修复/重建）/ 0 退出。

### 命令行（适合写脚本）

```bash
sb-users ip-add 203.0.113.10        # 把出口 IP 加入地址池（可多次添加；内网 IP 也一样加）
sb-users ip-del 203.0.113.10        # 从地址池删除 IP
sb-users ip-list                    # 查看地址池（哪个 IP 空闲/被谁用、是否已配网卡）
sb-users add zhangsan               # 加用户，自动取池里第一个空闲 IP，生成 UUID 并打印链接
sb-users add lisi 203.0.113.11      # 加用户并指定出口 IP
sb-users del zhangsan               # 删用户（会问一次确认）
sb-users del zhangsan y             # 删用户，跳过确认
sb-users list                       # 列出所有用户（名字、出口 IP、UUID、同步状态；端口与主节点相同）
sb-users show zhangsan              # 查看某用户的 5 条节点链接（除 UUID 外与主节点一致）
sb-users sync                       # 把用户库重新合并进 sb.json（修复/重建，幂等）
```

添加用户时会自动：从池里取下一个空闲 IP（或用指定的）→ 检查/配到网卡 →
用 `sing-box generate uuid` 生成一个 UUID → 写用户库 → `sync` 注入主入站、
专用 direct 出站与 auth_user 规则 → 校验配置 → 重启 sing-box → 打印 5 条节点链接。
不再分配端口、不再生成 Reality 密钥对（共用主节点的）。

### 换端口（全局，所有用户一起变）

端口只通过 sb 主菜单的原脚本 4 号换端口功能更换。换完后原脚本重建配置，
钩子会自动跑 `sb-users sync` 把用户重新注入，端口即为新端口，
各用户的链接用 `sb-users show <用户名>` 重新取即可。不用逐个用户改端口。

## 按用户出口的原理

每个用户在 `sb.json` 里只有：

- **5 个主入站里各一个带名用户**：往 `vless-sb` 加 `{name, uuid, flow: "xtls-rprx-vision"}`、
  往 `vmess-sb` 加 `{name, uuid, alterId: 0}`、往 `hy2-sb` 加 `{name, password: uuid}`、
  往 `tuic5-sb` 加 `{name, uuid, password: uuid}`、往 `anytls-sb` 加 `{name, password: uuid}`
  （仅当 `anytls-sb` 存在且内核 ≥ 1.12.0；缺失时跳过该协议）。
  主入站的 Reality 配置、VMess WS 路径、端口一律不动；主用户无 name，不会被误删；
- **1 个专用 direct 出站**（tag 为 `direct-u-<用户名>`），用 sing-box 的 dial 字段
  `inet4_bind_address` 绑定到该用户的出口 IP；
- **1 条路由规则**：`{"auth_user": ["<用户名>"], "outbound": "direct-u-<用户名>"}`，
  全部用户规则作为一块插在路由规则第 1 条之后（第 0 条是 `sniff` 动作，保持不动），
  在原脚本的分流规则和最后的 direct 兜底规则之前——这样该用户 5 个协议的流量一定走他的出口，
  不会被原分流规则拐走；主用户无 name，不命中任何用户规则，仍走最后的 direct 兜底。

字段名依据：sing-box 官方文档（sing-box.sagernet.org）Dial Fields，
旧的 `bind_address` 在 sing-box **1.1** 起拆分为 `inet4_bind_address` / `inet6_bind_address`，
原脚本安装的 1.10 / 1.11 / 1.12 / 1.13 / 1.14 均可用 `inet4_bind_address`；
路由规则的 `auth_user` 字段与各入站用户的 `name` 字段均为官方文档确认
（VLESS/TUIC/VMess 源码与官方文档均可佐证）。

## 用户隔离

- 不同用户只差一个 UUID：链接除 UUID 外一模一样，端口、Reality 公钥/short_id、
  VMess WS 路径、服务器地址全与主节点相同；各用户流量按 `auth_user` 分到各自的
  direct 出站，从各自的出口 IP 出去，互不干扰；
- 删用户就是把他的带名用户、专用出站、auth_user 规则从配置里清掉，
  IP 回到池里，不影响其他用户和主用户；
- 主节点（原脚本的 5 个协议、原来的 UUID）完全不受影响，仍走原来的出口。

## IP 地址池

- 数据在 `/etc/s-box/users/`：`users.json`（用户库，格式 `[{name, ip, uuid, created}]`，
  不再有 ports / reality 字段）、`ip-pool.txt`（地址池，每行一个 IP，
  排序存放，分配时取第一个空闲的）、`managed-ips.txt`（本脚本给网卡加上过的 IP）。
- `ip-add` 时先检查 IP 是否已配到网卡（`ip addr` 检查）：缺了就用
  `ip addr add <IP>/32 dev <默认出口网卡>` 加上；实在加不上就明确报错并拒绝入池，
  不会把一个配不上的 IP 分给用户。
- `ip-del` 时：如果 IP 正在被用户使用，拒绝；如果是服务器主 IP，拒绝
  （删了会影响主节点）；只有本脚本加上过的 IP，才会尝试从网卡移除。
- **IP 必须先在服务商后台绑定到这台 VPS**（比如在面板里把附加 IP 指到这台机器），
  否则 `ip addr add` 会失败——这是正常的，脚本会告诉你去检查后台绑定。
  内网/私有 IP（服务商 NAT 到公网）也一样：先在后台绑定，再 `ip addr add` 配到网卡，
  机制与公网 IP 相同。

## 节点链接格式（与原脚本一致，可直接导入客户端）

- `vless://<uuid>@<主节点地址>:<主端口>?encryption=none&flow=xtls-rprx-vision&security=reality&sni=<SNI>&fp=chrome&pbk=<主节点公钥>&sid=<主节点short_id>&type=tcp&headerType=none#vl-reality-<用户名>`
- `vmess://<base64>`，解开是标准 VMess JSON（`net=ws`，`path=<主节点uuid>-vm`；
  有 TLS 时 `add/host/sni` 用域名并带 `fp=chrome`，无 TLS 时 `add` 用主节点地址、
  `host` 用基础配置的 `tls.server_name`，与原脚本 `resvmess` 一致）
- `hysteria2://<uuid>@<主节点地址>:<主端口>?security=tls&alpn=h3&insecure=0&allowInsecure=0&sni=<SNI>&pinSHA256=<证书指纹>#hy2-<用户名>`（自签证书时；域名证书时无 `pinSHA256`，与原脚本一致）
- `tuic://<uuid>:<uuid>@<主节点地址>:<主端口>?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=<SNI>&insecure=<0/1>&allowInsecure=<0/1>&allow_insecure=<0/1>#tu5-<用户名>`
- `anytls://<uuid>@<主节点地址>:<主端口>?sni=<SNI>&allowInsecure=<0/1>&insecure=<0/1>#anytls-<用户名>`

自签证书时 SNI 用 `www.bing.com`、地址用主节点地址；域名证书时 SNI 和地址都用域名
（域名取自 `/root/ygkkkca/ca.log`，与原脚本一致）。一处小修正：原脚本 AnyTLS 链接是
`anytls://…?&sni=…`（`?` 后多个 `&`），这里改成了干净的 `?sni=…`，含义相同，客户端解析更稳。
Reality 公钥取法与原脚本 `resvless` 一致：优先读 `/etc/s-box/public.key`，
缺失时从 `private_key` 用 openssl 推导 X25519 公钥（已验证推导结果与 public.key 完全一致）。

## 从 v1 迁移

v1 是“每用户独立端口 + 每用户 Reality 密钥对”的设计，v2 改为共用主节点端口。
已在用 v1 的用户，**替换脚本后执行一次 `sb-users sync` 即可**：

- 旧的每用户入站（`vless-u-*` 等）、旧的 `direct-u-*` 出站与旧的 inbound 式路由规则会被清掉；
- 用户按 v2 重新注入主入站，**UUID 保留不变**（仍用 users.json 里的值），
  端口变为与主节点相同；
- 用 `sb-users show <用户名>` 重新取链接（除 UUID 外与主节点一致）。

注意：v1 的 users.json 里有 `ports` 与 `reality` 字段，v2 同步时只读 `name`/`ip`/`uuid`，
这两个旧字段会被忽略，不用手动删。

## 局限性与注意事项

- **只绑定 IPv4 出口**：用户访问纯 IPv6 目标会失败（出站只绑了 `inet4_bind_address`）。
  如需 IPv6，可给 direct 出站再加 `inet6_bind_address`，或另加规则，本版暂未做。
- **主节点不受影响**：原脚本的 5 个节点仍用原 UUID、原出口；本系统只管新增的用户。
- **不接管原脚本的其他功能**：Argo 临时/固定节点、订阅、Warp 分流、WARP-plus-Socks5 等
  仍按原脚本走；用户规则插在分流规则之前，所以用户流量不受原分流规则影响（这是有意的）。
- **AnyTLS 需要内核 ≥ 1.12.0** 且基础配置里有 `anytls-sb` 入站；内核是 1.10/1.11 或
  配置里没有 `anytls-sb` 时，添加用户只建 4 个协议并会明确提示。
- **端口不能按用户指定**：所有用户共用主节点端口，换端口是全局的（sb 菜单 4 号）。
- **原脚本模板的 1.14 兼容问题（与本系统无关）**：原脚本 `sb10.json`（1.10 分支）里有
  `domain_strategy`，sing-box 1.14 会拒绝该配置（1.12 起废弃，1.14 起移除，
  需设 `ENABLE_DEPRECATED_LEGACY_DOMAIN_STRATEGY_OPTIONS=true` 才能用）；
  `sb11.json` 模板没有这个问题。如果你的内核是 1.14 且配置走 sb10 分支，
  先让原脚本生成 sb11 分支的配置（升级内核到 1.11+），再用本系统。
- **重启**：`sync`、`add`、`del` 成功后会重启 sing-box 服务使配置生效；
  配置重建的钩子触发时，原脚本本身也会重启，可能出现两次重启（无害，只是多等几秒）。
  配置无变化时 `sync` 是空操作，不写回、不重启。
- **删除用户立即生效**：IP 马上回到池里；删除最后一个用户时，配置里的用户段落会被清干净。
- **备份**：每次同步前把当时的 `sb.json` 备份到 `/etc/s-box/users/sb.json.bak`；
  校验失败时自动恢复原配置，不会把坏配置写进去。

## 验证结果（2026-12-03，沙箱实测，sing-box 1.14.7 真实内核）

- `bash -n`：`sb-users.sh`（v2.0.3，590 行）通过；`sb.sh`（v2.0.3 补丁版）与 `install.sh` 通过。
- 用从原脚本 `sb11.json` 模板提取的真实基础配置测试（5 个主入站真实 tag 与结构、
  主 UUID、Reality 密钥对、自签证书、sniff + 最后 direct 兜底的路由规则）：
  - **加 2 个用户 + sync**：`sing-box check` 通过；用户进入 5 个主入站（主用户在前、无 name）、
    `direct-u-*` 出站与 `auth_user` 规则齐全；主入站 Reality 配置、VMess 路径、端口未动；
    `list` 显示两人已同步；`show` 的链接除 UUID 与 `#` 标签外完全相同。
  - **功能测试（分流）**：用 sing-box 客户端实测，服务端 debug 日志逐条确认——
    VMess-WS 与 AnyTLS 上，alice 命中 `match[1] auth_user=alice => route(direct-u-alice)`、
    bob 命中 `match[2] auth_user=bob => route(direct-u-bob)`、主用户（无 name）不命中任何用户规则、
    走最后的 `direct` 兜底；VLESS（普通 TLS 变体，见下）同样三人分流正确。
    出口绑定也验证：alice（绑 127.0.0.1）到环回目标 HTTP 200，
    bob（绑 198.19.0.2）到环回目标因跨地址环回被系统拦截而超时（符合绑定语义）。
  - **VLESS-Reality**：在沙箱里握手始终失败（服务端 `REALITY: processed invalid connection`，
    客户端 `tls: first record does not look like a TLS handshake`）。原因是沙箱网络：
    Reality 握手用的 detour 域名 `www.microsoft.com` 在沙箱 DNS 里解析到沙箱内部地址
    `198.18.194.128`（透明代理），不是真实微软 IP，导致握手无法完成。
    这是沙箱环境问题，不是 v2 设计问题——VLESS 入站的用户归属与 `auth_user` 分流机制
    已由同入站的普通 TLS 变体验证通过（与 Reality 共用同一套入站用户与路由逻辑）。
  - **Hysteria2 / TUIC**：沙箱禁止创建 UDP socket（`PermissionError: Operation not permitted`），
    QUIC 握手包根本发不出去，服务端收不到任何连接；这是沙箱限制，不是设计问题。
    两协议的入站用户注入与出站/规则生成与 VMess/AnyTLS 同一套代码，已由配置检查覆盖。
  - **del 一个用户**：bob 从 5 个主入站、专用出站、auth_user 规则里彻底消失，
    alice 与主用户不受影响；再跑一次 `sync` 是空操作（配置 md5 不变、不重启）。
  - **v1 清理**：手工造 v1 风格配置（`vless-u-carol` 入站 + inbound 式路由规则 +
    `direct-u-carol` 出站）与 v1 风格 users.json（含 ports 与 reality 密钥），
    跑 v2 `sync` 后 v1 段落全部清掉，carol 被重新注入 5 个主入站，UUID 保留 v1 的值，
    端口变为主节点端口。
  - **换端口**：改 5 个主入站端口模拟 sb 换端口，跑 `sync` 后用户仍在，
    `show` 的链接（含解码后的 VMess）全部是新端口；`sync` 本身识别为无变化、不重启。
  - **无 AnyTLS**：去掉 `anytls-sb` 的配置上加用户，只建 4 个协议、不报错，
    `show` 只打印 4 条链接。
- 沙箱限制（与 v1 相同）：测试沙箱不允许 `ip addr add`（无 CAP_NET_ADMIN），
  所以“网卡加 IP 成功”这条路径没能在沙箱里跑通，只验证了已在网卡上的 IP
  （127.0.0.1、198.19.0.2）可直接用；在真实 VPS（root + 完整权限）上
  `ip addr add <IP>/32 dev <网卡>` 是标准命令，应可正常工作。
- 测试方法教训（已修正）：沙箱环境变量 `no_proxy` 包含 `127.0.0.1`，
  会导致 curl 绕过 SOCKS5 代理直连目标，使功能测试结果全部失真
  （曾误判为 `auth_user` 失效）；修正后测试驱动在 curl 时清掉
  `no_proxy`/`NO_PROXY` 与全部 `*_proxy` 变量，流量才真正走代理。
  另：环回目标无法区分“走 direct-u-alice”与“走 direct 兜底”
  （内核对环回目标一律用 127.0.0.1 作源地址），分流结论以服务端
  `router: match[N] auth_user=… => route(…)` 的 debug 日志为准。

## v2.0.3 验证（2026-12-05，沙箱实测）

- **bug 复现**：用原脚本 `sb11.json` 模板的真实基础配置，先跑 `sync` 注入 2 个用户，
  再按旧版 `sbymfl` 的做法读 `.route.rules[1..4].domain_suffix | join(" ")`：
  恰好报 2 次 `jq: error (at <stdin>:259): Cannot iterate over null (null)`，
  与用户截图里的 2 次报错一致（有几个用户就报几次；`rules[1]`、`rules[2]` 是用户规则，
  没有 `domain_suffix`）；后两条读数虽没报错，但读到的是错位后的规则，值是错的。
- **修复后**：同样流程，改成先滤掉 `auth_user` 规则再按下标读并加 `// []` 兜底，
  6 条读数 0 报错，值与原配置一致（4 条分流规则的 `yg_kkk`，其余为空串）。
- `install.sh patch` 在原版脚本上跑出的结果，与手工打好补丁的 `sb.sh` 用 `diff` 比对完全一致，
  打完补丁后文件仍是 755；`bash -n` 全部通过。

## v2.0.2 验证（2026-12-05）

- 在沙箱里对一份 755 的 sb 脚本跑 `install.sh patch`，打完补丁后文件仍是 755
  （修复前会变成 644）；补丁内容与手工打好补丁的 `sb.sh` 用 `diff` 比对完全一致。

## v2.0.1 验证（2026-12-05，沙箱实测）

- **bug 复现**：用原脚本 `sb11.json` 模板的真实基础配置，先跑 `sync` 注入 1 个用户，
  再按旧版 `changeym` 的做法对三份文件做行号 sed（23/27 行换 Reality 域名）：
  模板被改成新域名，但 `sb.json` 里还是旧域名——`sb.json` 经 jq 重排后
  `server_name` 已不在 23 行（sb11 模板光重排就差 2 行，加 1 个用户又推后 5 行，
  实测在 26 行），sed 改的是 `],` 与 `"reality": {` 这两行，什么都没改成。
  VMess 换端口（41 行 sed）同样复现：模板端口变了，`sb.json` 还是旧端口。
- **修复后**：同样流程，模板 sed 后拷回 `sb.json` 再 `sync`，
  `sb.json` 里的域名与端口都变成新值，用户仍在（5 个主入站、专用出站、
  `auth_user` 规则齐全），`sb-users show` 显示的 `sni=` 也是新域名。
- `install.sh patch` 在原版脚本上跑出的结果，与手工打好补丁的 `sb.sh` 用 `diff` 比对完全一致；
  `bash -n` 全部通过。
