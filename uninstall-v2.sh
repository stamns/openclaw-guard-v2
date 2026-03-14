#!/bin/bash
# uninstall-v2.sh - 卸载 Guard V2

set -e

echo "=========================================="
echo "  OpenClaw Guard V2 - 卸载"
echo "=========================================="
echo ""

DATA_DIR="${OPENCLAW_DATA_DIR:-/opt/1panel/apps/openclaw/openclaw/data/conf}"
COMPOSE_DIR="${OPENCLAW_COMPOSE_DIR:-/opt/1panel/apps/openclaw/openclaw}"
OVERRIDE_FILE="$COMPOSE_DIR/docker-compose.override.yml"
GUARD_DIR="/opt/openclaw-guard-v2"

# 1. 停止 OpenClaw
echo "停止 OpenClaw 容器..."
cd "$COMPOSE_DIR" && docker-compose down 2>/dev/null || true
echo "  ✓ 已停止"

# 2. 删除 override 文件
if [ -f "$OVERRIDE_FILE" ]; then
    echo "删除 Docker Compose Override..."
    rm -f "$OVERRIDE_FILE"
    echo "  ✓ 已删除: $OVERRIDE_FILE"
fi

# 3. 保留 Good 备份（询问是否删除）
GOOD_BACKUP="$DATA_DIR/.last-known-good.json"
if [ -f "$GOOD_BACKUP" ]; then
    echo ""
    read -p "是否删除 last-known-good 备份? [y/N] " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        rm -f "$GOOD_BACKUP"
        echo "  ✓ 已删除"
    else
        echo "  保留备份: $GOOD_BACKUP"
    fi
fi

# 4. 重启 OpenClaw（恢复原版）
echo ""
echo "重启 OpenClaw（无 Guard 覆盖）..."
cd "$COMPOSE_DIR" && docker-compose up -d
echo "  ✅ OpenClaw 已恢复"

# 5. 可选删除 Guard 目录
echo ""
echo "Guard 文件位置:"
echo "  主目录: $GUARD_DIR"
read -p "是否删除 Guard 安装目录? [y/N] " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
    rm -rf "$GUARD_DIR"
    echo "  ✓ 已删除"
fi

echo ""
echo "=========================================="
echo "  卸载完成"
echo "=========================================="
