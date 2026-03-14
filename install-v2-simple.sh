#!/bin/bash
# install-v2-simple.sh - 简化版 Guard，基于 Docker Compose Override + 预启动钩子
# 核心原理：容器启动前验证配置，如果损坏自动恢复 last-known-good
#
# 优势：
# - 无需守护进程
# - 无需轮询
# - 1Panel 重启不会丢失（用 docker-compose.override.yml）
# - 秒级响应（容器启动前修复）

set -e

# 默认配置
DATA_DIR="${OPENCLAW_DATA_DIR:-/opt/1panel/apps/openclaw/openclaw/data/conf}"
WORKSPACE_DIR="${OPENCLAW_WORKSPACE_DIR:-/opt/1panel/apps/openclaw/openclaw/data/workspace}"
GOOD_BACKUP="$DATA_DIR/.last-known-good.json"
COMPOSE_DIR="${OPENCLAW_COMPOSE_DIR:-/opt/1panel/apps/openclaw/openclaw}"
OVERRIDE_FILE="$COMPOSE_DIR/docker-compose.override.yml"

echo "=========================================="
echo "  OpenClaw Guard V2 - Docker 预启动钩子"
echo "=========================================="
echo ""

# ============================================
# 1. 前置检查
# ============================================

if [ ! -f "$DATA_DIR/openclaw.json" ]; then
    echo "❌ 错误：未找到 openclaw.json"
    echo "路径: $DATA_DIR/openclaw.json"
    exit 1
fi

if [ ! -d "$COMPOSE_DIR" ]; then
    echo "❌ 错误：Docker Compose 目录不存在"
    echo "路径: $COMPOSE_DIR"
    exit 1
fi

echo "✓ 数据目录: $DATA_DIR"
echo "✓ Compose 目录: $COMPOSE_DIR"
echo ""

# ============================================
# 2. 初始化 last-known-good（首次运行）
# ============================================

echo "[1/4] 初始化备份..."

# 如果还没 last-known-good，立即创建
if [ ! -f "$GOOD_BACKUP" ]; then
    echo "  创建首次 last-known-good..."
    cp "$DATA_DIR/openclaw.json" "$GOOD_BACKUP"
    echo "  ✓ 已创建: $GOOD_BACKUP"
else
    echo "  ✓ last-known-good 已存在"
fi

# 同时复制到 Guard 管理目录（可选）
GUARD_DIR="/opt/openclaw-guard-v2"
mkdir -p "$GUARD_DIR"
cp "$GOOD_BACKUP" "$GUARD_DIR/openclaw.json.good" 2>/dev/null || true

# ============================================
# 3. 创建守卫脚本（挂载到容器内执行）
# ============================================

echo ""
echo "[2/4] 创建预启动守卫脚本..."

cat > "$GUARD_DIR/entrypoint-guard.sh" << 'GUARDEOF'
#!/bin/sh
# entrypoint-guard.sh - 容器启动前执行的守卫脚本
# 挂载到 /usr/local/bin/entrypoint-guard.sh
# Docker Compose entrypoint 调用此脚本

echo "[Guard] 预启动检查..."

CONFIG="/home/node/.openclaw/openclaw.json"
GOOD="/home/node/.openclaw/.last-known-good.json"
CRASH_DIR="/home/node/.openclaw/crash-logs"

# 1. 检查配置文件是否存在
if [ ! -f "$CONFIG" ]; then
    echo "[Guard] ❌ 配置文件不存在！"
    if [ -f "$GOOD" ]; then
        mkdir -p "$CRASH_DIR"
        echo "[Guard] 恢复 last-known-good..."
        cp "$GOOD" "$CONFIG"
        echo "[Guard] ✅ 配置已恢复"
    else
        echo "[Guard] ❌ 无法恢复，无备份"
        exit 1
    fi
fi

# 2. JSON 语法校验（用 node 或 Python，这里用 Python 因为更可靠）
if command -v python3 >/dev/null 2>&1; then
    if ! python3 -c "import json; json.load(open('$CONFIG'))" 2>/dev/null; then
        echo "[Guard] ❌ JSON 语法错误！"
        # 保存崩溃现场
        mkdir -p "$CRASH_DIR"
        CRASH_FILE="$CRASH_DIR/openclaw.json.crash-$(date +%m%d-%H%M%S)"
        cp "$CONFIG" "$CRASH_FILE"
        echo "[Guard] 崩溃现场: $CRASH_FILE"
        
        # 恢复
        if [ -f "$GOOD" ]; then
            echo "[Guard] 恢复 last-known-good..."
            cp "$GOOD" "$CONFIG"
            echo "[Guard] ✅ 配置已恢复，崩溃现场已保存"
        else
            echo "[Guard] ❌ 无法恢复，无备份"
            exit 1
        fi
    fi
