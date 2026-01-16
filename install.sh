#!/usr/bin/env bash
# =========================================================
# Xray VLESS + TCP + REALITY 管理脚本（最终完整版）
# Author: ChatGPT
# =========================================================

set -e

XRAY_DIR="/usr/local/etc/xray"
XRAY_CONF="$XRAY_DIR/config.json"
XRAY_BIN="/usr/local/bin/xray"
SERVICE_FILE="/etc/systemd/system/xray.service"
MAX_USERS=20

# ---------- 基础检查 ----------
check_root() {
    [ "$EUID" -ne 0 ] && echo "请使用 root 运行" && exit 1
}

check_os() {
    if ! grep -qiE "debian|ubuntu" /etc/os-release; then
        echo "仅支持 Debian / Ubuntu"
        exit 1
    fi
}

install_deps() {
    if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
        apt update -y
        apt install -y curl wget
    fi
    apt install -y iproute2 openssl uuid-runtime
}

pause() {
    read -n1 -r -p "按任意键返回..." _
}

backup_config() {
    [ -f "$XRAY_CONF" ] || return
    cp "$XRAY_CONF" "/root/xray_backup_$(date +%Y%m%d_%H%M%S).json"
}

# ---------- IP 获取 ----------
get_ip() {
    IP4=$(curl -4 -s ip.sb || true)
    IP6=$(curl -6 -s ip.sb || true)

    if [ -n "$IP4" ]; then
        echo "$IP4"
    else
        echo "[$IP6]"
    fi
}

# ---------- REALITY 伪装域名 ----------
choose_domain() {
    echo "请选择 REALITY 伪装域名："
    echo "1) www.microsoft.com"
    echo "2) www.bing.com"
    echo "3) www.yahoo.com"
    echo "4) 自定义"
    echo "5) 自动随机（默认）"
    read -rp "选择 [1-5]: " c

    case "$c" in
        1) DOMAIN="www.microsoft.com" ;;
        2) DOMAIN="www.bing.com" ;;
        3) DOMAIN="www.yahoo.com" ;;
        4)
            read -rp "请输入域名: " DOMAIN
            ;;
        *) DOMAINS=("www.microsoft.com" "www.bing.com" "www.yahoo.com")
           DOMAIN="${DOMAINS[$RANDOM % ${#DOMAINS[@]}]}"
           ;;
    esac
}

# ---------- 安装 Xray ----------
install_xray() {
    echo "安装 Xray..."
    bash <(curl -fsSL https://raw.githubusercontent.com/XTLS/Xray-install/main/install-release.sh) install
}

# ---------- 生成配置 ----------
generate_config() {
    mkdir -p "$XRAY_DIR"

    UUID=$(uuidgen)
    PORT=$(shuf -i10000-59999 -n1)
    SHORTID=$(openssl rand -hex 3)
    KEY=$(xray x25519)
    PRIV=$(echo "$KEY" | awk '/Private/{print $3}')
    PUB=$(echo "$KEY" | awk '/Public/{print $3}')
    DATE=$(date +%Y%m%d)

    choose_domain

cat >"$XRAY_CONF"<<EOF
{
  "inbounds": [
    {
      "port": $PORT,
      "listen": "::",
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "$UUID",
            "flow": "xtls-rprx-vision",
            "email": "REALITY-$PORT-$DATE"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "$DOMAIN:443",
          "xver": 0,
          "serverNames": [
            "www.microsoft.com",
            "www.bing.com",
            "www.yahoo.com"
          ],
          "privateKey": "$PRIV",
          "shortIds": ["$SHORTID"]
        }
      }
    }
  ],
  "outbounds": [{ "protocol": "freedom" }]
}
EOF

    systemctl enable xray
    systemctl restart xray

    IP=$(get_ip)

    echo
    echo "========== v2rayN 连接 =========="
    echo "vless://$UUID@$IP:$PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$DOMAIN&fp=chrome&pbk=$PUB&sid=$SHORTID&type=tcp#REALITY-$PORT-$DATE"
    echo "================================"
}

# ---------- 菜单功能 ----------
install_or_add() {
    if [ ! -f "$XRAY_CONF" ]; then
        install_xray
        generate_config
    else
        add_user
    fi
    pause
}

