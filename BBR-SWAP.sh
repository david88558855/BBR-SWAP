#!/bin/sh
# ==============================================================================
#  --- 脚本名称：VPS 基础开荒脚本 (v10.0 精简修复版)
# --- 适用系统：Debian 10+, Ubuntu 20+, Alpine Linux 3.15+
# ------------------------------------------------------------------------------
#  核心功能：
#  1. 网络：开启 BBR + FQ_PIE 拥塞控制与队列调度。
#  2. Swap：集成 spiritLHLS/addswap，并修复 Alpine 下 swap 重启失效问题。
#  3. 时区：设置系统时区为 Asia/Shanghai。
# ==============================================================================
RED='\033[0;31m' GREEN='\033[0;32m' YELLOW='\033[1;33m' CYAN='\033[0;36m' NC='\033[0m'
NEED_REBOOT=0 REBOOT_REASON=""
CHANGED=0

if [ "$(id -u)" -ne 0 ]; then printf "${RED}错误: 请以 root 权限运行（sudo bash <脚本>）${NC}\n"; exit 1; fi
if [ ! -t 0 ]; then printf "${RED}错误: 本脚本需要交互式终端${NC}\n"; exit 1; fi

IS_PVE=0
if command -v pveversion >/dev/null 2>&1; then IS_PVE=1; fi

sysctl_set() {
    key="$1"; value="$2"
    esc=$(printf '%s' "$key" | sed 's/\./\\./g')
    if grep -q "^${esc}[[:space:]]*=" /etc/sysctl.conf 2>/dev/null; then
        sed -i "s|^${esc}[[:space:]]*=.*|${key}=${value}|" /etc/sysctl.conf
    else
        printf '%s=%s\n' "$key" "$value" >> /etc/sysctl.conf
    fi
}

# ------------------------------------------------------------------------------
#  系统环境探测
# ------------------------------------------------------------------------------
distro=""
if [ -f /etc/os-release ]; then . /etc/os-release; distro=$ID; fi

cpu_cores=$(grep -c ^processor /proc/cpuinfo 2>/dev/null)
cpu_model=$(grep -m1 'model name' /proc/cpuinfo 2>/dev/null | cut -d: -f2 | sed 's/^[[:space:]]*//')
mem_total=$(free -h 2>/dev/null | awk '/^Mem:/{print $2}')
disk_total=$(df -h / 2>/dev/null | awk 'NR==2{print $2}')
_cpu_short=$(echo "$cpu_model" | cut -c1-30)

bbr_status=$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || echo "")
qdisc_status=$(cat /proc/sys/net/core/default_qdisc 2>/dev/null || echo "")

if [ "$bbr_status" = "bbr" ]; then
    HAS_BBR=1
    if [ "$qdisc_status" = "fq_pie" ]; then BBR_LABEL="BBR+FQ_PIE 已激活"
    elif [ -z "$qdisc_status" ]; then BBR_LABEL="BBR 已激活 (FQ_PIE 继承宿主机)"
    else BBR_LABEL="BBR 已激活 (当前 Qdisc: ${qdisc_status})"; fi
else
    HAS_BBR=0; BBR_LABEL="未开启"
fi

SWAP_STATUS="未配置"
if [ -f /swapfile ] && grep -q "/swapfile" /etc/fstab 2>/dev/null; then
    _swap_size=$(free -m 2>/dev/null | awk '/^Swap:/{print $2}')
    SWAP_STATUS="已配置 (${_swap_size}MB)"
fi

CUR_TZ=$(timedatectl show --property=Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null || echo "未知")

# ------------------------------------------------------------------------------
#  主菜单与状态显示
# ------------------------------------------------------------------------------
printf "${GREEN}==============================================================================${NC}\n"
printf "${CYAN}[ 1. 系统环境探测 ]${NC}\n"
printf " - 发行版   : ${GREEN}%s %s${NC}\n" "$NAME" "$VERSION_ID"
printf " - 硬件摘要 : %s 核 · %s · 内存 %s · 硬盘 %s\n" "$cpu_cores" "$_cpu_short" "$mem_total" "$disk_total"
[ $IS_PVE -eq 1 ] && printf " - 运行环境 : ${YELLOW}PVE 宿主机${NC}\n"
[ $HAS_BBR -eq 1 ] && printf " - 网络算法 : ${GREEN}${BBR_LABEL}${NC}\n" || printf " - 网络算法 : ${YELLOW}未开启${NC}\n"
printf " - Swap状态 : %s\n" "$SWAP_STATUS"
[ "$CUR_TZ" = "Asia/Shanghai" ] && printf " - 系统时区 : ${GREEN}Asia/Shanghai${NC}\n" || printf " - 系统时区 : ${YELLOW}%s${NC}\n" "$CUR_TZ"

