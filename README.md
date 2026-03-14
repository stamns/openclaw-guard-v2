# OpenClaw Guard V2

 Docker Compose Override + 预启动钩子方案 - 简单可靠、秒级恢复

## 为什么需要 V2

Guard V1 的问题：
- 守护进程监控有延迟
- Docker 事件监听器不可靠
- 1Panel 重启可能丢失配置

Guard V2 的核心改进：
- **容器启动前**自动校验配置
- **无守护进程**、**无轮询**、**纯 Docker 机制**
- 1Panel 重启不会丢失（用 `docker-compose.override.yml`）
- 秒级响应，在 OpenClaw 读取配置之前修复

## 原理

```
OpenClaw 容器启动
    ↓
Docker Compose 执行定义的 entrypoint
    ↓
Guard 脚本在校验配置
    ↓
配置合法 → 启动 OpenClaw
配置损坏 → 恢复 last-known-good → 启动 OpenClaw
```

关键：**OpenClaw 读取配置前，Guard 已经完成了校验和修复**

## 快速安装

```bash
cd /opt
git clone https://gitee.com/stamns/openclaw-guard.git openclaw-guard-v2
cd openclaw-guard-v2
bash install-v2-simple.sh
```

## 安装验证

```bash
# 1. 检查 override 文件存在
cat /opt/1panel/apps/openclaw/openclaw/docker-compose.override.yml

# 2. 查看容器日志（应该看到 Guard 预启动检查）
docker logs -f $(docker ps -q -f name=claw) --tail 20

# 3. 测试：故意改坏配置
echo '{"broken": "config"}' > /opt/1panel/apps/openclaw/openclaw/data/conf/openclaw.json

# 4. 重启容器
docker restart $(docker ps -q -f name=claw)

# 5. 查看日志（应该看到 Guard 修复）
docker logs -f $(docker ps -q -f name=claw) --tail 30

# 预期输出：
# [Guard] ❌ JSON 语法错误！
# [Guard] 恢复 last-known-good...
# [Guard] ✅ 配置已恢复
# [Guard] 启动 OpenClaw...
# [OpenClaw 正常启动日志...]
```

## 工作原理

### Docker Compose Override 机制

Docker Compose 会自动读取 `docker-compose.override.yml` 并合并到主配置。1Panel 通常不会删除此文件。

生成的 `override.yml`：
```yaml
services:
  openclaw:
    entrypoint: ["/usr/local/bin/entrypoint-guard.sh"]
    command: ["node", "server.js"]
    volumes:
      # 挂载 Guard 守卫脚本
      - /opt/openclaw-guard-v2/entrypoint-guard.sh:/usr/local/bin/entrypoint-guard.sh:ro
      # 确保 last-known-good 可访问
      - /opt/1panel/.../.last-known-good.json:/home/node/.openclaw/.last-known-good.json:ro
```

### 守卫脚本做什么

1. 检查 `openclaw.json` 是否存在
2. **Python JSON 语法校验**（最可靠）
3. 检查配置是否为空
4. 如果损坏，从 `.last-known-good.json` 恢复
5. 保存崩溃现场到 `crash-logs/`

## 文件结构

```
openclaw-guard-v2/
├── install-v2-simple.sh      # 一键安装
├── uninstall-v2.sh           # 卸载
└── README.md                 # 本文件

安装后生成的文件：
/opt/openclaw-guard-v2/
├── entrypoint-guard.sh       # 守卫脚本（挂载到容器内）
└── openclaw.json.good        # 额外备份

容器内数据：
/home/node/.openclaw/
├── openclaw.json             # 主配置（被保护）
├── .last-known-good.json     # 备份（只读挂载）
└── crash-logs/               # 崩溃现场

1Panel 配置：
/opt/1panel/apps/openclaw/openclaw/
├── docker-compose.yml        # 1Panel 原始配置
└── docker-compose.override.yml # Guard 覆盖配置
```

## 1Panel 兼容性

| 操作 | 行为 |
|------|------|
| OpenClaw 升级 | Override 保留，Guard 继续生效 |
| 1Panel 重启服务 | Override 保留，Guard 继续生效 |
| 1Panel 重建应用 | 可能丢失 Override，需重新 `bash install-v2-simple.sh` |
| 修改配置参数 | Override 保留，Guard 继续生效 |

**如果 1Panel 重建后 Guard 失效**，只需再运行一次：
```bash
bash /opt/openclaw-guard-v2/install-v2-simple.sh
```

## 卸载

```bash
bash /opt/openclaw-guard-v2/uninstall-v2.sh
```

保留备份数据，如需完全清理会提示确认。

## 对比 V1

| 维度 | Guard V1 | Guard V2 |
|------|----------|----------|
| 守护进程 | 3 个（监控、定时、Docker事件） | 0 |
| 系统复杂度 | 高 | 低 |
| 1Panel 重启 | 可能丢失 | 保留（除非重建） |
| 响应速度 | 秒级（取决于守护进程） | 启动前毫秒级 |
| 可靠性 | 有时依赖条件（Docker事件丢失） | 100%（钩子必然执行） |
| 维护成本 | 高 | 低 |

## 故障排查

### 容器起不来

```bash
# 查看容器日志
docker logs $(docker ps -a -q -f name=claw) --tail 50

# 检查 override 配置
cat /opt/1panel/apps/openclaw/openclaw/docker-compose.override.yml

# 手动测试守卫脚本
docker exec $(docker ps -q -f name=claw) /usr/local/bin/entrypoint-guard.sh echo test
```

### Override 被 1Panel 删除

如果 1Panel 完全重建应用（不是重启），Override 可能丢失。重新安装：

```bash
bash /opt/openclaw-guard-v2/install-v2-simple.sh
```

### 备份丢失

如果 `.last-known-good.json` 丢失，脚本会尝试：
1. 从 Guard 目录 `/opt/openclaw-guard-v2/openclaw.json.good` 恢复
2. 如果都没有，容器无法启动（防止用损坏的配置启动）

**建议**：定期备份 `/opt/openclaw-guard-v2/` 目录

## 许可证

MIT
