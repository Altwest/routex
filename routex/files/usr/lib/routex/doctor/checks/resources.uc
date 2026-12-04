#!/usr/bin/env ucode

let fs = require("fs");
let storage = require("core.storage");
let lib = require("doctor.lib.common");

const LOW_RAM_KB = 16384;       // 16 MiB
const CRIT_RAM_KB = 8192;       // 8 MiB
const LOW_DISK_BYTES = 1048576; // 1 MiB
const CRIT_DISK_BYTES = 262144; // 256 KiB
const MAX_TEMP_BYTES = 2097152; // 2 MiB of stale temp files

function read_meminfo() {
	let raw = fs.readfile("/proc/meminfo") || "";
	let total_kb = 0, avail_kb = 0, free_kb = 0;
	for (let line in split(raw, "\n")) {
		let m;
		if ((m = match(line, /^MemTotal:[ \t]+([0-9]+)/)) != null)
			total_kb = int(m[1], 10);
		else if ((m = match(line, /^MemAvailable:[ \t]+([0-9]+)/)) != null)
			avail_kb = int(m[1], 10);
		else if ((m = match(line, /^MemFree:[ \t]+([0-9]+)/)) != null)
			free_kb = int(m[1], 10);
	}
	return {
		total_kb,
		available_kb: avail_kb > 0 ? avail_kb : free_kb,
		free_kb
	};
}

function read_loadavg() {
	let raw = lib.trim_str(fs.readfile("/proc/loadavg") || "");
	let parts = split(raw, /[ \t]+/);
	return length(parts) >= 3 ? (parts[0] + " " + parts[1] + " " + parts[2]) : raw;
}

function count_stale_temp_files() {
	let patterns = [
		"/tmp/sing-box/*.tmp",
		"/tmp/sing-box/*.log",
		"/var/run/routex/*.tmp",
		"/var/run/routex/ui-state/*.tmp",
		"/tmp/routex-*.tmp"
	];
	let count = 0;
	let total_bytes = 0;
	for (let pat in patterns) {
		for (let p in fs.glob(pat)) {
			let st = fs.stat(p);
			if (st && st.type == "file") {
				count++;
				total_bytes += int(st.size || 0);
			}
		}
	}
	return { count, total_bytes };
}

function count_zombie_processes() {
	let zombies = [];
	for (let p in fs.glob("/proc/[0-9]*/stat")) {
		let raw = fs.readfile(p);
		if (!raw) continue;
		let end = rindex(raw, ")");
		if (end < 0) continue;
		let rest = lib.trim_str(substr(raw, end + 1));
		if (length(rest) > 0 && substr(rest, 0, 1) == "Z") {
			let sp = index(raw, " ");
			let pid = sp > 0 ? substr(raw, 0, sp) : "?";
			push(zombies, pid);
		}
	}
	return zombies;
}

