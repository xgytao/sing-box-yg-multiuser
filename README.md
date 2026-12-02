# Sing-box-yg 多用户管理（每用户固定出口 IPv4）

给勇哥（yonggekkk）的 sing-box 五合一 VPS 脚本（https://github.com/yonggekkk/sing-box-yg）
加一个多用户管理系统：**每个用户分配一个固定公网 IPv4，拥有自己的一套 5 个节点
（VLESS-Reality、VMess-WS、Hysteria2、TUIC、AnyTLS），用户之间互不影响；
一个用户全部 5 个协议的流量都从他那个公网 IPv4 出去（按用户分出口，不是按协议分）。**

## 文件清单

| 文件 | 说明 |
|---|---|
| `sb-users.sh` | 多用户管理 companion 脚本（核心），安装后放在 `/usr/bin/sb-users` |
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
sb-users ip-add 203.0.113.10        # 把公网 IP 加入地址池（可多次添加）
sb-users ip-del 203.0.113.10        # 从地址池删除 IP
sb-users ip-list                    # 查看地址池（哪个 IP 空闲/被谁用、是否已配网卡）
sb-users add zhangsan               # 加用户，自动取池里第一个空闲 IP，生成 5 个节点并打印链接
sb-users add lisi 203.0.113.11      # 加用户并指定出口 IP
sb-users del zhangsan               # 删用户（会问一次确认）
sb-users del zhangsan y             # 删用户，跳过确认
sb-users list                       # 列出所有用户（名字、出口 IP、端口、UUID、同步状态）
sb-users show zhangsan              # 查看某用户的 5 条节点链接
sb-users sync                       # 把用户库重新合并进 sb.json（修复/重建，幂等）
```

添加用户时会自动：从池里取下一个空闲 IP → 生成 UUID → 生成 Reality 密钥对和 short_id →
随机分配 5 个不重复的空闲端口（10000–65535，避开配置里已有端口、已分配端口和系统监听端口）→
把入站/出站/路由规则合并进 `sb.json` → 校验配置 → 重启 sing-box → 打印 5 条节点链接。

## 按用户出口的原理

每个用户在 `sb.json` 里有：

- **5 个入站**（tag 为 `vless-u-<用户名>`、`vmess-u-<用户名>`、`hy2-u-<用户名>`、
  `tuic-u-<用户名>`、`anytls-u-<用户名>`），从原脚本的基础入站克隆而来，
  所以 TLS、嗅探、WS 路径等配置和原节点完全一致，只换了 tag、端口、UUID，
  VLESS 另外换了自己的 Reality 密钥对和 short_id，VMess 换了自己的 WS 路径；
- **1 个专用 direct 出站**（tag 为 `direct-u-<用户名>`），用 sing-box 的 dial 字段
  `inet4_bind_address` 绑定到该用户的公网 IPv4；
- **1 条路由规则**：`{"inbound": [该用户 5 个入站的 tag], "outbound": "direct-u-<用户名>"}`，
  插在路由规则第 1 条之后（第 0 条是原脚本的 QUIC/STUN 拦截或 sniff 动作，保持不动），
  在原脚本的分流规则和最后的 direct 兜底规则之前——这样该用户 5 个协议的流量一定走他的出口，
  不会被原分流规则拐走。

字段名依据：sing-box 官方文档（sing-box.sagernet.org）Dial Fields，
旧的 `bind_address` 在 sing-box **1.1** 起拆分为 `inet4_bind_address` / `inet6_bind_address`，
原脚本安装的 1.10 / 1.11 / 1.12 / 1.13 / 1.14 均可用 `inet4_bind_address`；
路由规则的 `inbound` 字段也是官方文档确认的（按入站 tag 匹配）。

## 用户隔离

- 每个用户独占 5 个入站端口，各自的 UUID，各自的 Reality 密钥对和 short_id，
  删用户就是把他的入站/出站/路由规则从配置里清掉，端口和 IP 回到池里，不影响其他用户；
- 没有用“共用入站端口 + 按 user 路由”的方案：Reality 的 short_id 共用、
  Hysteria2 / TUIC / AnyTLS 的用户匹配在共用端口下都不可靠，独占端口简单、可删、好排查；
- 主节点（原脚本的 5 个协议、原来的 UUID）完全不受影响，仍走原来的出口。

## IP 地址池

- 数据在 `/etc/s-box/users/`：`users.json`（用户库）、`ip-pool.txt`（地址池，每行一个 IP，
  排序存放，分配时取第一个空闲的）、`managed-ips.txt`（本脚本给网卡加上过的 IP）。
- `ip-add` 时先检查 IP 是否已配到网卡（`ip addr` 检查）：缺了就用
  `ip addr add <IP>/32 dev <默认出口网卡>` 加上；实在加不上就明确报错并拒绝入池，
  不会把一个配不上的 IP 分给用户。
- `ip-del` 时：如果 IP 正在被用户使用，拒绝；如果是服务器主 IP，拒绝
  （删了会影响主节点）；只有本脚本加上过的 IP，才会尝试从网卡移除。
- **IP 必须先在服务商后台绑定到这台 VPS**（比如在面板里把附加 IP 指到这台机器），
  否则 `ip addr add` 会失败——这是正常的，脚本会告诉你去检查后台绑定。

## 节点链接格式（与原脚本一致，可直接导入客户端）

- `vless://<uuid>@<IP>:<端口>?encryption=none&flow=xtls-rprx-vision&security=reality&sni=<SNI>&fp=chrome&pbk=<公钥>&sid=<short_id>&type=tcp&headerType=none#vl-reality-<用户名>`
- `vmess://<base64>`，解开是标准 VMess JSON（`net=ws`，`path=<uuid>-vm`；
  有 TLS 时 `add/host/sni` 用域名并带 `fp=chrome`，无 TLS 时 `add` 用用户 IP、
  `host` 用基础配置的 `tls.server_name`，与原脚本 `resvmess` 一致）