uninstall_xray() {
    read -rp "确认卸载 Xray？[y/N]: " c
    [ "$c" != "y" ] && return
    systemctl stop xray || true
    rm -rf "$XRAY_DIR" "$XRAY_BIN" "$SERVICE_FILE"
    systemctl daemon-reload
    echo "已卸载"
    pause
}

list_users() {
    jq -r '.inbounds[0].settings.clients[].id' "$XRAY_CONF"
}

add_user() {
    COUNT=$(jq '.inbounds[0].settings.clients | length' "$XRAY_CONF")
    [ "$COUNT" -ge "$MAX_USERS" ] && echo "已达最大用户数" && pause && return

    UUID=$(uuidgen)
    jq ".inbounds[0].settings.clients += [{\"id\":\"$UUID\",\"flow\":\"xtls-rprx-vision\"}]" \
        "$XRAY_CONF" > /tmp/xray.json && mv /tmp/xray.json "$XRAY_CONF"
    systemctl restart xray
    echo "新增 UUID: $UUID"
}

status_xray() {
    systemctl status xray --no-pager
    pause
}

restart_xray() {
    systemctl restart xray
    echo "已重启"
    pause
}

show_links() {
    IP=$(get_ip)
    PORT=$(jq '.inbounds[0].port' "$XRAY_CONF")
    DOMAIN=$(jq -r '.inbounds[0].streamSettings.realitySettings.dest' "$XRAY_CONF" | cut -d: -f1)
    PUB=$(xray x25519 | awk '/Public/{print $3}')
    SHORTID=$(jq -r '.inbounds[0].streamSettings.realitySettings.shortIds[0]' "$XRAY_CONF")

    i=1
    for U in $(list_users); do
        echo "$i) vless://$U@$IP:$PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$DOMAIN&fp=chrome&pbk=$PUB&sid=$SHORTID&type=tcp"
        i=$((i+1))
    done
    pause
}

env_check() {
    echo "Xray 状态:"; systemctl is-active xray
    echo "监听端口:"; ss -lntp | grep xray || true
    echo "BBR:"; sysctl net.ipv4.tcp_congestion_control
    pause
}

bbr_menu() {
    echo "1) 查看 BBR"
    echo "2) 启用 BBR"
    echo "0) 返回"
    read -rp "选择: " c
    case "$c" in
        1) sysctl net.ipv4.tcp_congestion_control; pause ;;
        2)
            sysctl -w net.ipv4.tcp_congestion_control=bbr
            sysctl -w net.core.default_qdisc=fq
            echo "BBR 已启用（建议重启 VPS）"
            pause
            ;;
    esac
}

ssh_port_menu() {
    CUR=$(ss -lntp | grep sshd | awk '{print $4}' | awk -F: '{print $NF}' | head -1)
    echo "当前 SSH 端口: $CUR"
    read -rp "输入新端口 (0 返回): " NP
    [ "$NP" = "0" ] && return
    sed -i "/^Port /d" /etc/ssh/sshd_config
    echo "Port $NP" >> /etc/ssh/sshd_config
    systemctl reload sshd
    echo "SSH 端口已修改为 $NP"
    pause
}

# ---------- 主菜单 ----------
main_menu() {
    clear
    echo "=============================="
    echo " Xray VLESS + REALITY 管理脚本"
    echo "=============================="
    echo "1) 安装 / 新增节点"
    echo "2) 卸载 Xray"
    echo "3) 查看已有节点"
    echo "4) 查看运行状态"
    echo "5) 重启 Xray"
    echo "6) 查看 / 复制客户端配置"
    echo "7) 新增用户（UUID）"
    echo "8) 重建 REALITY 参数"
    echo "9) 环境自检 / 故障诊断"
    echo "10) BBR 管理"
    echo "11) 修改 SSH 端口"
    echo "0) 退出"
    read -rp "请选择: " opt

    case "$opt" in
        1) install_or_add ;;
        2) uninstall_xray ;;
        3) list_users; pause ;;
        4) status_xray ;;
        5) restart_xray ;;
        6) show_links ;;
        7) add_user; pause ;;
        8) backup_config; generate_config; pause ;;
        9) env_check ;;
        10) bbr_menu ;;
        11) ssh_port_menu ;;
        0) exit 0 ;;
    esac
}

# ---------- 启动 ----------
check_root
check_os
install_deps

while true; do
    main_menu
done
