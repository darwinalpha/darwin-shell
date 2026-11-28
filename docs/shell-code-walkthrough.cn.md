# darwin-fetch shell 代码梳理

[English](https://github.com/darwinalpha/darwin-shell/blob/main/docs/shell-code-walkthrough.md) · 简体中文

范围：`darwin-fetch/scripts/*.sh`、`scripts/lib/*.sh`、`scripts/utils/*.sh`，共 35 个 shell 文件、11,681 行。本文记录"现状是什么、哪些真正可复用、哪些只是单项目偶然"，是 `design.md` 的事实依据。

## 1. 文件清单

| 层 | 文件 | 行数 | 职责 |
|---|---|---:|---|
| 引导 | `lib/bootstrap.sh` | 57 | source 15 个库，定义 `bootstrap_init`（cd + 挂载检查 + venv） |
| 基础环境 | `lib/common.sh` | 102 | 路径（`PROJECT_DIR`/`DATA_DIR`/`LIB_DIR`）、颜色、`.env` 加载、`fatal`/`print_*` |
| 日志 | `lib/log.sh` | 107 | 5 级，文件 + stderr，按入口/pid 分文件 |
| JSON | `lib/json.sh` | 115 | `jq` 封装：get/get_raw/get_num/write/valid/exists |
| 类型 | `lib/types.sh` | 225 | 解析 `cmd --list_types` 为 `source:category:type:k=v,...` 并过滤 |
| 日期 | `lib/dates.sh` | 362 | 格式转换、GNU/BSD `date`、带缓存的交易日查询（Python CLI） |
| CLI | `lib/cli.sh` | 257 | 通用参数、日期/月份互斥、未知参数透传 |
| 工具 | `lib/utils.sh` | 218 | 文件操作、`.env` 读取、venv 激活、**flock 锁**、cleanup trap |
| 断点 | `lib/done.sh` | 109 | 断点路径构造、完成/失败/跳过标记 |
| Wrapper | `lib/wrapper.sh` | 112 | 重建命令、原子写 manifest、最小 fail/done manifest |
| Runner | `lib/runner.sh` | 124 | 单任务：退避重试、超时/代理、退出码分类 |
| Batch | `lib/batch.sh` | 488 | 分组并行 + 三层循环（`outer × middle × inner`）及限流 |
| Worker | `lib/worker.sh` | 389 | 扁平任务表 + 有界并发 + 通过文件收集 rc |
| Stats | `lib/stats.sh` | 451 | 计数/消息、跨进程汇总、JSON 持久化、cleanup trap |
| Notify | `lib/notify.sh` | 473 | 通知协议、中文排版、企业微信 webhook 传输 |
| Proxy | `lib/proxy.sh` | 147 | gost 后台服务 + 环境变量 + trap 协调 |
| Timeout | `lib/timeout.sh` | 59 | `timeout --kill-after` 封装、退出码描述 |
| Mount | `lib/mount.sh` | 50 | 数据卷标记检查、容器检测 |
| fetch 域 | `lib/fetch_common.sh`、`lib/fetch_command.sh`、`loop.sh` | 809 + 206 + 155 | 类型匹配、item 提供者、断点差集、任务组装 |
| clean 域 | `lib/clean_common.sh` | 734 | pattern DSL、`--all/--newer/--change` 差集、hash 比对 |
| select 域 | `lib/select_common.sh` | 715 | 两阶段差集扫描、依赖 mtime、worker handler |
| 入口脚本 | `fetch_batch.sh`、`clean_batch.sh`、`select_batch.sh`、`migrate.sh` | 314 + 246 + 94 + 179 | 组合库、分阶段解析参数、调用调度器 |
| Wrapper | `fetch_wrapper.sh`、`clean_wrapper.sh`、`select_wrapper.sh` | 229 + 192 + 192 | 幂等、临时 manifest、原子提交、rc→标记 |
| 运维工具 | `check_fetch.sh`、`slice_hist.sh`、`merge_symbol.sh`、`fix_done_path.sh`、`match_fetch.sh`、`add_cmd.sh`、`parquet2csv.sh` | 3,811 | 一次性运维工具，复用价值有限 |

## 2. 执行模型

```
batch 入口
  ├─ bootstrap_init            cd / 挂载 / venv
  ├─ stats_init + register_cleanup   （trap EXIT INT TERM）
  ├─ 分阶段 CLI 解析           通用 → 域专属 → 剩余透传
  ├─ 发现                       types / find done / 扫描 parquet
  └─ 调度器
       ├─ fetch:  batch_parallel（source 分组）→ batch_run（三层）→ run_task → wrapper → Python
       └─ clean/select: worker_init → 任务文件 → worker_run → handler → wrapper → Python
  EXIT trap：停子进程 → 汇总跨进程统计 → 持久化 JSON → hooks → 通知
```

退出码协议（已是事实标准，值得保留）：

| rc | 含义 | 重试 | 计入失败 |
|---:|---|---|---|
| 0 | 成功 / 空结果 | 否 | 否 |
| 1 | 业务失败 | 否 | 是 |
| 2 | 配置错误 | 否 | 是 |
| 3 | 临时错误（限流/网络） | 是（退避） | 是 |
| 4 | 认证失败 | 否 | 是 |
| 5 | 跳过（数据源不支持） | 否 | 否 |
| 6 | 输出已存在 | 否 | 否 |
| 7 | 同参数实例正在运行 | 否 | 否 |
| 124 | 超时 | 否 | 是 |
| 130 | 中断 | 否 | 否 |

## 3. 真正可复用的机制

这些不是样板代码，每一处都编码了一个非平凡的正确性属性。

1. **按资源而非参数加锁**（`fetch_wrapper.sh:120-126`、`utils.sh:110-140`）。锁键是目标 manifest 的哈希；动态 fd（`exec {fd}>...`）避免同进程二次加锁静默释放旧锁。锁文件绝不能删——语义挂在 inode 上，删路径会造成两个持有者。注释解释了原因，应保留。
2. **原子 JSON 提交**（`wrapper.sh:52-64`、`fetch_command.sh:195-199`）：写临时 → `jq` → `mv`，读者不会看到半截 JSON。
3. **带缓存的 CLI 调用**（`dates.sh:93-133`）：参数哈希 → 缓存文件；输出与 stderr 分别写临时文件，只有成功且非空才原子 `mv`。可泛化到任意确定性昂贵命令。
4. **跨进程统计**（`stats.sh:18-25, 162-231`）：子 shell 的改动回不到父 shell，所以每个子 shell 在 EXIT 时把计数序列化到 `${BASHPID}.stats`，父 shell 汇总。这是 Bash 聚合的正确解法。
5. **通知协议**（`notify.sh:1-21`）：`notify_send <event> [key=value | list:key=value | msg:level=text]` 把生产者与排版、传输解耦；中文标签与显示上限只存在于排版层。
6. **Pattern DSL**（`clean_common.sh:8-15, 368-460`）：`fixed` / `re:` / `glob:` / `exact:` 编译成 `find -regex`，过滤下推到 `find` 而非后处理。形态上领域无关。
7. **有界并发 + 串行快路径**（`worker.sh:328-353`）：`max_parallel=1` 完全跳过 `jobs`/`wait -n`；rc 文件避免 ARG_MAX 与子 shell 状态丢失。
8. **分阶段解析 + 透传**（`cli.sh`、`fetch_batch.sh:229-267`）：先消费通用参数，再消费域参数，未知参数原样转发给 Python 命令。

## 4. 不能照搬的问题

| # | 问题 | 证据 | 后果 |
|---:|---|---|---|
| 1 | 库修改调用方 shell 的 `set -e` / `set -u` | `common.sh:5-6` | source 即改变控制流；`set -u` 在旧 Bash 下让空数组的 `"${arr[@]}"` 报错 |
| 2 | trap 互相覆盖 | `utils.sh:217`、`stats.sh:435`、`proxy.sh:85-93` | 三处都写 `trap cleanup EXIT INT TERM`，后写覆盖先写；`proxy.sh` 专门判断 `_STATS_NOTIFY_FUNC` 来避免丢统计，这是缺少 trap 管理器的症状 |
| 3 | 三套重叠调度器 | `batch.sh`、`worker.sh`、`runner.sh` | `batch_parallel`、`batch_run`、`worker_run` 把限流/失败/concurrency 实现了三遍，参数名还不一致（`--max_failures` vs `--max-failures`、`--limit_inner` vs 无） |
| 4 | 字符串命令 + `eval` | `runner.sh:61-77`、`timeout.sh:24,40`、`proxy.sh:135-146` | 词分割与注入风险；含空格/引号的参数会出错或执行意外代码 |
| 5 | source guard 不一致 | `common.sh:14` vs `worker.sh:56-60` vs `notify.sh:26-28` | 有的只设标志，有的检查后返回；重复加载行为不同 |
| 6 | 全局命名空间膨胀 | `ENTRY_BASE`、`CURRENT_SOURCE`、`_BATCH_*`、`STATS*`、`FETCH_*`、`SELECT_*`、`MAX_PARALLEL` | 同进程加载两个域库会冲突；`MAX_PARALLEL` 默认值由最后加载的域决定 |
| 7 | 手写 `.env` 解析 | `common.sh:57-81` | `xargs` + `sed` 会破坏含空格、`#`、引号的值；对不可信 key 做间接展开 |
| 8 | "通用库"里塞业务概念 | `dates.sh` 交易日历、`loop.sh` CSV 标的、`types.sh` 类型目录、`mount.sh` 数据卷 | 别的产品想用 `dates.sh`，必须连带拖进 `trade_dates.py` 和 SSE/HKEX/NYSE |
| 9 | 相对路径 `DONE_DIR="data/done"` | `done.sh:44` | 正确性依赖别处先 `cd "$PROJECT_DIR"`（`bootstrap_init`） |
| 10 | shell 无测试 | 仓库 `tests/` 只覆盖 Python | 1.1 万行 shell 重构没有回归网 |
| 11 | 忙轮询 | `batch.sh:190-206` 的 `sleep 0.2` 循环 | 持续唤醒；`worker.sh` 已用 `wait -n`，这里没跟上 |
| 12 | 硬编码 Linux 路径 | `/tmp/darwin_*`、`find /tmp`、`flock`、`timeout` | Git Bash 下退化成"无锁 / 无超时"——安全保证被静默削弱 |

## 5. 边界建议

**不进**通用库（这些是 `darwin-fetch` 的业务资产）：

- `types.sh` / `loop.sh` / `fetch_command.sh` — 类型目录与标的提供者
- 交易日历（`trade_dates.py`、SSE/HKEX/NYSE、cutoff 小时）
- `fetch_common.sh` / `clean_common.sh` / `select_common.sh` — 阶段编排
- 代理实现（gost）与挂载策略（数据卷标记）
- `--cat`、`--raw_type`、`--clean_type`、`date_key`、`item_arg` 词汇

**泛化后进库**：

- 环境/路径/颜色、日志、JSON 助手、CLI 解析原语、日期**格式**助手（不含日历）
- 文件系统 + 原子写、source guard、缓存调用、锁
- 进程执行（超时、重试、cleanup/trap 注册表）
- 一套统一调度器
- 断点/标记存储（目录布局参数化）
- 统计采集 + 通知协议（传输方式注入）
- 旧函数名的兼容层

详细 API、打包与迁移方案见 `design.md`。
