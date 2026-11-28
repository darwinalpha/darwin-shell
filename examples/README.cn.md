# darwin-shell 示例

[English](README.md) · 简体中文

七个彼此独立、可直接运行的 bash 脚本。每个脚本只演示库的一个关注点，可单独执行。它们不会调用真实 webhook、不会在库内安装 trap，也不会在系统临时目录之外留下文件。

## 前置条件

| 要求 | 用途 | 说明 |
|---|---|---|
| Bash 4.0+ | nameref、关联数组、`wait -n` | `darwin-sh doctor` 会校验主版本号 |
| Python 包或仓库检出 | 定位 shell 模块 | 脚本会回退到 `../src/darwin_shell/share` |
| `timeout` | 仅 `05-scheduling.sh` 使用 | 主机缺失时该小节自动跳过 |
| `jq` 与 `flock` | 可选 | 缺失时示例注入确定性存根 |

脚本使用 `set -euo pipefail`。这是**调用方**的选择：库本身从不设置 shell 选项、从不安装 trap，也从不调用 `exit`。

## 运行方式

在任意目录执行即可，每个脚本都会解析自己的路径：

```bash
bash examples/01-quickstart.sh
bash examples/02-env-and-cli.sh
bash examples/03-files-and-json.sh
bash examples/04-datetime-and-lock.sh
bash examples/05-scheduling.sh
bash examples/06-checkpoint-and-stats.sh
bash examples/07-notify-wecom.sh
```

一次性运行全部脚本，遇到第一个失败即停止：

```bash
for f in examples/*.sh; do bash "$f" || exit 1; done
```

退出码为 0 表示脚本内所有断言通过。非 0 退出码是显式的（`exit 10`、`exit 11`…），可从脚本源码定位失败检查点。

若库安装在其他位置，可显式指定：

```bash
export DARWIN_SH_LIB_DIR="$(darwin-sh lib)"
bash examples/01-quickstart.sh
```

所有临时目录创建在 `${DARWIN_SH_TMPDIR:-/tmp}` 下，并由**调用方**的 `EXIT` trap 清理。若 `/tmp` 不可写，请设置 `DARWIN_SH_TMPDIR`。

## 脚本索引

| 脚本 | 关注点 | 涉及的公开 API |
|---|---|---|
| `01-quickstart.sh` | 引导、依赖检查、i18n、日志 | `dsh::use`、`core::have_cmd`、`core::require_cmd`、`core::tool`、`core::fail`、`core::warn_once`、`core::dry_run`、`i18n::set_lang`、`i18n::t`、`terminal::enabled`、`log::configure`、`log::info` |
| `02-env-and-cli.sh` | dotenv 解析与声明式 CLI 解析 | `env::parse`、`env::load`、`env::get`、`env::has`、`env::require`、`cli::spec`、`cli::flag`、`cli::value`、`cli::mutex`、`cli::help`、`cli::run`、`cli::remaining_append` |
| `03-files-and-json.sh` | 文件原语与原子 JSON 更新 | `file::size`、`file::count`、`file::is_empty`、`file::atomic_write`、`file::temp_dir`、`file::prune_stale`、`json::exists`、`json::valid`、`json::get`、`json::get_raw`、`json::set` |
| `04-datetime-and-lock.sh` | 历法校验与 inode 锁 | `datetime::now`、`datetime::stamp`、`datetime::today`、`datetime::to_compact`、`datetime::to_standard`、`datetime::normalize`、`datetime::valid`、`datetime::compare`、`datetime::add`、`datetime::month_range`、`lock::acquire`、`lock::release`、`lock::with_lock`、`lock::prune_stale` |
| `05-scheduling.sh` | 有界并发与结构化调度 | `process::parallel`、`process::run_timeout`、`process::spawn`、`process::alive`、`process::stop`，以及三种模式的 `sched::run` |
| `06-checkpoint-and-stats.sh` | 四态断点与统计 | `checkpoint::configure`、`checkpoint::path`、`checkpoint::mark`、`checkpoint::state`、`checkpoint::read`、`checkpoint::clear`、`stats::init`、`stats::record`、`stats::add`、`stats::list`、`stats::message`、`stats::get`、`stats::result`、`stats::flush`、`stats::merge`、`stats::dump_json` |
| `07-notify-wecom.sh` | 可插拔传输通道与长度策略 | `notify::transport::register`、`notify::configure`、`notify::render`、`notify::send`、`notify::from_result`、`stats::result` |

## 01-quickstart.sh

演示 source 过程无副作用、所有诊断都显式。关键输出：

```text
bash option flags: ehuB (unchanged by sourcing)
traps installed by library: 0
jq unavailable; code=3 (no silent fallback)
dsh: error: example: expected failure with argument
fail returned code 2 and the script continues
```

要点：

- `dsh::core::tool jq` 在工具缺失时返回 3，库内没有隐藏的静默降级。
- `dsh::core::fail` 写 stderr 并返回给定码，绝不退出进程。
- `dsh::core::warn_once` 对相同 key 的第二次警告不输出。
- `dsh::i18n::set_lang zh` 在运行时切换帮助与诊断语言；`auto` 恢复区域检测。