fi

# 3. 必需字段检查（简单检查）
if command -v python3 >/dev/null 2>&1; then
    python3 -c "
import json, sys
try:
    with open('$CONFIG') as f:
        d = json.load(f)
    if not d:
        print('[Guard] ❌ 配置为空对象')
        sys.exit(1)
    print('[Guard] ✅ 配置校验通过')
except Exception as e:
    print(f'[Guard] ❌ 配置检查失败: {e}')
    sys.exit(1)
" || exit 1
fi

echo "[Guard] 启动 OpenClaw..."

# 执行原始命令
exec "$@"
GUARDEOF

chmod +x "$GUARD_DIR/entrypoint-guard.sh"
echo "  ✓ 守卫脚本已创建: $GUARD_DIR/entrypoint-guard.sh"

# ============================================
# 4. 创建 Docker Compose Override（核心）
# ============================================

echo ""
echo "[3/4] 创建 Docker Compose Override..."

cat > "$OVERRIDE_FILE" << COMPOSEOF
# OpenClaw Guard V2 - Docker Compose Override
# 此文件会被 Docker Compose 自动合并，优先级高于 docker-compose.yml
# 1Panel 重启时通常不会覆盖此文件（除非完全重建应用）

version: '3'

services:
  openclaw:
    # 关键：覆盖 entrypoint，启动前先运行 Guard 校验
    entrypoint: ["/usr/local/bin/entrypoint-guard.sh"]
    command: ["node", "server.js"]
    
    # 挂载 Guard 守卫脚本到容器内
    volumes:
      - $GUARD_DIR/entrypoint-guard.sh:/usr/local/bin/entrypoint-guard.sh:ro
      # 确保 .last-known-good.json 在容器内可访问
      - $DATA_DIR/.last-known-good.json:/home/node/.openclaw/.last-known-good.json:ro
      # 保留原有挂载（1Panel 设置的其他挂载）
      # 注意：这里只添加新挂载，不覆盖原有挂载
      
    # 环境变量：告诉 Guard 这是受保护的
    environment:
      - GUARD_ENABLED=true
      - GUARD_VERSION=2.0
COMPOSEOF

echo "  ✓ Override 文件已创建: $OVERRIDE_FILE"

# ============================================
# 5. 重启容器应用新配置
# ============================================

echo ""
echo "[4/4] 应用新配置..."

cd "$COMPOSE_DIR"

# 验证配置
docker-compose config -q && echo "  ✓ Docker Compose 配置有效" || {
    echo "  ❌ Docker Compose 配置错误"
    exit 1
}

# 重启容器
echo "  重启 OpenClaw 容器..."
docker-compose up -d --force-recreate

# 检查状态
sleep 3
CONTAINER_STATUS=$(docker-compose ps -q | xargs docker inspect -f '{{.State.Status}}' 2>/dev/null || echo "unknown")
if [ "$CONTAINER_STATUS" = "running" ]; then
    echo "  ✅ 容器运行正常"
else
    echo "  ⚠️ 容器状态: $CONTAINER_STATUS"
    echo "  查看日志: docker-compose logs -f"
fi

# ============================================
# 完成
# ============================================

echo ""
echo "=========================================="
echo "  Guard V2 安装完成！"
echo "=========================================="
echo ""
echo "核心机制:"
echo "  容器每次启动前 → 自动校验配置 → 如果损坏立即恢复"
echo ""
echo "测试方法:"
echo "  1. 手动改坏配置: echo 'bad' > $DATA_DIR/openclaw.json"
echo "  2. 重启容器: docker restart \$(docker ps -q -f name=claw)"
echo "  3. 查看日志: docker logs -f \$(docker ps -q -f name=claw)"
echo "  4. 预期结果: 容器启动 → 检测到损坏 → 自动恢复 → 正常运行"
echo ""
echo "文件位置:"
echo "  Override配置: $OVERRIDE_FILE"
echo "  守卫脚本:   $GUARD_DIR/entrypoint-guard.sh"
echo "  Good备份:   $GOOD_BACKUP"
echo ""
