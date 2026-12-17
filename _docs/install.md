# 软件安装

安装走三条渠道，各有自己的清单与执行器：

| 安装渠道 | 清单 | 执行器 |
| --- | --- | --- |
| 系统包管理器（apt / brew / pacman） | `_install/<platform>/*.group` | `_install/install` |
| 官方安装脚本 | `_scripts/official_installers.conf` | `_install/install-by-curl.sh` |
| 生态包管理器（npm / uv / go / cargo） | `_scripts/eco.conf` | `_install/eco.sh` |

在现有安装方式支持的范围内，新增工具只需修改对应清单。

## 系统包管理器

`_install/<platform>/<group>.group` 列出各平台需要安装的软件包。组间允许重复包名，安装前统一去重。

```bash
# 预览合并去重后的清单（不安装）
INSTALL_DRY=1 bash ~/dotfiles/_install/install --brew default shell editor

# 多选组安装
bash ~/dotfiles/_install/install --apt default shell editor

# 不指定组 = default 组
bash ~/dotfiles/_install/install --brew
```

编辑组：

```bash
${EDITOR:-vi} ~/dotfiles/_install/brew/vcs.group
```

## 官方安装脚本

有些工具既可以由系统包管理器提供，也有自己的官方安装脚本。这里的官方安装脚本是补充渠道：执行器先检查命令是否已经可用；缺失时按清单中的 `y`/`n` 规则决定是否安装。它不判断现有命令由哪个来源安装。清单是 `_scripts/official_installers.conf`，执行器是 `_install/install-by-curl.sh`。

一行一工具，格式 `<default> <bin> <url> <detect> <interpreter> [args...]`：

```shell
y fnm    https://fnm.vercel.app/install   xdg-data:fnm/fnm        bash -s -- --skip-shell
y rustup https://sh.rustup.rs             home:.cargo/bin/rustup  sh -s -- -y --no-modify-path
y uv     https://astral.sh/uv/install.sh  path                    sh
```

| 字段 | 含义 |
| --- | --- |
| `default` | `y` 缺失即装、`n` 交互询问（非交互跳过），与 `eco.conf` 同义 |
| `bin` | 用户执行的命令名 |
| `url` | 安装脚本地址，须 `https://` |
| `detect` | 检测位置，**不区分来源**：`path`（PATH + `~/.local/bin/<bin>`）｜`home:<relative-path>`｜`xdg-data:<relative-path>` |
| `interpreter` … | 解释器及其参数。按空白分词，不支持引号、转义、变量替换、命令替换 |

加载时校验：必填字段、`default` 取值、`url` 前缀、`detect` 的根与相对路径（不得为空、以 `/` 开头、含 `.`/`..`/空段）、重复 `bin`、解释器非空。

行为：

- 下载先落临时文件，成功后才交给解释器；下载失败不执行任何内容
- 临时文件在下载失败、安装成功、安装失败、信号中断时都清理
- 单项失败继续后续行，最后整体返回非零
- `y` 行的解释器在下载前预检；`n` 行在批准后检查；已装的行不检查
- 对已安装的判断不区分来源：先查 PATH，再查 `~/.local/bin/<bin>` 和 `detect` 指定的额外路径；任一处命中就跳过安装
- 检测位置是目录不算已装（需可执行文件）

## 生态包管理器

`eco` 通过四个渠道安装、升级和卸载工具：`node` 使用 npm，`py` 使用 uv，`go` 使用 Go，`rust` 使用 Cargo。清单是 `_scripts/eco.conf`，入口是 `_install/eco.sh`。

以 `uv` 为例：它可以由系统包管理器提供，缺失时也可以通过官方脚本补齐；`eco` 的 `py` 渠道使用已有的 `uv` 命令安装、升级和卸载 Python 工具。

```bash
eco <node|py|go|rust> <list|install|update|uninstall> [-y] [-q] [-n] [pkg…]
```

| 动词 | 说明 |
| --- | --- |
| `list` | 已装版本与最新版本（只读） |
| `install [pkg…]` | 不带包名＝补装清单；带包名＝装指定包（已装的跳过） |
| `update [pkg…]` | 不带包名＝升级该渠道全部已装；带包名＝只升这些 |
| `uninstall <pkg…>` | 卸载（给包名，或该包声明过的可执行名） |

`-y` 不问确认；`-q` 只静音进度行（告警、错误、`list` 表格与 `-n` 计划照常）；`-n` 只打印计划。`list` 不接受 `-y`/`-n`。`DOTFILES_NON_INTERACTIVE=1` 时不发起询问；按清单安装时默认只选 `y` 行，`-y` 可批准 `n` 行。显式指定包的操作仍需 `-y` 批准。

