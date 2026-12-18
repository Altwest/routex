"use strict";
"require view";
"require form";
"require baseclass";
"require uci";
"require ui";
"require view.routex.main as main";
"require view.routex.settings as settings";
"require view.routex.alice as alice";
"require view.routex.profiles as profiles";
"require view.routex.history as history";
"require view.routex.gaming as gaming";
"require view.routex.routing as routing";
"require view.routex.section as section";
"require view.routex.catalog as catalog";
"require view.routex.server as server";
"require view.routex.dashboard as dashboard";
"require view.routex.monitoring as monitoring";
"require view.routex.diagnostic as diagnostic";
"require view.routex.doctor as doctor";
"require view.routex.service_check as serviceCheck";
"require view.routex.dpi_lab as dpiLab";
"require view.routex.adblock as adblock";
"require view.routex.updates as updates";
"require view.routex.theme as theme";

const RU_TABS = {
	"Dashboard": "Панель управления",
	"Monitoring": "Мониторинг",
	"Sections": "Секции",
	"Subscriptions & Tunnels": "Подписки и туннели",
	"General": "Основные",
	"Devices": "Устройства",
	"Adblock": "Блокировка рекламы",
	"Gaming presets": "Игровые пресеты",
	"Routing check": "Проверка маршрутов",
	"Settings": "Настройки",
	"Components": "Компоненты",
	"Servers": "Серверы",
	"Diagnostics": "Диагностика",
	"RouteX Doctor": "RouteX Доктор",
	"Service Check": "Проверка сервисов",
	"Smart DPI Lab": "Лаборатория DPI",
	"Profiles": "Профили",
	"Configuration History": "История конфигураций",
	"RouteX Settings": "Настройки RouteX",
	"Configuration for RouteX service": "Конфигурация сервиса RouteX"
};

const LEGACY_TAB_ROUTES = {
	alice: { top: "settings", sub: "alice" },
	devices: { top: "settings", sub: "alice" },
	adblock: { top: "settings", sub: "adblock" },
	gaming: { top: "settings", sub: "gaming" },
	profiles: { top: "settings", sub: "profiles" },
	history: { top: "settings", sub: "history" },
	routing: { top: "diagnostic", sub: "routing" },
	doctor: { top: "diagnostic", sub: "doctor" },
	service_check: { top: "diagnostic", sub: "service_check" },
	dpi_lab: { top: "diagnostic", sub: "dpi_lab" }
};

function trTab(s) {
	const r = _(s);
	if (r !== s) return r;
	const l = (typeof L < "u" && L.env && L.env.lang) || (typeof document < "u" && document.documentElement && document.documentElement.lang) || "";
	return String(l).toLowerCase().startsWith("ru") && RU_TABS[s] ? RU_TABS[s] : r;
}

const UCI_PACKAGE = main.ROUTEX_UCI_PACKAGE;

function wrapSectionTab(sec, tabName) {
	return new Proxy(sec, {
		get(target, prop) {
			if (prop === "option") {
				return function(...args) {
					return target.taboption(tabName, ...args);
				};
			}
			const val = Reflect.get(target, prop, target);
			return typeof val === "function" ? val.bind(target) : val;
		}
	});
}

