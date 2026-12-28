#!/bin/bash

# ============================================================
#  系统初始化脚本（仅 Debian / Ubuntu，apt）
#  功能：时区设置 | 中文环境 | 换源 | SSH 配置 | 系统清理
# ============================================================

# --- 颜色 ---
R='\033[1;31m'; G='\033[1;32m'; Y='\033[1;33m'
B='\033[1;34m'; C='\033[1;36m'; N='\033[0m'

# --- 权限检查 ---
check_root() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${R}错误：需要 root 权限。请使用 sudo 或切换到 root 用户。${N}"
        exit 1
    fi
}

# --- 发行版检测（仅 Debian/Ubuntu + apt）---
detect_distro() {
    source /etc/os-release
    DISTRO="${ID,,}"
    CODENAME="${VERSION_CODENAME,,}"
    VER_MAJOR=$(echo "$VERSION_ID" | cut -d. -f1)
    PKG="apt"
    case "$DISTRO" in
        ubuntu|debian) ;;
        *) echo -e "${R}不支持的发行版：$DISTRO（仅支持 Debian/Ubuntu + apt）${N}"; exit 1 ;;
    esac
    echo -e "${C}系统：${PRETTY_NAME:-$DISTRO}${N}"
}

# --- 1. 设置时区 ---
set_timezone() {
    echo -e "\n${B}--- 设置时区为 Asia/Shanghai ---${N}"
    if [[ "$(readlink /etc/localtime 2>/dev/null)" = *Asia/Shanghai ]] || \
       timedatectl show 2>/dev/null | grep -q 'Timezone=Asia/Shanghai'; then
        echo -e "${G}当前时区已是 Asia/Shanghai，跳过。${N}"
        return 0
    fi
    if command -v timedatectl &>/dev/null; then
        timedatectl set-timezone Asia/Shanghai && echo -e "${G}时区设置成功${N}" || \
            echo -e "${R}timedatectl 设置失败${N}"
    else
        ln -sfn /usr/share/zoneinfo/Asia/Shanghai /etc/localtime && \
            echo -e "${G}时区设置成功${N}" || \
            echo -e "${R}链接失败，请检查 /usr/share/zoneinfo/Asia/Shanghai 是否存在${N}"
    fi
    echo "当前时间：$(date)"
}

# --- 2. 中文环境 ---
setup_chinese() {
    echo -e "\n${B}--- 配置中文环境 ---${N}"

    echo -e "${Y}检查中文字体...${N}"
    local font_ok=false font_pkg="fonts-wqy-zenhei"
    dpkg -s "$font_pkg" &>/dev/null && font_ok=true
    if $font_ok; then
        echo -e "${G}文泉驿字体已安装${N}"
    else
        echo "安装文泉驿字体..."
        apt-get update -qq >/dev/null 2>&1 || true
        apt-get install -y "$font_pkg" >/dev/null 2>&1 && \
            echo -e "${G}字体安装成功${N}" || echo -e "${R}字体安装失败${N}"
    fi

    echo -e "${Y}配置中文 locale...${N}"
    local locale_file
    if [[ "$DISTRO" = ubuntu ]]; then locale_file=/etc/default/locale; else locale_file=/etc/default/locale; fi

    if grep -q 'LANG=zh_CN.UTF-8' /etc/default/locale 2>/dev/null; then
        echo -e "${G}中文 locale 已配置${N}"; return 0
    fi
    apt-get update -qq >/dev/null 2>&1 || true
    if [[ "$DISTRO" = ubuntu ]]; then
        apt-get install -y language-pack-zh-hans >/dev/null 2>&1 || true
    else
        apt-get install -y locales >/dev/null 2>&1 || true
    fi
    if command -v locale-gen &>/dev/null; then
        sed -i '/^# *zh_CN.UTF-8/s/^# *//' /etc/locale.gen 2>/dev/null
        locale-gen zh_CN.UTF-8 >/dev/null 2>&1
    fi
    touch /etc/default/locale
    # 不重复追加
    grep -q 'LANG=zh_CN.UTF-8' /etc/default/locale 2>/dev/null || echo 'LANG=zh_CN.UTF-8' >> /etc/default/locale
    export LANG=zh_CN.UTF-8
    echo -e "${G}中文环境配置完成（部分更改需要重新登录生效）${N}"
}

