"use strict";
"require baseclass";
"require form";
"require fs";
"require rpc";
"require ui";
"require uci";
"require view.routex.main as main";
"require view.routex.theme as theme";

const SOURCE_LABELS = {
	luci_save: () => _("LuCI save & apply"),
	pre_restore: () => _("Before restore"),
	profile_apply: () => _("Profile apply"),
	"profile-apply": () => _("Profile apply"),
	"gaming-preset": () => _("Gaming preset"),
	gaming_preset: () => _("Gaming preset"),
	core_pin: () => _("Core version pin"),
	component_change: () => _("Component change"),
	config_apply: () => _("Configuration apply"),
	manual: () => _("Manual snapshot")
};

const ERROR_LABELS = {
	not_found: () => _("Selected snapshot file was not found."),
	corrupted_snapshot: () => _("Snapshot integrity check failed (file is corrupted)."),
	incompatible_config: () => _("Snapshot configuration is incompatible with current RouteX."),
	insufficient_space: () => _("Not enough free disk space to complete the operation."),
	busy: () => _("Another configuration operation is currently in progress."),
	read_failed: () => _("Failed to read configuration file."),
	write_failed: () => _("Failed to write snapshot file."),
	candidate_check_failed: () => _("Restored configuration failed validation."),
	activation_failed: () => _("Failed to apply restored configuration."),
	conflict: () => _("Configuration changed during operation. Please retry."),
	overlay_unavailable: () => _("Directory /overlay is not available on this system."),
	overlay_backup_not_found: () => _("Backup archive /tmp/all_system_backup.tar.gz was not found."),
	overlay_backup_failed: () => _("Failed to create /overlay backup archive."),
	overlay_restore_failed: () => _("Failed to restore /overlay backup archive.")
};

function formatBytes(bytes) {
	const n = Number(bytes);
	if (!Number.isFinite(n) || n <= 0)
		return "0 B";
	if (n < 1024) return n + " B";
	if (n < 1048576) return (n / 1024).toFixed(1) + " KiB";
	return (n / 1048576).toFixed(2) + " MiB";
}

function downloadFile(path, filename) {
	const formEl = E("form", {
		method: "post",
		action: L.env.cgi_base + "/cgi-download",
		enctype: "application/x-www-form-urlencoded",
		style: "display:none"
	}, [
		E("input", { type: "hidden", name: "sessionid", value: rpc.getSessionID() }),
		E("input", { type: "hidden", name: "path", value: path }),
		E("input", { type: "hidden", name: "filename", value: filename })
	]);
	document.body.appendChild(formEl);
	formEl.submit();
	formEl.parentNode.removeChild(formEl);
}

function formatSource(source) {
	const fn = SOURCE_LABELS[source];
	return fn ? fn() : (source || _("Automatic snapshot"));
}

function formatError(code, result) {
	const fn = ERROR_LABELS[code];
	let msg = fn ? fn() : (_("Restore failed: %s").format(code || "unknown_error"));
	if (result && result.restored === true) {
		msg += " " + _("Previous configuration was automatically restored.");
	} else if (result && result.rollback_error) {
		msg += " " + _("Rollback warning: %s").format(result.rollback_error);
	}
	return msg;
}

function formatDate(ts) {
	const num = Number(ts);
	if (!Number.isFinite(num) || num <= 0)
		return "-";
	try {
		return new Date(num * 1000).toLocaleString();
	} catch (e) {
		return String(ts);
	}
}

function execHistory(bin, payload) {
	return fs.exec(bin, ["history_action", JSON.stringify(payload)]).then(res => {
		const raw = (res && res.stdout) ? res.stdout.trim() : "";
		if (!raw)
			return { success: false, error: "empty_response" };
		try {
			return JSON.parse(raw);
		} catch (e) {
			return { success: false, error: "invalid_response" };
		}
	}).catch(err => ({
		success: false,
		error: (err && err.message) ? err.message : "exec_failed"
	}));
}

function snapshotBeforeSave(source) {
	return execHistory("/usr/bin/routex-config", {
		action: "snapshot",
		source: source || "luci_save"
	}).catch(() => null);
}

