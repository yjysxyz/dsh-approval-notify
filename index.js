// dsh-approval-notify — Windows 右下角原生 toast，可直接在弹窗上审批。
//
// 解决的问题：应用在后台（最小化/被遮挡）时，审批请求只显示在应用内的
// 审批面板里，用户看不见。本插件把审批请求做成 Windows 原生 toast 通知，
// 通知上带「同意 / 拒绝」按钮，点按钮即可完成审批，不需要切回应用。
//
// 工作机制：
//   1. 监听宿主的 `approval/request` 瀑布事件（Host 侧应答者）。
//   2. 先判断应用窗口是否在前台：
//        - 在前台 → 不弹 toast，调用 next() 交给应用内审批 UI（不重复打扰）。
//        - 在后台 → 用 PowerShell + WinRT 弹带按钮的 toast，并接管这次审批。
//   3. toast 的按钮用 `dshapprove://approve?id=...` 自定义协议触发。
//      协议在 HKCU 注册，指向本目录下的 approve-handler.vbs（wscript 运行，
//      无窗口闪烁）；VBS 用 curl 静默回调本插件监听的 127.0.0.1 端口。
//   4. 按钮回调到达 → 以 allowed-once / rejected 结束等待，审批立即生效。
//   5. 超时或用户回到前台 → 交给应用内 UI 决定（避免死锁）。
//
// 安全约束（重要）：
//   - 监听端口只绑定 127.0.0.1，且回调必须带上本次审批的随机 token，
//     否则任何本机程序都能伪造"同意"。
//   - 判定失败一律回退到 fail-closed：交给应用内 UI，绝不静默放行。