# --- 3. 换源（apt；国内加速：清华/阿里云/中科大/华为）---
select_mirror_and_apply() {
    echo -e "\n${B}--- 更换镜像源 ---${N}"
    echo "1) 阿里云    2) 腾讯云    3) 华为云"
    echo "4) 中科大    5) 清华大学  0) 跳过"
    read -rp "$(echo -e "${C}请选择镜像源：${N}")" m_choice

    case "$m_choice" in
        1) HOST="mirrors.aliyun.com";   NAME="阿里云" ;;
        2) HOST="mirrors.tencent.com";  NAME="腾讯云" ;;
        3) HOST="repo.huaweicloud.com"; NAME="华为云" ;;
        4) HOST="mirrors.ustc.edu.cn";  NAME="中科大" ;;
        5) HOST="mirrors.tuna.tsinghua.edu.cn"; NAME="清华大学" ;;
        0) return 0 ;;
        *) echo -e "${R}无效选项${N}"; return 1 ;;
    esac
    echo -e "选择：${C}$NAME${N} ($HOST)"
    apply_apt_mirror
}

apply_apt_mirror() {
    local BACKUP_DIR="/etc/apt/backup_$(date +%s)"
    mkdir -p "$BACKUP_DIR"

    # 只处理发行版自身的源文件，保留 sources.list.d 下第三方 *.sources（如 docker.sources）
    local DIST_SOURCES
    if [[ "$DISTRO" = ubuntu ]]; then
        DIST_SOURCES="/etc/apt/sources.list.d/ubuntu.sources"
    else
        DIST_SOURCES="/etc/apt/sources.list.d/debian.sources"
    fi
    local USE_DEB822=false
    if [ -f "$DIST_SOURCES" ]; then USE_DEB822=true; fi

    if $USE_DEB822; then
        echo -e "${Y}检测到 DEB822 格式，使用新格式配置...${N}"
        mkdir -p "$BACKUP_DIR/sources.list.d"
        cp "$DIST_SOURCES" "$BACKUP_DIR/sources.list.d/" 2>/dev/null
        if [ -f /etc/apt/sources.list ]; then
            cp /etc/apt/sources.list "$BACKUP_DIR/"
        else
            touch "$BACKUP_DIR/sources.list.absent"
        fi
        rm -f "$DIST_SOURCES" 2>/dev/null
        : > /etc/apt/sources.list

        if [[ "$DISTRO" = ubuntu ]]; then
            local KEYRING="/usr/share/keyrings/ubuntu-archive-keyring.gpg"
            cat > /etc/apt/sources.list.d/ubuntu.sources <<EOF
Types: deb
URIs: https://$HOST/ubuntu/
Suites: $CODENAME $CODENAME-updates $CODENAME-backports $CODENAME-security
Components: main restricted universe multiverse
Signed-By: $KEYRING
EOF
        else
            local KEYRING="/usr/share/keyrings/debian-archive-keyring.gpg"
            cat > /etc/apt/sources.list.d/debian.sources <<EOF
Types: deb
URIs: https://$HOST/debian/
Suites: $CODENAME $CODENAME-updates $CODENAME-backports
Components: main contrib non-free non-free-firmware
Signed-By: $KEYRING

Types: deb
URIs: https://$HOST/debian-security/
Suites: $CODENAME-security
Components: main contrib non-free non-free-firmware
Signed-By: $KEYRING
EOF
        fi
    else
        if [ -f /etc/apt/sources.list ]; then
            cp /etc/apt/sources.list "$BACKUP_DIR/"
        else
            touch "$BACKUP_DIR/sources.list.absent"
        fi
        if [[ "$DISTRO" = ubuntu ]]; then
            cat > /etc/apt/sources.list <<EOF
deb https://$HOST/ubuntu/ $CODENAME main restricted universe multiverse
deb https://$HOST/ubuntu/ $CODENAME-updates main restricted universe multiverse
deb https://$HOST/ubuntu/ $CODENAME-backports main restricted universe multiverse
deb https://$HOST/ubuntu/ $CODENAME-security main restricted universe multiverse
EOF
        else
            local FW="non-free-firmware"
            cat > /etc/apt/sources.list <<EOF
deb https://$HOST/debian/ $CODENAME main contrib non-free $FW
deb https://$HOST/debian/ $CODENAME-updates main contrib non-free $FW
deb https://$HOST/debian/ $CODENAME-backports main contrib non-free $FW
deb https://$HOST/debian-security/ $CODENAME-security main contrib non-free $FW
EOF
        fi
    fi

    echo "备份目录：$BACKUP_DIR"
    echo "更新软件源..."
    apt-get update && echo -e "${G}换源成功${N}" || {
        echo -e "${R}更新失败，正在恢复备份...${N}"
        # 先删除本次新写入的发行版源，再从备份还原（其他第三方源未动过）
        rm -f "$DIST_SOURCES" 2>/dev/null
        if [ -f "$BACKUP_DIR/sources.list" ]; then
            cp "$BACKUP_DIR/sources.list" /etc/apt/sources.list 2>/dev/null
        elif [ -f "$BACKUP_DIR/sources.list.absent" ]; then
            rm -f /etc/apt/sources.list 2>/dev/null
        fi
        if [ -d "$BACKUP_DIR/sources.list.d" ]; then
            cp -a "$BACKUP_DIR/sources.list.d/." /etc/apt/sources.list.d/ 2>/dev/null
        fi
        apt-get update
    }
}

