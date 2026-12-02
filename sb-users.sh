#!/bin/bash
# ==============================================================================
# sb-users — Sing-box-yg（勇哥五合一）多用户管理 companion 脚本
#
# 配合原版 sb.sh 使用，不改动原脚本的安装与配置生成逻辑。
# 每个用户独占一套 5 个协议节点（VLESS-Reality / VMess-WS / Hysteria2 / TUIC / AnyTLS），
# 每个用户固定一个公网 IPv4 出口：该用户的全部 5 个协议流量，
# 都经由一个绑定了他那块 IP 的专用 direct 出站出去（sing-box dial 字段
# inet4_bind_address，自 1.1 起取代旧的 bind_address，1.10/1.11/1.12/1.13/1.14 均可用）。
# 路由上用一条 inbound 规则把该用户的 5 个入站指到他的专用出站，
# 插在原配置第 1 条规则之后（QUIC/STUN 拦截、sniff 动作不受影响），
# 在原配置最后那条 direct 兜底规则之前。
#
# 数据目录：/etc/s-box/users/
# users.json 用户库 [{name, ip, uuid, ports, reality{private_key,public_key,short_id}, created}]
# ip-pool.txt 公网 IPv4 地址池（每行一个）
# managed-ips.txt 本脚本给网卡加上过的 IP（删池时可安全移除）
#
# 用法（均需 root）：
# sb-users 交互菜单
# sb-users add <用户名> [指定IP] 添加用户
# sb-users del <用户名> [y] 删除用户（y 跳过确认）
# sb-users list 用户列表
# sb-users show <用户名> 查看该用户的 5 条节点链接
# sb-users sync 把用户库重新合并进 sb.json（修复/重建）
# sb-users ip-add <公网IPv4> 地址池加 IP（自动配到网卡）
# sb-users ip-del <公网IPv4> 地址池删 IP
# sb-users ip-list 查看地址池
#
# 环境变量（仅供测试覆盖默认值）：SB_BOX_DIR、SB_BIN、SB_USERS_DIR
# ==============================================================================
export LANG=en_US.UTF-8
red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
blue='\033[0;36m'
plain='\033[0m'
red(){ echo -e "\033[31m\033[01m$1\033[0m";}
green(){ echo -e "\033[32m\033[01m$1\033[0m";}
yellow(){ echo -e "\033[33m\033[01m$1\033[0m";}
blue(){ echo -e "\033[36m\033[01m$1\033[0m";}
white(){ echo -e "\033[37m\033[01m$1\033[0m";}
readp(){ read -p "$(yellow "$1")" $2;}

SB_BOX_DIR="${SB_BOX_DIR:-/etc/s-box}"
SB_BIN="${SB_BIN:-/etc/s-box/sing-box}"
USERS_DIR="${SB_USERS_DIR:-/etc/s-box/users}"
USERS_JSON="$USERS_DIR/users.json"
IP_POOL="$USERS_DIR/ip-pool.txt"
MANAGED_IPS="$USERS_DIR/managed-ips.txt"
SB_JSON="$SB_BOX_DIR/sb.json"

[[ $EUID -ne 0 ]] && red "请以 root 模式运行" && exit 1

# ---------------- 基础检查 ----------------
init_data(){
mkdir -p "$USERS_DIR"
[[ -f "$USERS_JSON" ]] || echo '[]' > "$USERS_JSON"
[[ -f "$IP_POOL" ]] || : > "$IP_POOL"
[[ -f "$MANAGED_IPS" ]] || : > "$MANAGED_IPS"
}

check_deps(){
for c in jq ip ss openssl base64; do
command -v "$c" >/dev/null 2>&1 || { red "缺少依赖命令：$c"; exit 1;}
done
[[ -x "$SB_BIN" ]] || { red "找不到 sing-box 内核：$SB_BIN"; exit 1;}
[[ -f "$SB_JSON" ]] || { red "未找到 $SB_JSON，请先用 sb 安装 sing-box"; exit 1;}
}

