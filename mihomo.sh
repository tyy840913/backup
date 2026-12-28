#!/bin/bash
set -o pipefail
#================================================================
# Mihomo Docker 一键部署与管理脚本（Debian / Ubuntu，APT 系）
# 命令: install | uninstall | status | restart | logs | menu
#================================================================

# ---------- 颜色 ----------
R='\033[1;31m'; G='\033[1;32m'; Y='\033[1;33m'
B='\033[1;34m'; C='\033[1;36m'; N='\033[0m'

# ---------- 常量 ----------
CONF_DIR="/etc/mihomo"
DATA_DIR="/docker_data/mihomo"
CONTAINER="mihomo"
IMAGE="metacubex/mihomo:latest"
GH_PROXY="https://cdn.woskee.nyc.mn/"
DOCKER_MIRRORS=(docker.m.daocloud.io docker.1ms.run dockerpull.org)

# ---------- 通用工具 ----------
handle_error() { echo -e "${R}$1${N}"; exit 1; }
ok()   { echo -e "  ${G}✓${N} $1"; }
warn() { echo -e "  ${Y}⚠ $1${N}"; }

require_root() {
  [[ $EUID -ne 0 ]] && handle_error "请以 root 运行（sudo -i 或 sudo bash $0 $1）"
}

require_docker() {
  command -v docker &>/dev/null || handle_error "Docker 未安装，请先执行: bash $0 install"
}

# 等待 Docker daemon 就绪（新装后不会立刻可用）
wait_docker_ready() {
  local timeout=${1:-30} i
  for ((i = 0; i < timeout; i++)); do
    docker info &>/dev/null && return 0
    sleep 1
  done
  return 1
}

# 容器存在性 / 运行状态（精确匹配容器名）
container_exists() {
  docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER"
}
container_up() {
  [[ -n $(docker ps -q --filter "name=^/$CONTAINER$" 2>/dev/null) ]]
}
remove_container() {
  docker rm -f "$CONTAINER" &>/dev/null
}

get_host_ip() {
  local ip
  ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  [[ -z "$ip" ]] && ip=$(ip -4 route get 1 2>/dev/null | awk '{print $7; exit}')
  echo "$ip"
}

docker_version() {
  docker --version 2>/dev/null | awk '{print $3}' | tr -d ','
}

# 下载文件：dl_file <url> <输出路径> <描述>
dl_file() {
  local url=$1 out=$2 desc=$3
  echo -ne "下载 $desc ... "
  if curl -fsSL --connect-timeout 15 --max-time 120 --retry 2 "$url" -o "$out"; then
    echo -e "${G}✓${N}"; return 0
  fi
  echo -e "${R}✗${N}"; return 1
}

# ========================== 系统检测 ==========================
detect_os() {
  [[ -r /etc/os-release ]] || handle_error "无法检测操作系统（缺少 /etc/os-release）"
  . /etc/os-release
  [[ "$ID" == "debian" || "$ID" == "ubuntu" ]] \
    || handle_error "仅支持 Debian/Ubuntu（当前: ${ID:-未知}）"
  echo -e "${G}系统: ${PRETTY_NAME:-$ID $VERSION_ID}，架构: $(uname -m)${N}"
}

