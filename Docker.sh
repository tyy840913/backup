#!/bin/bash
set -o pipefail

# ============================================================
#  Docker 安装与配置脚本（仅 Debian / Ubuntu，apt）
#  功能：安装 Docker（社区版 docker.io）+ Docker Compose v2 | 配置镜像加速
#  安装顺序：发行版软件源 -> 国内加速源(清华/中科大/阿里云) -> 第三方加速
#  不使用 Docker 官方源（不走 get.docker.com / download.docker.com / docker-ce 官方仓库）
# ============================================================

R='\033[1;31m'; G='\033[1;32m'; Y='\033[1;33m'; B='\033[1;34m'; C='\033[1;36m'; N='\033[0m'

# 国内加速源顺序
DOMESTIC_MIRRORS=(mirrors.tuna.tsinghua.edu.cn mirrors.ustc.edu.cn mirrors.aliyun.com)

check_root() {
    if [[ $EUID -ne 0 ]]; then
        echo -e "${R}需要 root 权限${N}"
        exit 1
    fi
}

detect_os() {
    if [[ -f /etc/os-release ]]; then
        source /etc/os-release
        OS="${ID,,}"
        CODENAME="${VERSION_CODENAME,,}"
        echo -e "${G}系统：${PRETTY_NAME:-$ID}${N}"
    else
        echo -e "${R}无法检测操作系统${N}"
        exit 1
    fi
    case "$OS" in
        ubuntu|debian) ;;
        *) echo -e "${R}不支持的发行版：$OS（仅支持 Debian/Ubuntu + apt）${N}"; exit 1 ;;
    esac
}

install_dependencies() {
    echo -e "${B}--- 检查依赖 ---${N}"
    if command -v curl &>/dev/null; then
        echo -e "${G}✔ curl 已安装${N}"
        return 0
    fi
    echo "安装 curl..."
    apt-get update -qq && apt-get install -y curl
    echo -e "${G}依赖安装完成${N}"
}

# 等待 Docker daemon 就绪（新装后不会立刻可用）
wait_docker_ready() {
    local i
    for ((i = 0; i < 30; i++)); do
        docker info &>/dev/null && return 0
        sleep 1
    done
    return 1
}

# 启动 docker daemon（systemd 优先，回退 service）
start_docker() {
    if command -v systemctl &>/dev/null; then
        systemctl enable docker >/dev/null 2>&1 || true
        systemctl start docker >/dev/null 2>&1 || service docker start >/dev/null 2>&1 || true
    else
        service docker start >/dev/null 2>&1 || true
    fi
    wait_docker_ready || echo -e "${Y}警告：Docker 服务尚未就绪，请稍后检查 systemctl status docker${N}"
}

# 安装 Docker 后检查 Compose；社区版不带时才装 docker-compose-v2，已有就不再装
setup_compose() {
    if ! docker compose version &>/dev/null; then
        apt-get install -y docker-compose-v2 2>/dev/null || true
    fi
}

# 用临时 source 从国内镜像一次性装 docker.io（不改系统源、不用 Docker 官方源）
install_dockerio_from_mirror() {
    local mirror="$1" tmp repo comps
    tmp="$(mktemp -d)"
    if [[ "$OS" = ubuntu ]]; then repo=ubuntu; comps="main universe"; else repo=debian; comps="main contrib non-free non-free-firmware"; fi
    printf 'deb https://%s/%s %s %s\n' \
        "$mirror" "$repo" "$CODENAME" "$comps" > "$tmp/list"
    apt-get update -qq \
        -o Dir::Etc::sourcelist="$tmp/list" -o Dir::Etc::sourceparts="-" -o APT::Get::List-Cleanup=0 \
        2>/dev/null || { rm -rf "$tmp"; return 1; }
    apt-get install -y docker.io \
        -o Dir::Etc::sourcelist="$tmp/list" -o Dir::Etc::sourceparts="-" -o APT::Get::List-Cleanup=0
    local rc=$?
    rm -rf "$tmp"
    return $rc
}

install_docker() {
    echo -e "\n${B}--- 安装 Docker（社区版 docker.io，不用 Docker 官方源）---${N}"
    if command -v docker &>/dev/null; then
        echo -e "${Y}Docker 已安装，版本：$(docker --version 2>/dev/null)${N}"
        local reinstall
        read -rp "Docker 已安装，是否仍重新安装？[y/N]: " reinstall
        if [[ ! "$reinstall" =~ ^[Yy]$ ]]; then
            if ! pgrep dockerd &>/dev/null; then start_docker; fi
            setup_compose
            return 0
        fi
        if dpkg -s docker-ce &>/dev/null 2>&1; then
            echo -e "${R}警告：当前为 Docker CE，重装会替换为发行版 docker.io，可能影响现有容器与镜像存储！${N}"
            local force_ce
            read -rp "确认要把 Docker CE 替换为发行版 docker.io？输入 yes 继续: " force_ce
            if [[ "$force_ce" != "yes" ]]; then
                echo -e "${Y}已取消重装${N}"
                if ! pgrep dockerd &>/dev/null; then start_docker; fi
                setup_compose
                return 0
            fi
        fi
    fi

    # 1) 优先发行版软件源
    apt-get update -qq || true
    if apt-get install -y docker.io; then
        start_docker; setup_compose
        command -v docker &>/dev/null && return 0
    fi

    # 2) 发行版源装不上 -> 国内加速源（清华 / 中科大 / 阿里云），仍装 docker.io
    echo -e "${Y}系统源失败，尝试国内加速源（清华/中科大/阿里云）...${N}"
    local mirror
    for mirror in "${DOMESTIC_MIRRORS[@]}"; do
        if install_dockerio_from_mirror "$mirror"; then
            start_docker; setup_compose
            command -v docker &>/dev/null && return 0
        fi
    done

    # 3) 第三方加速源（不使用 Docker 官方 get.docker.com）
    echo -e "${Y}国内加速源失败，尝试第三方加速...${N}"
    apt-get update -qq || true
    apt-get install -y docker.io || true
    start_docker; setup_compose

    command -v docker &>/dev/null || { echo -e "${R}Docker 安装失败${N}"; return 1; }
}