```bash
eco node list
eco node install                     # 补装清单里缺的
eco node install biome codex         # 装指定包
eco node update wrangler             # 只升一个
eco go uninstall gopls               # 卸载
```

### 清单：`_scripts/eco.conf`

一行一工具，格式 `<渠道> <默认y|n> <bin> <pkg> [flag]`：

| 字段 | 说明 |
| --- | --- |
| 渠道 | `node` `py` `go` `rust` |
| 默认 | `y` 缺失即装、不问；`n` 交互时询问 `[y/N]`，非交互跳过 |
| bin | 用户敲的命令名，必须是包真实提供的可执行文件 |
| pkg | npm 包 / pip 包 / go module 路径 / cargo crate |
| flag | 透传参数（仅 `node`、`rust` 支持），不得含空格 |

加载时校验并直接失败：渠道白名单、重复 bin（全局）、同渠道重复 pkg、bin 含空格或 `/` 或为 `.`/`..`、flag 含空格、给 `py`/`go` 写 flag。

### 行为

- **不钉版本**：装与升都取包管理器解析的版本，`pkg@版本` 直接报错（各家 `@` 语义不同）。要锁版本用包管理器自己的机制或 lockfile。
- **装完校验**：`install` 后确认可执行文件真的出现在 `~/.local/bin`，否则失败（包名与命令名不同时，查该包声明的任一命令）。
- **动手前校验**：`update`/`uninstall` 要求快照里有该包、且 `~/.local/bin` 里有它的可执行文件；缺一个就跳过并提示。执行后还会检查实际状态，避免仅凭退出码把未完成的操作报成成功。
- **结果照实报**：`update` 比对动手前后的版本，报真实变化或 `already up to date`。
- **查不到就报错**：不把失败报成「空列表」或「全部最新」；查询失败或结果无法解析时，报告错误并返回非零。

### 退出码

`eco`：`0` 成功、`1` 执行失败或无法校验、`2` 用法错误。渠道脚本另有 `3`＝所需的 fnm、uv、go 或 cargo 不可用，未执行任何动作（清单模式据此跳过，不阻塞 bootstrap）。

### 渠道实现

| 渠道 | 快照（本地） | 最新版本 | 升级 | 卸载 |
| --- | --- | --- | --- | --- |
| node (npm) | `npm ls -g --prefix ~/.local --json` | `npm outdated -g … --json` | `npm install -g <pkg>@latest` | `npm uninstall -g --prefix ~/.local <pkg>` |
| py (uv) | `uv tool list` | `uv tool list --outdated` | `uv tool upgrade` | `uv tool uninstall <pkg>` |
| go | `go version -m <prefix>/*` | `go list -m`（批量） | `go install <包路径>@latest` | 确认是 Go 产物后 `rm ~/.local/bin/<bin>` |
| rust (cargo) | `cargo install --list --root ~/.local` | 逐 crate `cargo search` | `cargo install --force --root ~/.local` | `cargo uninstall --root ~/.local <pkg>` |

`~/.local/bin` 是四个渠道共用的前缀，所以 go 卸载前用 `go version -m` 确认目标是 Go 产物，避免删掉别家的文件。

检测策略：npm 只看 `~/.local/bin/<bin>`（避开旧 fnm 前缀的同名命令）；uv/go/cargo 先看 PATH 再看该路径，代价是 PATH 上任何同名可执行文件都算已装。

`eco.conf` 每行登记一个包和一个代表命令：安装时把包名交给对应的包管理器，检查安装结果时查看 `~/.local/bin` 中的可执行文件。

## bootstrap 顺序

第 3 步按 `官方安装脚本 → node → py → go → rust` 执行，三平台一致。先检查并补齐 fnm 等命令，后续渠道才能使用它们安装工具。`DOTFILES_SKIP_ECOSYSTEM_TOOLS=1` 跳过整步（不影响显式的 `eco <ch> update`/`uninstall`）。

## go 布局

`install-by-go.sh` 把 `GOBIN` 定到 `~/.local/bin`、`GOMODCACHE` 定到 `~/.cache/go-mod`，经 `go env -w` 写入 Go 用户配置，对所有 `go` 命令生效（`GOPATH` 不设）。

- 覆盖已有值前先提示，不静默改写。
- `go env -w` 写入失败不影响工具安装。