printf "${CYAN}[ 2. 本脚本核心功能清单 ]${NC}\n"
printf " - 网络算法 : 开启 BBR+FQ_PIE 拥塞控制与队列调度\n"
printf " - Swap管理 : 集成 addswap，并修复 Alpine 重启后 Swap 失效问题\n"
printf " - 系统时区 : 设置系统时区为 Asia/Shanghai\n"
printf "${GREEN}==============================================================================${NC}\n\n"

# ------------------------------------------------------------------------------
#  功能模块
# ------------------------------------------------------------------------------

# 4.1 BBR+FQ_PIE
if [ $HAS_BBR -eq 1 ]; then
    printf "网络算法 : ${BBR_LABEL}，是否覆盖配置? [y/N]: "
    read -r bbr_confirm
else
    printf "网络算法 : 是否开启 BBR+FQ_PIE? [y/N]: "
    read -r bbr_confirm
fi
bbr_confirm=${bbr_confirm:-"n"}
if [ "$bbr_confirm" = "y" ] || [ "$bbr_confirm" = "Y" ]; then
    modprobe tcp_bbr >/dev/null 2>&1
    modprobe sch_fq_pie >/dev/null 2>&1
    _cc_avail=$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null)
    if echo "$_cc_avail" | grep -qw "bbr"; then
        sysctl_set "net.core.default_qdisc" "fq_pie"
        sysctl_set "net.ipv4.tcp_congestion_control" "bbr"
        sysctl -p >/dev/null 2>&1
        now_cc=$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)
        now_qdisc=$(cat /proc/sys/net/core/default_qdisc 2>/dev/null)
        if [ "$now_cc" = "bbr" ] && [ "$now_qdisc" = "fq_pie" ]; then
            printf " ${GREEN}> BBR+FQ_PIE 已配置并立即生效，无需重启${NC}\n"; CHANGED=1
        else
            printf " ${YELLOW}> BBR+FQ_PIE 已写入配置，但未立即生效，重启后激活${NC}\n"
            NEED_REBOOT=1; REBOOT_REASON="${REBOOT_REASON:+$REBOOT_REASON }BBR+FQ_PIE 未立即生效;"
        fi
    else
        printf " ${RED}> 错误: 当前内核不支持 BBR，无法配置。${NC}\n"
    fi
fi