# --- 4. SSH 配置 ---
configure_ssh() {
    echo -e "\n${B}--- SSH 远程登录配置 ---${N}"
    echo -e "${R}!!! 开启 root/密码登录会增加安全风险 !!!${N}"
    read -rp "确认开启？(y/N): " confirm
    [[ ! "$confirm" =~ ^[Yy]$ ]] && echo "已取消" && return 0

    local CFG="/etc/ssh/sshd_config"
    if [[ ! -f "$CFG" ]]; then
        echo -e "${Y}未检测到 SSH 服务，尝试安装...${N}"
        apt-get update -qq >/dev/null 2>&1 || true
        apt-get install -y openssh-server >/dev/null 2>&1
    fi

    sed -i 's/^#*PermitRootLogin.*/PermitRootLogin yes/' "$CFG" 2>/dev/null
    sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication yes/' "$CFG" 2>/dev/null

    mkdir -p /etc/ssh/sshd_config.d
    printf 'PermitRootLogin yes\nPasswordAuthentication yes\n' > /etc/ssh/sshd_config.d/00-init-root-password.conf
    if command -v sshd &>/dev/null; then
        if ! sshd -t 2>/dev/null; then
            echo -e "${R}sshd 配置校验未通过，已跳过重启，请手动检查${N}"
            return 1
        fi
    fi

    if command -v systemctl &>/dev/null; then
        systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null || \
            echo -e "${Y}请手动重启 SSH 服务${N}"
    elif command -v rc-service &>/dev/null; then
        rc-service sshd restart 2>/dev/null || rc-service ssh restart 2>/dev/null
    else
        /etc/init.d/ssh restart 2>/dev/null || /etc/init.d/sshd restart 2>/dev/null
    fi
    echo -e "${G}SSH 配置已应用${N}"
}

# --- 5. 系统清理 ---
clean_system() {
    echo -e "\n${B}--- 系统清理 ---${N}"

    echo -n "清理临时文件..."
    for d in /tmp /var/tmp; do
        # 保留运行时目录（.bun-*、opencode），避免误删正在使用的会话文件
        [[ -d "$d" ]] && find "$d" -mindepth 1 \( -name '.bun-*' -o -name 'opencode' \) -prune -o -mtime +1 -exec rm -rf -- {} + 2>/dev/null
    done
    echo -e " ${G}完成${N}"

    echo -n "清理旧日志..."
    find /var/log \( -name "*.log" -o -name "*.gz" -o -name "syslog" -o -name "messages" \
        -o -name "kern.log" -o -name "auth.log" -o -name "daemon.log" \) \
        -type f -mtime +7 -delete 2>/dev/null
    echo -e " ${G}完成${N}"

    echo -n "清理缓存..."
    for d in /root/.cache /root/.thumbnails; do
        [[ -d "$d" ]] && find "$d" -mindepth 1 -mtime +30 -exec rm -rf -- {} + 2>/dev/null
    done
    echo -e " ${G}完成${N}"

    echo -n "APT 清理..."
    apt-get autoremove -y >/dev/null 2>&1
    apt-get clean >/dev/null 2>&1
    echo -e " ${G}完成${N}"

    if command -v updatedb &>/dev/null; then
        echo -n "更新数据库索引..."
        updatedb >/dev/null 2>&1
        echo -e " ${G}完成${N}"
    fi

    sync
    echo -e "${G}清理完毕${N}"
}

# --- 主菜单 ---
main_menu() {
    while true; do
        clear
        echo -e "${C}==============================================${N}"
        echo -e "${C}           系统初始化工具                      ${N}"
        echo -e "${C}==============================================${N}"
        echo " 1) 设置时区 (Asia/Shanghai)"
        echo " 2) 配置中文环境 (字体 + locale)"
        echo " 3) 更换镜像源"
        echo " 4) 开启 SSH root/密码登录"
        echo " 5) 系统清理"
        echo " 6) 全部执行 (1→2→3→4→5)"
        echo " 0) 退出"
        echo -e "${C}==============================================${N}"
        read -rp "$(echo -e "${Y}请输入选项：${N}")" choice

        case "$choice" in
            1) set_timezone ;;
            2) setup_chinese ;;
            3) select_mirror_and_apply ;;
            4) configure_ssh ;;
            5) clean_system ;;
            6)
                set_timezone
                setup_chinese
                select_mirror_and_apply
                configure_ssh
                clean_system
                echo -e "\n${G}全部任务执行完毕${N}"
                ;;
            0) echo "退出"; exit 0 ;;
            *) echo -e "${R}无效选项${N}" ;;
        esac
        read -rp "按回车键继续..."
    done
}

# --- 入口 ---
check_root
detect_distro
main_menu