## 02-env-and-cli.sh

写入一个小型 `.env`，包含 `export` 前缀、单双引号、行内注释、空值和重复 key。随后展示 `parse` 保留第一个重复值、`load` 不覆盖已存在的变量。

CLI 部分用声明式 spec 替代手写 `while/case`：

```bash
dsh::cli::spec demo
dsh::cli::value demo date --short d --into OPT_DATE --required \
  --check check_positive_int --help 'Numeric date, e.g. 20261128'
dsh::cli::mutex demo date month
dsh::cli::run demo --date 20261128 --limit 3 --verbose -- passthrough-a --raw
```

`--` 结束选项解析，其后的内容进入 `DSH_CLI_REMAINING`，再由 `cli::remaining_append` 复制到调用方数组。同时传入 `--date` 与 `--month` 会通过互斥声明返回码 2。

## 03-files-and-json.sh

展示 stdin 原子写与文件大小的 `stat` 回退。陈旧文件示例使用 `--dry-run`，因此旧文件仍在。

许多主机没有 jq，脚本通过 `DARWIN_SH_TOOL_JQ` 注入 shell 函数存根。存根记录每次 argv 并返回确定性 JSON，同时验证两条契约：

- `json::get` 不注入 `// empty`，合法的 `false` 会被保留；
- `json::set` 用 `--arg K=V` 传值，绝不把值拼进 filter，且只在 jq 成功后替换目标文件。

## 04-datetime-and-lock.sh

`DARWIN_SH_NOW` 冻结时钟，使 `now`、`stamp`、`today` 可复现。随后脚本拒绝 `2026-02-30`（真实历法校验，不是正则），并输出与 GNU/BSD 无关的日期加减结果。

锁部分注入记录 argv 的 `flock` 存根。这里展示的关键语义：

- 锁挂在打开的文件 inode 上，不是路径；
- `release` 关闭 fd，绝不删除锁文件；
- `with_lock` 把 acquire 与 release 包在一个命令两侧；
- `prune_stale --dry-run` 只打印候选。

## 05-scheduling.sh

在临时目录创建四个任务文件，依次运行：

1. `process::parallel`，带 `--max-parallel 2`、`--skip-codes 5`、`--max-failures 3`；
2. `sched::run --mode flat`，委托 `process::parallel`；
3. `sched::run --mode grouped`，带起止钩子；
4. `sched::run --mode nested`，带 `--limit-outer`、`--limit-middle`、`--limit-inner`。

`process::parallel` 与 `sched::run` 在任一任务失败时返回 1。示例用 `if ! ...; then` 捕获该状态，从而在 `set -e` 下仍掌握控制权。统计通过 `--into` 回传关联数组：

```text
total=4 ok=2 skip=1 fail=1
```

最后一节启动后台命令，用 `alive` 探测，再用 `stop` 终止（TERM → 等待 → KILL）。库不安装任何 trap。

## 06-checkpoint-and-stats.sh

把同一个单元依次标记为 `done`、`fail`、`empty`，最后清除。每种状态都有独立的物理文件前缀，因此 `state` 无需读取 JSON 即可判断状态。

库刻意不实现 `retry_count`。示例在标记 `fail` 时通过 `--json` 写入它；读改写语义归调用方。

统计部分演示：

- 计数器与列表接受任意文本，包括内嵌换行；
- `result --into` 返回扁平的 `counter.*`、`list.*`、`msg.*` 数组；
- `flush` 写入以 `BASHPID` 命名的 NUL 分隔记录；
- `merge` 汇总回本地状态，并只删除已合并的文件；
- `dump_json` 用 jq 正确转义字符串，此处注入存根。

## 07-notify-wecom.sh

注册一个传输函数，从 stdin 读取完整消息，把 webhook 形状的 JSON payload 写入文件。全过程不发起网络请求。

传输通道声明 `--limit 120`。十二条错误行超过上限，因此 `send` 保留头尾并插入省略标记。这一行：

```text
transport=wecom event=done payload_bytes=164
```

由传输函数输出，不是库输出。库在 `send` 过程中不写 stdout。

JSON 转义优先使用 `jq -n --arg content "$message"`。纯 bash 回退让示例在没有 jq 的主机上仍可运行；生产适配器应无条件使用 jq，因为回退只处理引号、反斜杠和三个常见控制字符。

最后一节用 `notify::from_result` 转换 `stats::result` 数组，并在运行时切换为中文渲染。

## 故障排查

| 现象 | 原因 | 处理 |
|---|---|---|
| `bootstrap.sh: No such file` | `DARWIN_SH_LIB_DIR` 指向别处 | 取消设置，或设为 `darwin-sh lib` 的输出 |
| `timeout: failed to run command` | 系统 `timeout` 过旧 | 更新 coreutils；`run_timeout` 已不再传尾部 `--` |
| `flock unavailable` | 主机没有 `flock` | 属预期；`04` 会注入存根 |
| Git 报 CRLF 警告 | 平台自动换行转换 | `.gitattributes` 与 `.editorconfig` 强制 LF |
| 消息被意外截断 | 传输通道 `--limit` 或 `configure --max-chars` | 任一项设为 `0` 即不限制 |
