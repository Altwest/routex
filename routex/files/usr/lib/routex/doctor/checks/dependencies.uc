#!/usr/bin/env ucode

let fs = require("fs");
let lib = require("doctor.lib.common");

function detect_pkg_manager() {
	if (lib.command_exists("apk"))
		return "apk";
	if (lib.command_exists("opkg"))
		return "opkg";
	return "none";
}

function pkg_installed(pkg_mgr, pkg_name) {
	if (pkg_mgr == "apk")
		return lib.run_args([ "apk", "info", "-e", pkg_name ], 4).status == 0;
	if (pkg_mgr == "opkg") {
		let res = lib.run_cmd("opkg list-installed " + lib.shell_quote(pkg_name) + " 2>/dev/null", 4);
		return res.status == 0 && index(res.output, pkg_name + " - ") >= 0;
	}
	return false;
}

function repo_reachable(pkg_mgr) {
	if (pkg_mgr == "apk") {
		let res = lib.run_cmd("apk search -q busybox 2>/dev/null", 5);
		return res.status == 0 && lib.trim_str(res.output) != "";
	}
	if (pkg_mgr == "opkg") {
		let lists = fs.glob("/var/opkg-lists/*");
		return type(lists) == "array" && length(lists) > 0;
	}
	return false;
}

function run_check(mode) {
	let issues = [];
	let pkg_mgr = detect_pkg_manager();
	let meta = {
		package_manager: pkg_mgr,
		repo_available: false,
		checked: [],
		missing_binaries: [],
		missing_packages: []
	};

	// Required binaries & corresponding OpenWrt packages actually used by RouteX (from routex/Makefile)
	let required_bins = [
		{ bin: "nft", pkg: "nftables", label: "nftables (nft)" },
		{ bin: "ip", pkg: "ip-full", label: "ip-full (ip)" },
		{ bin: "curl", pkg: "curl", label: "curl", alt_bin: "wget" },
		{ bin: "dig", pkg: "bind-dig", label: "bind-dig (dig)", alt_bin: "nslookup" },
		{ bin: "ucode", pkg: "ucode", label: "ucode" }
	];

	for (let dep in required_bins) {
		let present = lib.command_exists(dep.bin);
		let alt_present = dep.alt_bin ? lib.command_exists(dep.alt_bin) : false;
		push(meta.checked, {
			name: dep.pkg,
			binary: dep.bin,
			present: present || alt_present,
			exact_present: present
		});
		if (!present && !alt_present) {
			push(meta.missing_binaries, dep.label);
			push(meta.missing_packages, dep.pkg);
		} else if (!present && alt_present && (dep.bin == "curl" || dep.bin == "dig")) {
			push(meta.missing_packages, dep.pkg);
		}
	}

	// Required OpenWrt packages checked via apk/opkg (coreutils-base64, kmod-*, etc.)
	let required_pkgs = [
		"coreutils-base64",
		"ip-full",
		"ca-bundle",
		"kmod-nft-tproxy",
		"kmod-nft-nat",
		"kmod-tun",
		"kmod-inet-diag",
		"kmod-netlink-diag"
	];
	if (pkg_mgr != "none") {
		for (let rpkg in required_pkgs) {
			let inst = pkg_installed(pkg_mgr, rpkg);
			push(meta.checked, { name: rpkg, binary: "", present: inst, exact_present: inst });
			if (!inst && index(meta.missing_packages, rpkg) < 0)
				push(meta.missing_packages, rpkg);
		}
	} else {
		// Fallback check for CA bundle if no package manager
		if (!lib.file_exists("/etc/ssl/certs/ca-certificates.crt") && !lib.file_exists("/etc/ssl/cert.pem")) {
			if (index(meta.missing_packages, "ca-bundle") < 0)
				push(meta.missing_packages, "ca-bundle");
		}
	}

	if (mode == "full" && pkg_mgr != "none")
		meta.repo_available = repo_reachable(pkg_mgr);

	if (length(meta.missing_packages) > 0) {
		let pkg_list = join(", ", meta.missing_packages);
		push(issues, lib.make_issue({
			id: "deps_missing_packages",
			code: "DEPS_MISSING_PACKAGES",
			category: "dependencies",
			title: "Отсутствуют необходимые системные зависимости",
			description: "Для полноценной работы RouteX не хватает пакетов: " + pkg_list + ".",
			severity: length(meta.missing_binaries) > 0 ? "error" : "warning",
			cause: "Пакеты не были установлены или были удалены при обновлении прошивки OpenWrt.",
			proposed_fix: "Установить отсутствующие пакеты (" + pkg_list + ") через " + pkg_mgr + " после вашего подтверждения.",
			safety_level: pkg_mgr != "none" ? 3 : 4,
			fix_action: pkg_mgr != "none" ? "deps_install_packages" : "",
			fix_params: { packages: meta.missing_packages, package_manager: pkg_mgr },
			confirm_summary: "Будут установлены следующие пакеты через " + pkg_mgr + ": " + pkg_list + ". Продолжить?",
			details: "Package manager: " + pkg_mgr + "\nMissing packages: " + pkg_list + "\nMissing binaries: " + (length(meta.missing_binaries) > 0 ? join(", ", meta.missing_binaries) : "none")
		}));
	}

	let status = "ok";
	for (let iss in issues) {
		if (iss.severity == "critical" || iss.severity == "error")
			status = "error";
		else if (status == "ok" && iss.severity == "warning")
			status = "warning";
	}

	return { category: "dependencies", status, meta, issues };
}

return { run_check, detect_pkg_manager };