function createHistoryContent(section) {
	const opt = section.option(form.DummyValue, "_history");
	opt.render = function(sectionId) {
		const writable = !this.map.readonly;
		const container = E("div", { id: this.cbid(sectionId), class: "routex-feature-slot rx-history-wrap" });
		const statusBox = E("div", { class: "cbi-value-description", style: "margin-bottom: 10px;" });
		const bodyBox = E("div", {});
		let busy = false;

		const refreshBtn = E("button", {
			type: "button",
			class: "btn cbi-button cbi-button-action",
			click: () => loadHistory()
		}, [_("Refresh")]);

		const hero = theme.createHero({
			icon: "history",
			accent: "#0ea5e9",
			title: _("Configuration History"),
			subtitle: _("RouteX automatically saves up to 5 recent configuration versions before changes."),
			actions: [refreshBtn]
		});

		const snapshotsCard = E("div", { class: "rx-card" }, [
			E("div", { class: "rx-card-title" }, [
				E("span", { class: "rx-card-title-left" }, [
					theme.svgIcon("history"),
					_("Configuration History")
				])
			]),
			statusBox,
			bodyBox
		]);

		container.appendChild(hero);
		container.appendChild(snapshotsCard);

		function setStatus(text, isError) {
			statusBox.textContent = text || "";
			statusBox.style.color = isError ? "#c62828" : "";
		}

		function confirmRestore(item) {
			if (busy || !writable)
				return;
			ui.showModal(_("Restore configuration"), [
				E("p", {}, [
					_("Restore version #%d saved on %s?").format(item.version, formatDate(item.created_at))
				]),
				E("p", { class: "cbi-value-description" }, [
					_("The current configuration will be saved to history before restoring, and RouteX will apply the restored configuration.")
				]),
				E("div", { class: "right" }, [
					E("button", {
						type: "button",
						class: "btn",
						click: ui.hideModal
					}, [_("Cancel")]),
					" ",
					E("button", {
						type: "button",
						class: "btn cbi-button cbi-button-positive",
						click: () => {
							ui.hideModal();
							performRestore(item);
						}
					}, [_("Restore")])
				])
			]);
		}

		function performRestore(item) {
			busy = true;
			refreshBtn.disabled = true;
			setStatus(_("Restoring version #%d and applying configuration...").format(item.version), false);

			execHistory("/usr/bin/routex-config", {
				action: "restore",
				id: item.id
			}).then(res => {
				busy = false;
				refreshBtn.disabled = false;
				if (res && res.success) {
					setStatus("", false);
					ui.addNotification(null, E("p", {}, [
						_("Configuration version #%d was restored and applied. Previous configuration was saved as version #%d.")
							.format(item.version, res.backup_version || 0)
					]), "info");
					if (main.RouteXShellMethods && typeof main.RouteXShellMethods.getUiState === "function") {
						main.RouteXShellMethods.getUiState().then(state => {
							if (state && state.success && typeof main.applyUiStateToStore === "function")
								main.applyUiStateToStore(state.data);
						}).catch(() => null);
					}
					loadHistory();
				} else {
					const errText = formatError(res ? res.error : "restore_failed", res);
					setStatus(errText, true);
					ui.addNotification(null, E("p", {}, [errText]), "error");
					loadHistory();
				}
			});
		}

		function renderList(items) {
			bodyBox.innerHTML = "";
			if (!Array.isArray(items) || items.length === 0) {
				bodyBox.appendChild(E("div", {
					class: "alert-message notice",
					style: "padding:12px 16px;"
				}, [
					_("Configuration history is empty. Snapshots are created automatically before RouteX configuration changes.")
				]));
				return;
			}

			const rows = items.map(item => {
				const restoreBtn = E("button", {
					type: "button",
					class: "btn cbi-button cbi-button-apply",
					disabled: !writable || busy ? "disabled" : null,
					click: () => confirmRestore(item)
				}, [_("Restore")]);

				return E("tr", { class: "tr" }, [
					E("td", { class: "td", "data-title": _("Version") }, ["#" + item.version]),
					E("td", { class: "td", "data-title": _("Date & Time") }, [formatDate(item.created_at)]),
					E("td", { class: "td", "data-title": _("Source") }, [formatSource(item.source)]),
					E("td", { class: "td right", "data-title": _("Action") }, [restoreBtn])
				]);
			});

			const table = E("table", { class: "table cbi-section-table" }, [
				E("tr", { class: "tr table-titles" }, [
					E("th", { class: "th" }, [_("Version")]),
					E("th", { class: "th" }, [_("Date & Time")]),
					E("th", { class: "th" }, [_("Source")]),
					E("th", { class: "th right" }, [_("Action")])
				]),
				...rows
			]);
			bodyBox.appendChild(table);
		}

		function loadHistory() {
			if (busy)
				return;
			refreshBtn.disabled = true;
			setStatus(_("Loading configuration history..."), false);
			execHistory("/usr/bin/routex-read", { action: "list" }).then(res => {
				refreshBtn.disabled = false;
				if (res && res.success) {
					setStatus("", false);
					renderList(res.items || []);
				} else {
					setStatus(_("Failed to load configuration history."), true);
					renderList([]);
				}
			});
		}

		loadHistory();

		// Full system /overlay backup block
		const ovSection = E("div", {
			class: "rx-card"
		});
		const ovStatus = E("div", { class: "cbi-value-description", style: "margin:8px 0 12px 0;" });
		const ovCreateBtn = E("button", {
			type: "button",
			class: "btn cbi-button cbi-button-action",
			disabled: !writable ? "disabled" : null,
			click: () => createOverlayBackup()
		}, [_("Create /overlay backup")]);
		const ovDownloadBtn = E("button", {
			type: "button",
			class: "btn cbi-button cbi-button-positive",
			disabled: "disabled",
			click: () => downloadFile("/tmp/routex-backup/all_system_backup.tar.gz", "all-system-backup.tar.gz")
		}, [_("Download archive")]);
		const ovRestoreBtn = E("button", {
			type: "button",
			class: "btn cbi-button cbi-button-apply",
			disabled: "disabled",
			click: () => confirmOverlayRestore()
		}, [_("Restore from /tmp")]);

		function loadOverlayInfo() {
			execHistory("/usr/bin/routex-backup", { action: "overlay_backup_info" }).then(res => {
				if (res && res.success && res.exists) {
					let note = "";
					if (res.size <= 256)
						note = " — " + _("/overlay is empty on this ext4 system (on squashfs routers it contains all changes above factory)");
					ovStatus.textContent = _("Archive ready: %s (%s, %s)").format(
						res.path, formatBytes(res.size), formatDate(res.mtime)
					) + note;
					ovStatus.style.color = "";
					ovDownloadBtn.disabled = !writable;
					ovRestoreBtn.disabled = !writable;
				} else {
					ovStatus.textContent = _("Archive /tmp/all_system_backup.tar.gz has not been created yet.");
					ovStatus.style.color = "";
					ovDownloadBtn.disabled = true;
					ovRestoreBtn.disabled = true;
				}
			});
		}

		function createOverlayBackup() {
			if (!writable) return;
			ovCreateBtn.disabled = true;
			ovStatus.textContent = _("Creating /tmp/all_system_backup.tar.gz...");
			ovStatus.style.color = "";
			execHistory("/usr/bin/routex-backup", { action: "overlay_backup_create" }).then(res => {
				ovCreateBtn.disabled = false;
				if (res && res.success) {
					ui.addNotification(null, E("p", {}, [
						_("Full /overlay backup created (%s). You can now download it to your PC or phone.").format(formatBytes(res.size))
					]), "info");
					loadOverlayInfo();
				} else {
					const errText = formatError(res ? res.error : "overlay_backup_failed", res);
					ovStatus.textContent = errText;
					ovStatus.style.color = "#c62828";
					ui.addNotification(null, E("p", {}, [errText]), "error");
				}
			});
		}

		function confirmOverlayRestore() {
			if (!writable) return;
			ui.showModal(_("Restore full system backup (/overlay)"), [
				E("p", {}, [
					_("Extract /tmp/all_system_backup.tar.gz into /overlay/ and overwrite current system changes?")
				]),
				E("p", { class: "cbi-value-description" }, [
					_("After restoring /overlay, reboot the router so all interfaces, Wi-Fi, packages and settings take effect.")
				]),
				E("div", { class: "right" }, [
					E("button", { type: "button", class: "btn", click: ui.hideModal }, [_("Cancel")]),
					" ",
					E("button", {
						type: "button",
						class: "btn cbi-button cbi-button-positive",
						click: () => {
							ui.hideModal();
							ovRestoreBtn.disabled = true;
							ovStatus.textContent = _("Restoring /overlay from /tmp/all_system_backup.tar.gz...");
							execHistory("/usr/bin/routex-backup", { action: "overlay_backup_restore" }).then(res => {
								ovRestoreBtn.disabled = false;
								if (res && res.success) {
									ovStatus.textContent = _("Backup restored to /overlay/. Reboot the router to apply all changes.");
									ui.addNotification(null, E("p", {}, [
										_("Full /overlay backup restored successfully. Please reboot the router.")
									]), "info");
								} else {
									const errText = formatError(res ? res.error : "overlay_restore_failed", res);
									ovStatus.textContent = errText;
									ovStatus.style.color = "#c62828";
									ui.addNotification(null, E("p", {}, [errText]), "error");
								}
							});
						}
					}, [_("Restore")])
				])
			]);
		}

		ovSection.appendChild(E("div", { class: "rx-card-title" }, [
			E("span", { class: "rx-card-title-left" }, [
				theme.svgIcon("archive"),
				_("Full System Backup (/overlay)")
			])
		]));
		ovSection.appendChild(E("div", { class: "cbi-value-description", style: "margin:0 0 10px 0;" }, [
			_("Packs all changes made on top of factory (/overlay/: IP addresses, interfaces, Wi-Fi, installed packages and all settings) into /tmp/all_system_backup.tar.gz for saving to a PC/phone and full restoration after reset.")
		]));
		ovSection.appendChild(ovStatus);
		ovSection.appendChild(E("div", { style: "display:flex;gap:8px;flex-wrap:wrap;margin-bottom:12px;" }, [
			ovCreateBtn, ovDownloadBtn, ovRestoreBtn
		]));
		ovSection.appendChild(E("div", { class: "rx-code-box" }, [
			E("div", {}, [_("SSH backup:") + " tar -czf /tmp/all_system_backup.tar.gz -C /overlay/ ."]),
			E("div", {}, [_("SSH restore:") + " tar -xzf /tmp/all_system_backup.tar.gz -C /overlay/"])
		]));
		container.appendChild(ovSection);
		loadOverlayInfo();

		return container;
	};
}

return baseclass.extend({
	createHistoryContent,
	snapshotBeforeSave
});
