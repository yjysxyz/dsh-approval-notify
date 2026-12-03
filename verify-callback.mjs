// dsh-approval-notify 验证工具（不依赖 PowerShell）
//
// 作用：在 3098 端口起一个临时监听，模拟插件收到一次审批回调，
// 打印实际到达的请求行，用来验证「协议注册 → VBS → curl → 插件」这条链路。
// 用法：node verify-callback.mjs [port]
import { createServer } from "node:http";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

const port = Number(process.argv[2] ?? 3098);
const token = "verify-token-1234";
const id = "appr-verify-1";
const here = dirname(fileURLToPath(import.meta.url));
const handler = join(here, "approve-handler.vbs");

const server = createServer((req, res) => {
	let raw = "";
	req.on("data", (c) => { raw += c; });
	req.on("end", () => {
		res.writeHead(200, { "Content-Type": "text/plain" });
		res.end("ok");
		console.log(`RECEIVED ${req.method} ${req.url}`);
		const url = new URL(req.url, "http://127.0.0.1");
		const gotToken = url.searchParams.get("token");
		const gotId = url.searchParams.get("id");
		console.log(`  path=${url.pathname.replace(/\/+$/, "")} id=${gotId} token=${gotToken}`);
		console.log(`  token matches: ${gotToken === token}`);
		console.log(`  id matches   : ${gotId === id}`);
		server.close(() => process.exit(0));
	});
});

server.listen(port, "127.0.0.1", () => {
	const target = `dshapprove://approve/?id=${id}&token=${token}`;
	console.log(`# listening on ${port}, invoking handler with: ${target}`);
	spawnSync("wscript.exe", [handler, target], { windowsHide: true });
	console.log("# wscript returned; waiting for the callback…");
	setTimeout(() => {
		console.log("TIMEOUT: no callback arrived");
		server.close(() => process.exit(1));
	}, 15000);
});