# 4.2 Swap 管理 (集成 addswap + Alpine 持久化修复)
setup_swap() {
    if [ -f /swapfile ] && grep -q "/swapfile" /etc/fstab 2>/dev/null; then
        printf "Swap : 检测到已存在 Swap 配置（/swapfile）。如需重新设置，请先手动删除或使用 addswap 的删除功能。\n"
        printf "是否仍要进入 addswap 管理界面? [y/N]: "
        read -r swap_confirm; swap_confirm=${swap_confirm:-"n"}
        if [ "$swap_confirm" != "y" ] && [ "$swap_confirm" != "Y" ]; then return; fi
    else
        printf "Swap : 是否进入 addswap 交换空间管理界面? [y/N]: "
        read -r swap_confirm; swap_confirm=${swap_confirm:-"n"}
        if [ "$swap_confirm" != "y" ] && [ "$swap_confirm" != "Y" ]; then return; fi
    fi

    if [ "$distro" = "alpine" ]; then
        if ! command -v bash >/dev/null 2>&1; then
            printf " ${YELLOW}> Alpine 检测：正在安装 bash 以保障 addswap 正常运行...${NC}\n"
            apk add --no-cache bash >/dev/null 2>&1
        fi
    fi

    _swap_tmp="/tmp/addswap.sh"
    _swap_url="https://raw.githubusercontent.com/spiritLHLS/addswap/main/addswap.sh"
    printf " ${CYAN}> 正在下载 addswap.sh ...${NC}\n"
    if curl -fsSL "$_swap_url" -o "$_swap_tmp"; then
        chmod +x "$_swap_tmp"
        printf " ${GREEN}> 下载成功，即将进入 addswap 中文交互界面...${NC}\n"
        printf " ${YELLOW}提示：在 addswap 中可选择 1 添加 Swap、2 删除 Swap、3 设置 swappiness。${NC}\n"
        sleep 1
        sh "$_swap_tmp"
        CHANGED=1

        # ======================== Alpine 持久化修复核心 ========================
        if [ "$distro" = "alpine" ]; then
            printf " ${CYAN}> Alpine 检测：正在补全 Swap 开机自动启用配置...${NC}\n"

            # 确保 /etc/fstab 中存在 swapfile 条目（addswap 通常已写入，此处兜底）
            if ! grep -q "/swapfile" /etc/fstab 2>/dev/null; then
                printf '/swapfile none swap defaults 0 0\n' >> /etc/fstab
                printf " ${GREEN}> 已补写 /etc/fstab 中的 swapfile 条目${NC}\n"
            else
                printf " ${GREEN}> /etc/fstab 中已存在 swapfile 条目${NC}\n"
            fi

            # 关键一步：将 swap 服务加入 OpenRC 启动级别
            if command -v rc-update >/dev/null 2>&1; then
                rc-update add swap 2>/dev/null
                printf " ${GREEN}> 已执行 rc-update add swap，Swap 将在重启后自动启用${NC}\n"
            else
                printf " ${YELLOW}> 警告: 未找到 rc-update，请手动执行 rc-update add swap${NC}\n"
            fi

            # 立即验证当前状态
            _swap_now=$(free -m 2>/dev/null | awk '/^Swap:/{print $2}')
            if [ "${_swap_now:-0}" -gt 0 ]; then
                printf " ${GREEN}> 当前 Swap 已生效：${_swap_now}MB${NC}\n"
            else
                printf " ${YELLOW}> 当前 Swap 仍未激活，请检查 /swapfile 是否存在或手动执行 swapon /swapfile${NC}\n"
            fi
        fi
        # =====================================================================

    else
        printf " ${RED}> 下载 addswap.sh 失败，请检查网络后重试。${NC}\n"
    fi
}

setup_swap

# 4.3 系统时区
printf "系统时区 : 当前为 %s，是否设置为 Asia/Shanghai? [y/N]: " "$CUR_TZ"
read -r tz_confirm; tz_confirm=${tz_confirm:-"n"}
if [ "$tz_confirm" = "y" ] || [ "$tz_confirm" = "Y" ]; then
    if [ "$distro" = "alpine" ]; then apk add --no-cache tzdata >/dev/null 2>&1; fi
    if command -v timedatectl >/dev/null 2>&1; then
        timedatectl set-timezone Asia/Shanghai >/dev/null 2>&1
    else
        ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime 2>/dev/null
        echo "Asia/Shanghai" > /etc/timezone 2>/dev/null
    fi
    if [ "$(timedatectl show --property=Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null)" = "Asia/Shanghai" ]; then
        printf " ${GREEN}> 时区设置成功${NC}\n"; CHANGED=1
    else
        printf " ${RED}> 时区设置失败（时区数据缺失或权限不足）${NC}\n"
    fi
fi

# ------------------------------------------------------------------------------
#  结尾提示
# ------------------------------------------------------------------------------
printf "${GREEN}==============================================================================${NC}\n"
if [ $NEED_REBOOT -eq 1 ]; then
    printf "${YELLOW}提示: 部分配置需要重启服务器后生效。${NC}\n"
    printf " 重启原因: %s\n" "$REBOOT_REASON"
    printf " 重启命令: ${CYAN}reboot${NC}\n"
elif [ $CHANGED -eq 1 ]; then
    printf "${GREEN}所有配置已即时生效，无需重启。${NC}\n"
else
    printf "未做任何更改。\n"
fi
printf "${GREEN}==============================================================================${NC}\n"