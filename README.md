# dsh-approval-buttons

> 包名 `dsh-approval-buttons`，GitHub 仓库沿用早期名字 `dsh-approval-notify`。本包**未发布到 npm**，用 GitHub 地址或本地目录安装。

在**桌面版**里，当应用退到后台（最小化 / 被其他窗口盖住）时：

- **审批请求**以 Windows 原生 toast 弹出，通知上带「同意 / 拒绝」两个按钮，点按钮即可完成审批，不必切回应用；
- **任务结束**（完成 / 出错）弹一条通知，带「回到界面」按钮，点一下窗口回到前台。

应用在前台时不打扰，一律交给应用内审批面板。

## 为什么需要它

桌面版的审批面板只在窗口可见时有用；窗口在后台时请求会一直挂着，任务停在那里。Windows 通知本身不支持自定义按钮，所以不能靠 Electron 的 `Notification`，必须直接构造 WinRT toast。

## 工作流程

审批请求：

```
approval/request（Host 侧瀑布事件）
  ├─ 应用在前台 → next()，交给应用内面板，不重复打扰
  └─ 应用在后台 → toast（同意 / 拒绝）
         │  点按钮
         ▼
   dshapprove://approve?id=..&token=..        （Windows 协议激活）
         ▼
   wscript 运行 approve-handler.vbs（无窗口）
         ▼
   curl → 127.0.0.1:3098/approve?id=..&token=..
         ▼
   以 allowed-once / rejected 结束本次审批
```

任务结束：

```
session/event turn/end（只处理顶层会话，delegationDepth = 0）
  ├─ completed → toast「任务完成」+「回到界面」
  └─ error     → toast「任务出错」+「回到界面」
         │  点按钮
         ▼
   dshapprove://focus → approve-handler.vbs → focus.ps1
         ▼
   Alt 解锁前台锁 → ShowWindow(SW_RESTORE) → BringWindowToTop → SetForegroundWindow
```

点通知**正文**（不是按钮）同样能回到界面——这条走 Windows 的 AUMID 激活器，与按钮机制无关。

## 组成

| 文件 | 作用 |
|---|---|
| `index.js` | Host 插件本体：监听 `approval/request` 与 `session/event`，本地回调端点，协议注册 |
| `toast.ps1` | 前台判定 + 用 WinRT 渲染 toast；按钮支持 `protocol` / `foreground` 两种 activationType |
| `focus.ps1` | 把主窗口拉回前台（Alt 解锁 + 还原 + 置顶 + SetForegroundWindow） |
| `approve-handler.vbs` | 协议处理器：`approve`/`reject` 回调 3098，`focus` 转给 `focus.ps1` |
| `cordis.patch.yml` | bundle 层：以插件方式安装时插入 `approval-notify` 行 |
| `setup.ps1` | 一次性注册：AUMID、`dshapprove://` 协议、正文点击激活器、可选 loopback 豁免 |
| `test-toast.ps1` | 不依赖真实审批，直接弹一条样本通知 |
| `verify-callback.mjs` | 链路自检：验证「协议 → VBS → curl → 插件」 |

## 安装

分两步：注册（机器级，一次）和安装（profile 级）。

### 1. 注册 AUMID 和协议（管理员 PowerShell，只需一次）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "D:\DeepSeek harness\plugins\dsh-approval-notify\setup.ps1"
```

它做的事（可重复运行，幂等）：

1. 注册 toast 的 AUMID `com.dsh.desktop`。**这是硬前提**：不注册的话 `CreateToastNotifier` 会报 `0x80073D54`，一条通知都弹不出来。
2. 把 `dshapprove://` 指向本目录的 `approve-handler.vbs`。
3. 注册正文点击的激活器（`CustomActivator` + `AppID` 下的 exe），让点通知正文能回到应用。
4. 可选：给该 AUMID 加 WebView2 loopback 豁免（`-SkipLoopback` 跳过）。

> 它**不再**改 profile。早期版本会往 `profiles\node_modules` 建 junction、往 profile 的 `cordis.patch.yml` 插手写行；那套做法与插件管理器冲突，现在只在显式传 `-LegacyProfileWiring` 时才执行。正常安装请用下一步。

### 2. 安装插件（推荐：插件管理器）

**插件 → 添加插件**，两种写法：

- **GitHub 地址**：`https://github.com/yjysxyz/dsh-approval-notify`（换机时推荐）
- **本地目录**：`D:\DeepSeek harness\plugins\dsh-approval-notify`

用本地目录安装时以 `link:` 方式接入 profile（`profiles\desktop\node_modules\dsh-approval-buttons` 是指向本目录的 junction），改源码即时生效；用 GitHub 地址则是复制安装，改完要重装。

> 包名 `dsh-approval-buttons` **未发布到 npm**：npm 上已有一个同名的 `dsh-approval-notify`，但它出自他人、是另一个插件，按那个名字安装会装错东西，所以这里坚持用 GitHub 地址。

装完在「插件」列表里可见，可停用 / 启用 / 卸载。

### 3. 重启桌面版

让 profile 重新组合、插件重新加载。

## 换一台机器

1. **注册**（管理员，一次）：

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File <克隆下来的目录>\setup.ps1
   ```

   它会按当前机器重新注册 AUMID、协议和激活器——这些是机器级状态，不随仓库走。

2. **安装**：插件 → 添加插件，填 GitHub 地址
   `https://github.com/yjysxyz/dsh-approval-notify`（或本地目录）。

   装完重启桌面版。

> 从 GitHub 安装是**复制**进 profile，之后改仓库源码不会自动生效，需要重装；本机开发时用本地目录 `link:` 安装更方便。

### 发布到仓库

仓库根目录就是包根（`package.json` + `cordis.patch.yml`），直接推上去即可：

