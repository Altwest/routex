#!/usr/bin/env ucode
// RouteX Smart DPI Lab — CLI / RPC Entrypoint

let dispatch = require("dpi_lab.dispatch");
let job_handlers = require("dpi_lab.job_handlers");
let cleanup = require("dpi_lab.cleanup");

let cmd = ARGV[0] || "overview";
if (cmd == "action") {
	let res = dispatch.handle_action(ARGV[1] || "{}");
	print(sprintf("%.2J\n", res));
	exit(res.success ? 0 : 1);
} else if (cmd == "run-job") {
	exit(job_handlers.execute_job(ARGV[1] || ""));
} else if (cmd == "stop") {
	let r = dispatch.with_schema(cleanup.stop_all_jobs(ARGV[1] || "routex_stop"));
	print(sprintf("%.2J\n", r));
	exit(r.success ? 0 : 1);
} else if (cmd == "boot-cleanup" || cmd == "cleanup") {
	let r = dispatch.with_schema(cleanup.run_boot_cleanup());
	print(sprintf("%.2J\n", r));
	exit(r.success ? 0 : 1);
} else if (cmd == "scheduler-tick") {
	let res = dispatch.handle_action('{"action":"scheduler_tick"}');
	print(sprintf("%.2J\n", res));
	exit(res.success ? 0 : 1);
} else if (cmd == "quick" || cmd == "full" || cmd == "smart") {
	let res = dispatch.handle_action(sprintf('{"action":"start_test","mode":"%s"}', cmd));
	print(sprintf("%.2J\n", res));
	exit(res.success ? 0 : 1);
} else {
	let res = dispatch.build_overview();
	print(sprintf("%.2J\n", res));
	exit(0);
}
