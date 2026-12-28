#!/bin/bash

# ============================================================
#  一键运行 Docker 容器
#  功能：下载 docker-compose.yml 并启动容器
#  说明：远程优先 → 失败则用本地 /root/docker-compose.yml
# ============================================================

REMOTE_URL="https://cdn.luxxk.dpdns.org/raw.githubusercontent.com/tyy840913/backup/main/docker-compose.yml"
LOCAL_YML="/root/docker-compose.yml"
TMP_YML="$(mktemp /tmp/docker-compose.XXXXXX.yml)"
trap 'rm -f "$TMP_YML"' EXIT

command -v docker &>/dev/null || { echo "❌ 未安装 docker（请先运行 Docker.sh 子脚本）"; exit 1; }

# 优先从远程下载到临时文件，校验通过后再替换本地文件
echo "⬇️ 正在下载 docker-compose.yml..."
if curl --fail --silent --show-error --connect-timeout 15 --retry 3 --retry-delay 1 --retry-connrefused \
        "$REMOTE_URL" -o "$TMP_YML" && [ -s "$TMP_YML" ] && \
   docker compose -f "$TMP_YML" config -q 2>/dev/null; then
    echo "✅ 远程下载成功"
    if [ -f "$LOCAL_YML" ] && ! cmp -s "$TMP_YML" "$LOCAL_YML"; then
        cp -a "$LOCAL_YML" "${LOCAL_YML}.bak-$(date +%Y%m%d%H%M%S)"
        echo "⚠️ 本地文件有差异，已备份后更新 $LOCAL_YML"
    fi
    cp -f "$TMP_YML" "$LOCAL_YML"
elif [ -f "$LOCAL_YML" ] && [ -s "$LOCAL_YML" ]; then
    echo "⚠️ 使用本地文件"
else
    echo "❌ 获取 docker-compose.yml 失败"
    exit 1
fi

echo "🚀 启动服务..."
if ! docker compose -f "$LOCAL_YML" config -q 2>/dev/null; then
    echo "❌ docker-compose.yml 语法校验失败"
    exit 1
fi

# 预检：同名容器已存在但不属于本项目（无 docker_data 项目标签）时，compose up 会因重名失败/冲突
conflicts=()
while IFS= read -r cname; do
    [ -z "$cname" ] && continue
    if docker ps -a --format '{{.Names}}' | grep -qxF "$cname"; then
        proj="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project"}}' "$cname" 2>/dev/null || true)"
        if [ "$proj" != "docker_data" ]; then
            conflicts+=("$cname")
        fi
    fi
done < <(awk -F: '/^[[:space:]]*container_name:/{ v=$2; gsub(/[[:space:]]/,"",v); gsub(/["\047]/,"",v); print v }' "$LOCAL_YML")
if ((${#conflicts[@]})); then
    echo "⚠️ 以下同名容器已存在但不属于本项目（docker_data）：${conflicts[*]}"
    echo "   为避免覆盖/冲突，未执行 docker compose up；请先确认这些容器，或改用 update-docker.sh 维护"
    exit 1
fi

# --no-recreate：只补齐缺失容器，不重建现有容器（避免破坏用户已调整的容器配置）
if cd /root && docker compose -f "$LOCAL_YML" up -d --no-recreate; then
    echo "🎉 已成功启动"
else
    echo "❌ 执行失败"; exit 1
fi
