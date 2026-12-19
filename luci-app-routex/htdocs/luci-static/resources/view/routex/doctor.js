"use strict";
"require baseclass";
"require form";
"require fs";
"require rpc";
"require ui";
"require view.routex.main as main";

const STATUS_META = {
	ok: { label: () => _("Исправно"), color: "#16a34a", bg: "rgba(22,163,74,0.12)", desc: () => _("Проблем не обнаружено") },
	warning: { label: () => _("Предупреждение"), color: "#d97706", bg: "rgba(217,119,6,0.12)", desc: () => _("Обнаружены некритичные проблемы") },
	error: { label: () => _("Ошибка"), color: "#dc2626", bg: "rgba(220,38,38,0.12)", desc: () => _("Обнаружена неисправность") },
	fixed: { label: () => _("Исправлено"), color: "#2563eb", bg: "rgba(37,99,235,0.12)", desc: () => _("Проблемы успешно устранены") }
};

const SEVERITY_META = {
	critical: { label: () => _("Критично"), color: "#dc2626" },
	error: { label: () => _("Ошибка"), color: "#ea580c" },
	warning: { label: () => _("Предупреждение"), color: "#d97706" }
};

const LEVEL_META = {
	1: () => _("Уровень 1 — безопасное автоисправление"),
	2: () => _("Уровень 2 — автоисправление с резервной копией"),
	3: () => _("Уровень 3 — требуется подтверждение"),
	4: () => _("Уровень 4 — ручное вмешательство")
};

const DOCTOR_READ_TIMEOUT_MS = 15000;
const DOCTOR_WRITE_TIMEOUT_MS = 30000;
const DOCTOR_POLL_MAX_ERRORS = 8;

function execDoctor(bin, payload, timeoutMs) {
	const limit = timeoutMs || (bin && bin.indexOf("routex-read") >= 0 ? DOCTOR_READ_TIMEOUT_MS : DOCTOR_WRITE_TIMEOUT_MS);
	let timer = null;
	const rpcPromise = Promise.resolve().then(() => fs.exec(bin, ["doctor_action", JSON.stringify(payload)])).then(res => {
		const raw = (res && res.stdout) ? res.stdout.trim() : "";
		if (!raw)
			return { success: false, error: "empty_response", message: _("Пустой ответ от RouteX Doctor") };
		try {
			return JSON.parse(raw);
		} catch (e) {
			return { success: false, error: "invalid_response", message: _("Некорректный JSON-ответ от RouteX Doctor") };
		}
	}).catch(err => ({
		success: false,
		error: "exec_failed",
		message: (err && err.message) ? err.message : _("Не удалось выполнить команду RouteX Doctor")
	}));
	const timeoutPromise = new Promise(resolve => {
		timer = window.setTimeout(() => resolve({
			success: false,
			error: "timeout",
			message: _("Превышено время ожидания ответа от RouteX Doctor")
		}), limit);
	});
	return Promise.race([rpcPromise, timeoutPromise]).then(result => {
		if (timer !== null) {
			window.clearTimeout(timer);
			timer = null;
		}
		return result;
	});
}