configure_docker() {
    local DAEMON_JSON="/etc/docker/daemon.json"
    local CONFIG_CHANGED=0

    echo -e "\n${B}--- 配置 Docker 镜像加速 ---${N}"
    mkdir -p "$(dirname "$DAEMON_JSON")"

    local MIRRORS='["https://docker.xuanyuan.me","https://docker.1ms.run","https://docker.woskee.nyc.mn","https://docker.wosken.dpdns.org","https://docker.luxxk.dpdns.org","https://docker.woskee.dpdns.org"]'

    if grep -q "registry-mirrors" "$DAEMON_JSON" 2>/dev/null; then
        echo -e "${Y}检测到已有镜像加速配置，跳过${N}"
    else
        if command -v python3 &>/dev/null; then
            python3 -c "
import json
try:
    with open('$DAEMON_JSON') as f:
        cfg = json.load(f)
except (FileNotFoundError, json.JSONDecodeError):
    cfg = {}
cfg['registry-mirrors'] = $MIRRORS
cfg['live-restore'] = True
with open('$DAEMON_JSON', 'w') as f:
    json.dump(cfg, f, indent=2)
" && CONFIG_CHANGED=1 && echo -e "${G}已配置镜像加速${N}"
        else
            cat > "$DAEMON_JSON" <<EOF
{
  "registry-mirrors": $MIRRORS,
  "live-restore": true
}
EOF
            CONFIG_CHANGED=1
            echo -e "${G}已创建 daemon.json${N}"
        fi
    fi

    # systemd 代理（可选）
    local PROXY_DIR="/etc/systemd/system/docker.service.d"
    if [[ ! -f "$PROXY_DIR/http-proxy.conf" ]]; then
        echo -e "\n${Y}是否配置 Docker systemd 代理？(y/N)${N}"
        read -rp "(y/N): " input
        if [[ "$input" =~ ^[Yy]$ ]]; then
            mkdir -p "$PROXY_DIR"
            cat > "$PROXY_DIR/http-proxy.conf" <<EOF
[Service]
Environment="HTTP_PROXY=http://127.0.0.1:7890"
Environment="HTTPS_PROXY=http://127.0.0.1:7890"
Environment="NO_PROXY=localhost,127.0.0.1,docker.xuanyuan.me,docker.1ms.run,.nyc.mn,.dpdns.org"
Environment="http_proxy=http://127.0.0.1:7890"
Environment="https_proxy=http://127.0.0.1:7890"
Environment="no_proxy=localhost,127.0.0.1,docker.xuanyuan.me,docker.1ms.run,.nyc.mn,.dpdns.org"
EOF
            CONFIG_CHANGED=1
            echo -e "${G}代理配置已写入${N}"
        fi
    fi

    if [[ $CONFIG_CHANGED -eq 1 ]]; then
        echo "重启 Docker 服务..."
        systemctl daemon-reload && systemctl restart docker && echo -e "${G}Docker 已重启${N}"
    else
        echo -e "${G}配置无变化，无需重启${N}"
    fi
}

verify_docker() {
    echo -e "\n${B}--- 验证安装 ---${N}"
    docker --version 2>/dev/null && echo -e "${G}✔ Docker 可用${N}" || echo -e "${R}✖ Docker 不可用${N}"
    # 安装 Docker 后检查 Compose；已有就不再装
    if docker compose version 2>/dev/null; then
        echo -e "${G}✔ Docker Compose v2 可用${N}"
    else
        echo -e "${R}✖ Docker Compose v2 未找到，请安装 docker-compose-v2${N}"
        apt-get install -y docker-compose-v2 2>/dev/null || true
    fi

    echo -e "\n${C}镜像加速器：${N}"
    docker info 2>/dev/null | awk '/Registry Mirrors:/{flag=1; next} /^$/{flag=0} flag{sub(/^[ \t]+/,""); print}'
    echo -e "\n${C}代理配置：${N}"
    docker info 2>/dev/null | awk '/HTTP Proxy:|HTTPS Proxy:|No Proxy:/{sub(/^[ \t]+/,""); print}'
}

main() {
    check_root
    detect_os
    install_dependencies
    local ret
    install_docker
    ret=$?
    configure_docker
    verify_docker
    if [[ $ret -eq 0 ]]; then
        echo -e "\n${G}Docker 安装配置完成${N}"
    else
        echo -e "\n${R}Docker 安装失败，请检查后重试${N}"
    fi
}

main "$@"
