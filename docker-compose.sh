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

# 优先从远程下载到临时文件，确认有效后再替换本地文件
echo "⬇️ 正在下载 docker-compose.yml..."
if curl --fail --silent --show-error --connect-timeout 15 --retry 3 --retry-delay 1 --retry-connrefused \
        "$REMOTE_URL" -o "$TMP_YML" && [ -s "$TMP_YML" ]; then
    echo "✅ 远程下载成功"
    if [ -f "$LOCAL_YML" ] && ! cmp -s "$TMP_YML" "$LOCAL_YML"; then
        cp -a "$LOCAL_YML" "${LOCAL_YML}.bak-$(date +%Y%m%d%H%M%S)"
        echo "⚠️ 本地文件有差异，已备份后更新 $LOCAL_YML"
    fi
    cp -f "$TMP_YML" "$LOCAL_YML"
elif [ -f "$LOCAL_YML" ] && [ -s "$LOCAL_YML" ]; then
    echo "⚠️ 使用本地文件"
    cp -f "$LOCAL_YML" "$TMP_YML"
else
    echo "❌ 获取 docker-compose.yml 失败"
    exit 1
fi

echo "🚀 启动服务..."
command -v docker &>/dev/null || { echo "❌ 未安装 docker（请先运行 Docker.sh 子脚本）"; exit 1; }
# --no-recreate：只补齐缺失容器，不重建现有容器（避免破坏用户已调整的容器配置）
if docker compose -f "$TMP_YML" config -q && cd /root && docker compose -f "$TMP_YML" up -d --no-recreate; then
    echo "🎉 已成功启动"
else
    echo "❌ 执行失败"; exit 1
fi