```powershell
git remote add origin https://github.com/yjysxyz/dsh-approval-notify.git
git branch -M main
git push -u origin main
```

`node_modules/`、诊断日志、`*.bak-*` 已在 `.gitignore` 里。

> DSH 官方插件市场（Discover）需要官方收录，个人插件走 GitHub 地址即可安装，不必等收录。

## 验证

1. 先确认能弹通知（不依赖审批）：

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File "D:\DeepSeek harness\plugins\dsh-approval-notify\test-toast.ps1" -SkipForeground
   ```

   打印 `verdict : SHOWN` 并看到右下角带「同意 / 拒绝」的通知 → 渲染正常。
   报 `0x80073D54` → AUMID 没注册，或当前进程不是 Medium 完整性。

   > 必须在 **Medium 完整性**的进程里跑。受限 shell（Low）即使已注册 AUMID 也会报 `0x80073D54`，这是通知平台对调用进程的要求。

2. 自检回调链路：`node verify-callback.mjs 3098`，期望收到 `GET /approve?id=..&token=..` 且 `token matches: true`。

3. 端到端：把窗口切到后台 → 触发一个需要审批的操作 → 点通知上的「同意」。
   诊断日志：`%USERPROFILE%\.dsh\approval-notify.log`。

## 配置

在插件配置（或 profile patch 的 `config` 下）改：

| 键 | 默认值 | 说明 |
|---|---|---|
| `listenPort` | `3098` | 协议回调监听端口（仅 127.0.0.1） |
| `approveTimeoutSeconds` | `300` | 等按钮决定的秒数，超时交回应用内 UI |
| `approvalTitle` | `DeepSeek Harness 需要审批` | 审批通知标题 |
| `doneTitle` | `DeepSeek Harness 任务完成` | 正常结束通知标题 |
| `errorTitle` | `DeepSeek Harness 任务出错` | 出错通知标题 |
| `returnToAppLabel` | `回到界面` | 任务结束通知上按钮的文案 |
| `appId` | `com.dsh.desktop` | toast 的 AUMID，必须与注册的一致 |
| `foregroundMatch` | `DeepSeek Harness` | 前台判定用的可执行文件路径子串 |
| `notifyCompleted` / `notifyErrors` | `true` | 任务结束 / 出错是否弹通知 |
| `logFile` | `%USERPROFILE%\.dsh\approval-notify.log` | 置空可关闭日志；默认在用户目录，换机不用改 |
| `powerShellCommand` | `powershell` | 想用 PowerShell 7 可改成 `pwsh` |

## 已实测确认（2026-12-03，桌面版 0.2.2-rc.5）

| 项 | 结果 |
|---|---|
| AUMID 注册后能从 Medium 完整性进程弹 toast | ✅ `test-toast.ps1` 返回 `SHOWN`，中文正常 |
| 低完整性进程弹不出 toast | ✅ 报 `0x80073D54`（平台限制，非插件问题） |
| 插件以 bundle 方式安装并被 profile 解析 | ✅ `installed: true`、`fiberPhase: active` |
| 后台审批：toast → 点「同意」→ 审批通过 | ✅ 日志 `shown=shown → callback know=true → allowed-once` |
| 前台不打扰 | ✅ 日志 `shown=front`，交给应用内面板 |
| 完成通知上的「回到界面」 | ✅ 日志 `vbs focus: rc=0`，窗口从最小化还原并拿到前台 |
| 点通知正文回前台 | ✅ 走 AUMID 激活器 |

## 已知边界与约束

- **两个脚本必须保持纯 ASCII**：`approve-handler.vbs` 和 `focus.ps1`。WSH 与 PowerShell 5.1 都会把无 BOM 文件按 ANSI 解析，中文注释会直接撑破语法（踩过：插件能加载但按钮永远回调不到）。
- **改 `index.js` 要重启桌面版**才会重新加载；`toast.ps1` / `focus.ps1` / `approve-handler.vbs` 是每次调用重新读，改完立即生效。
- `activationType="foreground"` 的按钮对本应用**无效**（实测点按无反应），所以「回到界面」走的是 `protocol` → `focus.ps1`。
- 协议未注册时：通知能弹，但按钮点不动；应用内审批面板始终正常，超时也会交回面板。
- 前台判定失败时**按后台处理**——多弹一条通知，好过漏掉一次审批；应用内面板仍保留所有权，不会双重审批。
- 回调带**每请求随机 token**，本机其他程序即使知道端口和 id 也伪造不了「同意」；只接受 `allowed-once` / `rejected`。
- 子进程不能用管道 stdio 启动（受限宿主会返回 `EPERM`），所以插件与 toast 脚本之间用临时文件传参和取值。
- 端口 3098 只能有一个实例；若日志出现 `EADDRINUSE`，说明同时装了两份（例如手工接入 + 管理器安装）。

## 排障

| 现象 | 先看 |
|---|---|
| 完全没弹 | `0x80073D54` → AUMID 未注册 / 进程完整性不够；或日志里 `shown=front`（判定为前台） |
| 通知弹了但按钮没反应 | `dshapprove://` 是否指向当前目录的 `approve-handler.vbs`；脚本是否是纯 ASCII |
| 点「同意」后挂住 | 3098 是否有监听、日志里 `callback ... known=false`（旧实例占着端口） |
| 「回到界面」没反应 | 日志 `vbs focus: rc=`：`2` = 没找到主窗口，`1` = 前台锁未解开，`0` = 成功 |
| 插件加载失败 | 检查 `@deepseek-ai/schemastery` 能否从插件目录解析（`link:` 安装通常交给 profile 共享依赖） |

## 许可证

MIT，见 [LICENSE](LICENSE)。