sb_version(){
"$SB_BIN" version 2>/dev/null | awk '/version/{print $NF}'
}

# ver_ge <当前版本> <最低版本> ：当前 >= 最低 返回 0
ver_ge(){
[ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n1)" = "$2" ]
}

# AnyTLS 入站是 sing-box 1.12.0 才加入的；1.10/1.11 的配置里没有它
has_anytls(){
ver_ge "$(sb_version)" "1.12.0" && jq -e '.inbounds[] | select(.tag=="anytls-sb")' "$SB_JSON" >/dev/null 2>&1
}

restart_sb(){
if command -v apk >/dev/null 2>&1; then
rc-service sing-box restart 2>&1 | tail -n 3
rc-service sing-box status 2>/dev/null | grep -q started
elif command -v systemctl >/dev/null 2>&1; then
systemctl restart sing-box 2>&1 | tail -n 3
systemctl is-active sing-box 2>/dev/null | grep -qw active
else
yellow "找不到 systemctl / rc-service，请手动重启 sing-box"
return 0
fi
}

# ---------------- 网卡 / IP ----------------
main_iface(){
ip route show default 2>/dev/null | awk '{print $5; exit}'
}

main_ip(){
local ip
ip=$(cat "$SB_BOX_DIR/server_ip.log" 2>/dev/null | tr -d '[]')
[[ -n "$ip" ]] && { echo "$ip"; return 0;}
ip route get 1.1.1.1 2>/dev/null | awk '/src/{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}'
}

ip_on_nic(){
ip addr show 2>/dev/null | grep -qw "$1"
}

# 把 IP 配到网卡上（缺了才加）。加不上就明确报错返回 1
ensure_ip_on_nic(){
local ip="$1" iface
ip_on_nic "$ip" && return 0
iface=$(main_iface)
[[ -z "$iface" ]] && { red "找不到默认出口网卡，无法把 $ip 配到网卡上"; return 1;}
yellow "网卡上没有 $ip，正在添加到 $iface..."
if ip addr add "$ip/32" dev "$iface" 2>/tmp/sb-users-ip.err; then
if ip_on_nic "$ip"; then
echo "$ip" >> "$MANAGED_IPS"; sort -u -o "$MANAGED_IPS" "$MANAGED_IPS"
green "已把 $ip 配到网卡 $iface"
return 0
fi
fi
red "无法把 $ip 添加到网卡 $iface：$(cat /tmp/sb-users-ip.err 2>/dev/null)"
red "请检查该 IP 是否已在服务商后台绑定到这台 VPS，或手动执行：ip addr add $ip/32 dev $iface"
return 1
}

