# darwin-shell

[English](README.md) · 简体中文

**状态：17 个模块已全部交付，198 项契约测试通过。**

从 `darwin-fetch` 的 shell 编排层抽取的可复用 Bash 4+ 函数库。它负责机制——加载、错误、i18n、日志、CLI 解析、文件、JSON、日期、锁、进程、调度、断点、统计与通知——并且刻意不了解数据源、标的、交易日历等业务概念。

## 为什么做这件事

`darwin-fetch` 累积了 35 个 shell 文件、11,681 行代码。三套调度器用不同的参数名实现相似的限流/失败语义；三个模块争抢 EXIT trap；一个库把 `set -e`、`set -u` 注入每个调用方；命令被拼成字符串再用 `eval` 执行。抽取只有在这些问题被解决而非搬运时才值得做。

由此得到一组严格规则：

- 库从不调用 `exit`、不安装 trap、不修改 shell 选项；
- 调用方可以安全地使用 `set -euo pipefail`；
- 公开函数形如 `dsh::<模块>::<动词>`，私有辅助函数前缀 `_dsh_private_<模块>_<名称>`，配置前缀 `DARWIN_SH_*`；
- 消息是英文 msgid，经 `i18n.sh` 渲染，可加载中文表并在运行时切换语言；
- 外部工具在调用时解析，测试时可注入替身。

## 安装

### 从 wheel 或源码检出

```bash
uv build
pip install dist/darwin_shell-0.2.0-py3-none-any.whl
darwin-sh doctor
```

### 在脚本中引导

`darwin-sh init` 只打印一段可 source 的片段，不修改 rc 文件：

```bash
eval "$(darwin-sh init)"
dsh::use i18n core log cli
```

若要把模块复制到 Python 环境之外的稳定目录：

```bash
eval "$(darwin-sh install --dir ~/.local/share/darwin-shell)"
```

`darwin-sh lib [模块]` 输出库目录或单个模块路径；`darwin-sh version` 输出版本；`darwin-sh doctor` 检查 bash、模块文件与语言表；`darwin-worker` 启动 `dsh::worker::*` 对接的常驻 worker 服务端。

直接检出仓库也可使用，无需安装：

```bash
export DARWIN_SH_LIB_DIR="$PWD/src/darwin_shell/share"
source "$DARWIN_SH_LIB_DIR/bootstrap.sh"
dsh::use core log
```

## 快速上手

```bash
#!/usr/bin/env bash
set -euo pipefail
eval "$(darwin-sh init)"

dsh::use i18n core log cli
dsh::log::configure --name demo --stderr-only --level INFO
dsh::core::require_cmd bash
dsh::log::info 'darwin-shell is ready'

dsh::cli::spec demo
dsh::cli::value demo target --into TARGET --required --help 'Target path'
dsh::cli::run demo --target ./data
printf 'target=%s\n' "$TARGET"
```

`dsh::use` 幂等且采用白名单。模块不会因隐式副作用加载，source 过程也不会创建文件、目录、trap 或全局计数器。

## 模块清单

| 模块 | 职责 | 代表性 API |
|---|---|---|
| `bootstrap.sh` | 定位库并加载模块 | `dsh::use` |
| `i18n.sh` | msgid 渲染、语言检测、语言表 | `t`、`set_lang`、`lang` |
| `core.sh` | 退出码、依赖检查、工具解析、dry-run | `fail`、`have_cmd`、`require_cmd`、`tool`、`warn_once`、`dry_run` |
| `env.sh` | dotenv 解析与导出策略 | `parse`、`load`、`get`、`has`、`require` |
| `terminal.sh` | 颜色策略与 ANSI 输出 | `enabled`、`code`、`line`、`info`、`warn`、`error` |
| `log.sh` | 级别、格式化 stderr 与延迟文件 sink | `configure`、`level`、`file`、`debug`、`info`、`warn`、`error` |
| `cli.sh` | 声明式选项 spec 与解析器 | `spec`、`flag`、`value`、`optional_value`、`mutex`、`help`、`run`、`remaining_append` |
| `file.sh` | 大小、计数、原子写、临时目录、陈旧清理 | `size`、`count`、`is_empty`、`atomic_write`、`temp_dir`、`prune_stale` |
| `json.sh` | 基于 jq 的读取、写入与原子更新 | `jq`、`valid`、`exists`、`get`、`get_raw`、`set` |
| `datetime.sh` | 历法校验、格式化、日期运算、月末区间 | `now`、`today`、`valid`、`compare`、`add`、`month_range` |
| `lock.sh` | inode 锁与显式 fd 生命周期 | `acquire`、`release`、`with_lock`、`prune_stale` |
| `process.sh` | 超时、有界并行任务、进程生命周期 | `parallel`、`run_timeout`、`spawn`、`alive`、`stop` |
| `sched.sh` | flat、grouped、nested 三种调度 | `run --mode ...` |
| `checkpoint.sh` | 四态标记与可配置布局 | `configure`、`path`、`state`、`mark`、`read`、`clear` |
| `stats.sh` | 计数器、列表、消息、跨进程汇总、JSON 导出 | `init`、`record`、`result`、`flush`、`merge`、`dump_json` |
| `notify.sh` | 数据驱动排版与可插拔传输 | `configure`、`render`、`send`、`from_result`、`transport::register` |
| `queue.sh` | 文件支持的任务队列（pending/leased/done/failed） | `init`、`push`、`lease`、`reap`、`ack`、`fail`、`count`、`prune` |
| `worker.sh` | 基于文件 spool 的常驻 worker 客户端 | `start`、`alive`、`request`、`stop`、`base` |