function parseDirectTabRoute() {
	if (typeof window === "undefined") return null;
	let top = "";
	let sub = "";
	try {
		const params = new URLSearchParams(window.location.search || "");
		const qTab = (params.get("tab") || "").trim().toLowerCase();
		const qSub = (params.get("subtab") || params.get("sub") || "").trim().toLowerCase();
		if (qTab) {
			if (LEGACY_TAB_ROUTES[qTab]) {
				return LEGACY_TAB_ROUTES[qTab];
			}
			top = qTab;
			sub = qSub;
		}
	} catch {}
	const rawHash = (window.location.hash || "").replace(/^#/, "").trim();
	if (rawHash) {
		const cleaned = rawHash.replace(/^tab\.routex\./i, "").replace(/^tab\./i, "");
		const parts = cleaned.split(/[./]/).map(p => p.trim().toLowerCase()).filter(Boolean);
		if (parts.length === 1 && LEGACY_TAB_ROUTES[parts[0]]) {
			return LEGACY_TAB_ROUTES[parts[0]];
		}
		if (parts.length >= 2) {
			if (LEGACY_TAB_ROUTES[parts[1]]) {
				return LEGACY_TAB_ROUTES[parts[1]];
			}
			return { top: parts[0], sub: parts[1] };
		}
		if (parts.length === 1) {
			return { top: parts[0], sub: "" };
		}
	}
	return top ? { top, sub } : null;
}

function dispatchScreenChanged(detail) {
	if (typeof window !== "undefined") {
		window.dispatchEvent(new CustomEvent("routex:screen-changed", { detail: detail || {} }));
	}
}

function activateTabRoute(rootEl, route) {
	if (!rootEl || !route || !route.top) return false;
	const topMenu = rootEl.querySelector(".cbi-tabmenu");
	if (!topMenu) return false;
	const topLi = topMenu.querySelector(`:scope > li[data-tab="${route.top}"]`);
	if (!topLi) return false;
	const topLink = topLi.querySelector("a") || topLi;
	topLink.click();
	if (route.sub) {
		const topPane = rootEl.querySelector(`.cbi-tabcontainer > [data-tab="${route.top}"]`) || rootEl.querySelector(`[data-tab="${route.top}"][data-tab-active]`);
		const subLi = topPane
			? topPane.querySelector(`.cbi-tabmenu > li[data-tab="${route.sub}"]`)
			: rootEl.querySelector(`.cbi-tabmenu li[data-tab="${route.sub}"]`);
		if (subLi) {
			const subLink = subLi.querySelector("a") || subLi;
			subLink.click();
		}
	}
	dispatchScreenChanged(route);
	return true;
}

function bindNavigationLifecycle(rootEl) {
	if (!rootEl || typeof window === "undefined") return;
	rootEl.addEventListener("click", ev => {
		const li = ev.target && ev.target.closest ? ev.target.closest(".cbi-tabmenu li[data-tab]") : null;
		if (!li) return;
		window.setTimeout(() => dispatchScreenChanged({ tab: li.getAttribute("data-tab") || "" }), 0);
	}, true);
	rootEl.addEventListener("cbi-tab-active", ev => {
		window.setTimeout(() => dispatchScreenChanged({ tab: ev?.detail?.tab || "" }), 0);
	}, true);
	const applyCurrentRoute = () => {
		const route = parseDirectTabRoute();
		if (route) activateTabRoute(rootEl, route);
		else dispatchScreenChanged({});
	};
	if (typeof window.__rxHashChangeHandler === "function") {
		window.removeEventListener("hashchange", window.__rxHashChangeHandler);
	}
	window.__rxHashChangeHandler = applyCurrentRoute;
	window.addEventListener("hashchange", window.__rxHashChangeHandler);
	window.setTimeout(applyCurrentRoute, 0);
}

function renderSectionAdd(e, o) {
	const s = form.GridSection.prototype.renderSectionAdd.apply(e, [o]);
	const u = s.querySelector(".cbi-section-create-name");
	return ui.addValidator(u, "uciname", !0, n => {
		const l = s.querySelector(".cbi-section-create > .cbi-button-add");
		const x = e.uciconfig || e.map.config;
		return n ? (uci.get(x, n) ? (l.disabled = !0, _("Expecting: %s").format(_("unique UCI identifier"))) : (l.disabled = null, !0)) : (l.disabled = !0, !0);
	}, "blur", "keyup"), s;
}

function getRuleEditButtonText() {
	const e = _("Edit rule action");
	return e === "Edit rule action" ? "Edit" : e;
}

function configureGridSection(e, o, s, u) {
	e.anonymous = !1;
	e.addremove = !0;
	e.sortable = !0;
	e.rowcolors = !0;
	e.nodescriptions = !0;
	e.modaltitle = function(n) {
		const l = uci.get(UCI_PACKAGE, n, "label");
		return n ? `${s}: ${l || n}` : u;
	};
	e.sectiontitle = function(n) {
		return uci.get(UCI_PACKAGE, n, "label") || n;
	};
	e.renderSectionAdd = function(n) {
		return renderSectionAdd(e, n);
	};
	if (o === "section") {
		e.renderRowActions = function(n) {
			return form.TableSection.prototype.renderRowActions.call(this, n, getRuleEditButtonText());
		};
	}
}

const EntryPoint = {
	async render() {
		main.injectGlobalStyles();
		const e = {
			loaded: !1,
			singBoxExtended: !1,
			singBoxTiny: !1,
			singBoxTailscale: !0,
			zapretInstalled: !1,
			zapret2Installed: !1,
			byedpiInstalled: !1,
			serverInboundsEnabledCount: -1
		};
		let o = null, s = null;
		const u = function() {
			if (s && server.applyServerCapabilities(s, e), typeof window < "u" && window.dispatchEvent(new CustomEvent(main.ROUTEX_ACTION_PROVIDERS_AVAILABILITY_EVENT, { detail: { zapretInstalled: e.zapretInstalled, zapret2Installed: e.zapret2Installed, byedpiInstalled: e.byedpiInstalled } })), main.store && typeof main.store.set == "function") {
				const t = main.store.get().diagnosticsSystemInfo;
				main.store.set({
					diagnosticsSystemInfo: {
						...t,
						providerInfoLoaded: !0,
						sing_box_extended: e.singBoxExtended ? 1 : 0,
						sing_box_tiny: e.singBoxTiny ? 1 : 0,
						sing_box_tailscale: e.singBoxTailscale ? 1 : 0,
						zapret_installed: e.zapretInstalled ? 1 : 0,
						zapret2_installed: e.zapret2Installed ? 1 : 0,
						byedpi_installed: e.byedpiInstalled ? 1 : 0,
						server_inbounds_enabled_count: e.serverInboundsEnabledCount,
						zapret_version: e.zapretInstalled ? t.zapret_version : "not installed",
						zapret2_version: e.zapret2Installed ? t.zapret2_version : "not installed",
						byedpi_version: e.byedpiInstalled ? t.byedpi_version : "not installed"
					}
				});
			}
		};
		const n = function(t) {
			e.loaded = !0;
			e.singBoxExtended = Number(t?.sing_box_extended) === 1;
			e.singBoxTiny = Number(t?.sing_box_tiny) === 1;
			e.singBoxTailscale = typeof t?.sing_box_tailscale > "u" ? !0 : Number(t.sing_box_tailscale) === 1;
			e.zapretInstalled = Number(t?.zapret_installed) === 1;
			e.zapret2Installed = Number(t?.zapret2_installed) === 1;
			e.byedpiInstalled = Number(t?.byedpi_installed) === 1;
			const r = typeof t?.server_inbounds_enabled_count < "u" ? Number(t.server_inbounds_enabled_count) : -1;
			return e.serverInboundsEnabledCount = Number.isFinite(r) ? r : -1, u(), e;
		};
		const l = function(t) {
			const r = n(t?.capabilities || t || {});
			return typeof main.applyUiStateToStore == "function" && t?.service
				? main.applyUiStateToStore(t)
				: main.store && typeof main.store.set == "function" && t?.service && main.store.set({
					servicesInfoWidget: {
						loading: !1,
						failed: !1,
						data: {
							singbox: Number(t.service.sing_box?.running) || 0,
							routexRunning: Number(t.service.routex?.running) || 0,
							routexEnabled: Number(t.service.routex?.enabled) || 0,
							routexStatus: t.service.routex?.status || ""
						}
					}
				}), r;
		};
		const x = function() {
			return Promise.allSettled([
				main.RouteXShellMethods.getServerCapabilities(),
				main.RouteXShellMethods.checkZapretRuntime(),
				main.RouteXShellMethods.checkZapret2Runtime(),
				main.RouteXShellMethods.checkByedpiRuntime(),
				main.RouteXShellMethods.checkInboundsConfig()
			]).then(([t, r, d, a, A]) => {
				const c = t.status === "fulfilled" ? t.value : null;
				const z = r.status === "fulfilled" ? r.value : null;
				const E = d.status === "fulfilled" ? d.value : null;
				const q = a.status === "fulfilled" ? a.value : null;
				const C = A.status === "fulfilled" ? A.value : null;
				return n({
					sing_box_extended: c?.success && Number(c.data?.sing_box_extended) === 1 ? 1 : 0,
					sing_box_tiny: c?.success && Number(c.data?.sing_box_tiny) === 1 ? 1 : 0,
					sing_box_tailscale: !c?.success || typeof c.data?.sing_box_tailscale > "u" || Number(c.data?.sing_box_tailscale) === 1 ? 1 : 0,
					zapret_installed: z?.success && Number(z.data?.zapret_installed) === 1 ? 1 : 0,
					zapret2_installed: E?.success && Number(E.data?.zapret2_installed) === 1 ? 1 : 0,
					byedpi_installed: q?.success && Number(q.data?.byedpi_installed) === 1 ? 1 : 0,
					server_inbounds_enabled_count: C?.success && typeof C.data?.enabled_count < "u" ? C.data.enabled_count : -1
				});
			});
		};
		const f = function() {
			return e.loaded ? Promise.resolve(e) : o || (o = main.RouteXShellMethods.getUiCapabilities().then(t => {
				if (!t?.success) throw new Error("UI capabilities request failed");
				return n(t.data);
			}).catch(t => (console.warn("Failed to load RouteX UI capabilities", t), main.RouteXShellMethods.getUiState().then(r => {
				if (!r?.success) throw new Error("UI state request failed");
				return l(r.data);
			}).catch(r => (console.warn("Failed to load RouteX UI state", r), x())))).finally(() => {
				o = null;
			})), o;
		};

		const i = new form.Map(UCI_PACKAGE, trTab("RouteX Settings"), trTab("Configuration for RouteX service"));
		i.tabbed = !0;

		const U = i.handleSaveApply;
		i.handleSaveApply = function(t, r) {
			const d = function() {
				main.RouteXShellMethods.getUiState().then(a => {
					a?.success && typeof main.applyUiStateToStore == "function" && main.applyUiStateToStore(a.data);
				}).catch(() => null);
			};
			if (main.store && typeof main.store.set == "function") {
				const a = main.store.get().servicesInfoWidget;
				main.store.set({ servicesInfoWidget: { ...a, data: { ...a.data, routexStatus: "reloading" } } });
			}
			return Promise.resolve(history.snapshotBeforeSave("luci_save")).catch(() => null).then(() => U.call(this, t, r)).then(a => (window.setTimeout(d, 250), a)).catch(a => {
				throw d(), a;
			});
		};
		const Hsave = i.handleSave;
		if (typeof Hsave == "function") {
			i.handleSave = function(t) {
				return Promise.resolve(history.snapshotBeforeSave("luci_save")).catch(() => null).then(() => Hsave.call(this, t));
			};
		}

		// 1. Dashboard
		const p = i.section(form.TypedSection, "dashboard", trTab("Dashboard"));
		p.anonymous = !0; p.addremove = !1; p.cfgsections = function() { return ["dashboard"]; };
		dashboard.createDashboardContent(p);

		// 2. Monitoring
		const g = i.section(form.TypedSection, "monitoring", trTab("Monitoring"));
		g.anonymous = !0; g.addremove = !1; g.cfgsections = function() { return ["monitoring"]; };
		monitoring.createMonitoringContent(g);

		// 3. Sections
		const w = i.section(form.GridSection, "section", trTab("Sections"), _("Drag rows to change priority. The rule at the top is checked first."));
		configureGridSection(w, "section", _("Section"), _("Add a section"));
		section.configureSectionSection(w, { loadActionProvidersAvailability: f });
		section.createSectionContent(w);

		// 4. Subscriptions & Tunnels
		const CAT = i.section(form.TypedSection, "catalog", trTab("Subscriptions & Tunnels"));
		CAT.anonymous = !0; CAT.addremove = !1; CAT.cfgsections = function() { return ["catalog"]; };
		catalog.createCatalogContent(CAT);

		// 5. Settings (with sub-tabs: General, Devices, Adblock, Gaming presets, Profiles, Configuration History)
		const S = i.section(form.TypedSection, "settings", trTab("Settings"));
		S.anonymous = !0; S.addremove = !1; S.cfgsections = function() { return ["settings"]; };
		S.tab("general", trTab("General"));
		S.tab("alice", trTab("Devices"));
		S.tab("adblock", trTab("Adblock"));
		S.tab("gaming", trTab("Gaming presets"));
		S.tab("profiles", trTab("Profiles"));
		S.tab("history", trTab("Configuration History"));
		theme.addTabHero(wrapSectionTab(S, "general"), {
			id: "general",
			icon: "sliders",
			accent: "#3b82f6",
			title: trTab("General"),
			subtitle: theme.trText("DNS protocol, traffic handling, list updates, and core engine settings", "Параметры DNS, перехвата трафика, обновления списков и ядра RouteX")
		});
		settings.createSettingsContent(wrapSectionTab(S, "general"), e);
		theme.addTabHero(wrapSectionTab(S, "alice"), {
			id: "alice",
			icon: "devices",
			accent: "#0ea5e9",
			title: trTab("Devices"),
			subtitle: theme.trText("Choose which LAN devices use RouteX or bypass it directly", "Управление маршрутизацией устройств локальной сети через RouteX или напрямую")
		});
		alice.createAliceContent(wrapSectionTab(S, "alice"));
		adblock.createAdblockContent(wrapSectionTab(S, "adblock"));
		theme.addTabHero(wrapSectionTab(S, "gaming"), {
			id: "gaming",
			icon: "gamepad",
			accent: "#8b5cf6",
			title: trTab("Gaming presets"),
			subtitle: theme.trText("Route game stores through proxy while keeping game traffic direct", "Маршрутизация игровых магазинов через прокси при прямом игровом трафике")
		});
		gaming.createGamingContent(wrapSectionTab(S, "gaming"));
		theme.addTabHero(wrapSectionTab(S, "profiles"), {
			id: "profiles",
			icon: "layers",
			accent: "#10b981",
			title: trTab("Profiles"),
			subtitle: theme.trText("Save, compare, switch, and import/export RouteX configuration profiles", "Сохранение, сравнение, переключение и импорт/экспорт профилей конфигурации RouteX")
		});
		profiles.createProfilesContent(wrapSectionTab(S, "profiles"));
		history.createHistoryContent(wrapSectionTab(S, "history"));

		// 6. Components
		const y = i.section(form.TypedSection, "updates", trTab("Components"));
		y.anonymous = !0; y.addremove = !1; y.cfgsections = function() { return ["updates"]; };
		updates.createUpdatesContent(y);

		// 7. Servers
		const h = i.section(form.GridSection, "server", trTab("Servers"), _("Accept external proxy connections and route them with sing-box."));
		configureGridSection(h, "server", _("Server"), _("Add a server inbound"));
		s = h;
		server.configureServerSection(h, { loadCapabilities: f });
		server.createServerContent(h, e);

		// 8. Diagnostics (with sub-tabs: Diagnostics, Routing check, RouteX Doctor, Service Check, Smart DPI Lab)
		const I = i.section(form.TypedSection, "diagnostic", trTab("Diagnostics"));
		I.anonymous = !0; I.addremove = !1; I.cfgsections = function() { return ["diagnostic"]; };
		I.tab("general", trTab("Diagnostics"));
		I.tab("routing", trTab("Routing check"));
		I.tab("doctor", trTab("RouteX Doctor"));
		I.tab("service_check", trTab("Service Check"));
		I.tab("dpi_lab", trTab("Smart DPI Lab"));
		diagnostic.createDiagnosticContent(wrapSectionTab(I, "general"));
		theme.addTabHero(wrapSectionTab(I, "routing"), {
			id: "routing",
			icon: "route",
			accent: "#3b82f6",
			title: trTab("Routing check"),
			subtitle: theme.trText("Trace which rule and outbound will handle a device connection to a domain or IP", "Проверка того, какое правило и какой выход обработают подключение устройства к сайту или IP")
		});
		routing.createRoutingContent(wrapSectionTab(I, "routing"));
		doctor.createDoctorContent(wrapSectionTab(I, "doctor"));
		serviceCheck.createServiceCheckContent(wrapSectionTab(I, "service_check"));
		dpiLab.createDpiLabContent(wrapSectionTab(I, "dpi_lab"));

		await f().catch(() => null);
		const N = await i.render();
		N.classList.add("routex-unified-ui");
		theme.injectStyles();
		bindNavigationLifecycle(N);
		main.coreService({ waitForLogWatcherStart: f, logWatcherStartDelayMs: 5e3 });
		return N;
	}
};

return view.extend(EntryPoint);
