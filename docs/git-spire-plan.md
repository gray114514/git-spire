# Git Spire（暂定名）项目设计与开发计划

> 一款融合 **《杀戮尖塔》回合制卡牌构筑趣味** 与 **真实 Git 引擎** 的独立教学游戏。  
> 画面原型见同目录 v3 极简工业科幻系列：`./git-spire-mockup-v3.svg`、`./git-spire-pty-v3.svg`、`./git-spire-conflict-v3.svg`、`./git-spire-interactive-v3.svg`、`./git-spire-map-v3.svg`

---

## 1. 背景与设计目标

### 1.1 竞品复盘：对本机 `Oh My Git!` 的实证剖析

经分析本机 `~/Downloads/Oh My Git!.app` 二进制及开源仓库 [git-learning-game/oh-my-git](https://github.com/git-learning-game/oh-my-git)（Godot 3 / GDScript），总结其优缺点：

#### 必须保留的核心思想
1. **真实 Git 驱动**：每个关卡运行在独立沙盒目录中的真实 `.git` 仓库（多仓库通过本地 `git remote add` 互联），不设“模拟命令白名单”，所有真实参数和边缘语法天然生效。
2. **卡牌（直觉层）→ 终端（掌控层）双轨学习**：拖拽卡牌到目标节点自动拼出并执行真实命令，配合纯 CLI 荣誉激励，帮助玩家从图形直觉自然过渡到命令行肌肉记忆。
3. **三区模型可视化**：显式区分 Working Tree / Staging (Index) / HEAD，直击 Git 最大的理解门槛。
4. **纯文本声明式关卡**：关卡即配置（场景描述、初始脚本、对手动作、胜利校验），便于扩展和社区共创。

#### 必须彻底根治的缺陷
| 缺陷类别 | Oh My Git! 的根因 | 本项目的根治方案 |
|---|---|---|
| **架构与图形栈老旧** | 2022 年 x86_64 打包（在 M1 上跑 Rosetta 2）+ Godot 3 OpenGL 兼容层 + `NSHighResolutionCapable=false` | **Godot 4.4+ 原生 arm64 + Metal（Mobile 渲染器）+ HiDPI / MSDF 矢量字体** |
| **静止空转发热** | `repository.gd` `_process()` 每帧对全节点跑 $O(N^2)$ 弹簧斥力且无阻尼停机 | **确定性分层泳道布局 + 有限时长 Tween + `low_processor_mode = true` 静止休眠** |
| **主线程进程风暴** | `shell.gd` 同步 `OS.execute("bash", ...)`；单次状态刷新 N+1 次 fork（每对象 3–4 次、每文件 6 次 `bash+git`）；补全时每敲一键跑一次 `find .` | **Rust `gix`（gitoxide）纯内存直读 `.git`**（0 fork，< 5ms 全量快照）；仅在执行命令时后台运行真实 `git` |
| **交互粗糙 / 伪终端** | 非 PTY 执行，无法支持 `add -p` / `rebase -i`；通过本地 TCP 1234 + Perl `fake-editor` 劫持编辑器 | **Rust `portable-pty` + `vt100`** 嵌入式真终端 + 原生内置 Hunk 拆块/冲突解决/交互变基面板 |
| **游戏性半成品** | `game.gd` 残留未完成的 `energy = 2`；无敌人对抗、无构筑成长、无回放反馈 | 完整实现 **杀戮尖塔式回合博弈（手牌/AP/意图/诅咒/遗物/爬塔/升级）** |
| **Git 覆盖不全** | 仍以老 `checkout` 为主；`low-level` 20 关未接入主线；缺少 `switch`/`restore`/`add -p`/`rebase --onto`/`--force-with-lease`/`worktree`/`rerere`/`blame`/`hooks` | 建立覆盖 **入门 → 团队协作 → 线上急救 → 底层对象模型** 的全谱系 3 幕战役 |

### 1.2 核心目标与硬指标（针对轻薄本基准：MacBook Air M1 / 8GB / 无风扇 / 4K 外接屏）

- **流畅与低功耗**：
  - 动画与交互期间稳定 **60fps**；
  - 静态等待思考阶段 **CPU 占用 < 2%**，GPU 近乎 0 负载，无风扇机身不发热不降频；
  - 单次 Git 命令执行后的仓库快照解析 + 布局重算耗时 **< 10ms**（目标 1–3ms）；
  - 运行态常驻内存 **< 350 MB**（8GB 统一内存下与浏览器/编辑器共存不触发剧烈 Swap）。
- **视觉与手感**：
  - 4K HiDPI 锐利显示，暗色科幻「时空轨道工作台」美术风格，具备《杀戮尖塔》级别的卡牌抛掷、磁吸瞄准、变基克隆、冲突故障、诅咒碎裂等 Shader 与音效反馈。
- **教学与趣味统一**：
  - 所有 Roguelike 机制与真实 Git 语义 1:1 对应，不搞脱离 Git 的数值套皮；
  - 新手靠卡牌也能无痛上手，老手用真终端可享策略/奖励加成。

---

## 2. 核心玩法设计：杀戮尖塔 × 真实 Git 同构体系

### 2.1 机制 1:1 映射表

| 游戏机制 | 真实 Git 语义映射 | 教学价值 |
|---|---|---|
| **仓库稳定度（HP）** | 生产环境健康度（如 80/80）。未处理事故、强推覆盖队友、把密钥/崩溃提交推入主干会扣减稳定度 | 赋予每个 Git 决策真实后果感与紧张感 |
| **行动点（AP）** | 每回合操作预算（默认 3 AP），防止盲目乱试，鼓励用最优命令（如 1 次 `rebase --onto` 胜过 4 次 `cherry-pick`） | 培养“精准、少走弯路”的工程操作习惯 |
| **手牌（攻击 / 技能 / 能力）** | 真实可执行 Git 命令卡；拖向目标节点/文件/分支时预览拓扑变化，松手执行真实命令并回显到终端 | 把抽象参数变成空间化拖拽直觉 |
| **诅咒 / 状态牌** | 仓库异常状态直接具象为占手牌位的负面卡：<br>- **冲突诅咒**（`<<<< HEAD`）：不可打出，解决冲突并 `git add` 后碎裂净化<br>- **游离状态**（Detached HEAD）：新提交无法推进分支，需建分支或切回<br>- **脏工作区**：阻挡 `rebase` / 切换分支，需 `stash` / `restore` / `commit` | 让玩家直观体会“为什么 Git 会报这些错”及如何根治 |
| **敌人意图（Intent）** | AI 同事（`origin`/`teammate` 独立真仓库）或 CI/QA 系统的下回合预告动作：<br>- 下回合推送 `hotfix` 制造分叉冲突<br>- 下回合触发安全审计（检查历史中是否残留敏感文件）<br>- 下回合开启回归测试（触发 `bisect` 限回合排查） | 将静态练习升级为需要预判与规划的回合对抗 |
| **遗物（Relics）** | 真实 Git 工程配置与自动化机制，提供全局被动效果：<br>- `.gitignore 护符`：自动免疫日志/构建产物垃圾状态牌<br>- `rerere 印记`：同类冲突第二次出现时自动套用历史解法<br>- `pre-commit 护盾`：拦截一次含密钥/语法错误的致命提交<br>- `reflog 怀表`：每场战斗免费显影并免 AP 恢复一次被 `reset --hard` 抛弃的幽灵提交<br>- `alias 羽毛`：选定一张常用复合卡 AP -1 | 自然引入真实团队开发的高级配置 |
| **卡牌升级（Upgrade +）** | 命令从基础形态进化到高阶参数：<br>- `git add` → `git add -p+`（支持 Hunk 拆块暂存）<br>- `git commit` → `git commit --amend+`<br>- `git rebase` → `git rebase -i+`（开启交互式重排/压缩面板）<br>- `git push` → `git push --force-with-lease+`（安全强推）<br>- `git stash` → `git stash -u+`（连同未追踪文件一起入栈） | 渐进解锁复杂度，避免新手信息过载 |

### 2.2 防“发牌卡死”与双轨 CLI 设计（关键体验底线）

教学游戏绝不能出现“我知道要 `git commit`，但手牌抽不到导致憋屈输掉”的问题，采用 **三层保底机制**：
1. **常驻基础面板（0 AP、不进牌库）**：只读检查类（`status` / `diff` / `log` / `show`）与文件编辑/冲突解决界面永远可用。
2. **核心牌检索 + 流派构筑**：基础流程牌（`add` / `commit` / `switch`）采用低费高循环或“保留（Retain）”词条；进阶流派分化为 **「线性变基流」**（`rebase`/`amend`/`squash`）、**「稳健协作流」**（`merge --no-ff`/`revert`/`rerere`）、**「时空手术流」**（`cherry-pick`/`reflog`/`bisect`/`worktree`）。
3. **真终端自由输入（CLI 悟道机制）**：
   - 玩家**任何时候**都可以直接在右下角真 PTY 终端手敲任意真实 Git 命令；
   - 手敲命令可突破“当前手牌未抽到某命令”的限制（同样按规则计入本回合行动或触发对应状态变化）；
   - **纯 CLI 通关挑战**：整场战斗不使用拖拽卡牌，纯手敲通关可获得 **金色终端印记 + 额外遗物/升级奖励**，给进阶玩家极强成就感。

---

## 3. 内容蓝图：三幕爬塔战役 + 全量 Git 技能树

每幕采用《杀戮尖塔》式分叉路线地图，节点类型包括：**常规事故战 / 精英线上救火 / 篝火（升级卡牌或精简卡组）/ 技术抉择事件 / 遗物商店 / 关底 Boss**。

### 第一幕：单兵废墟（三区掌控与基础闭环）
- **覆盖知识**：`init`, `status`, `add`, `add -p`, `commit`, `commit --amend`, `diff`, `log`, `restore` / `restore --staged`, `rm --cached`, `.gitignore`, `switch` / `switch -c`, `branch`, `stash`（`push`/`pop`/`apply`/`branch`/`-u`）
- **核心视觉教学**：三区工作台联动演示、`add -p` 代码块拖拽、`restore` 取代旧 `checkout` 的清晰分工
- **关底 Boss：「脏代码史莱姆」**——每回合向工作区注入未追踪临时文件和混合修改，要求玩家利用 `.gitignore` + `add -p` + `stash` 拆分出干净的原子提交链。

### 第二幕：分叉高塔（并行协作、冲突与历史重写）
- **覆盖知识**：`merge`（Fast-Forward / 3-way / `--no-ff` / `--squash` / `--abort`）, 三方冲突解决, `rebase`, `rebase -i`（pick/reword/edit/squash/fixup/drop/reorder）, `rebase --onto`, `cherry-pick`, `revert`, `reset --soft / --mixed / --hard`, `reflog`, `remote`, `fetch`, `pull` (`--rebase`), `push`, `--force-with-lease`, `tag`
- **核心视觉教学**：**幽灵提交层（Dangling Commits）**直观解释 `reset`/`rebase` 不会立刻销毁对象；变基克隆轨迹动画；`reset` 三模式对 HEAD / Staging / WD 的差异动画；AI 队友实时推送并发冲突
- **关底 Boss：「凌晨三点分叉巨兽」**——对应 `git-spire-mockup-v3.svg` 场景：远端 `origin/main` 已被 AI 队友抢推紧急热修，本地 `feat/auth` 分叉且含冲突，同时需要从一条已废弃分支 `cherry-pick` 抢救关键补丁并安全推送。

### 第三幕：深渊内核（考古排障、高阶工程与底层对象模型）
- **覆盖知识**：`bisect`（`start`/`good`/`bad`/`run`）, `blame`, `log -S / -G / -L`, `worktree`, `rerere`, `submodule`, `hooks`（`pre-commit` / `commit-msg`）, `clean`, `gc` / packfile，以及 **X-Ray 底层 Plumbing 模式**（`hash-object`, `cat-file`, `write-tree`, `commit-tree`, `update-ref`, `symbolic-ref`）
- **核心视觉教学**：开启 **X-Ray 透视开关**，展开 Commit 内部指向的 Tree / Blob 哈希图与内容去重复用连线，把 `.git` 目录本质讲透
- **关底 Boss：「千层历史幽灵」**——在 16+ 提交的复杂历史与多工作区并发危机中，于有限回合内通过 `git bisect` 精准定位线上崩溃根源、安全 `revert`（不破坏已发布公共历史），并在 X-Ray 阶段修复损坏的符号引用。

### 通关后扩展模式（高复玩价值）
1. **生产急救挑战（每日/随机种子的事故修复）**：程序化生成一团乱麻的真实仓库（冲突 + 游离 HEAD + 误删分支 + 脏提交），比拼最少步数与纯 CLI 无伤通关。
2. **自由沙盒 & 本地仓库透视**：支持无限制自由实验，甚至可**以只读模式打开玩家自己电脑上的任意真实 Git 仓库**查看泳道 DAG 与 X-Ray 对象图。
3. **自定义关卡工坊**：读取外部 TOML 关卡包，支持团队自定义入职培训关卡并一键分享。

---

## 4. 视觉、交互与动画手感设计

结合 `./git-spire-mockup-v3.svg`（主战斗态）与配套的 PTY / 冲突解决 / 交互面板 / 爬塔地图原型，采用极简工业科幻（FUI）风格，确保画面克制清晰同时信息密度高：

1. **顶部状态栏**：稳定度血条、幕/层/回合数、遗物槽（悬停显示真实对应的 `.gitconfig` / hook 说明）、`X-Ray 透视` 开关、`CLI 大师挑战` 状态、`撤销一步`（非挑战模式可用，基于仓库快照栈）。
2. **左侧三区工作台（HEAD / Staging / Working Tree）**：
   - 文件状态差异实时同步；
   - 点击文件弹出轻量行级 Diff 面板，支持**勾选单个 Hunk 块直接暂存/取消暂存**（底层映射 `git add -p` / `git restore --staged -p`）；
   - 冲突文件标红脉冲，点击弹出直观的**三色块冲突解决器**（选保留 Current / Incoming / Both 或手改）。
3. **中央时空轨道战场（Real Git DAG）**：
   - **确定性分层泳道**：`origin/*` 远端轨、`main` 主轨、各特性分支轨、底部半透明 `reflog` 幽灵轨；泳道顺序稳定不乱跳；
   - **拖拽瞄准反馈**：拖起 `rebase` / `merge` / `cherry-pick` / `reset` 卡牌时，合法目标节点亮起琥珀色磁吸环，并**在轨道上绘制虚线“结果预览虚影”**（如 `f2'` 变基克隆预览），松手前就能建立清晰因果预期；
   - **关键操作因果动效（250–400ms Tween，播完即休眠）**：
     - `commit`：从 Staging 区汇聚光点飞入主轨生成新圆节点 + 分支铭牌滑移；
     - `rebase`：原节点复制出光影分身跃迁到目标基底后方，旧节点退色下沉至幽灵层；
     - `reset --soft / --mixed / --hard`：分别高亮闪动“仅移动指针 / 退回工作区 / 清空三区”的受影响区域；
     - `conflict`：冲突节点发出红紫故障 Shader 抖动，同时飞出一张【冲突诅咒】卡拍入玩家手牌；解决冲突后该诅咒卡原地碎裂化为粒子消散。
4. **右侧 Boss 与击破条件区**：
   - 敌人立绘/机械徽章 + 明显的**下回合意图气泡** + AI 同事剧情对话；
   - 下方列明实时高亮的**真实 Git 状态击破条件**（全部亮绿即斩杀胜利）。
5. **底部操作区（AP 球 + 扇形手牌 + 真 PTY 终端）**：
   - 手牌悬停平滑放大上浮、出牌带贝塞尔瞄准曲线与命中顿帧（Hitstop）+ 音效；
   - 右下角真终端支持 ANSI 色彩、历史上下翻、内存级 0ms Tab 补全、**右键 DAG 任意节点将短 Hash 自动填入光标处**。

---

## 5. 技术架构与轻薄本性能设计

### 5.1 技术栈选型

- **游戏引擎（表现与交互层）**：**Godot 4.4+（Apple Silicon 原生 arm64）**
  - 渲染器：`Mobile`（走原生 Metal，支持全部 2D Shader、发光与粒子，比 Forward+ 更省显存与功耗）
  - 字体：开启 MSDF（多通道有向距离场）渲染，4K 屏任意缩放无锯齿
  - 语言：GDScript（强类型注解，快速迭代 UI、Tween、Shader 与音频）
- **核心内核（系统与 Git 层）**：**Rust GDExtension（`godot-rust / gdext`）**
  - `gix`（gitoxide）：纯 Rust 内存级直读 `.git` 对象库、索引、引用、reflog 与工作区 diff，彻底消灭 N+1 子进程 fork
  - `portable-pty` + `vt100`：跨平台伪终端与终端屏幕状态机，承载 100% 真实交互式 `git` CLI（含 `add -p`、`rebase -i`、分页、色彩）
  - `notify`：文件系统事件监听（debounce 30ms），用户无论通过卡牌、内置编辑器还是外部终端改仓库，画面毫秒级自动同步
  - `serde` + `toml`：强类型解析关卡 DSL、卡牌库、遗物配置与存档

### 5.2 模块分层与数据流

```text
┌──────────────────────────────────────────────────────────────────────┐
│ Godot 4 前端 (主线程只做渲染与输入，绝对禁止阻塞 I/O)                     │
│  ├─ BattleScene / MapScene / CardHand (扇形手牌、拖拽预览、Shader)      │
│  ├─ DagCanvas (接收布局坐标 -> 250ms Tween 插值 -> 到达阈值后休眠)       │
│  ├─ ThreeZonePanel / DiffModal / ConflictResolver / RebaseEditor     │
│  ├─ TerminalView (渲染 Rust 推送的 vt100 字符网格，转发键盘/IME)         │
│  └─ FrameRateGuard (管理 low_processor_mode 与动画活跃计数器)          │
└───────────────────────────────▲──────────────────────────────────────┘
                                │ GDExtension Signals / Packed Structs
┌───────────────────────────────▼──────────────────────────────────────┐
│ Rust Core (godot-rust cdylib，独立工作线程处理所有耗时操作)              │
│  ├─ RepoSandboxManager  管理临时目录安全创建/清理/快照栈（防误删宿主机）  │
│  ├─ GitReader (gix)     <3ms 扫描 commits/refs/HEAD/index/WD/reflog  │
│  ├─ DagLayoutEngine     确定性拓扑分层 + 稳定泳道分配（无物理永动）       │
│  ├─ PtyRunner           运行真实 git 命令 + GIT_SEQUENCE_EDITOR 桥接  │
│  ├─ BattleRuleEngine    回合/AP/诅咒/遗物触发/AI 队友回合脚本/胜利断言   │
│  └─ ContentLoader       加载 TOML 关卡、卡池、遗物、战役地图配置         │
└───────────────────────────────▲──────────────────────────────────────┘
                                │ 真实文件系统操作
┌───────────────────────────────▼──────────────────────────────────────┐
│ 隔离沙盒目录 (${user_data}/sandboxes/run_<id>/{yours,origin,...})     │
└──────────────────────────────────────────────────────────────────────┘
```

### 5.3 针对 M1 Air（8GB / 无风扇 / 4K）的 5 条工程铁律

1. **按需渲染守卫（`FrameRateGuard`）**：
   - 项目默认开启 `application/run/low_processor_mode = true`，休眠间隔 `low_processor_mode_sleep_usec = 33000`（空闲约 30Hz 低功耗检测或纯事件触发）；
   - 仅当拖拽卡牌、播放 Tween、粒子活跃或终端输出滚动时递增 `active_animations` 计数切回全速 60fps；计数归零立即恢复低功耗休眠。
2. **禁止任何主线程同步子进程调用**：
   - GDScript 层完全禁用 `OS.execute`；一切 Git 命令经 Rust 线程池异步执行，完成后通过 `call_deferred` 触发 Godot Signal。
3. **增量快照对比（Snapshot Diff）**：
   - Rust 侧维护上一次 `RepoSnapshot`，仅推送新增/变更/转幽灵的 Commit 与变更文件，Godot 侧节点池复用，避免每次操作全量 `queue_free()` 重建场景树。
4. **8GB 内存开发环境优化**：
   - Rust 编译配置 `.cargo/config.toml`：开发态使用 `opt-level = 1`（依赖 `opt-level = 2`）、限制 `jobs = 2` 防止链接阶段 OOM 触发 macOS Swap，使用 `lld` 或 Apple `ld_prime` 加速增量链接。
5. **沙盒安全隔离**：
   - 所有命令注入隔离环境变量：`HOME=<sandbox_home>`、`GIT_CONFIG_GLOBAL=<sandbox_gitconfig>`、`GIT_CONFIG_NOSYSTEM=1`、`GIT_TERMINAL_PROMPT=0`；
   - 任何清理删除严格校验 `canonicalize()` 路径前缀必须位于沙盒根目录下，杜绝路径穿越。

---

## 6. 核心数据模型与 DSL 草案

### 6.1 仓库快照协议（Rust → Godot：`RepoSnapshot`）

```toml
# 逻辑结构示意（实际通过 Rust Struct / PackedByteArray 或 Dictionary 传递）
repo_id = "yours"
head = { mode = "symbolic", target = "refs/heads/feat/auth", commit_oid = "a3f21b..." }
repo_state = "merging" # clean | merging | rebasing | cherry_picking | bisecting

# 节点（含正常可达提交 + reflog 幽灵提交）
[[commits]]
oid = "a3f21b..."
short_oid = "a3f2"
parents = ["b92a..."]
summary = "token guard"
author = "you"
timestamp = 1733000000
is_dangling = false
lane = 2          # Rust 布局器输出的确定性泳道号
column = 4        # 拓扑列号（时间顺序）
x = 766.0         # 目标屏幕逻辑坐标
y = 340.0

[[refs]]
full_name = "refs/heads/feat/auth"
kind = "local_branch" # local_branch | remote_branch | tag | stash
target_oid = "a3f21b..."

[[files]]
path = "auth.ts"
in_head = true
in_index = true
in_workdir = true
status = "conflicted" # clean | modified | staged | untracked | deleted | conflicted
diff_stats = { added = 14, removed = 3 }
```

### 6.2 卡牌与遗物数据规范（`data/cards.toml`）

```toml
[[card]]
id = "rebase"
name = "时空嫁接 · 变基"
kind = "attack"           # attack | skill | power | curse
rarity = "uncommon"
cost = 2
command_template = "git rebase {target}"
target_types = ["commit", "branch", "remote_branch"]
preview_mode = "rebase_ghost" # 拖拽时在 DAG 显示克隆虚影
description = "将当前分支的提交克隆重放到目标之后，形成线性历史。"

[card.upgrade]
name = "时空嫁接+"
cost = 2
command_template = "git rebase -i {target}"
ui_interceptor = "interactive_rebase_modal" # 拦截 GIT_SEQUENCE_EDITOR 弹出可视化拖拽重排窗
description = "开启交互式变基，可重排、压缩（squash）或丢弃历史提交。"
```

### 6.3 宣言式战斗关卡 DSL（`data/encounters/act2_hotfix_beast.toml`）

```toml
[meta]
id = "act2_hotfix_beast"
act = 2
kind = "elite" # normal | elite | boss
title = "分叉巨兽 · 凌晨热修事故"
enemy_name = "AI 队友 origin"
par_turns = 4

[repos.origin]
init_script = """
echo 'export const auth = "v1";' > auth.ts
git add . && git commit -m "init"
echo 'export const router = "v1";' > router.ts
git add . && git commit -m "v1.0"
"""

[repos.yours]
clone_from = "origin"
init_script = """
git switch -c feat/auth
echo 'export const auth = "oauth";' > auth.ts
git add . && git commit -m "add oauth"
echo 'export const guard = true;' >> auth.ts
git add . && git commit -m "token guard"
"""

# Boss 回合脚本（决定敌人意图气泡与回合末真实执行的远端 Git 动作）
[[enemy_turns]]
turn = 1
intent_title = "强推袭击"
intent_desc = "向 origin/main 推送紧急热修，造成分叉与 auth.ts 冲突"
damage_if_unhandled = 15
repo = "origin"
script = """
echo 'export const auth = "hotfix-patch";' > auth.ts
git commit -am "urgent hotfix"
"""

# 击破条件（支持 Rust 原生结构化断言 + 可选 shell 断言，告别脆弱正则）
[[win_conditions]]
label = "已获取远端 origin/main 提交"
check = { type = "ref_exists", repo = "yours", ref = "refs/remotes/origin/main" }

[[win_conditions]]
label = "feat/auth 线性变基至 origin/main 且无冲突"
check = { type = "is_linear_descendant", repo = "yours", branch = "feat/auth", ancestor = "refs/remotes/origin/main", clean_worktree = true }
```

---

## 7. 建议项目目录结构

```text
git-spire/
├── rust-core/                    # Rust GDExtension 内核
│   ├── Cargo.toml
│   ├── src/
│   │   ├── lib.rs                # GDExtension 入口注册
│   │   ├── git/
│   │   │   ├── reader.rs         # gix 零 fork 仓库读取 + reflog 幽灵扫描
│   │   │   ├── layout.rs         # 确定性分层拓扑泳道布局算法
│   │   │   ├── diff.rs           # Hunk 级 diff 与三方冲突块解析
│   │   │   └── sandbox.rs        # 安全隔离沙盒与步骤撤销栈
│   │   ├── terminal/
│   │   │   ├── pty.rs            # portable-pty 进程与环境变量隔离
│   │   │   └── screen.rs         # vt100 屏幕缓冲区增量输出
│   │   └── game/
│   │       ├── encounter.rs      # TOML 关卡加载与结构化胜利判定
│   │       └── engine.rs         # 回合状态机、AP、遗物、诅咒同步
├── godot-app/                    # Godot 4.4+ 项目
│   ├── project.godot             # Mobile(Metal) + HiDPI + low_processor_mode
│   ├── git_spire.gdextension     # 绑定 rust-core 动态库
│   ├── scenes/
│   │   ├── battle/               # 战斗主场景、DAG 画布、节点/边/幽灵层
│   │   ├── cards/                # 扇形手牌容器、单卡视图、瞄准曲线
│   │   ├── workbench/            # 三区工作台、Hunk Diff、冲突解决器、Rebase -i 面板
│   │   ├── terminal/             # 轻量 PTY 终端视图与补全弹窗
│   │   ├── map/                  # 爬塔地图、遗物栏、商店/篝火/事件
│   │   └── xray/                 # Commit -> Tree -> Blob 透视视图
│   ├── shaders/                  # 卡牌燃烧/溶解、冲突故障、光轨流动、磁吸脉冲
│   ├── assets/                   # 矢量图标、MSDF 字体、打击音效、分层 BGM
│   └── data/
│       ├── cards.toml
│       ├── relics.toml
│       └── encounters/           # 3 幕关卡剧本（纯文本可热重载）
└── docs/
    ├── git-spire-plan.md
    ├── git-spire-mockup-v3.svg
    ├── git-spire-pty-v3.svg
    ├── git-spire-conflict-v3.svg
    ├── git-spire-interactive-v3.svg
    └── git-spire-map-v3.svg
```

---

## 8. 分阶段开发里程碑与验收标准

### Phase 0：基础骨架与性能基准验证（约 1 周）
- **交付物**：
  - 搭通 `Godot 4.4+ (arm64)` + `godot-rust (gdext)` 本地编译与热加载闭环；
  - Rust 实现 `GitReader (gix)` + `PtyRunner` + `DagLayoutEngine` 最小版；
  - Godot 实现静态 DAG 渲染 + 250ms Tween + `FrameRateGuard` 低功耗休眠。
- **硬验收门槛（不达标不进下一阶段）**：
  - 在 M1 Air 8GB + 4K 外接屏上实测：50 个提交的仓库单次快照解析 + 布局 **< 5ms**；
  - 画面静止 5 秒后 Activity Monitor 中 CPU **< 2%**；
  - 终端内可正常执行真实 `git status` / `git log` / `git commit` 且无主线程掉帧。

### Phase 1：单关可玩垂直切片（Vertical Slice，约 2 周）
- **交付物**：
  - 完整实现 `git-spire-mockup-v3.svg` 所示的精英战 **「分叉巨兽 · 凌晨热修事故」**；
  - 实现 5–8 张核心卡牌的扇形手牌、拖拽磁吸高亮、变基虚影预览、真实命令执行与终端回显；
  - 实现三区工作台、冲突诅咒自动塞入手牌 + 冲突解决器净化碎裂动画；
  - 实现 AI 队友回合意图与自动向 `origin` 推送。
- **验收标准**：
  - 可以用**纯拖拽卡牌**打通该关，也可以用**纯终端手敲**打通该关；
  - 玩起来明确具备《杀戮尖塔》的回合策略感与出牌爽感，而非“壳子套表单”。

### Phase 2：核心游戏循环与交互补全（约 3–4 周）
- **交付物**：
  - 爬塔地图系统（路径分叉、篝火升级、遗物商店、技术抉择随机事件、战后三选一抓牌）；
  - 交互式高阶面板：`add -p` 可视化 Hunk 拆块、`rebase -i` 可视化拖拽重排/压缩器、`bisect` 二分进度高亮；
  - **X-Ray 底层对象透视模式**（`Commit → Tree → Blob` 展开与去重连线）；
  - 完整第一幕（10–12 关）+ 8 个核心遗物 + 音频与 Shader 抛光。

### Phase 3：完整三幕内容与生态扩展（约 4–6 周）
- **交付物**：
  - 补全第二幕、第三幕（总计 35–45 场精心设计的遭遇战/Boss 战，覆盖第 3 节全部 Git 能力）；
  - 每日事故急救室（程序化生成残局）+ 自由沙盒 + 本地仓库只读透视模式；
  - 外部 TOML 关卡包导入导出文档 + macOS（arm64/x64 通用包）/ Windows / Linux 自动化 CI 打包。

---

## 9. 关键技术风险与规避方案

| 风险点 | 具体表现 | 规避策略 |
|---|---|---|
| **Godot 4 终端输入法（IME）与复制粘贴体验** | 自绘终端处理中文输入、选区复制、快捷键冲突容易踩坑 | 底层仍用 `vt100` 渲染输出区，但命令行输入行可复用 Godot 原生 `LineEdit`（支持系统原生 IME/剪贴板），仅当进程切入全屏交互模式（如 `add -p`）时透传原始按键给 PTY |
| **交互式 Git 命令卡死等待 `$EDITOR`** | 玩家在终端里手动输入 `git commit`（不带 `-m`）或 `git rebase -i` 时，默认会启动 `vim` 阻塞 | 预设 `GIT_EDITOR` / `GIT_SEQUENCE_EDITOR` 指向内置轻量 IPC 桥接可执行文件（Rust 编写，替代 Oh My Git 的 Perl 脚本），自动唤醒 Godot 内置提交信息框或可视化 `rebase -i` 面板 |
| **8GB 内存编译 Rust + 开 Godot 编辑器卡顿** | `cargo build` 多线程链接吃满内存导致系统卡死 | Rust 核心拆分为纯逻辑 crate（可脱离 Godot 用 `cargo test` 秒跑单元测试）和极薄的 `gdext` 绑定层；配置 `.cargo/config.toml` 限制并发编译线程数 |
| **Godot 4 macOS Metal 偶发驱动边界问题** | 极少数新版 Godot dev 分支在 Metal 上存在 fence 超时 bug | 锁定 **Godot 4.x 稳定 LTS/Stable 发布版**，不在开发期追 dev/beta 分支；保留一键切换 `Compatibility` 渲染器的回退配置 |
| **玩家在真终端乱敲危险命令（如 `rm -rf ~`）** | 毕竟接入了真实 shell | PTY 默认不提供任意宿主机路径访问（可选择**内置安全受限 Shell / 仅允许 Git + 沙盒白名单文件命令**，如 `git`, `ls`, `cat`, `echo`, `touch`, `mv`, `rm` 且路径锁定在沙盒目录内），兼顾真实 Git 完整度与绝对安全 |

---

## 10. 美术参考库、Shader 资源与已安装 OMP Skills

### 10.1 视觉与交互参考站（搭建视觉契约 / Moodboard）
- **游戏 UI 截图与动效库**：
  - [Game UI Database 2.0](https://www.gameuidatabase.com/)：重点参考 [Balatro](https://www.gameuidatabase.com/gameData.php?id=1935)（卡牌动效）、[Cobalt Core](https://www.gameuidatabase.com/gameData.php?id=2061)（科幻轨道与战场排版）、[Hades](https://gameuidatabase.com/gameData.php?id=534)（UI 质感）、[Card Crawl](https://www.gameuidatabase.com/gameData.php?id=396)
  - [Interface In Game](https://interfaceingame.com/games)：筛选 `Card Game` 与 `Indie` 观察真实 HUD 过场动效视频
- **Godot 4 卡牌 Shader**：
  - [Godot Shaders — Card 标签](https://godotshaders.com/shader-tag/card)（伪 3D 悬停倾斜 `card-tilt`、全息镭射高光 `2d-holographic-card-shader`、`balatro-card-hover`）
- **免费开源美术素材与色板**：
  - [Game-icons.net](https://game-icons.net/)（4,000+ 统一风格 SVG 图标，适合遗物/意图/卡面主视觉）
  - [Lospec Palette List](https://lospec.com/palette-list)（锁死 10–12 色主题色板，保证画面高级统一）
  - [Kenney.nl Assets](https://kenney.nl/assets)（CC0 九宫格 UI 框、桌游图标与基础音效）

### 10.2 本项目已安装的 OMP Skills（位于 `.omp/skills/`）
在 `git-spire/` 目录下启动 `omp` 时会自动发现以下 **20 个项目级原生 Skill**（优先级最高 `native:project`）：

- **Godot 4 核心（10 个）**：`godot-gdscript`、`godot-nodes-scenes`、`godot-signals-groups`、`godot-resources`、`godot-ui-control`、`godot-animation`、`godot-shaders`、`godot-audio`、`godot-gdscript-headless-testing`、`godot-export`
- **品类玩法架构（2 个）**：`card-game`、`roguelike`
- **画面、手感与工程规范（7 个）**：`game-ui-ux`、`game-feel`、`shader-programming`、`create-game-assets`、`audio-design`、`performance-optimization`、`save-systems`
- **参考图转 Godot 场景（1 个）**：`game-ui-image-to-godot`（支持将视觉稿切图并生成 Godot 4 `.tscn`/`.gd`）