# ========================== 基础工具（APT） ==========================
ensure_tools() {
  local need=()
  command -v curl &>/dev/null || need+=(curl)
  command -v tar  &>/dev/null || need+=(tar)
  command -v ip   &>/dev/null || need+=(iproute2)
  ((${#need[@]})) || return 0

  echo -e "${Y}安装依赖: ${need[*]} ...${N}"
  apt-get update -y &>/dev/null || true
  apt-get install -y "${need[@]}" || handle_error "依赖安装失败: ${need[*]}"
  ok "依赖就绪"
}

# ========================== Docker 安装 ==========================
install_docker() {
  if command -v docker &>/dev/null; then
    ok "Docker 已安装: $(docker_version)"
  else
    echo -e "${Y}安装 Docker（社区版 docker.io，不用 Docker 官方源）...${N}"
    # 优先发行版软件源；装不上再国内加速源(清华/中科大/阿里云，见 init.sh 换源)；不用 get.docker.com
    apt-get update -qq &>/dev/null || true
    apt-get install -y docker.io || handle_error "Docker 安装失败（可先运行 init.sh 换国内镜像源）"
    systemctl enable --now docker &>/dev/null || service docker start &>/dev/null
    command -v docker &>/dev/null || handle_error "Docker 安装失败"
    ok "Docker 安装成功: $(docker_version)"
  fi

  wait_docker_ready || handle_error "Docker 守护进程未就绪，请手动执行: systemctl start docker"
}

# ========================== 配置检查 + 软链 + 下载 ==========================
setup_config() {
  echo -e "\n${B}--- 检查配置 ---${N}"
  mkdir -p "$CONF_DIR" "$DATA_DIR"

  # 优先级 1: DATA_DIR 已有配置 → 硬链到 CONF_DIR（容器挂载只认硬链接，软链在容器内会断链）
  if [[ -f "$DATA_DIR/config.yaml" ]]; then
    ok "从 $DATA_DIR 检测到配置"
    local f target linked=0
    for f in "$DATA_DIR"/*; do
      [[ -f "$f" ]] || continue
      target="$CONF_DIR/$(basename "$f")"
      if [[ -f "$target" && "$(stat -c %i "$f" 2>/dev/null)" == "$(stat -c %i "$target" 2>/dev/null)" ]]; then
        ok "已是硬链接: $(basename "$f")"
        linked=1
        continue
      fi
      if ln -f "$f" "$target" 2>/dev/null; then
        ok "已硬链接 $(basename "$f")"
      elif ln -sfn "$f" "$target" 2>/dev/null; then
        warn "$(basename "$f") 跨文件系统，已退化为软链接（容器内可能断链）"
      else
        warn "链接 $(basename "$f") 失败"
        continue
      fi
      linked=1
    done
    ((linked)) || warn "$DATA_DIR 中没有需要链接的文件"
    return 0
  fi

  # 优先级 2: CONF_DIR 已有配置 → 直接使用，并把真身补到 DATA_DIR（保持备份体系）
  if [[ -f "$CONF_DIR/config.yaml" ]]; then
    if [[ ! -f "$DATA_DIR/config.yaml" ]]; then
      mkdir -p "$DATA_DIR"
      cp -a "$CONF_DIR/config.yaml" "$DATA_DIR/config.yaml"
      ln -f "$DATA_DIR/config.yaml" "$CONF_DIR/config.yaml" 2>/dev/null || \
        warn "无法将 $CONF_DIR/config.yaml 改为硬链接（跨文件系统），仍使用现有文件"
    fi
    ok "使用现有配置: $CONF_DIR"
    return 0
  fi

  # 优先级 3: 全新下载
  echo -e "${Y}未检测到配置，开始下载...${N}"
  mkdir -p "$CONF_DIR/ruleset" "$CONF_DIR/ui"

  # config.yaml 是必需文件，失败则终止（避免带病启动）
  dl_file "https://cdn.luxxk.dpdns.org/raw.githubusercontent.com/tyy840913/mihomo-proxy/refs/heads/master/mihomo-docker/files/config.yaml" \
          "$CONF_DIR/config.yaml" "Mihomo 配置" \
    || handle_error "config.yaml 下载失败，无法继续。请检查网络后重新运行安装"

  # 以下均为可选文件，失败仅警告
  # 仓库内实际文件是 mihomo_config.yaml（非 mihomo_config.sh）；Git 下载走 CDN 中间代理

  if [[ ! -f "$CONF_DIR/ui/index.html" ]]; then
    local tmpd; tmpd=$(mktemp -d)
    if dl_file "https://cdn.luxxk.dpdns.org/github.com/MetaCubeX/metacubexd/releases/download/v1.187.1/compressed-dist.tgz" \
               "$tmpd/ui.tgz" "UI 面板"; then
      if tar -xzf "$tmpd/ui.tgz" -C "$CONF_DIR/ui" 2>/dev/null; then
        ok "UI 解压完成"
      else
        warn "UI 解压失败"
      fi
    fi
    rm -rf "$tmpd"
    [[ -f "$CONF_DIR/ui/index.html" ]] || warn "UI 面板不可用（不影响代理功能）"
  fi

  if [[ ! -f "$CONF_DIR/Country.mmdb" ]]; then
    dl_file "https://cdn.woskee.dpdns.org/github.com/MetaCubeX/meta-rules-dat/releases/download/latest/country.mmdb" \
            "$CONF_DIR/Country.mmdb" "GeoIP 数据库" \
      || warn "GeoIP 下载失败，Mihomo 启动后会自动重试"
  fi
}

# ========================== 镜像拉取 ==========================
pull_image() {
  echo -e "\n${C}→ 拉取镜像 $IMAGE（可能需要几分钟）...${N}"
  if docker pull "$IMAGE"; then
    ok "镜像拉取成功"; return 0
  fi

  warn "Docker Hub 拉取失败，尝试国内镜像源..."
  local m
  for m in "${DOCKER_MIRRORS[@]}"; do
    if docker pull "$m/metacubex/mihomo:latest"; then
      docker tag "$m/metacubex/mihomo:latest" "$IMAGE"
      ok "通过 $m 拉取成功"; return 0
    fi
    warn "镜像源 $m 不可用"
  done
  handle_error "所有镜像源均拉取失败，请检查网络后手动执行: docker pull $IMAGE"
}

# ========================== 启动容器 ==========================
print_info() {
  local ip=$1
  echo -e "${G} ✓ 控制面板: http://$ip:9090/ui${N}"
  echo -e "${G} ✓ 混合代理: $ip:7890${N}"
  echo -e "${G} ✓ HTTP 代理: $ip:7891${N}"
  echo -e "${G} ✓ SOCKS代理: $ip:7892${N}"
}

start_container() {
  local ip; ip=$(get_host_ip)

  setup_config
  pull_image

  echo -e "\n${B}--- 部署容器 ---${N}"
  remove_container   # 清理残留，避免重名冲突

  # --- 方式一: host 网络 ---
  echo -e "${C}尝试 host 网络模式...${N}"
  if docker run -d --name "$CONTAINER" --restart unless-stopped --network host \
       -v "$CONF_DIR:/root/.config/mihomo" \
       -v "$DATA_DIR:$DATA_DIR" \
       "$IMAGE" >/dev/null; then
    sleep 5
    if container_up; then
      ok "host 模式启动成功"
      print_info "$ip"; return 0
    fi
    echo -e "${Y}容器启动后退出，最近日志:${N}"
    docker logs "$CONTAINER" --tail 15 2>&1 | sed 's/^/    /'
  fi
  warn "host 模式失败，切换桥接模式..."

  # --- 方式二: 桥接网络 ---
  remove_container
  echo -e "${C}尝试桥接网络模式...${N}"
  if docker run -d --name "$CONTAINER" --restart unless-stopped \
       -p 7890:7890 -p 7891:7891 -p 7892:7892 -p 9090:9090 \
       -v "$CONF_DIR:/root/.config/mihomo" \
       -v "$DATA_DIR:$DATA_DIR" \
       "$IMAGE" >/dev/null; then
    sleep 5
    if container_up; then
      ok "桥接模式启动成功"
      print_info "$ip"; return 0
    fi
    echo -e "${Y}容器启动后退出，最近日志:${N}"
    docker logs "$CONTAINER" --tail 15 2>&1 | sed 's/^/    /'
  fi

  # --- 两种方式均失败: 给出真实原因 ---
  local reason
  if container_exists; then
    reason="容器日志:\n$(docker logs "$CONTAINER" --tail 20 2>&1)"
  else
    reason="容器未创建，请检查上方 Docker 报错（常见原因: 端口占用 / 镜像拉取失败）"
  fi
  handle_error "启动失败。$reason"
}

# ========================== 安装 ==========================
cmd_install() {
  require_root install
  echo -e "\n${C}══════════ 开始安装 ══════════${N}"

  detect_os
  echo -e "${C}→ 检查系统依赖...${N}"; ensure_tools
  echo -e "${C}→ 检查 Docker...${N}";  install_docker

  # 先确认用户意图；旧容器由 start_container 在配置/镜像就绪后再删除，避免中途失败导致代理中断
  if container_exists; then
    local re
    read -rp "已检测到 $CONTAINER 容器，是否重新部署？[y/N]: " re
    [[ "$re" =~ ^[yY]$ ]] || { echo -e "${Y}已取消${N}"; return 0; }
  fi

  start_container

  echo -e "\n${G}══════════ 安装完成 ══════════${N}"
}

# ========================== 卸载 ==========================
cmd_uninstall() {
  require_root uninstall
  require_docker

  if container_exists; then
    local re
    read -rp "确认卸载 $CONTAINER 容器？[y/N]: " re
    [[ "$re" =~ ^[yY]$ ]] || { echo -e "${Y}已取消${N}"; return 0; }
    docker rm -f "$CONTAINER" && ok "容器已删除"
  else
    warn "容器不存在，无需卸载"
  fi

  local re
  read -rp "是否同时删除配置和数据目录（$CONF_DIR / $DATA_DIR，其中 $DATA_DIR 是备份真身）？输入 yes 确认: " re
  if [[ "$re" == "yes" ]]; then
    rm -rf "$CONF_DIR" "$DATA_DIR"
    ok "配置和数据目录已删除"
  else
    ok "配置和数据目录已保留"
  fi
}

# ========================== 状态检查 ==========================
check_status() {
  local ip iface
  ip=$(get_host_ip)
  iface=$(ip route 2>/dev/null | awk '/default/{print $5; exit}')

  echo -e "\n${G}========== Mihomo 状态 ==========${N}"
  echo -e "主机 IP: ${G}${ip:-未知}${N}   网卡: ${G}${iface:-未知}${N}"

  if ! command -v docker &>/dev/null; then
    echo -e "Docker: ${R}未安装${N}"
    return 1
  fi
  echo -e "Docker: ${G}已安装${N} ($(docker_version))"

  if wait_docker_ready 3; then
    echo -e "Docker 服务: ${G}运行中${N}"
  else
    echo -e "Docker 服务: ${R}未运行${N}（执行: systemctl start docker）"
    return 1
  fi

  if container_exists; then
    if container_up; then
      local net started sec
      net=$(docker inspect -f '{{.HostConfig.NetworkMode}}' "$CONTAINER" 2>/dev/null)
      started=$(docker inspect -f '{{.State.StartedAt}}' "$CONTAINER" 2>/dev/null)
      sec=0
      [[ -n "$started" ]] && sec=$(( $(date +%s) - $(date -d "$started" +%s) ))
      echo -e "容器: ${G}运行中${N} | 网络: ${G}$net${N} | 已运行: $((sec/86400))天 $((sec%86400/3600))小时 $((sec%3600/60))分"
    else
      echo -e "容器: ${R}已停止${N}，尝试自动启动..."
      if docker start "$CONTAINER" &>/dev/null; then
        ok "已启动"
      else
        warn "启动失败，最近日志:"
        docker logs "$CONTAINER" --tail 5 2>&1 | sed 's/^/    /'
      fi
    fi
  else
    echo -e "容器: ${R}不存在${N}（执行: bash $0 install）"
    return 1
  fi

  if curl -s -m 3 http://127.0.0.1:9090 &>/dev/null; then
    echo -e "控制面板: ${G}可访问 http://$ip:9090/ui${N}"
  else
    echo -e "控制面板: ${R}无法访问${N}"
  fi

  [[ -f "$CONF_DIR/config.yaml" ]] \
    && echo -e "配置文件: ${G}存在 ($CONF_DIR)${N}" \
    || echo -e "配置文件: ${R}不存在${N}"
  echo -e "${G}================================${N}"
}

# ========================== 重启 / 日志 ==========================
cmd_restart() {
  require_docker
  container_exists || handle_error "容器不存在，请先执行安装"
  if docker restart "$CONTAINER" &>/dev/null; then
    echo -e "${G}已重启${N}"
  else
    handle_error "重启失败，请查看日志: bash $0 logs"
  fi
}

cmd_logs() {
  require_docker
  container_exists || handle_error "容器不存在，请先执行安装"
  docker logs -f --tail 100 "$CONTAINER"
}

# ========================== 菜单 ==========================
show_menu() {
  while true; do
    clear
    echo -e "${C}══════════ Mihomo 管理 ══════════${N}"
    echo "  1) 安装/重新部署"
    echo "  2) 状态检查"
    echo "  3) 重启容器"
    echo "  4) 查看日志"
    echo "  5) 卸载"
    echo "  0) 退出"
    read -rp "请选择: " ch
    case "$ch" in
      1) cmd_install ;;
      2) check_status ;;
      3) cmd_restart ;;
      4) cmd_logs ;;
      5) cmd_uninstall ;;
      0) exit 0 ;;
      *) warn "无效选择" ;;
    esac
    echo ""
    read -rp "按回车键继续..." _
  done
}

usage() {
  cat <<EOF
用法: bash $0 <命令>
  install    安装/重新部署
  uninstall  卸载容器（可选删除配置）
  status     查看运行状态
  restart    重启容器
  logs       实时查看容器日志
  menu       交互菜单（默认）
EOF
}

# ========================== 主入口 ==========================
case "${1:-menu}" in
  install|i)      cmd_install ;;
  uninstall|rm)   cmd_uninstall ;;
  status|st)      check_status ;;
  restart|re)     cmd_restart ;;
  logs|log)       cmd_logs ;;
  menu)           show_menu ;;
  -h|--help|help) usage ;;
  *)              usage; exit 1 ;;
esac