- `hysteria2://<uuid>@<地址>:<端口>?security=tls&alpn=h3&insecure=0&allowInsecure=0&sni=<SNI>&pinSHA256=<证书指纹>#hy2-<用户名>`（自签证书时；域名证书时无 `pinSHA256`，与原脚本一致）
- `tuic://<uuid>:<uuid>@<地址>:<端口>?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=<SNI>&insecure=<0/1>&allowInsecure=<0/1>&allow_insecure=<0/1>#tu5-<用户名>`
- `anytls://<uuid>@<地址>:<端口>?sni=<SNI>&allowInsecure=<0/1>&insecure=<0/1>#anytls-<用户名>`

自签证书时 SNI 用 `www.bing.com`、地址用用户 IP；域名证书时 SNI 和地址都用域名
（域名取自 `/root/ygkkkca/ca.log`，与原脚本一致）。一处小修正：原脚本 AnyTLS 链接是
`anytls://…?&sni=…`（`?` 后多个 `&`），这里改成了干净的 `?sni=…`，含义相同，客户端解析更稳。

## 局限性与注意事项

- **只绑定 IPv4 出口**：用户访问纯 IPv6 目标会失败（出站只绑了 `inet4_bind_address`）。
  如需 IPv6，可给 direct 出站再加 `inet6_bind_address`，或另加规则，本版暂未做。
- **主节点不受影响**：原脚本的 5 个节点仍用原 UUID、原出口；本系统只管新增的用户节点。
- **不接管原脚本的其他功能**：Argo 临时/固定节点、订阅、Warp 分流、WARP-plus-Socks5 等
  仍按原脚本走；用户规则插在分流规则之前，所以用户流量不受原分流规则影响（这是有意的）。
- **AnyTLS 需要内核 ≥ 1.12.0** 且基础配置里有 `anytls-sb` 入站；内核是 1.10/1.11 时，
  添加用户只建 4 个节点并会明确提示。
- **端口随机分配，不能指定**（只能指定出口 IP）。
- **原脚本模板的 1.14 兼容问题（与本系统无关）**：原脚本 `sb10.json`（1.10 分支）里有
  `domain_strategy`，sing-box 1.14 会拒绝该配置（1.12 起废弃，1.14 起移除，
  需设 `ENABLE_DEPRECATED_LEGACY_DOMAIN_STRATEGY_OPTIONS=true` 才能用）；
  `sb11.json` 模板没有这个问题。如果你的内核是 1.14 且配置走 sb10 分支，
  先让原脚本生成 sb11 分支的配置（升级内核到 1.11+），再用本系统。
- **重启**：`sync`、`add`、`del` 成功后会重启 sing-box 服务使配置生效；
  配置重建的钩子触发时，原脚本本身也会重启，可能出现两次重启（无害，只是多等几秒）。
- **删除用户立即生效**：端口和 IP 马上回到池里；删除最后一个用户时，配置里的用户段落会被清干净。
- **备份**：每次同步前把当时的 `sb.json` 备份到 `/etc/s-box/users/sb.json.bak`；
  校验失败时自动恢复原配置，不会把坏配置写进去。

## 验证结果（2026-12-03，沙箱实测）

- `bash -n`：`sb-users.sh`、`install.sh`、`sb.sh` 全部通过。
- 用 sing-box **1.14.7** 真实内核 + 从原脚本 `sb11.json` 模板提取的真实基础配置测试：
  地址池增删、加用户（自动/指定 IP）、重复添加、非法用户名、池满、列出用户、
  查看链接、删除用户（包括删最后一个用户后配置清干净）、`sync` 幂等、
  配置被重建后 `sync` 恢复用户，全部通过；合并后的配置 `sing-box check` 通过，
  `sing-box run` 实际启动，全部 15 个入站（5 个基础 + 10 个用户）正常监听。
- 两种证书分支都测过：自签证书（SNI `www.bing.com` + `pinSHA256` 与证书实际指纹一致）
  和域名证书（TLS 的 VMess 链接含 `sni`/`fp`，Hysteria2/TUIC/AnyTLS 用域名）。
- 沙箱限制：测试沙箱不允许 `ip addr add`（无 CAP_NET_ADMIN），所以“网卡加 IP 成功”这条
  路径没能在沙箱里跑通，只验证了失败时报错明确、拒绝入池；在真实 VPS（root + 完整权限）上
  `ip addr add <IP>/32 dev <网卡>` 是标准命令，应可正常工作。
