# DSH 主机侧优化：现状与待办（2026-12-15）

## 已具备（核验，不用改）

- `dsh-api-gateway`：`websocketCompression` 默认 `deflate`（≥1024 字符的帧压缩）、
  `websocketHeartbeatIntervalMs` 默认 2s、上行 `streamInboxBytes` 25 万字节背压；
- `dsh-host-webserver`：HTTP gzip（`compression: gzip`），可配级别/阈值；
- 会话 projection cache 已存在（`~/.dsh/storages/session_projcache`）。

## 本轮已做

- `tools/pocket/host_session_audit.py`：会话日志体检（压缩大小、事件数、年龄分桶），
  可选把超过 N 天的会话移到备份（默认 dry-run，`--apply` 才移动）；
- cron 每天 05:13 写 `/root/logs/pocket/session-audit.log`；
- 实测：359 个会话、压缩 351.9MB；最大会话压缩 12.7MB / 19,162 事件 / 解压 44.6MB。

## 仍需改 DSH 核心（不能靠插件）

1. `session/follow` 增加 `afterSeq` 断点续传（客户端带最后 seq，主机只补增量）；
2. 首屏快照消息投影 + 限额 + 最新优先分块；
3. 同会话快照缓存 / single-flight / 多客户端 fanout；
4. 冷会话尾读、事件 seq 索引；
5. assistant token 合批（主机当前仍按小帧下发）。

## 需要手机端配合

- 推送唤醒（FCM/UnifiedPush/自建）与通知里的审批按钮：App 目前没有独立于进程的
  推送接收端；做之前需要先选推送通道，并在 Android 原生加接收器。

## 注意

改 DSH 核心要重启正在服务手机和本会话的 `dsh` 进程，且 `npm` 升级会覆盖补丁；
需要把补丁做成可重放的 patch/脚本并先在副本上回归。

## 决策（2026-12-15）

- **不改 DSH 内核**：`afterSeq`、快照投影/缓存、token 合批、冷会话尾读全部放弃；
- **不做推送通道**：FCM / UnifiedPush / 自建推送都不引入，App 被杀后收不到通知这一
  限制接受；
- 保留：客户端缓存优先/离线队列（1.7.28）、DSH 原生 deflate+心跳+背压、
  会话审计脚本与每日体检日志。