valid_ipv4(){
[[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
awk -F. '{for(i=1;i<=4;i++) if($i>255) exit 1}' <<<"$1"
}

ip_in_pool(){
grep -qx "$1" "$IP_POOL" 2>/dev/null
}

# 该 IP 被哪个用户占用（无则输出空）
ip_used_by(){
jq -r --arg ip "$1" '.[] | select(.ip==$ip) |.name' "$USERS_JSON" 2>/dev/null
}

ippool_add(){
local ip="$1"
valid_ipv4 "$ip" || { red "IP 格式不对：$ip（要写完整的公网 IPv4，如 203.0.113.10）"; return 1;}
ip_in_pool "$ip" && { yellow "IP $ip 已在地址池里"; return 0;}
ensure_ip_on_nic "$ip" || return 1
echo "$ip" >> "$IP_POOL"; sort -u -o "$IP_POOL" "$IP_POOL"
green "IP $ip 已加入地址池"
}

ippool_del(){
local ip="$1" u iface
ip_in_pool "$ip" || { red "IP $ip 不在地址池里"; return 1;}
u=$(ip_used_by "$ip")
[[ -n "$u" ]] && { red "IP $ip 正在被用户 $u 使用，请先删除该用户"; return 1;}
[[ "$ip" == "$(main_ip)" ]] && { red "IP $ip 是服务器主 IP，不能从池里删除（删了会影响主节点）"; return 1;}
sed -i "/^${ip//./\\.}\$/d" "$IP_POOL"
if grep -qx "$ip" "$MANAGED_IPS" 2>/dev/null; then
iface=$(main_iface)
if ip addr del "$ip/32" dev "$iface" 2>/dev/null; then
green "已从网卡 $iface 移除 $ip"
else
yellow "网卡上移除 $ip 失败（可能已被手动删掉），池记录已清除"
fi
sed -i "/^${ip//./\\.}\$/d" "$MANAGED_IPS"
fi
green "IP $ip 已从地址池删除"
}

ippool_list(){
local ip u on
white "---------------- 地址池 ----------------"
if [[ ! -s "$IP_POOL" ]]; then
yellow "地址池是空的，先用「添加 IP」把公网 IP 加进来"
return 0
fi
while read -r ip; do
[[ -z "$ip" ]] && continue
u=$(ip_used_by "$ip")
ip_on_nic "$ip" && on="已配网卡" || on="未配网卡"
if [[ -n "$u" ]]; then
echo -e "$ip ${blue}用户：$u${plain} $on"
else
echo -e "$ip ${green}空闲${plain} $on"
fi
done < "$IP_POOL"
white "----------------------------------------"
}

# 池里第一个空闲 IP
free_pool_ip(){
local ip
while read -r ip; do
[[ -z "$ip" ]] && continue
[[ -z $(ip_used_by "$ip") ]] && { echo "$ip"; return 0;}
done < "$IP_POOL"
return 1
}

# ---------------- 端口 ----------------
# 已占用的端口：配置里的入站端口 + 已分配给用户的端口 + 系统正在监听的端口
used_ports(){
{
jq -r '.inbounds[]?.listen_port' "$SB_JSON" 2>/dev/null
jq -r '.[].ports | to_entries[] | select(.value!= null) |.value' "$USERS_JSON" 2>/dev/null
ss -tuln 2>/dev/null | awk '{print $5}' | sed 's/.*://' | grep -E '^[0-9]+$'
} | sort -un
}

# 分配 N 个不重复的空闲端口（10000-65535），空格分隔输出
alloc_ports(){
local n="$1" p picked=() used
used=$(used_ports)
while [[ ${#picked[@]} -lt $n ]]; do
p=$(shuf -i 10000-65535 -n 1)
if ! grep -qx "$p" <<<"$used" && ! [[ " ${picked[*]} " =~ " $p " ]]; then
picked+=("$p")
fi
done
echo "${picked[@]}"
}

# ---------------- 用户库 ----------------
valid_name(){
[[ "$1" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_-]{0,31}$ ]]
}

user_get(){
jq -c --arg n "$1" '.[] | select(.name==$n)' "$USERS_JSON" 2>/dev/null
}

# 检查某用户的入站/出站/路由是否都在当前 sb.json 里（用于列表显示同步状态）
user_synced(){
local name="$1" tag
for tag in "vless-u-$name" "vmess-u-$name" "hy2-u-$name" "tuic-u-$name" "direct-u-$name"; do
jq -e --arg t "$tag" '(.inbounds[]? | select(.tag==$t)) // (.outbounds[]? | select(.tag==$t))' "$SB_JSON" >/dev/null 2>&1 || return 1
done
if has_anytls; then
jq -e --arg t "anytls-u-$name" '.inbounds[]? | select(.tag==$t)' "$SB_JSON" >/dev/null 2>&1 || return 1
fi
return 0
}

# ---------------- 节点链接 ----------------
# 按原脚本 resvless/resvmess/reshy2/restu5/resan 的格式生成，
# 地址用该用户自己的出口 IP（自签证书时）；有域名证书时按原脚本用域名。
print_user_links(){
local name="$1" user ip uuid pub sid
user=$(user_get "$name")
[[ -z "$user" ]] && { red "没有用户 $name"; return 1;}
ip=$(jq -r '.ip' <<<"$user")
uuid=$(jq -r '.uuid' <<<"$user")
pub=$(jq -r '.reality.public_key' <<<"$user")
sid=$(jq -r '.reality.short_id' <<<"$user")
local p_vl p_vm p_hy p_tu p_an
p_vl=$(jq -r '.ports.vless' <<<"$user")
p_vm=$(jq -r '.ports.vmess' <<<"$user")
p_hy=$(jq -r '.ports.hy2' <<<"$user")
p_tu=$(jq -r '.ports.tuic' <<<"$user")
p_an=$(jq -r '.ports.anytls // empty' <<<"$user")

local vl_sni vm_tls vm_sni hy_key tu_key an_key ca_domain cert_path sha
vl_sni=$(jq -r '.inbounds[] | select(.tag=="vless-sb") |.tls.server_name' "$SB_JSON")
vm_tls=$(jq -r '.inbounds[] | select(.tag=="vmess-sb") |.tls.enabled' "$SB_JSON")
vm_sni=$(jq -r '.inbounds[] | select(.tag=="vmess-sb") |.tls.server_name' "$SB_JSON")
hy_key=$(jq -r '.inbounds[] | select(.tag=="hy2-sb") |.tls.key_path' "$SB_JSON")
tu_key=$(jq -r '.inbounds[] | select(.tag=="tuic5-sb") |.tls.key_path' "$SB_JSON")
an_key=$(jq -r '.inbounds[] | select(.tag=="anytls-sb") |.tls.key_path' "$SB_JSON")
ca_domain=$(cat /root/ygkkkca/ca.log 2>/dev/null)

white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
green "用户 $name 的节点（出口 IP：$ip）"
echo
# 1. VLESS-Reality
echo ""
echo "vless://$uuid@$ip:$p_vl?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$vl_sni&fp=chrome&pbk=$pub&sid=$sid&type=tcp&headerType=none#vl-reality-$name"
echo
# 2. VMess-WS（跟原脚本一样：有 TLS 用域名，无 TLS 用 IP）
echo ""
if [[ "$vm_tls" == "true" ]]; then
echo "vmess://$(echo '{"add":"'$vm_sni'","aid":"0","host":"'$vm_sni'","id":"'$uuid'","net":"ws","path":"'$uuid'-vm","port":"'$p_vm'","ps":"vm-ws-tls-'$name'","tls":"tls","sni":"'$vm_sni'","fp":"chrome","type":"none","v":"2"}' | base64 -w 0)"
else
echo "vmess://$(echo '{"add":"'$ip'","aid":"0","host":"'$vm_sni'","id":"'$uuid'","net":"ws","path":"'$uuid'-vm","port":"'$p_vm'","ps":"vm-ws-'$name'","tls":"","type":"none","v":"2"}' | base64 -w 0)"
fi
echo
# 3. Hysteria2（自签证书：SNI www.bing.com + 证书指纹；域名证书：用域名）
echo ""
if [[ "$hy_key" == "/etc/s-box/private.key" ]]; then
cert_path=$(jq -r '.inbounds[] | select(.tag=="hy2-sb") |.tls.certificate_path' "$SB_JSON")
sha=$(openssl x509 -in "$cert_path" -outform DER 2>/dev/null | sha256sum | awk '{print $1}')
echo "hysteria2://$uuid@$ip:$p_hy?security=tls&alpn=h3&insecure=0&allowInsecure=0&sni=www.bing.com&pinSHA256=$sha#hy2-$name"
else
echo "hysteria2://$uuid@$ca_domain:$p_hy?security=tls&alpn=h3&insecure=0&allowInsecure=0&sni=$ca_domain#hy2-$name"
fi
echo
# 4. TUIC
echo ""
if [[ "$tu_key" == "/etc/s-box/private.key" ]]; then
echo "tuic://$uuid:$uuid@$ip:$p_tu?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=www.bing.com&insecure=1&allowInsecure=1&allow_insecure=1#tu5-$name"
else
echo "tuic://$uuid:$uuid@$ca_domain:$p_tu?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=$ca_domain&insecure=0&allowInsecure=0&allow_insecure=0#tu5-$name"
fi
echo
# 5. AnyTLS（1.10 内核没有该协议时不显示）
if [[ -n "$p_an" ]]; then
echo ""
if [[ "$an_key" == "/etc/s-box/private.key" ]]; then
echo "anytls://$uuid@$ip:$p_an?sni=www.bing.com&allowInsecure=1&insecure=1#anytls-$name"
else
echo "anytls://$uuid@$ca_domain:$p_an?sni=$ca_domain&allowInsecure=0&insecure=0#anytls-$name"
fi
echo
fi
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
}

# ---------------- 配置合并（核心） ----------------
# 从基础配置克隆一个入站：改 tag、端口、用户；vless 另外换 Reality 密钥，vmess 换 path
clone_inbound(){
# $1=原 tag，$2=新 tag，$3=端口，$4=users 数组(JSON)，$5=额外 jq 过滤（可空）
local orig newtag port users extra
orig="$1"; newtag="$2"; port="$3"; users="$4"; extra="$5"
jq -c --arg ot "$orig" --arg tag "$newtag" --argjson port "$port" --argjson users "$users" \
".inbounds[] | select(.tag==\$ot) |.tag=\$tag |.listen_port=\$port |.users=\$users ${extra:+| $extra}" \
"$SB_JSON"
}

# 同步单个用户：把他的入站/出站/路由规则合并进临时配置文件
sync_one_user(){
local user="$1" tmp="$2"
local name ip uuid p_vl p_vm p_hy p_tu p_an priv sid
name=$(jq -r '.name' <<<"$user")
ip=$(jq -r '.ip' <<<"$user")
uuid=$(jq -r '.uuid' <<<"$user")
p_vl=$(jq -r '.ports.vless' <<<"$user")
p_vm=$(jq -r '.ports.vmess' <<<"$user")
p_hy=$(jq -r '.ports.hy2' <<<"$user")
p_tu=$(jq -r '.ports.tuic' <<<"$user")
p_an=$(jq -r '.ports.anytls // empty' <<<"$user")
priv=$(jq -r '.reality.private_key' <<<"$user")
sid=$(jq -r '.reality.short_id' <<<"$user")

local vl vm hy tu an
vl=$(clone_inbound "vless-sb" "vless-u-$name" "$p_vl" \
"[{\"uuid\":\"$uuid\",\"flow\":\"xtls-rprx-vision\"}]" \
".tls.reality.private_key=\"$priv\" |.tls.reality.short_id=[\"$sid\"]")
[[ -n "$vl" ]] || { red "基础配置里缺少 vless-sb 入站，请先检查 sb 配置"; return 1;}
vm=$(clone_inbound "vmess-sb" "vmess-u-$name" "$p_vm" \
"[{\"uuid\":\"$uuid\",\"alterId\":0}]" \
".transport.path=\"$uuid-vm\"")
[[ -n "$vm" ]] || { red "基础配置里缺少 vmess-sb 入站，请先检查 sb 配置"; return 1;}
hy=$(clone_inbound "hy2-sb" "hy2-u-$name" "$p_hy" \
"[{\"password\":\"$uuid\"}]" "")
[[ -n "$hy" ]] || { red "基础配置里缺少 hy2-sb 入站，请先检查 sb 配置"; return 1;}
tu=$(clone_inbound "tuic5-sb" "tuic-u-$name" "$p_tu" \
"[{\"uuid\":\"$uuid\",\"password\":\"$uuid\"}]" "")
[[ -n "$tu" ]] || { red "基础配置里缺少 tuic5-sb 入站，请先检查 sb 配置"; return 1;}
if [[ -n "$p_an" ]]; then
an=$(clone_inbound "anytls-sb" "anytls-u-$name" "$p_an" \
"[{\"password\":\"$uuid\"}]" "")
[[ -n "$an" ]] || { red "基础配置里缺少 anytls-sb 入站，请先检查 sb 配置"; return 1;}
fi

local ibs ob rule tags_json
if [[ -n "$an" ]]; then
ibs=$(jq -nc --argjson a "$vl" --argjson b "$vm" --argjson c "$hy" --argjson d "$tu" --argjson e "$an" '[$a,$b,$c,$d,$e]')
tags_json=$(jq -nc --arg n "$name" '["vless-u-\($n)","vmess-u-\($n)","hy2-u-\($n)","tuic-u-\($n)","anytls-u-\($n)"]')
else
ibs=$(jq -nc --argjson a "$vl" --argjson b "$vm" --argjson c "$hy" --argjson d "$tu" '[$a,$b,$c,$d]')
tags_json=$(jq -nc --arg n "$name" '["vless-u-\($n)","vmess-u-\($n)","hy2-u-\($n)","tuic-u-\($n)"]')
fi
ob=$(jq -nc --arg tag "direct-u-$name" --arg ip "$ip" '{type:"direct",tag:$tag,inet4_bind_address:$ip}')
rule=$(jq -nc --argjson inb "$tags_json" --arg out "direct-u-$name" '{inbound:$inb,outbound:$out}')

# 入站追加到末尾；出站追加到末尾；路由规则插到第 1 条之后
# （第 0 条是原脚本的 QUIC/STUN 拦截或 sniff 动作，保持不动；
# 用户规则在所有分流规则和最后的 direct 兜底之前，保证该用户流量一定走他的出口）
jq --argjson ibs "$ibs" --argjson ob "$ob" --argjson rule "$rule" \
'.inbounds += $ibs |.outbounds += [$ob] | .route.rules |= ((. // []) | (.[0:1] + [$rule] + .[1:]))' \
"$tmp" > "$tmp.1" && mv "$tmp.1" "$tmp"
}

# 把用户库重新合并进 sb.json（幂等：先清掉旧的用户段落再重建）
sync_users(){
local base="$SB_JSON" tmp="$USERS_DIR/.sb.json.tmp" bak="$USERS_DIR/sb.json.bak"
local count user
init_data
[[ -f "$base" ]] || { red "未找到 $base，请先用 sb 安装 sing-box"; return 1;}
count=$(jq 'length' "$USERS_JSON" 2>/dev/null || echo 0)
cp "$base" "$bak"
cp "$base" "$tmp"
# 清掉上次合并留下的用户段落（按 tag 前缀识别）
jq '.inbounds |= ((. // []) | map(select((.tag // "") | test("^(vless|vmess|hy2|tuic|anytls)-u-") | not)))
| .outbounds |= ((. // []) | map(select((.tag // "") | test("^direct-u-") | not)))
| .route.rules |= ((. // []) | map(select(((.outbound // "") | test("^direct-u-")) | not)))' \
"$tmp" > "$tmp.1" && mv "$tmp.1" "$tmp"
if [[ "$count" == "0" ]]; then
yellow "用户库为空，已清除配置里的用户段落"
else
while IFS= read -r user; do
sync_one_user "$user" "$tmp" || {
red "同步失败，已恢复原配置"
cp "$bak" "$base"; rm -f "$tmp" "$tmp.1"
return 1
}
done < <(jq -c '.[]' "$USERS_JSON")
fi
# 配置没变就不写回、不重启（重复同步是空操作）
if cmp -s "$tmp" "$base"; then
green "配置无变化，无需重启"
rm -f "$tmp" "$tmp.1"
return 0
fi
if ! "$SB_BIN" check -c "$tmp" >"$USERS_DIR/.check.log" 2>&1; then
red "配置校验失败，未应用更改，原因如下："
cat "$USERS_DIR/.check.log"
cp "$bak" "$base"; rm -f "$tmp" "$tmp.1"
return 1
fi
cp "$tmp" "$base"; rm -f "$tmp" "$tmp.1"
if restart_sb; then
green "已同步 $count 个用户到 sing-box 配置并重启服务"
else
yellow "配置已写入并通过校验，但 sing-box 重启失败，请手动执行：systemctl restart sing-box"
fi
return 0
}

# ---------------- 用户管理 ----------------
user_add(){
local name="$1" want_ip="$2" ip uuid keypair priv pub sid ports
local p_vl p_vm p_hy p_tu p_an nports
init_data; check_deps
valid_name "$name" || { red "用户名只能用字母、数字、下划线、连字符（1-32位），且以字母/数字/下划线开头"; return 1;}
[[ -n $(user_get "$name") ]] && { red "用户 $name 已存在"; return 1;}
if [[ -n "$want_ip" ]]; then
valid_ipv4 "$want_ip" || { red "IP 格式不对：$want_ip"; return 1;}
ip_in_pool "$want_ip" || { red "IP $want_ip 不在地址池里，请先用「IP 池管理」添加"; return 1;}
[[ -n $(ip_used_by "$want_ip") ]] && { red "IP $want_ip 已被用户 $(ip_used_by "$want_ip") 占用"; return 1;}
ip="$want_ip"
else
ip=$(free_pool_ip) || { red "地址池里没有空闲 IP，请先添加公网 IP 到地址池"; return 1;}
fi
ensure_ip_on_nic "$ip" || return 1
if has_anytls; then nports=5; else nports=4; yellow "当前内核 $(sb_version) 没有 AnyTLS 协议，本次只建 4 个节点"; fi
ports=$(alloc_ports "$nports")
p_vl=$(awk '{print $1}' <<<"$ports")
p_vm=$(awk '{print $2}' <<<"$ports")
p_hy=$(awk '{print $3}' <<<"$ports")
p_tu=$(awk '{print $4}' <<<"$ports")
p_an=$(awk '{print $5}' <<<"$ports")
uuid=$("$SB_BIN" generate uuid)
keypair=$("$SB_BIN" generate reality-keypair)
priv=$(echo "$keypair" | awk '/PrivateKey/ {print $2}')
pub=$(echo "$keypair" | awk '/PublicKey/ {print $2}')
sid=$("$SB_BIN" generate rand --hex 4)
[[ -n "$uuid" && -n "$priv" && -n "$pub" && -n "$sid" ]] || { red "生成 UUID / Reality 密钥失败"; return 1;}
local ports_json
if [[ -n "$p_an" ]]; then
ports_json=$(jq -nc --argjson a "$p_vl" --argjson b "$p_vm" --argjson c "$p_hy" --argjson d "$p_tu" --argjson e "$p_an" \
'{vless:$a,vmess:$b,hy2:$c,tuic:$d,anytls:$e}')
else
ports_json=$(jq -nc --argjson a "$p_vl" --argjson b "$p_vm" --argjson c "$p_hy" --argjson d "$p_tu" \
'{vless:$a,vmess:$b,hy2:$c,tuic:$d,anytls:null}')
fi
jq --arg n "$name" --arg ip "$ip" --arg uuid "$uuid" --argjson ports "$ports_json" \
--arg priv "$priv" --arg pub "$pub" --arg sid "$sid" --arg created "$(date -u +%FT%TZ)" \
'. + [{name:$n, ip:$ip, uuid:$uuid, ports:$ports, reality:{private_key:$priv, public_key:$pub, short_id:$sid}, created:$created}]' \
"$USERS_JSON" > "$USERS_JSON.tmp" && mv "$USERS_JSON.tmp" "$USERS_JSON"
green "用户 $name 已创建：出口 IP $ip，端口 vless $p_vl / vmess $p_vm / hy2 $p_hy / tuic $p_tu${p_an:+ / anytls $p_an}"
sync_users || return 1
echo
print_user_links "$name"
}

user_del(){
local name="$1" skip_confirm="$2"
init_data; check_deps
[[ -n $(user_get "$name") ]] || { red "没有用户 $name"; return 1;}
if [[ "$skip_confirm" != "y" ]]; then
readp "确认删除用户 $name？将删除其全部节点并释放 IP（y/N）：" yn
[[ "$yn" == "y" || "$yn" == "Y" ]] || { yellow "已取消"; return 0;}
fi
jq --arg n "$name" 'map(select(.name!=$n))' "$USERS_JSON" > "$USERS_JSON.tmp" && mv "$USERS_JSON.tmp" "$USERS_JSON"
sync_users || return 1
green "用户 $name 已删除，其 IP 已回到地址池"
}

user_list(){
local count user name ip uuid st
init_data
count=$(jq 'length' "$USERS_JSON" 2>/dev/null || echo 0)
white "---------------- 用户列表（共 $count 个） ----------------"
[[ "$count" == "0" ]] && { yellow "还没有用户，先添加用户"; return 0;}
while IFS= read -r user; do
name=$(jq -r '.name' <<<"$user")
ip=$(jq -r '.ip' <<<"$user")
uuid=$(jq -r '.uuid' <<<"$user")
if user_synced "$name"; then st="${green}已同步${plain}"; else st="${yellow}未同步（执行同步）${plain}"; fi
echo -e "用户：${blue}$name${plain} 出口 IP：$ip 状态：$st"
echo " UUID：$uuid"
echo " 端口：vless $(jq -r '.ports.vless' <<<"$user") / vmess $(jq -r '.ports.vmess' <<<"$user") / hy2 $(jq -r '.ports.hy2' <<<"$user") / tuic $(jq -r '.ports.tuic' <<<"$user")$(jq -r '.ports.anytls // empty' <<<"$user" | awk '{print " / anytls " $1}')"
echo
done < <(jq -c '.[]' "$USERS_JSON")
white "------------------------------------------------------------"
}

# ---------------- 菜单 ----------------
ippool_menu(){
while true; do
echo
white "---------------- IP 地址池 ----------------"
green " 1. 添加 IP 到地址池"
green " 2. 从地址池删除 IP"
green " 3. 查看地址池"
green " 0. 返回"
white "--------------------------------------------"
readp "请选择：" m || return 0
case "$m" in
1) readp "请输入要加入池的公网 IPv4：" ip; ippool_add "$ip";;
2) readp "请输入要删除的公网 IPv4：" ip; ippool_del "$ip";;
3) ippool_list;;
0) return 0;;
*) red "输入错误";;
esac
done
}

show_menu(){
init_data
check_deps
while true; do
clear 2>/dev/null || true
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
green " Sing-box-yg 多用户管理（每用户固定出口 IPv4）"
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
green " 1. 添加用户（自动分配空闲 IP + 生成 5 个节点）"
green " 2. 删除用户"
green " 3. 用户列表"
green " 4. 查看用户节点链接"
green " 5. IP 地址池管理"
green " 6. 同步用户配置到 sing-box（修复/重建）"
white "------------------------------------------------------"
green " 0. 退出"
white "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
readp "请选择：" m || exit 0
case "$m" in
1) readp "请输入用户名（字母/数字/_/-，如 alice）：" name
readp "指定出口 IP（回车自动取池里第一个空闲 IP）：" ip
user_add "$name" "$ip"
readp "按回车返回菜单：" _;;
2) readp "请输入要删除的用户名：" name
user_del "$name"
readp "按回车返回菜单：" _;;
3) user_list
readp "按回车返回菜单：" _;;
4) readp "请输入用户名：" name
print_user_links "$name"
readp "按回车返回菜单：" _;;
5) ippool_menu;;
6) sync_users
readp "按回车返回菜单：" _;;
0) exit 0;;
*) red "输入错误";;
esac
done
}

# ---------------- 命令行入口 ----------------
case "${1:-menu}" in
menu) show_menu;;
add) user_add "$2" "$3";;
del) user_del "$2" "$3";;
list) init_data; user_list;;
show) init_data; check_deps; print_user_links "$2";;
sync) init_data; check_deps; sync_users;;
ip-add) init_data; check_deps; ippool_add "$2";;
ip-del) init_data; check_deps; ippool_del "$2";;
ip-list) init_data; ippool_list;;
*) red "用法：sb-users [menu|add <用户名> [IP]|del <用户名> [y]|list|show <用户名>|sync|ip-add <IP>|ip-del <IP>|ip-list]"; exit 1;;
esac
