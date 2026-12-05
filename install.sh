#!/bin/bash
# install.sh — 安装 sb-users 多用户管理（配合勇哥 sing-box-yg 原脚本）
#
# 用法：
#   ./install.sh               完整安装：装 companion 到 /usr/bin/sb-users，
#                              并给 /usr/bin/sb 打补丁（主菜单加 17 号入口，
#                              配置重生成后自动同步用户）
#   ./install.sh patch <文件>  只给指定的 sb 脚本文件打补丁（不安装其它东西）
#
# 打补丁只改 6 处（其余一字不动），并先备份原文件为 <原文件>.bak.yg-users，
# 打完做 bash -n 语法检查和关键点验证，失败自动恢复备份。
# ==============================================================================
red(){ echo -e "\033[31m\033[01m$1\033[0m";}
green(){ echo -e "\033[32m\033[01m$1\033[0m";}
yellow(){ echo -e "\033[33m\033[01m$1\033[0m";}

SB_USERS_SRC="$(cd "$(dirname "$0")" && pwd)/sb-users.sh"

# 给一份 sb 脚本打补丁（原地修改，先备份）
patch_sb_file(){
  local f="$1"
  [[ -f "$f" ]] || { red "找不到文件：$f"; return 1; }
  cp "$f" "$f.bak.yg-users"
  # 1) 主菜单加 17 号入口
  if ! grep -q '17\. 多用户管理' "$f"; then
    sed -i '/green "16\. Sing-box-yg脚本使用说明书"/a green "17. 多用户管理 【每用户固定出口IP / 五协议节点】"' "$f"
  fi
  # 2) 选择范围 0-16 改为 0-17
  sed -i 's|请输入数字【0-16】|请输入数字【0-17】|' "$f"
  # 3) 菜单分发加 17（进 companion，退出后回到主菜单）
  if ! grep -q '^17 ) sb-users' "$f"; then
    sed -i '/^ *16 ) sbsm;;$/a 17 ) sb-users; sb;;' "$f"
  fi
  # 4) 配置重生成点加钩子：每次 sb.json 从模板重建后，自动把用户段落同步回来。
  #    原脚本有 6 处 cp sb${num}.json 到 sb.json（inssbjsonser、changewg、changef、
  #    upsbcroe、ins），sed 会给每一处都加上钩子；sync 本身是幂等的、无用户时是空操作。
  if ! grep -q 'sb-users sync' "$f"; then
    sed -i '\|^cp /etc/s-box/sb${num}\.json /etc/s-box/sb\.json$|a if [ -x /usr/bin/sb-users ]; then /usr/bin/sb-users sync >/dev/null 2>\&1; fi' "$f"
  fi
  # 5) v2.0.1 修复：changeym（换 Reality 域名/证书）、changeport（换端口）、changeuuid（换 VMess 路径）
  #    这些函数按行号 sed 改 sb.json，但 sb.json 经 sb-users sync 用 jq 重排并注入用户后行号已变，
  #    行号 sed 会改错行或改不上（模板 sb10/sb11.json 行号未变，sed 改模板是对的）。
  #    在每次重启前把当前模板拷回 sb.json 再同步用户，保证改动生效。
  #    （changewg/changef 等函数本来就是这么做的；upsbcroe 那处重复一次也无害，sync 是幂等的。）
  if ! grep -q 'sync_sb_from_template' "$f"; then
    awk '
    /^changeym\(\)\{/ && !helper_done {
      print "# 多用户版补丁：sb.json 经 sb-users sync 用 jq 重排并注入用户后，行号已变，"
      print "# 原脚本按行号 sed 改 sb.json 会改错行或改不上（模板 sb10/sb11.json 行号未变，sed 改模板是对的）。"
      print "# 在重启前把当前模板拷回 sb.json 再同步用户，保证改动生效（changewg/changef 等函数本来就是这么做的）。"
      print "sync_sb_from_template(){"
      print "[[ \"$sbnh\" == \"1.10\" ]] && num=10 || num=11"
      print "cp /etc/s-box/sb${num}.json /etc/s-box/sb.json"
      print "if [ -x /usr/bin/sb-users ]; then /usr/bin/sb-users sync >/dev/null 2>&1; fi"
      print "}"
      print ""
      helper_done=1
    }
    $0 == "restartsb && sbshare > /dev/null 2>&1" { print "sync_sb_from_template" }
    { print }
    ' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    chmod 755 "$f"  # awk 输出重定向生成的新文件默认 644，mv 会丢掉可执行位；sb 必须是可执行文件
  fi
  # 6) v2.0.3 修复：sbymfl（分流域名显示）按下标读 .route.rules[1..6]，
  #    但 sync 把用户规则（auth_user）插在 rules[0]（sniff）之后，分流规则整体后移，
  #    下标就指到用户规则上（没有 domain_suffix/geosite），join(null) 报
  #    "Cannot iterate over null"，分流显示的值也是错位的。
  #    改成先滤掉用户规则再按下标读，并给 join 加 // [] 兜底（规则缺失时返回空串，不报错）。
  if ! grep -q 'map(select(.auth_user == null))' "$f"; then
    sed -i 's#\.route\.rules\[\([0-9]\)\]#(.route.rules | map(select(.auth_user == null)))[\1]#g' "$f"
    sed -i 's#\.domain_suffix | join(" ")#.domain_suffix // [] | join(" ")#g' "$f"
    sed -i 's#\.geosite | join(" ")#.geosite // [] | join(" ")#g' "$f"
  fi
  bash -n "$f" || { red "补丁后语法检查失败，已恢复备份"; cp "$f.bak.yg-users" "$f"; return 1; }
  grep -q '17\. 多用户管理' "$f" \
    && grep -q '^17 ) sb-users' "$f" \
    && grep -q 'sb-users sync' "$f" \
    && grep -q 'sync_sb_from_template' "$f" \
    && grep -q 'map(select(.auth_user == null))' "$f" \
    && grep -q '请输入数字【0-17】' "$f" \
    || { red "补丁验证失败，已恢复备份"; cp "$f.bak.yg-users" "$f"; return 1; }
  green "已打补丁：$f（备份：$f.bak.yg-users）"
  return 0
}

do_install(){
  [[ $EUID -ne 0 ]] && { red "请以 root 运行"; exit 1; }
  [[ -f /etc/s-box/sb.json ]] || { red "未找到 /etc/s-box/sb.json，请先用 sb 安装 sing-box"; exit 1; }
  [[ -x /etc/s-box/sing-box ]] || { red "未找到 /etc/s-box/sing-box 内核"; exit 1; }
  command -v jq >/dev/null 2>&1 || { red "缺少 jq（原脚本本身也需要 jq，请先安装）"; exit 1; }
  [[ -f "$SB_USERS_SRC" ]] || { red "找不到 $SB_USERS_SRC，请在解压后的目录里运行本脚本"; exit 1; }
  bash -n "$SB_USERS_SRC" || { red "sb-users.sh 语法检查失败"; exit 1; }
  cp "$SB_USERS_SRC" /usr/bin/sb-users
  chmod 755 /usr/bin/sb-users
  mkdir -p /etc/s-box/users
  [[ -f /etc/s-box/users/users.json ]] || echo '[]' > /etc/s-box/users/users.json
  [[ -f /etc/s-box/users/ip-pool.txt ]] || : > /etc/s-box/users/ip-pool.txt
  [[ -f /etc/s-box/users/managed-ips.txt ]] || : > /etc/s-box/users/managed-ips.txt
  green "已安装 /usr/bin/sb-users"
  if [[ -f /usr/bin/sb ]]; then
    patch_sb_file /usr/bin/sb || yellow "给 /usr/bin/sb 打补丁失败，可手动把本目录的 sb.sh 复制到 /usr/bin/sb"
  else
    yellow "未找到 /usr/bin/sb（原脚本），跳过菜单补丁；可手动把本目录的 sb.sh 放到 /usr/bin/sb"
  fi
  echo
  green "安装完成！接下来："
  echo "  1) sb-users ip-add <公网IPv4>   # 把要分配的 IP 加入地址池（可多次添加）"
  echo "  2) sb-users add <用户名>        # 创建用户，自动分配 IP 并生成 5 个节点"
  echo "  3) 在 sb 主菜单选 17 也能进多用户管理"
}

case "${1:-install}" in
  patch) patch_sb_file "${2:-}" ;;
  install) do_install ;;
  *) red "用法：$0 [install|patch <sb脚本文件>]"; exit 1 ;;
esac