function downloadTxtReport(path, filename) {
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

function copyText(text) {
	if (navigator.clipboard && navigator.clipboard.writeText) {
		return navigator.clipboard.writeText(text).then(() => true).catch(() => false);
	}
	try {
		const ta = E("textarea", { style: "position:fixed;opacity:0;" }, [text]);
		document.body.appendChild(ta);
		ta.select();
		const ok = document.execCommand("copy");
		document.body.removeChild(ta);
		return Promise.resolve(!!ok);
	} catch (e) {
		return Promise.resolve(false);
	}
}

function formatDate(ts) {
	const num = Number(ts);
	if (!Number.isFinite(num) || num <= 0) return "-";
	try {
		return new Date(num * 1000).toLocaleString();
	} catch (e) {
		return String(ts);
	}
}

function makeBadge(text, color, bg) {
	return E("span", {
		style: "display:inline-block;padding:2px 8px;border-radius:10px;font-size:12px;font-weight:600;color:" + color + ";background:" + (bg || "rgba(128,128,128,0.12)") + ";border:1px solid " + color + "33;"
	}, [text]);
}

function createDoctorContent(section) {
	const opt = section.option(form.DummyValue, "_doctor");
	opt.render = function(sectionId) {
		const writable = !this.map.readonly;
		const root = E("div", { id: this.cbid(sectionId), class: "routex-feature-slot", style: "display:flex;flex-direction:column;gap:14px;" });

		let busy = false;
		let currentState = {
			boot_mode: "disabled",
			core: null,
			latest_run: null,
			history: []
		};

		const headerBox = E("div", { style: "display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:10px;padding:14px;border:1px solid var(--border-color-medium,#d4d4d8);border-radius:8px;" });
		const statusIndicator = E("div", { style: "display:flex;align-items:center;gap:12px;flex-wrap:wrap;" });
		const actionsBar = E("div", { style: "display:flex;flex-wrap:wrap;gap:8px;" });
		headerBox.appendChild(statusIndicator);
		headerBox.appendChild(actionsBar);

		const statsGrid = E("div", { style: "display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:10px;" });
		const alertBox = E("div", { style: "display:none;padding:10px 12px;border-radius:6px;font-size:13px;" });
		const bootRow = E("div", { style: "display:flex;flex-wrap:wrap;align-items:center;gap:10px;padding:10px 14px;border:1px solid var(--border-color-low,#e5e7eb);border-radius:8px;font-size:13px;" });
		const issuesContainer = E("div", { style: "display:flex;flex-direction:column;gap:10px;" });
		const historyContainer = E("div", { style: "border:1px solid var(--border-color-low,#e5e7eb);border-radius:8px;padding:12px;" });

		root.appendChild(headerBox);
		root.appendChild(alertBox);
		root.appendChild(statsGrid);
		root.appendChild(bootRow);
		root.appendChild(issuesContainer);
		root.appendChild(historyContainer);

		function showMessage(text, type) {
			if (!text) {
				alertBox.style.display = "none";
				return;
			}
			const colors = {
				info: { fg: "#1d4ed8", bg: "rgba(37,99,235,0.10)" },
				ok: { fg: "#15803d", bg: "rgba(22,163,74,0.10)" },
				warn: { fg: "#b45309", bg: "rgba(217,119,6,0.10)" },
				error: { fg: "#b91c1c", bg: "rgba(220,38,38,0.10)" }
			}[type || "info"];
			alertBox.style.display = "block";
			alertBox.style.color = colors.fg;
			alertBox.style.background = colors.bg;
			alertBox.style.border = "1px solid " + colors.fg + "44";
			alertBox.textContent = text;
		}

		function setBusy(flag, msg) {
			busy = !!flag;
			if (msg) showMessage(msg, "info");
			renderAll();
		}

		function pollJob(jobId, maxWaitMs) {
			const deadline = Date.now() + (maxWaitMs || 180000);
			let consecutiveErrors = 0;
			return new Promise(resolve => {
				function tick() {
					if (!root.isConnected) {
						resolve({ success: false, error: "aborted", message: _("Операция прервана при смене экрана") });
						return;
					}
					execDoctor("/usr/bin/routex-read", { action: "job_status", job_id: jobId }, DOCTOR_READ_TIMEOUT_MS).then(res => {
						if (!root.isConnected) {
							resolve({ success: false, error: "aborted", message: _("Операция прервана при смене экрана") });
							return;
						}
						if (res && res.success && res.job) {
							consecutiveErrors = 0;
							if (res.job.state === "done") {
								resolve(res.job.result || { success: false, message: _("Пустой результат операции") });
								return;
							}
							if (res.job.state === "error" || res.job.state === "failed") {
								resolve(res.job.result || { success: false, error: "job_failed", message: res.job.error || _("Операция RouteX Doctor завершилась с ошибкой") });
								return;
							}
						} else if (res && res.success === false && (res.error === "job_not_found" || res.error === "job_mismatch")) {
							resolve({ success: false, error: res.error, message: _("Фоновая задача RouteX Doctor не найдена") });
							return;
						} else {
							consecutiveErrors++;
							if (consecutiveErrors >= DOCTOR_POLL_MAX_ERRORS) {
								resolve({ success: false, error: (res && res.error) || "timeout", message: (res && res.message) || _("Потеряна связь с роутером во время операции") });
								return;
							}
						}
						if (Date.now() > deadline) {
							resolve({ success: false, error: "timeout", message: _("Превышено время ожидания операции RouteX Doctor") });
							return;
						}
						window.setTimeout(tick, 1500);
					}).catch(() => {
						consecutiveErrors++;
						if (!root.isConnected || consecutiveErrors >= DOCTOR_POLL_MAX_ERRORS || Date.now() > deadline) {
							resolve({ success: false, error: "timeout", message: _("Потеряна связь с роутером во время операции") });
							return;
						}
						window.setTimeout(tick, 2000);
					});
				}
				window.setTimeout(tick, 1000);
			});
		}

		function runAsyncDoctor(payload) {
			return execDoctor("/usr/bin/routex-config", payload).then(res => {
				if (res && res.success && res.async && res.job_id)
					return pollJob(res.job_id, 180000);
				return res;
			});
		}

		function runDiagnose(mode) {
			if (busy || !writable) return;
			setBusy(true, mode === "full" ? _("Выполняется полная диагностика системы...") : _("Выполняется диагностика RouteX..."));
			runAsyncDoctor({ action: "diagnose_async", mode }).then(res => {
				if (!res || !res.success) {
					showMessage(res?.message || _("Ошибка выполнения диагностики"), "error");
					return;
				}
				currentState.latest_run = res.run;
				showMessage(_("Диагностика завершена."), res.run.overall_status === "ok" ? "ok" : (res.run.overall_status === "warning" ? "warn" : "error"));
				return refreshHistory();
			}).finally(() => {
				busy = false;
				renderAll();
			});
		}

		function runFixAll() {
			if (busy || !writable) return;
			setBusy(true, _("Выполняется безопасное автоматическое исправление найденных ошибок..."));
			runAsyncDoctor({ action: "fix_async", all_safe: true }).then(res => {
				if (!res || !res.success) {
					showMessage(res?.message || _("Не удалось выполнить автоматическое исправление"), "error");
					return;
				}
				if (res.run) currentState.latest_run = res.run;
				const count = Array.isArray(res.fixes) ? res.fixes.filter(f => f.success).length : 0;
				showMessage(count > 0 ? _("Автоматически исправлено проблем: %d").format(count) : _("Безопасных проблем для автоматического исправления не найдено."), count > 0 ? "ok" : "info");
				return refreshHistory();
			}).finally(() => {
				busy = false;
				renderAll();
			});
		}

		function runFixSingle(issue, confirmed, variant) {
			if (busy || !writable) return;
			if (Number(issue.safety_level) === 3 && !confirmed) {
				const choices = (issue.fix_params && Array.isArray(issue.fix_params.choices)) ? issue.fix_params.choices : null;
				let selectedVariant = (issue.fix_params && issue.fix_params.default_variant) ? issue.fix_params.default_variant : "";
				const modalBody = [
					E("p", { style: "font-weight:600;" }, [issue.title]),
					E("p", { style: "color:var(--text-color-secondary,#555);" }, [issue.confirm_summary || issue.proposed_fix])
				];
				if (choices && choices.length > 0) {
					const sel = E("select", {
						class: "cbi-input-select",
						style: "width:100%;margin-top:8px;",
						change: ev => { selectedVariant = ev.target.value; }
					}, choices.map(ch => E("option", { value: ch.id, selected: ch.id === selectedVariant ? "selected" : null }, [ch.label])));
					modalBody.push(sel);
				}
				modalBody.push(E("div", { class: "right", style: "margin-top:14px;display:flex;gap:8px;justify-content:flex-end;" }, [
					E("button", { class: "btn", click: ui.hideModal }, [_("Отмена")]),
					E("button", {
						class: "btn cbi-button-action",
						click: () => {
							ui.hideModal();
							runFixSingle(issue, true, selectedVariant);
						}
					}, [_("Подтвердить и исправить")])
				]));
				ui.showModal(_("Подтверждение исправления"), modalBody);
				return;
			}
			setBusy(true, _("Выполняется исправление: %s...").format(issue.title));
			const payload = { action: "fix_async", issue_id: issue.id, confirmed: !!confirmed };
			if (variant) payload.variant = variant;
			runAsyncDoctor(payload).then(res => {
				if (res && res.run) currentState.latest_run = res.run;
				if (res && res.fix) {
					showMessage(res.fix.message, res.fix.success ? "ok" : "error");
				} else {
					showMessage(res?.message || _("Ошибка выполнения исправления"), "error");
				}
				return refreshHistory();
			}).finally(() => {
				busy = false;
				renderAll();
			});
		}

		function runReport(runId) {
			if (busy) return;
			setBusy(true, _("Формирование диагностического отчёта..."));
			execDoctor("/usr/bin/routex-read", { action: "report", run_id: runId || "" }).then(res => {
				if (!res || !res.success) {
					showMessage(res?.message || _("Не удалось сформировать отчёт"), "error");
					return;
				}
				showMessage(_("Диагностический отчёт сформирован (конфиденциальные данные скрыты)."), "ok");
				ui.showModal(_("Диагностический отчёт RouteX Doctor"), [
					E("pre", {
						style: "max-height:360px;overflow:auto;padding:10px;background:rgba(0,0,0,0.05);border-radius:6px;font-size:12px;white-space:pre-wrap;word-break:break-word;"
					}, [res.report || ""]),
					E("div", { class: "right", style: "margin-top:12px;display:flex;gap:8px;justify-content:flex-end;flex-wrap:wrap;" }, [
						E("button", {
							class: "btn",
							click: () => copyText(res.report || "").then(ok => ui.addNotification(null, E("p", ok ? _("Отчёт скопирован в буфер обмена") : _("Не удалось скопировать")), "info"))
						}, [_("Копировать отчёт")]),
						E("button", {
							class: "btn cbi-button-action",
							click: () => downloadTxtReport(res.path || "/tmp/routex-doctor-report.txt", "routex-doctor-report.txt")
						}, [_("Скачать TXT")]),
						E("button", { class: "btn", click: ui.hideModal }, [_("Закрыть")])
					])
				]);
			}).finally(() => {
				busy = false;
				renderAll();
			});
		}

		function openHistoryDetails(runId) {
			execDoctor("/usr/bin/routex-read", { action: "history_get", id: runId }).then(res => {
				if (!res || !res.success || !res.run) {
					showMessage(_("Не удалось загрузить запись истории"), "error");
					return;
				}
				const r = res.run;
				const list = (r.issues || []).map(iss => E("li", { style: "margin-bottom:6px;" }, [
					E("strong", {}, ["[" + (iss.status || iss.severity) + "] " + iss.title]),
					E("div", { style: "font-size:12px;opacity:0.85;" }, [iss.description + (iss.recheck_result ? (" — " + iss.recheck_result) : "")])
				]));
				ui.showModal(_("Подробности проверки: %s").format(formatDate(r.timestamp)), [
					E("p", {}, [_("Режим: %s | Статус: %s").format(r.mode || "quick", (STATUS_META[r.overall_status]?.label() || r.overall_status))]),
					list.length > 0 ? E("ul", { style: "max-height:280px;overflow:auto;padding-left:18px;" }, list) : E("p", {}, [_("Проблем не обнаружено.")]),
					E("div", { class: "right", style: "margin-top:12px;display:flex;gap:8px;justify-content:flex-end;" }, [
						E("button", { class: "btn", click: () => { ui.hideModal(); runReport(r.id); } }, [_("Сформировать отчёт")]),
						E("button", { class: "btn", click: ui.hideModal }, [_("Закрыть")])
					])
				]);
			});
		}

		function clearHistory() {
			if (busy || !writable) return;
			execDoctor("/usr/bin/routex-config", { action: "history_clear", keep: 0 }).then(() => {
				currentState.history = [];
				showMessage(_("История диагностики очищена."), "info");
				renderAll();
			});
		}

		function updateBootMode(val) {
			if (!writable) return;
			execDoctor("/usr/bin/routex-config", { action: "set_boot_mode", boot_mode: val }).then(res => {
				if (res && res.success) {
					currentState.boot_mode = res.boot_mode;
					showMessage(_("Настройка автопроверки при запуске RouteX сохранена."), "ok");
				} else {
					showMessage(_("Не удалось сохранить настройку автопроверки."), "error");
				}
				renderAll();
			});
		}

		function refreshHistory() {
			return execDoctor("/usr/bin/routex-read", { action: "history_list" }).then(res => {
				if (res && res.success && Array.isArray(res.runs))
					currentState.history = res.runs;
			});
		}

		function renderIssueCard(issue) {
			const isFixed = issue.status === "fixed";
			const sev = SEVERITY_META[issue.severity] || SEVERITY_META.warning;
			const lvl = Number(issue.safety_level || 4);
			const lvlLabel = (LEVEL_META[lvl] || LEVEL_META[4])();

			const card = E("div", {
				style: "border:1px solid " + (isFixed ? "#2563eb55" : sev.color + "55") + ";border-left:4px solid " + (isFixed ? "#2563eb" : sev.color) + ";border-radius:8px;padding:12px 14px;display:flex;flex-direction:column;gap:8px;"
			});

			const topRow = E("div", { style: "display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:8px;" }, [
				E("div", { style: "display:flex;align-items:center;gap:8px;flex-wrap:wrap;" }, [
					E("strong", { style: "font-size:14px;" }, [issue.title]),
					isFixed ? makeBadge(_("Исправлено"), "#2563eb", "rgba(37,99,235,0.12)") : makeBadge(sev.label(), sev.color, sev.color + "18"),
					makeBadge(lvlLabel, "#4b5563", "rgba(75,85,99,0.10)")
				]),
				(!isFixed && writable && lvl <= 3 && issue.fix_action)
					? E("button", {
						class: "btn cbi-button-action",
						disabled: busy ? "disabled" : null,
						click: () => runFixSingle(issue, false)
					}, [lvl === 3 ? _("Исправить (с подтверждением)") : _("Исправить")])
					: (isFixed ? E("span", { style: "color:#16a34a;font-weight:600;font-size:13px;" }, ["✓ " + _("Исправлено")]) : E("span", { style: "font-size:12px;opacity:0.75;" }, [_("Ручное решение")]))
			]);

			card.appendChild(topRow);
			card.appendChild(E("div", { style: "font-size:13px;" }, [issue.description]));

			if (issue.cause) {
				card.appendChild(E("div", { style: "font-size:13px;" }, [
					E("strong", {}, [_("Причина: ")]),
					issue.cause
				]));
			}
			if (issue.proposed_fix) {
				card.appendChild(E("div", { style: "font-size:13px;" }, [
					E("strong", {}, [_("Предлагаемое исправление: ")]),
					issue.proposed_fix
				]));
			}
			if (issue.recheck_result) {
				card.appendChild(E("div", {
					style: "font-size:13px;padding:6px 10px;border-radius:6px;background:" + (isFixed ? "rgba(22,163,74,0.10)" : "rgba(220,38,38,0.10)") + ";color:" + (isFixed ? "#15803d" : "#b91c1c") + ";"
				}, [
					E("strong", {}, [_("Результат исправления: ")]),
					issue.recheck_result
				]));
			}

			const detailsEl = E("details", { style: "margin-top:2px;" }, [
				E("summary", { style: "cursor:pointer;font-size:12px;font-weight:600;opacity:0.8;" }, [_("Подробности")]),
				E("pre", {
					style: "margin-top:6px;padding:8px;background:rgba(0,0,0,0.04);border-radius:6px;font-size:12px;white-space:pre-wrap;word-break:break-word;"
				}, ["Code: " + (issue.code || "-") + " | Category: " + (issue.category || "-") + "\n" + (issue.details || _("Нет дополнительных данных"))])
			]);
			card.appendChild(detailsEl);

			return card;
		}

		function renderAll() {
			const run = currentState.latest_run;
			const overall = run ? (run.overall_status || "ok") : "ok";
			const stMeta = STATUS_META[overall] || STATUS_META.ok;

			// Header status indicator
			statusIndicator.innerHTML = "";
			statusIndicator.appendChild(E("span", {
				style: "width:12px;height:12px;border-radius:50%;display:inline-block;background:" + stMeta.color + ";"
			}));
			statusIndicator.appendChild(E("div", {}, [
				E("div", { style: "font-weight:700;font-size:15px;" }, [
					_("RouteX Doctor — "),
					E("span", { style: "color:" + stMeta.color + ";" }, [run ? stMeta.label() : _("Готов к проверке")])
				]),
				E("div", { style: "font-size:12px;opacity:0.75;" }, [
					run
						? (stMeta.desc() + " · " + _("Последняя проверка: %s").format(formatDate(run.timestamp)))
						: _("Нажмите «Начать диагностику» для анализа состояния системы")
				])
			]));

			// Action buttons
			actionsBar.innerHTML = "";
			actionsBar.appendChild(E("button", {
				class: "btn cbi-button-action",
				disabled: (busy || !writable) ? "disabled" : null,
				click: () => runDiagnose("quick")
			}, [_("Начать диагностику")]));

			actionsBar.appendChild(E("button", {
				class: "btn cbi-button-neutral",
				disabled: (busy || !writable) ? "disabled" : null,
				click: () => runDiagnose("full")
			}, [_("Полная проверка")]));

			actionsBar.appendChild(E("button", {
				class: "btn cbi-button-positive",
				disabled: (busy || !writable) ? "disabled" : null,
				click: () => runFixAll()
			}, [_("Исправить найденные ошибки")]));

			actionsBar.appendChild(E("button", {
				class: "btn",
				disabled: busy ? "disabled" : null,
				click: () => runReport("")
			}, [_("Сформировать отчёт")]));

			// Stats counters
			const sum = (run && run.summary) ? run.summary : { total: 0, auto_fixed: 0, manual_required: 0, remaining: 0 };
			const coreInfo = currentState.core ? (currentState.core.name + (currentState.core.installed ? "" : " (нет)")) : "-";
			statsGrid.innerHTML = "";
			[
				{ label: _("Обнаружено проблем"), val: String(sum.total || 0), color: (sum.remaining > 0 ? "#dc2626" : "#16a34a") },
				{ label: _("Автоматически исправлено"), val: String(sum.auto_fixed || 0), color: "#2563eb" },
				{ label: _("Требуют вмешательства"), val: String(sum.manual_required || 0), color: (sum.manual_required > 0 ? "#d97706" : "#4b5563") },
				{ label: _("Активное ядро"), val: coreInfo, color: "#0f766e" }
			].forEach(c => {
				statsGrid.appendChild(E("div", {
					style: "padding:10px 12px;border:1px solid var(--border-color-low,#e5e7eb);border-radius:8px;"
				}, [
					E("div", { style: "font-size:12px;opacity:0.75;" }, [c.label]),
					E("div", { style: "font-size:18px;font-weight:700;color:" + c.color + ";margin-top:2px;" }, [c.val])
				]));
			});

			// Boot check setting
			bootRow.innerHTML = "";
			const selectEl = E("select", {
				class: "cbi-input-select",
				disabled: (!writable || busy) ? "disabled" : null,
				change: ev => updateBootMode(ev.target.value)
			}, [
				E("option", { value: "disabled", selected: currentState.boot_mode === "disabled" ? "selected" : null }, [_("Отключено")]),
				E("option", { value: "check", selected: currentState.boot_mode === "check" ? "selected" : null }, [_("Только проверка")]),
				E("option", { value: "check_and_fix", selected: currentState.boot_mode === "check_and_fix" ? "selected" : null }, [_("Проверка и безопасное исправление")])
			]);
			bootRow.appendChild(E("strong", {}, [_("Автодиагностика при запуске RouteX:")]));
			bootRow.appendChild(selectEl);

			// Issue cards
			issuesContainer.innerHTML = "";
			if (run && Array.isArray(run.issues) && run.issues.length > 0) {
				run.issues.forEach(iss => issuesContainer.appendChild(renderIssueCard(iss)));
			} else if (run) {
				issuesContainer.appendChild(E("div", {
					style: "padding:14px;border:1px solid #16a34a44;background:rgba(22,163,74,0.08);border-radius:8px;color:#15803d;font-weight:600;"
				}, ["✓ " + _("Все проверенные компоненты RouteX работают исправно.")]));
			}

			// History table
			historyContainer.innerHTML = "";
			const histHeader = E("div", { style: "display:flex;align-items:center;justify-content:space-between;margin-bottom:8px;" }, [
				E("strong", {}, [_("История последних проверок")]),
				(writable && currentState.history.length > 0)
					? E("button", { class: "btn btn-sm", click: clearHistory }, [_("Очистить историю")])
					: E("span", {})
			]);
			historyContainer.appendChild(histHeader);

			if (currentState.history.length === 0) {
				historyContainer.appendChild(E("div", { style: "font-size:13px;opacity:0.7;" }, [_("История проверок пока пуста.")]));
			} else {
				const table = E("table", { class: "table", style: "width:100%;" }, [
					E("tr", { class: "tr table-titles" }, [
						E("th", { class: "th" }, [_("Дата и время")]),
						E("th", { class: "th" }, [_("Режим")]),
						E("th", { class: "th" }, [_("Статус")]),
						E("th", { class: "th" }, [_("Проблем / Исправлено")]),
						E("th", { class: "th" }, [_("Действия")])
					])
				]);
				currentState.history.slice(0, 10).forEach(item => {
					const m = STATUS_META[item.overall_status] || STATUS_META.ok;
					const s = item.summary || {};
					table.appendChild(E("tr", { class: "tr" }, [
						E("td", { class: "td" }, [formatDate(item.timestamp)]),
						E("td", { class: "td" }, [item.mode || "quick"]),
						E("td", { class: "td" }, [makeBadge(m.label(), m.color, m.bg)]),
						E("td", { class: "td" }, [(s.total || 0) + " / " + (s.auto_fixed || 0)]),
						E("td", { class: "td" }, [
							E("button", { class: "btn btn-sm", click: () => openHistoryDetails(item.id) }, [_("Подробности")])
						])
					]));
				});
				historyContainer.appendChild(table);
			}
		}

		renderAll();

		// Initial load
		Promise.all([
			execDoctor("/usr/bin/routex-read", { action: "status" }),
			execDoctor("/usr/bin/routex-read", { action: "history_list" })
		]).then(([st, hist]) => {
			if (st && st.success) {
				currentState.boot_mode = st.boot_mode || "disabled";
				currentState.core = st.core || null;
				currentState.latest_run = st.latest_run || null;
			}
			if (hist && hist.success && Array.isArray(hist.runs)) {
				currentState.history = hist.runs;
			}
			renderAll();
		});

		return root;
	};
}

return baseclass.extend({ createDoctorContent });