完整签名可用 `dsh::<模块>::<动词> --help` 查看。

## 关键契约

### 错误与退出码

`dsh::core::fail <码> <msgid> [参数...]` 写 stderr 并返回给定码，不退出进程。统一退出码表：

| 码 | 常量 | 含义 |
|---|---|---|
| 0 | `DSH_RC_OK` | 成功 |
| 1 | `DSH_RC_FAILURE` | 一般失败 |
| 2 | `DSH_RC_USAGE` | 用法或校验错误 |
| 3 | `DSH_RC_TRANSIENT` | 必需工具不可用 |
| 4 | `DSH_RC_AUTH` | 保留 |
| 5 | `DSH_RC_SKIP` | 跳过的任务 |
| 6 | `DSH_RC_EXISTS` | 目标已存在 |
| 7 | `DSH_RC_LOCK_BUSY` | 锁被其他进程持有 |
| 124 | `DSH_RC_TIMEOUT` | 超时 |
| 130 | `DSH_RC_INTERRUPT` | 中断 |

### 依赖注入

逻辑工具名经 `dsh::core::tool` 解析，可用 `DARWIN_SH_TOOL_JQ`、`DARWIN_SH_TOOL_FLOCK`、`DARWIN_SH_TOOL_TIMEOUT` 等覆盖。工具缺失是显式失败，不是静默降级。

时间与环境同样可注入：`DARWIN_SH_NOW` 冻结时钟，`DARWIN_SH_TZ` 只作用于单个子进程，`DARWIN_SH_TMPDIR` 选择临时根目录，`DARWIN_SH_LANG` 选择语言。

### 状态归属

模块状态保存在私有关联数组中。`stats::init` 与 `checkpoint::configure` 必须显式调用；source 时不初始化任何状态。结果通过 `--into VAR` nameref 交回调用方，不依赖全局计数器或 stdout 副作用。

### Worker 响应协议

handler 返回 `<code>` 或 `<code>\t<line>`。服务端把第一列当退出码，按 `--fail-codes` 判断是否计入失败（逗号列表或范围，如 `1,2,3-4,7`）；SKIP/EXISTS 这类业务码不在列表里，不会误触连续失败熔断。省略 `--fail-codes` 时仍识别旧版 `FAIL\t<code>` 前缀，兼容未迁移调用方。客户端原样透传服务端响应。

### 刻意排除的边界

- 业务 rc→状态映射、`retry_count`、交易日历；
- 超出 `sched.sh` 通用模式的业务编排；
- 硬编码 webhook 客户端——调用方在 `notify.sh` 注册传输通道；
- 兼容原 `darwin-fetch` 函数名的 shim；
- 库文件内的 `set -euo pipefail`、trap 与 `exit`。

## 示例

见 [examples/README.md](examples/README.md)：七个独立可运行脚本，含预期输出、前置条件与故障排查。覆盖引导、dotenv + CLI、文件 + JSON、日期 + 锁、调度、断点 + 统计，以及不访问网络的 webhook 形状通知传输。

## 测试与验证

```bash
uv run pytest -q          # 177 项契约测试
uv run darwin-sh doctor
for f in examples/*.sh; do bash "$f" || exit 1; done
uv build
```

测试快速且相互独立。主机缺少 jq 或 flock 时，shell 存根验证的是库的调用契约（argv、退出码、数据流），而非外部二进制本身。BSD `date` 分支与真实企业微信 webhook 建议在对应平台的 CI 中补测。

所有随包文本文件均为 UTF-8 + LF；`.gitattributes` 与 `.editorconfig` 强制该约定，测试套件检查 CRLF 回归。

## 文档

- [设计](docs/design.cn.md)——边界、API 决策、打包与迁移。
- [shell 代码梳理](docs/shell-code-walkthrough.cn.md)——原代码证据与绝不能复制的十二个问题。
- [示例](examples/README.cn.md)——可运行的使用指南。

设计与代码梳理文档的首行都给出英文对照链接。

## 许可

MIT。
