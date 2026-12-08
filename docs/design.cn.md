# darwin-shell 设计（v0.1 草案）

[English](https://github.com/darwinalpha/darwin-shell/blob/main/docs/design.md) · 简体中文

状态：**实现中。** `bootstrap.sh`、`i18n.sh`、`core.sh`、`env.sh`、`terminal.sh`、`log.sh` 与 `cli.sh` 已交付；其余模块逐个讨论、确认后编写。

## 1. 先给结论

抽取通用 shell 函数库是合理的，但必须受三条硬约束：

1. **抽机制，不抽业务。** 库负责"怎么"记日志、加锁、重试、调度、断点、通知；它不知道什么是股票、数据源、清洗类型或交易日。
2. **三套调度器合成一套。** 保留 `batch_parallel` + `batch_run` + `worker_run` 等于保留我们想消除的不一致。一个调度器、三种模式、一套参数词汇、一张退出码表。
3. **不隐式改变调用方 shell。** 库文件里不写全局 `set -euo pipefail`、不裸写 `trap`、不用无前缀全局变量。显式错误处理 + trap 注册表 + `dsh::` 命名空间。

分发：**PyPI 主渠道**（`pip install darwin-shell`，CLI 为 `darwin-sh`），因为同族库（`darwin-cli`、`darwin-config`、`darwin-logger`、`darwin-cleaner`、`darwin-merger`）都已走这条流水线。仓库布局同时兼容 `basher install darwinalpha/darwin-shell`，作为零 Python 的备选。不新造包管理器。

## 2. 调研带来的取舍

| 来源 | 采纳 | 不采纳 |
|---|---|---|
| [codeforester/base](https://github.com/codeforester/base) STANDARDS | 模块专属 source guard（`_dsh_<module>_sourced=1; readonly ...`）；私有名 `_` 前缀；全大写只给导出变量/常量；**每个库单文件边界**，不拆 source 片段链；显式错误处理代替 `set -e` | "业务逻辑全放 Python"的切分——我们的编排确实需要 shell |
| [pnguyen215/shell](https://github.com/pnguyen215/shell) 约定 | `shell::domain::verb` 命名空间；公共函数带帮助与 `-n` dry-run；生成 API 参考；install/upgrade/uninstall 三件套；`doctor` 查依赖 | 运行时自动安装缺失系统依赖；330 个函数的大杂烩 |
| [basher](https://github.com/basherpm/basher) | 仓库即包；`include user/repo path` 加载；`package.sh` 元数据；`bin/` 自动进 PATH；`link` 本地开发 | 作为唯一安装路径——它不在我们现有工具链里 |
| [bashly](https://github.com/DannyBen/bashly) | YAML 声明 CLI → 生成 shellcheck/shfmt 干净的脚本；命令面与实现分离 | Ruby 运行时依赖；把代码生成当库 API |
| ShellCheck / shfmt / Bats / ShellSpec | 静态分析 + 格式化 + 快速独立的 Bats 测试进 CI；stdout 只放数据，stderr 放诊断 | — |
| setuptools `data-files` / `importlib.resources` / console_scripts | 把 `.sh` 作为包数据放进 wheel；暴露一个很小的 Python CLI 做路径定位 | 指望 `pip install` 自动把任意 `.sh` 放上 PATH |

关键打包认知：通过 PyPI 分发的 shell 库**运行时并不需要 Python**——CLI 只在安装/引导阶段用。项目在自己的 Python 环境里 pin `darwin-shell==0.2.0`，然后 source 解析出的绝对路径即可。`darwin-fetch` 所在容器本来就有 Python，等于零成本。

## 3. 边界

### 纳入

| 模块 | 职责 | 明确不做 |
|---|---|---|
| `i18n.sh` | 英文 msgid + 运行时查找表、`DARWIN_SH_LANG=zh\|en\|auto`、位置占位符、翻译缺失回退 | 外部 gettext、业务域消息目录 |
| `core.sh` | 环境默认值、错误契约、退出码表、工具解析/降级、dry-run 探测 | 模块加载、`.env`、颜色、文件操作 |
| `env.sh` | 安全 `.env` 解析、`load_env <file>`、`get_env <key> [default]` | 隐式扫描项目根、覆盖已定义变量 |
| `terminal.sh` | 颜色策略（`DARWIN_SH_COLOR`/`NO_COLOR`/TTY）、ANSI 码、`printf` 单行输出 | 日志级别、时间戳、标题 |
| `log.sh` | 分级文本日志、延迟文件 sink、stderr 输出 | 颜色/TTY（terminal.sh）、JSON、轮转 |
| `cli.sh` | 声明式规格（flag/value/optional_value/mutex）、解析与自动生成 i18n 帮助、参数透传 | 业务 flag、校验器、日期与日历规则 |
| `file.sh` | `file_size`/`count_files`/`is_dir_empty`、原子替换、临时目录、陈旧文件清理 | 数据布局 |
| `json.sh` | `jq` 封装、原子写、合法性校验 | schema 校验 |
| `datetime.sh` | 格式转换、区间迭代、GNU/BSD 兼容、cache-call 原语 | 交易所日历、cutoff 规则 |
| `lock.sh` | 按资源的 `flock`、陈旧锁回收 | 重试策略 |
| `process.sh` | 超时、退避重试、信号安全的子进程回收、**trap 注册表** | 代理实现 |
| `sched.sh` | 一个调度器：flat / grouped / nested 三模式、限流、熔断、rc 分类 | 任务语义 |
| `checkpoint.sh` | 标记存储：可配 root + 布局、done/fail/skip、原子写标记 | "任务"是什么 |
| `stats.sh` | 计数 + 消息、跨进程汇总、JSON 落盘 | 通知排版 |
| `notify.sh` | 协议解析、可插拔传输注册表、排版钩子 | 硬编码企业微信 |

### 不纳入（留在 `darwin-fetch` 或后续域库）

类型目录 / 标的提供者 / 交易日历 / 阶段编排 / gost 代理 / 挂载策略 / 所有 `*_common.sh` / 所有 wrapper / `date_key` 与 `item_arg` 词汇。

理由与 `darwin-cleaner`、`darwin-merger` 一致：**库边界是所有权边界，不是便利边界。** 一个函数如果需要知道 source 或 clean type 是什么，它属于调用方。

## 4. API 形态

### 4.1 命名空间与可见性

- 公共：`dsh::<module>::<verb>`，如 `dsh::log::info`、`dsh::json::get`、`dsh::sched::run`。
- 私有：`_dsh_private_<module>_<name>`，不导出，可随时变更；`private` 一词始终显式出现。
- 环境/配置：`DARWIN_SH_*`（如 `DARWIN_SH_LOG_LEVEL`、`DARWIN_SH_LOCK_DIR`）。
- 局部变量：小写 + `local`；模块文档化的状态之外不出现无前缀全局变量。
- 公共函数带简短 docstring 注释并支持 `--help`；会改状态的读取 `dsh::core::dry_run`。

### 4.2 加载器与 guard

```bash
# 使用方
eval "$(darwin-sh init --prefix dsh)"   # 只输出加载器定义，不执行任何动作
dsh::use core log json sched             # 显式、幂等的模块加载
```

每个模块开头：

```bash
if [[ -n "${_dsh_private_sched_sourced:-}" ]]; then
  return 0
fi
_dsh_private_sched_sourced=1
readonly _dsh_private_sched_sourced
```

`dsh::use` 是范围很窄的模块加载器，不是 `source` 的通用替代：它通过 `DARWIN_SH_LIB_DIR` 解析路径、套用 guard、对模块名做白名单校验。`source` 仍用于项目自有文件。

### 4.3 显式错误处理

库文件里不写 `set -e`、`set -u`、`set -o pipefail`。可能失败的命令用 `if` / `case` / `|| return` 处理。一个助手统一契约：

```bash
dsh::core::fail <code> <message...>  # 写 stderr，返回 code；绝不 exit
dsh::core::require_cmd <cmd...>      # 显式依赖检查，给出可操作信息
dsh::core::tool <logical>            # 解析逻辑工具名；DARWIN_SH_TOOL_<NAME> 可覆盖
dsh::core::warn_once <key> <msg...>  # 可审计的降级警告，每个 key 只发一次
```

退出码在 `core.sh` 中集中定义为 `DSH_RC_*` 常量，继承现有实践：0 成功、1 失败、2 配置/用法、3 临时、4 认证、5 跳过、6 已存在、7 锁忙、124 超时、130 中断。

### 4.4 trap 注册表（替代三套互相覆盖的 trap）

```bash
dsh::process::on_exit <priority> <handler> [args...]
dsh::process::run_traps <exit_code>
```

只装一次 `trap 'dsh::process::run_traps $?' EXIT INT TERM`。处理器按优先级降序、只执行一次（INT 与 EXIT 双触发时去重），保留原退出码。`proxy_stop`、统计汇总、通知、子进程回收都变成注册处理器，不再争抢 trap。

### 4.5 调度器——一个原语、三种模式

```bash
dsh::sched::run \
  --mode flat|grouped|nested \
  --items <file|array-ref> \
  --handler <func> \
  [--groups <file|array-ref>] \
  [--item-provider <func>] \
  [--max-parallel N] \
  [--limit-outer N] [--limit-middle N] [--limit-inner N] \
  [--skip-codes 5,6] [--retry-codes 3] \
  [--max-retries N] [--backoff F] \
  [--fail-fast-code N] [--max-failures N] \
  [--on-group-start FN] [--on-group-end FN] [--on-item-start FN] [--on-item-end FN]
```

设计规则：

- `--items` 是文件路径（避开 ARG_MAX）或数组 nameref；`--item-provider` 是动态列表回调。
- handler 签名恒为 `handler <id> <item...>`；返回退出码，**不调用 `exit`**。
- 所有模式共用一套 rc 收集机制（现有 `worker.sh` 的临时文件方案）；串行是快路径。
- 计数通过文档化结果变量返回（`DSH_SCHED_RESULT` 关联数组：`ok`/`skip`/`fail`/`total`），不散落 `_BATCH_*` 全局。
- 不用 `eval`：命令是数组。边界处若不得不接收字符串，用 `read -ra` 一次性分词后以 `"${arr[@]}"` 传递。

### 4.6 断点存储

```bash
dsh::checkpoint::configure --root <dir> --layout '<stage>/<key1>/<key2>/<file>.json' \
                           --skip-prefix skip. --fail-prefix fail.
dsh::checkpoint::path <values...>
dsh::checkpoint::is_done <path>
dsh::checkpoint::mark <path> <done|fail|skip> [json]
dsh::checkpoint::prune <stage> <key> [--older-than days]
```

现有硬编码的 `data/done/{stage}/{source}/{type}/{date}/{file}.json` 变成一份配置。"不要删活锁/标记路径，用原子替换"的推理原样保留在注释里。

### 4.7 通知传输注册表

```bash
dsh::notify::transport::register <name> <func>    # func 接收渲染好的完整消息
dsh::notify::send <event> [key=value|list:key=value|msg:level=text]...
```

企业微信 webhook 变成调用方注册的一个可选传输，而不是 `notify.sh` 的硬编码依赖。排版可通过 `dsh::notify::formatter::register <event> <func>` 钩子覆盖。

### 4.8 缓存调用原语

```bash
dsh::core::cached <key> <ttl_seconds> <command> [args...]
```

对参数向量取哈希，输出与 stderr 分别写临时文件，仅成功且非空才原子 `mv`。`dates.sh` 里的交易日缓存变成这个原语的调用方，不再自己持有缓存逻辑。

## 5. 安装与管理

### 5.1 主渠道：PyPI + 定位 CLI

包 `darwin-shell` 只含：

```text
src/darwin_shell/
├── __init__.py          # __version__, lib_dir()
├── cli.py               # darwin-sh
└── share/               # 作为包数据发布
    ├── bootstrap.sh
    ├── core.sh
    ├── env.sh
    ├── terminal.sh
    ├── cli.sh
    ├── file.sh
    ├── json.sh
    ├── datetime.sh
    ├── lock.sh
    ├── process.sh
    ├── sched.sh
    ├── checkpoint.sh
    ├── stats.sh
    └── notify.sh
```

`pyproject.toml` 对齐同族库：setuptools 后端、英文 `description`、`README.md`、 `[project.urls]` 含 `Chinese Documentation`、`[project.scripts] darwin-sh = "darwin_shell.cli:main"`、`[tool.setuptools.package-data]` 包含 `share/*.sh`。

使用流程：

```bash
# 与其他 darwin 库一起 pin
pip install 'darwin-shell==0.2.0'

# 查路径 / 验环境
darwin-sh version
darwin-sh lib sched                 # sched.sh 的绝对路径
darwin-sh init --prefix dsh         # 只输出加载器定义
darwin-sh doctor                    # 检查 bash 版本、jq、flock、timeout

# 脚本里
eval "$(darwin-sh init --prefix dsh)"
dsh::use core log sched
```

若项目不想引入运行时 Python 依赖，可在镜像构建时执行一次 `darwin-sh install --dir /opt/darwin-shell`：它复制一个带版本号的目录并生成写入 `DARWIN_SH_LIB_DIR` 的 shell 片段。之后只需要 bash。

### 5.2 备选：basher 兼容仓库

保留 `bin/`、`package.sh`（`BINS`、`DEPS`）与扁平 `lib/*.sh` 命名，使 `basher install darwinalpha/darwin-shell` 与 `include darwinalpha/darwin-shell lib/sched.sh` 原样可用。共用同一 Git tag 与版本号。

### 5.3 版本、发布、卸载

- 版本号只出现在三处：`pyproject.toml`、`darwin_shell/__init__.py::__version__`、CLI `--version` 输出；CI 做同步检查。
- 发布流程与同族库一致：`uv build` → 校验 wheel 内容 → git tag `vX.Y.Z` → GitHub Actions OIDC 发布（或本地 `uv publish --trusted-publishing never` 兜底）。
- `pip uninstall darwin-shell` 或 `basher uninstall darwinalpha/darwin-shell`；除非显式安装 `darwin-sh init`，不往用户 profile 写文件。
- 源码注释英文；README/docs 双语（`README.md` + `README.cn.md`、`docs/*.md` + `*.cn.md`）；跨语言链接用 GitHub blob 绝对 URL——与其他四个库一致。

## 6. 迁移路径（增量，不做大爆炸）

| 阶段 | 变更 | 完成标准 |
|---|---|---|
| 0 | 交付 `bootstrap.sh`、`i18n.sh`、`core.sh`、`env.sh`、`terminal.sh`、`log.sh` 与 `cli.sh`，建立加载、国际化、错误、配置、终端、日志与 CLI 契约 | 契约测试通过；不创建别名层 |
| 1 | 试点 `clean_batch.sh` / `select_batch.sh`：`lib/worker.sh` 与 `lib/stats.sh` 改指向 `dsh::sched::run` 与 trap 注册表 | 3 天数据 fixture 上批量行为与统计完全一致 |
| 2 | 迁移 `fetch_batch.sh`：三套调度器换成 `dsh::sched::run --mode nested`，接入 checkpoint store | 待跑集合与 rc 计数不变 |
| 3 | 从 `darwin-fetch/scripts/lib/` 删除重复实现，只留域库 | darwin-fetch shell 行数显著下降；Bats 全绿 |
| 4 | 发布 1.0，冻结公共 `dsh::` API | CI 中加入公共 API 契约测试 |

每个阶段都保持 `darwin-fetch` 可运行；替代实现通过测试之前，不删任何东西。

## 7. 测试与 CI

- **Bats**：每模块一份，快速独立；每个用例在全新进程里只 source 一个模块，用临时沙箱，绝不碰真实 home 或 data 目录。
- **pytest 契约测试**：wheel 含全部 `share/*.sh`；`darwin-sh lib <m>` 可解析；库文件里没有 `set -e`/`set -u`/`eval`；每个公共函数有 `--help` 分支；语言链接约定成立。
- **CI**：`shellcheck -x`、`shfmt -d`、`bats tests/`、`pytest`、版本同步检查，tag 触发发布任务。
- stdout 只放数据，诊断进 stderr；测试对两者都做断言。

## 8. 决策（2026-11-28 已全部确认）

1. **名称与命名空间。** 确认 `darwin-shell` / `dsh::`；私有助手用 `_dsh_private_<module>_<name>`。
2. **checkpoint 与 notify 的边界。** 确认纳入并参数化。
3. **单一调度器 vs 兼容外观。** 确认只做 `dsh::sched::run`；不做 `compat.sh`，不做别名层。
4. **分发渠道。** 确认 PyPI 主 + basher 兼容布局，运行时可走纯 bash 路径。
5. **严格模式。** 确认库内禁用 `set -euo pipefail`，只做显式错误处理。
6. **执行顺序。** 确认先建框架、再逐模块讨论后编写；`bootstrap.sh`、`i18n.sh`、`core.sh`、`env.sh`、`terminal.sh`、`log.sh` 与 `cli.sh` 已完成。