function run_check(mode) {
	let issues = [];
	let mem = read_meminfo();
	let loadavg = read_loadavg();
	let root_path = lib.file_exists("/overlay") ? "/overlay" : "/";
	let disk_avail = storage.available_bytes(root_path);
	let tmp_avail = storage.available_bytes("/tmp");
	let stale = count_stale_temp_files();
	let zombies = count_zombie_processes();

	// Allow test override via env var for low disk scenario testing
	let env_min_disk = getenv("ROUTEX_DOCTOR_TEST_DISK_AVAIL");
	if (env_min_disk != null && match(env_min_disk, /^[0-9]+$/))
		disk_avail = int(env_min_disk, 10);

	let meta = {
		ram_total_kb: mem.total_kb,
		ram_available_kb: mem.available_kb,
		disk_path: root_path,
		disk_available_bytes: disk_avail,
		tmp_available_bytes: tmp_avail,
		loadavg,
		stale_temp_count: stale.count,
		stale_temp_bytes: stale.total_bytes,
		zombie_count: length(zombies)
	};

	// 1. Free disk space check
	if (disk_avail >= 0 && disk_avail < LOW_DISK_BYTES) {
		let is_crit = disk_avail < CRIT_DISK_BYTES;
		push(issues, lib.make_issue({
			id: "res_low_disk_space",
			code: "RES_LOW_DISK_SPACE",
			category: "resources",
			title: is_crit ? "Критически мало свободного места на диске" : "Мало свободного места на диске",
			description: "На разделе " + root_path + " осталось всего " + int(disk_avail / 1024) + " KiB свободного места.",
			severity: is_crit ? "critical" : "warning",
			cause: "Накопление старых резервных копий, журналов или временных файлов на flash-памяти роутера.",
			proposed_fix: "Безопасно очистить устаревшие временные файлы, старые логи и лишние резервные копии Doctor (пользовательские конфигурации не удаляются).",
			safety_level: 1,
			fix_action: "res_cleanup_temp",
			details: "Path: " + root_path + "\nAvailable bytes: " + disk_avail + "\nStale temp files: " + stale.count + " (" + stale.total_bytes + " bytes)"
		}));
	}

	// 2. Free RAM check
	if (mem.total_kb > 0 && mem.available_kb < LOW_RAM_KB) {
		let is_crit = mem.available_kb < CRIT_RAM_KB;
		push(issues, lib.make_issue({
			id: "res_low_ram",
			code: "RES_LOW_RAM",
			category: "resources",
			title: is_crit ? "Критически мало свободной оперативной памяти" : "Низкий запас свободной оперативной памяти",
			description: "Доступно " + int(mem.available_kb / 1024) + " MiB из " + int(mem.total_kb / 1024) + " MiB ОЗУ.",
			severity: is_crit ? "error" : "warning",
			cause: "Большие списки маршрутизации (rule-set) или высокая нагрузка других сервисов роутера.",
			proposed_fix: "Очистить временные файлы в /tmp и уменьшить количество активных списков/подписок.",
			safety_level: 1,
			fix_action: "res_cleanup_temp",
			details: "MemTotal: " + mem.total_kb + " kB\nMemAvailable: " + mem.available_kb + " kB\nLoadAvg: " + loadavg
		}));
	}

	// 3. Stale temp files check
	if (stale.count > 0 && (stale.total_bytes > MAX_TEMP_BYTES || stale.count >= 5)) {
		push(issues, lib.make_issue({
			id: "res_stale_temp_files",
			code: "RES_STALE_TEMP_FILES",
			category: "resources",
			title: "Обнаружены устаревшие временные файлы RouteX",
			description: "Найдено " + stale.count + " временных файлов RouteX общим размером " + int(stale.total_bytes / 1024) + " KiB.",
			severity: "warning",
			cause: "Прерванные операции обновления или логирования оставили временные файлы.",
			proposed_fix: "Безопасно удалить устаревшие временные файлы RouteX.",
			safety_level: 1,
			fix_action: "res_cleanup_temp",
			details: "Stale files: " + stale.count + "\nTotal bytes: " + stale.total_bytes
		}));
	}

	// 4. Excessive zombie processes
	if (length(zombies) >= 5) {
		push(issues, lib.make_issue({
			id: "res_zombie_processes",
			code: "RES_ZOMBIE_PROCESSES",
			category: "resources",
			title: "Обнаружены зависшие (zombie) процессы",
			description: "В системе обнаружено " + length(zombies) + " zombie-процессов.",
			severity: "warning",
			cause: "Дочерние процессы не были корректно завершены родительским сервисом.",
			proposed_fix: "Проверьте список процессов и при необходимости перезапустите проблемный сервис.",
			safety_level: 4,
			details: "Zombie PIDs: " + join(", ", zombies)
		}));
	}

	let status = "ok";
	for (let iss in issues) {
		if (iss.severity == "critical" || iss.severity == "error")
			status = "error";
		else if (status == "ok" && iss.severity == "warning")
			status = "warning";
	}

	return { category: "resources", status, meta, issues };
}

return { run_check, read_meminfo, read_loadavg };