import { spawn, execFileSync } from "node:child_process";
import { createServer } from "node:http";
import { appendFileSync, writeFileSync, readFileSync, rmSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import { randomBytes } from "node:crypto";
import z from "@deepseek-ai/schemastery";

const name = "approval-notify";

/** 不依赖任何服务：只监听宿主上下文上的事件。 */
const inject = [];

/** 默认日志位置：用户目录下，换机不需要改配置。 */
const DEFAULT_LOG_FILE = join(homedir(), ".dsh", "approval-notify.log");

const Config = z.object({
	/** 协议处理器回调本插件所用的本地端口（仅监听 127.0.0.1）。 */
	listenPort: z.number().default(3098),
	/** 等待 toast 按钮决定的秒数，超时后交给应用内 UI。 */
	approveTimeoutSeconds: z.number().default(300),
	/** 审批 toast 标题。 */
	approvalTitle: z.string().default("DeepSeek Harness 需要审批"),
	/** 任务正常结束的 toast 标题。 */
	doneTitle: z.string().default("DeepSeek Harness 任务完成"),
	/** 任务出错的 toast 标题。 */
	errorTitle: z.string().default("DeepSeek Harness 任务出错"),
	/** toast 归属的 AppUserModelID（与开始菜单快捷方式上的 AUMID 一致）。 */
	appId: z.string().default("com.dsh.desktop"),
	/** 前台判定：可执行文件路径需包含该子串（不区分大小写），空串则不按路径判断。 */
	foregroundMatch: z.string().default("DeepSeek Harness"),
	/** 任务完成时是否弹通知。 */
	notifyCompleted: z.boolean().default(true),
	/** 任务出错时是否弹通知。 */
	notifyErrors: z.boolean().default(true),
	/** 任务结束通知上「回到界面」按钮的文案。 */
	returnToAppLabel: z.string().default("回到界面"),
	/** 诊断日志路径；置空则关闭日志。 */
	logFile: z.string().default(DEFAULT_LOG_FILE),
	/** 调用 toast.ps1 的 PowerShell 可执行文件（Windows PowerShell 5.1 已足够）。 */
	powerShellCommand: z.string().default("powershell")
});

function apply(ctx, config) {
	const port = Math.max(1, Number(config.listenPort) || 3098);
	const timeoutMs = Math.max(1, Number(config.approveTimeoutSeconds) || 300) * 1000;
	const appId = String(config.appId);
	const logFile = config.logFile ? String(config.logFile) : "";

	function log(message) {
		if (!logFile) return;
		try {
			appendFileSync(logFile, `${new Date().toISOString()} ${message}\n`);
		} catch {
			/* 日志失败不影响功能 */
		}
	}

	const here = dirname(fileURLToPath(import.meta.url));
	const handlerPath = join(here, "approve-handler.vbs");
	const toastScriptPath = join(here, "toast.ps1");

	/** 待决定的 toast：id -> { resolve, token }。 */
	const pending = new Map();
	let seq = 0;

	// ── 注册 dshapprove:// 协议（HKCU，幂等）─────────────────────────────
	// 只在路径变化时改写，避免每次启动都动注册表。
	try {
		const command = `wscript.exe "${handlerPath}" "%1"`;
		const current = execFileSync(
			"reg",
			["query", "HKCU\\Software\\Classes\\dshapprove\\shell\\open\\command", "/ve"],
			{ encoding: "utf8", windowsHide: true }
		);
		if (!current.includes(command)) {
			execFileSync("reg", ["add", "HKCU\\Software\\Classes\\dshapprove", "/ve", "/d", "URL:DSHApprove", "/f"], { windowsHide: true });
			execFileSync("reg", ["add", "HKCU\\Software\\Classes\\dshapprove", "/v", "URL Protocol", "/d", "", "/f"], { windowsHide: true });
			execFileSync("reg", ["add", "HKCU\\Software\\Classes\\dshapprove\\shell\\open\\command", "/ve", "/d", command, "/f"], { windowsHide: true });
			log(`protocol registered -> ${command}`);
		}
	} catch (error) {
		// 注册失败仍然可用：前台审批 UI 不受影响，只是后台 toast 按钮点不动。
		ctx.logger?.warn?.(`approval-notify: 协议注册失败: ${String(error)}`);
		log(`protocol registration failed: ${String(error)}`);
	}

	// ── 本地回调端点：协议处理器用 curl 打这里 ────────────────────────────
	const server = createServer((req, res) => {
		res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8" });
		try {
			const url = new URL(req.url ?? "/", "http://127.0.0.1");
			const path = url.pathname.replace(/\/+$/, "");
			const id = url.searchParams.get("id");
			const token = url.searchParams.get("token");

			// 窗口重新获得焦点：把挂起的决定交还应用内 UI。
			if (path === "/focused") {
				const count = pending.size;
				for (const [key, entry] of [...pending.entries()]) {
					pending.delete(key);
					entry.resolve("delegate");
				}
				log(`focused: ${count} pending approval(s) delegated to UI`);
				res.end("ok");
				return;
			}

			log(`callback ${req.method} ${path} id=${id} known=${id !== null && pending.has(id)}`);
			if (id !== null && pending.has(id)) {
				const entry = pending.get(id);
				// token 必须匹配，防止本机其它程序伪造审批结果。
				if (token !== entry.token) {
					log(`callback id=${id} rejected: bad token`);
					res.end("bad token");
					return;
				}
				pending.delete(id);
				if (path === "/approve") {
					log(`approve id=${id} -> allowed-once`);
					entry.resolve("allowed-once");
				} else if (path === "/reject") {
					log(`reject id=${id} -> rejected`);
					entry.resolve("rejected");
				} else {
					log(`unknown action id=${id} -> delegate`);
					entry.resolve("delegate");
				}
			}
			res.end("ok");
		} catch (error) {
			log(`callback error: ${String(error)}`);
			res.end("ok");
		}
	});
	// 端口可能在插件热替换时被上一个实例短暂占用（EADDRINUSE），
	// 所以监听失败不是致命错误：退避重试几次，直到旧实例真正关闭。
	let listenRetries = 0;
	const MAX_LISTEN_RETRIES = 6;
	function startListening() {
		server.listen(port, "127.0.0.1", () => {
			ctx.logger?.info?.(`approval-notify: 回调端点 127.0.0.1:${port}`);
		});
	}
	startListening();
	server.on("error", (error) => {
		if (error?.code === "EADDRINUSE" && listenRetries < MAX_LISTEN_RETRIES) {
			listenRetries += 1;
			log(`listen busy, retry ${listenRetries}/${MAX_LISTEN_RETRIES}`);
			setTimeout(startListening, 500 * listenRetries);
			return;
		}
		ctx.logger?.warn?.(`approval-notify: 端口监听失败: ${String(error)}`);
		log(`listen failed: ${String(error)}`);
	});
	ctx.on("dispose", () => {
		try {
			server.close();
			server.closeAllConnections?.();
		} catch { /* 已关闭 */ }
	});

	/**
	 * 调用 toast.ps1：先做前台判定，非前台时弹 toast。
	 * 载荷与结论都走临时文件（而不是管道）：受限宿主会拒绝带管道的子进程
	 * （named pipe EPERM），文件通道在受限与不受限环境下都可用。
	 * @returns 'shown' 已弹出 | 'front' 应用在前台 | null 脚本失败
	 */
	function showToast({ title, body, actions }) {
		return new Promise((resolve) => {
			const stamp = `${process.pid}-${Date.now()}-${++seq}`;
			const payloadFile = join(tmpdir(), `dsh-toast-${stamp}.json`);
			const resultFile = join(tmpdir(), `dsh-toast-${stamp}.txt`);
			const cleanup = () => {
				for (const file of [payloadFile, resultFile, `${resultFile}.tmp`]) {
					try { rmSync(file, { force: true }); } catch { /* 清理失败无所谓 */ }
				}
			};

			try {
				writeFileSync(payloadFile, JSON.stringify({
					appId,
					foregroundMatch: String(config.foregroundMatch),
					title,
					body,
					actions: actions ?? []
				}), "utf8");
			} catch (error) {
				log(`payload write failed: ${String(error)}`);
				cleanup();
				resolve(null);
				return;
			}

			const child = spawn(
				String(config.powerShellCommand),
				[
					"-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
					"-File", toastScriptPath,
					"-PayloadFile", payloadFile,
					"-ResultFile", resultFile
				],
				{ windowsHide: true, stdio: "ignore" }
			);

			const settle = (verdict) => {
				cleanup();
				resolve(verdict);
			};

			child.on("error", (error) => {
				log(`toast spawn failed: ${String(error)}`);
				settle(null);
			});
			child.on("close", (code) => {
				let verdict = "";
				try {
					verdict = readFileSync(resultFile, "utf8").trim();
				} catch { /* 无结论文件 */ }
				if (verdict.startsWith("SHOWN")) return settle("shown");
				if (verdict.startsWith("FRONT")) return settle("front");
				log(`toast failed code=${code} verdict=${verdict.slice(0, 300)}`);
				settle(null);
			});
		});
	}

	// ── 审批请求 ─────────────────────────────────────────────────────────
	ctx.on("approval/request", async (req, next) => {
		try {
			const tool = req?.toolName ?? "未知工具";
			// displayReason 是本地化展示文案（en/zh/...），优先用它，其次用 reason。
			const display = req?.displayReason;
			const reason = display ? (display.zh ?? display.en ?? "") : (req?.reason ?? "");
			const id = `appr-${Date.now()}-${++seq}`;
			const token = randomBytes(16).toString("hex");

			const actions = [
				{
					content: "同意",
					arguments: `dshapprove://approve?id=${id}&token=${token}`
				},
				{
					content: "拒绝",
					arguments: `dshapprove://reject?id=${id}&token=${token}`
				}
			];

			// 请求本身可能被取消（用户中断/回合结束）：及时收尾，避免悬挂。
			if (req?.signal?.aborted) return next();

			const body = reason ? `工具：${tool}\n${reason}` : `工具：${tool}`;
			const shown = await showToast({ title: String(config.approvalTitle), body, actions });
			log(`approval id=${id} tool=${tool} shown=${shown}`);

			if (shown !== "shown") return next();

			return await new Promise((resolve) => {
				let settled = false;
				const onAbort = () => settle("delegate");
				function settle(outcome) {
					if (settled) return;
					settled = true;
					pending.delete(id);
					clearTimeout(timer);
					req?.signal?.removeEventListener?.("abort", onAbort);
					// delegate = 这次不由本插件作答，交回瀑布的下一个应答者（应用内 UI）。
					if (outcome === "delegate") resolve(next());
					else resolve(outcome);
				}
				const timer = setTimeout(() => {
					log(`timeout id=${id} -> delegate to UI`);
					settle("delegate");
				}, timeoutMs);
				req?.signal?.addEventListener?.("abort", onAbort, { once: true });
				pending.set(id, { token, resolve: settle });
			});
		} catch (error) {
			ctx.logger?.warn?.(`approval-notify: ${String(error)}`);
			return next();
		}
	});

	// ── 任务结束通知（仅顶层会话，不打扰子代理）─────────────────────────
	ctx.on("session/event", (session, event) => {
		if (event?.type !== "turn/end") return;
		const reason = event.data?.reason?.kind;
		if (reason !== "completed" && reason !== "error") return;
		const depth = session?.header?.delegationDepth;
		if (depth !== undefined && depth > 0) return;
		if (reason === "completed" && !config.notifyCompleted) return;
		if (reason === "error" && !config.notifyErrors) return;

		const title = reason === "completed" ? String(config.doneTitle) : String(config.errorTitle);
		const body = reason === "completed" ? "任务已完成。" : "任务执行出错。";
		// 「回到界面」走自定义协议：系统的 protocol 激活会把处理器拉到前台并
		// 授予前台权限，由 approve-handler.vbs 在本进程内 AppActivate 主窗口。
		// （曾试过 activationType="foreground" 按钮，对注册了 CustomActivator
		// 的桌面应用不触发窗口激活，实测点按无效。）
		const backAction = [{
			content: String(config.returnToAppLabel),
			arguments: "dshapprove://focus"
		}];
		showToast({ title, body, actions: backAction }).catch(() => {});
	});
}

export { Config, apply, inject, name };
