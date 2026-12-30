// Structured update & error diagnostics presenter for RouteX LuCI UI.
// Pure ES/DOM helpers (no browser extensions, no innerHTML, zero ACL changes).

const ROUTEX_UPDATE_UI_STATUSES = [
	"idle",
	"downloading",
	"parsing",
	"validating",
	"staging",
	"publishing",
	"reloading",
	"applied",
	"failed",
	"rollback",
	"degraded"
];

const ROUTEX_ACTIVE_UPDATE_STATUSES = new Set([
	"downloading",
	"parsing",
	"validating",
	"staging",
	"publishing",
	"reloading",
	"rollback"
]);

function rxRedactSensitiveText(input) {
	let text = input == null ? "" : String(input);
	if (!text)
		return "";
	text = text.replace(/\b(vless|vmess|trojan|ss|ssr|hysteria2|hysteria|tuic|wireguard):\/\/[^\s"'<>]+/gi, "[REDACTED_URI]");
	text = text.replace(/\b(https?:\/\/)([^/\s"'<>@]+@)?([A-Za-z0-9._:\[\]-]+)(\/[^\s"'<>]*)?/gi, (_, scheme, _auth, host, rest) => {
		return rest && rest.length > 1 ? `${scheme}${host}/[REDACTED]` : `${scheme}${host}`;
	});
	text = text.replace(/\bBearer\s+[A-Za-z0-9._~+/=-]+/gi, "Bearer [REDACTED]");
	text = text.replace(/\b(token|secret|password|passwd|private_key|pre_shared_key|uuid|key|auth)\s*([=:])\s*[^\s&;,"'<>]+/gi, "$1$2[REDACTED]");
	return text;
}

function rxNormalizeUpdateStatus(raw) {
	const d = raw && typeof raw === "object" ? raw : {};
	const explicit = String(d.ui_status || d.status || "").trim().toLowerCase();
	const stage = String(d.stage || "").trim().toLowerCase();
	const rollback = String(d.rollback || "").trim().toLowerCase();
	const lockStatus = String(d.lock_status || "").trim().toLowerCase();

	if (ROUTEX_UPDATE_UI_STATUSES.includes(explicit))
		return explicit;

	if (explicit === "ok" || explicit === "success") {
		if (d.desired_matches_applied === false)
			return "degraded";
		return d.applied_generation_id || d.generation_id ? "applied" : "idle";
	}

	if (rollback === "in_progress")
		return "rollback";

	if (explicit === "running" || explicit === "in_progress" || lockStatus === "waiting") {
		if (stage === "download" || stage === "downloading") return "downloading";
		if (stage === "parse" || stage === "parsing") return "parsing";
		if (stage === "validate" || stage === "validating" || stage === "checksum") return "validating";
		if (stage === "stage" || stage === "staging") return "staging";
		if (stage === "nft_publish" || stage === "publish" || stage === "publishing") return "publishing";
		if (stage === "service_reload" || stage === "reload" || stage === "reloading") return "reloading";
		if (stage === "rollback") return "rollback";
		return "staging";
	}

	if (explicit === "error" || explicit === "failed" || (typeof d.exit_code === "number" && d.exit_code !== 0)) {
		if (rollback === "success" && (d.applied_generation_id || d.previous_state_preserved === true))
			return "degraded";
		return "failed";
	}

	if (stage === "rollback")
		return "rollback";

	return "idle";
}

function rxHumanizeUpdateReason(stage, reason, rawMessage) {
	const st = String(stage || "").trim().toLowerCase();
	const r = String(reason || "").trim().toLowerCase();
	const reasonMap = {
		source_unavailable: "Source is unreachable (DNS or network error)",
		download_timeout: "Download timed out before receiving full response",
		checksum_mismatch: "SHA-256 checksum verification failed",
		parse_failed: "Failed to parse downloaded subscription or ruleset",
		validation_failed: "Configuration validation failed before publication",
		lock_timeout: "Another update or reload holds the lock; operation waited and timed out",
		nft_failed: "nftables publication failed while preparing shadow sets",
		nft_timeout: "nftables command timed out",
		reload_failed: "RouteX service reload failed health check",
		rollback_failed: "Rollback could not restore previous working generation",
		state_corrupted: "State file was corrupted and safely recovered",
		cleanup_failed: "Temporary staging cleanup reported a warning",
		all_probes_failed: "All probed proxy servers failed reachability check"
	};

	if (r && reasonMap[r])
		return reasonMap[r];

	const safeRaw = rxRedactSensitiveText(rawMessage || "");
	if (safeRaw && !/^operation failed\.?$/i.test(safeRaw.trim()))
		return safeRaw;

	if (r && r !== "operation_failed")
		return `Stage '${st || "update"}' failed (${rxRedactSensitiveText(r)})`;

	if (st)
		return `Operation failed at stage '${st}'`;

	return "Update did not complete; inspect stage and exit code details";
}

function rxFormatRollbackLabel(rollback, preserved) {
	const rb = String(rollback || "none").trim().toLowerCase();
	if (rb === "success")
		return "Rollback succeeded — previous working configuration restored";
	if (rb === "failed")
		return "Rollback failed — manual recovery may be required";
	if (rb === "in_progress")
		return "Rollback in progress...";
	if (rb === "not_needed")
		return preserved ? "Not needed — previous active configuration untouched" : "Not needed";
	return preserved ? "Previous active configuration preserved" : "None";
}

function rxBuildUpdateViewModel(payload) {
	const d = payload && typeof payload === "object" ? payload : {};
	const status = rxNormalizeUpdateStatus(d);
	const stage = String(d.stage || status || "idle");
	const reason = rxRedactSensitiveText(d.reason || "");
	const rollback = String(d.rollback || "none").trim().toLowerCase() || "none";
	const lockStatus = String(d.lock_status || (reason === "lock_timeout" ? "waiting" : "free")).trim().toLowerCase();
	const activeGen = String(d.applied_generation_id || d.active_generation || "");
	const desiredGen = String(d.desired_generation_id || d.desired_generation || d.generation_id || "");
	const inSync = d.desired_matches_applied != null ? !!d.desired_matches_applied : (activeGen !== "" && activeGen === desiredGen);
	const prevPreserved = d.previous_state_preserved != null
		? !!d.previous_state_preserved
		: (activeGen !== "" && (rollback === "success" || rollback === "not_needed" || status === "applied" || status === "degraded"));

	const exitCode = typeof d.exit_code === "number" && Number.isFinite(d.exit_code) ? d.exit_code : 0;
	const attempt = typeof d.attempt === "number" && d.attempt > 0 ? Math.trunc(d.attempt) : 1;
	const startedAt = Number(d.started_at || d.timestamp || 0) || 0;
	const durationSec = typeof d.duration_sec === "number" && d.duration_sec >= 0 ? d.duration_sec : 0;
	const lastSuccessAt = Number(d.last_success_at || 0) || 0;
	const lastFailureAt = Number(d.last_failure_at || 0) || 0;

	const isError = status === "failed" || status === "degraded" || exitCode !== 0;
	const lastError = isError ? rxHumanizeUpdateReason(stage, reason, d.message || d.last_error || "") : "";
	const lockWaiting = lockStatus === "waiting" || lockStatus === "held" || lockStatus === "busy";
	const isActive = ROUTEX_ACTIVE_UPDATE_STATUSES.has(status) || lockWaiting;

	return {
		operation_id: rxRedactSensitiveText(d.operation_id || ""),
		generation_id: rxRedactSensitiveText(d.generation_id || desiredGen || activeGen),
		active_generation: rxRedactSensitiveText(activeGen),
		desired_generation: rxRedactSensitiveText(desiredGen),
		in_sync: inSync,
		status,
		stage: rxRedactSensitiveText(stage),
		started_at: startedAt,
		duration_sec: durationSec,
		attempt,
		last_error: lastError,
		reason,
		exit_code: exitCode,
		rollback,
		rollback_label: rxFormatRollbackLabel(rollback, prevPreserved),
		previous_state_preserved: prevPreserved,
		last_success_at: lastSuccessAt,
		last_failure_at: lastFailureAt,
		lock_status: lockStatus,
		lock_waiting: lockWaiting,
		lock_message: lockWaiting ? "Operation is waiting for an active lock to be released" : "Lock free",
		retry_disabled: isActive
	};
}

function rxCanRetryUpdate(vm) {
	return !!(vm && !vm.retry_disabled && !ROUTEX_ACTIVE_UPDATE_STATUSES.has(vm.status) && !vm.lock_waiting);
}

function rxRenderUpdateStatusPanel(payload, opts) {
	const vm = rxBuildUpdateViewModel(payload);
	const o = opts && typeof opts === "object" ? opts : {};
	const rows = [
		["Status", vm.status],
		["Stage", vm.stage],
		["Operation ID", vm.operation_id || "—"],
		["Generation ID", vm.generation_id || "—"],
		["Active configuration", vm.active_generation || "—"],
		["Desired configuration", vm.desired_generation || "—"],
		["Attempt", String(vm.attempt)],
		["Duration", `${vm.duration_sec}s`],
		["Lock status", vm.lock_message],
		["Previous working state", vm.previous_state_preserved ? "Preserved" : "Not confirmed"],
		["Rollback", vm.rollback_label]
	];
	if (vm.last_error) {
		rows.push(["Error reason", vm.last_error]);
		rows.push(["Exit code", String(vm.exit_code)]);
	}
	if (vm.last_success_at > 0)
		rows.push(["Last success", String(vm.last_success_at)]);
	if (vm.last_failure_at > 0)
		rows.push(["Last failure", String(vm.last_failure_at)]);

	const children = [
		E("div", { class: `routex-update-diag__header routex-update-diag__status--${vm.status}` }, [
			E("strong", {}, `Update status: ${vm.status}`),
			vm.lock_waiting ? E("span", { class: "routex-update-diag__lock-badge" }, "Waiting for lock") : ""
		]),
		E("dl", { class: "routex-update-diag__grid" }, rows.map(([k, v]) =>
			E("div", { class: "routex-update-diag__row" }, [
				E("dt", {}, k),
				E("dd", {}, v)
			])
		)),
		E("div", { class: "routex-update-diag__actions" }, [
			E("button", {
				type: "button",
				class: "cbi-button cbi-button-action routex-update-diag__retry",
				disabled: vm.retry_disabled ? true : undefined,
				click: (ev) => {
					if (ev && typeof ev.preventDefault === "function") ev.preventDefault();
					if (rxCanRetryUpdate(vm) && typeof o.onRetry === "function")
						o.onRetry({ operation_id: vm.operation_id, attempt: vm.attempt + 1 });
				}
			}, vm.retry_disabled ? "Operation in progress..." : "Retry update")
		])
	];

	return E("div", {
		class: "routex-update-diag",
		"data-routex-update-status": vm.status,
		"data-routex-lock-waiting": vm.lock_waiting ? "1" : "0"
	}, children);
}

const RouteXUpdateDiagnostics = {
	VALID_STATUSES: ROUTEX_UPDATE_UI_STATUSES,
	ACTIVE_STATUSES: ROUTEX_ACTIVE_UPDATE_STATUSES,
	redactSensitiveText: rxRedactSensitiveText,
	normalizeStatus: rxNormalizeUpdateStatus,
	humanizeReason: rxHumanizeUpdateReason,
	formatRollbackLabel: rxFormatRollbackLabel,
	buildViewModel: rxBuildUpdateViewModel,
	canRetry: rxCanRetryUpdate,
	renderPanel: rxRenderUpdateStatusPanel
};
