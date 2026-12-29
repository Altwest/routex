# RouteX Smart DPI Lab — Real-Browser LuCI Acceptance Report (Task 9)

**Date:** 2026-12-26
**Browser:** Google Chrome `159.0.8154.113` (real Chromium engine via Chrome DevTools Protocol, `--headless=new`)
**Targets:**
- **OpenWrt 24.10.6** (`x86_64`, `opkg`, live LuCI + `uhttpd` + `rpcd`, Russian locale `luci.main.lang=ru`)
- **OpenWrt 25.12.3** (`x86_64`, `apk`, live LuCI + `uhttpd` + `rpcd`, Russian locale `luci.main.lang=ru`)
**Package Version:** RouteX `3.2.24` (`routex`, `luci-app-routex`, `luci-i18n-routex-ru`)
**Final Verdict:** **PASS**

---

## 1. Executive Summary

Real-browser acceptance testing was performed against live `LuCI/uhttpd` instances running on disposable QEMU VMs for both **OpenWrt 24.10.6** and **OpenWrt 25.12.3** using **Google Chrome `159.0.8154.113`** (not DOM mocks).

Running in a real browser against live OpenWrt `LuCI` / `uhttpd` uncovered **4 real production defects (`LUCI-ACC-01`…`LUCI-ACC-04`)** that mock DOM tests could not detect:
- **`LUCI-ACC-02` (Critical):** LuCI's real `dom.create()` (`E(...)`) rendered `disabled: null` as an active HTML `disabled` attribute on the Transport, Media Probe, and Node Discovery start buttons, making them unclickable even when no job was running.
- **`LUCI-ACC-01` (Medium):** Missing `Copy JSON` and `Copy Text Report` actions for diagnostic results, plus missing `overflow-wrap:anywhere` on long error/evidence blocks.
- **`LUCI-ACC-03` (Medium):** Unthrottled `setInterval(..., 2500)` polling firing 4 concurrent `/cgi-bin/cgi-exec` calls without an in-flight guard (`pollInFlight`).
- **`LUCI-ACC-04` (Medium):** `loadData()` bursting 10 parallel `/cgi-bin/cgi-exec` calls on mount (exceeding OpenWrt's default `uhttpd max_requests=3`), plus missing `</dev/null` on `spawn_worker()` in `lab.uc`.

All 4 defects were fixed in `dpi_lab.js` and `lab.uc`, deployed to both OpenWrt VMs, and re-verified in real Chrome `159.0.8154.113` with **100% PASS** across all acceptance scenarios and regressions.

---

## 2. Acceptance Scenario Matrix

| # | Scenario | OpenWrt 24.10.6 | OpenWrt 25.12.3 | Notes |
|---|---|---|---|---|
| 1 | LuCI login (`root` / password auth) | **PASS** | **PASS** | Live `/cgi-bin/luci/` form auth |
| 2 | Open RouteX Dashboard (`/admin/services/routex`) | **PASS** | **PASS** | `.routex-dpi-lab` mounted cleanly |
| 3 | Open tab «ТСПУ и Транспорт» | **PASS** | **PASS** | `Диагностика` → `Лаборатория DPI` → `ТСПУ и Транспорт` |
| 4 | Capability info (`IPv6`, `uTLS`, `nftables`, `nf_conntrack`) | **PASS** | **PASS** | Explicit `supported` / `unsupported` / `not_configured` / `not_tested` badges |
| 5a | `node_discovery` launch, completion & table | **PASS** | **PASS** | Verified `1.0.0.1` row rendered; write (`routex-config`) + read (`routex-read`) split confirmed |
| 5b | `media_probe` launch & `expired_url` UI | **PASS** | **PASS** | Deterministic `expired_url` badge + Russian hint «Ссылка истекла…» |
| 5c | `transport_diagnostic` launch, mid-job reload & cancel | **PASS** | **PASS** | Started (`[data-job-banner="running"]`), `Page.reload()`, resumed & terminated cleanly with SNI/Probe table |
| 5d | `strategy_test` (`Quick Test` + `Emergency Stop`) | **PASS** | **PASS** | Launched from Overview tab, stopped cleanly |
| 6 | Cancel during active job | **PASS** | **PASS** | Verified on `transport_diagnostic` & `strategy_test` |
| 7 | Page reload mid-job (`Page.reload`) | **PASS** | **PASS** | State and polling recovered without duplicate timers or JS errors |
| 8 | Switch to another tab and return | **PASS** | **PASS** | `Overview` ↔ `ТСПУ и Транспорт` preserves form & state |
| 9 | Terminal polling stop (no infinite polling) | **PASS** | **PASS** | `dpi_delta=0` requests over 6s after terminal; `data-rx-screen-polling="0"` |
| 10 | Two simultaneous LuCI browser sessions | **PASS** | **PASS** | 2nd tab opened `/admin/services/routex` concurrently (`tab2Errs=0`) |
| 11 | Statuses (`open`/`inconclusive`/`unsupported`/`not_configured`/`not_tested`/`cancelled`/`stopped_resource_limit`) | **PASS** | **PASS** | Live `stopped_resource_limit` banner verified (`CPU load too high (100% > 30% limit)`) + capability/probe badges |
| 12 | Copy JSON & Copy Text Report | **PASS** | **PASS** | Verified `Copy JSON` (`"node_discovery_result"`) and `Copy Text Report` (`RouteX DPI Lab Report (...)`) |
| 13 | Long errors & evidence wrapping | **PASS** | **PASS** | `word-break:break-word;overflow-wrap:anywhere` verified across viewports |
| 14 | Node & Transport probe tables | **PASS** | **PASS** | Horizontal scroll container `.rx-table-wrap` (`overflow-x: auto`) verified |
| 15 | Responsive layout (Desktop / Tablet / Mobile) | **PASS** | **PASS** | `0px` horizontal overflow across all 3 viewports |

---

## 3. DevTools Console, Network & Security Audit

### 3.1 Console & Network

| Metric | OpenWrt 24.10.6 | OpenWrt 25.12.3 |
|---|---|---|
| DPI Lab JS exceptions (`dpi_lab.js`) | `0` | `0` |
| DPI Lab Console errors | `0` | `0` |
| Mixed-content warnings | `0` | `0` |
| Failed HTTP requests (`>= 400`, excl. login `403`) | `0` | `0` |
| Total `dpi_lab_action` RPC calls captured | `59` | `59` |
| Idle DPI Lab polling after terminal (6s) | `0` (`attr=0`) | `0` (`attr=0`) |

> **Pre-existing non-DPI-Lab observation:** On RouteX Dashboard initial load, `dashboard.js` logged a pre-existing `RPCError: RPC call to uci/get failed with error -32002: Access denied` (unrelated to `dpi_lab.js`, which had `0` JS exceptions and `0` console errors on both OpenWrt versions).

### 3.2 ACL, Read/Write Separation & Security (Live Browser Context)

- **Read/Write RPC separation:** Captured `/cgi-bin/cgi-exec` calls confirmed `*_start` and `*_cancel` exclusively invoke `/usr/bin/routex-config`, while `overview`, `*_status`, and `*_result` exclusively invoke `/usr/bin/routex-read`.
- **Read-only ACL enforcement:** Direct browser `fetch('/ubus/')` calling `/usr/bin/routex-read` with `{"action":"transport_start","domain":"example.com"}` was rejected (`ReadOnlyBlocked=true` on both VMs).
- **Shell/curl flag injection rejection:** Direct browser `fetch('/ubus/')` calling `/usr/bin/routex-config` with `domain: "example.com;id"` and `utls_profile: "--config /etc/passwd"` was rejected (`ShellFlagBlocked=true` on both VMs).
- **DOM XSS protection:** Injecting `<img src=x onerror="window.__xss_fired=true">` into the domain field triggered client-side validation and never executed (`window.__xss_fired === false`).

---

## 4. Responsive Viewport Verification

| Viewport | Dimensions | OpenWrt 24.10.6 | OpenWrt 25.12.3 |
|---|---|---|---|
| Desktop | `1440×900` (`dpr=1`) | `overflow=0px`, `17` visible buttons, `scrollTbl=true` | `overflow=0px`, `17` visible buttons, `scrollTbl=true` |
| Tablet | `768×1024` (`dpr=1`) | `overflow=0px`, `17` visible buttons, `scrollTbl=true` | `overflow=0px`, `17` visible buttons, `scrollTbl=true` |
| Mobile | `390×844` (`dpr=2`, mobile) | `overflow=0px`, `17` visible buttons, `scrollTbl=true` | `overflow=0px`, `17` visible buttons, `scrollTbl=true` |

---

## 5. Defects Found & Fixed During Real-Browser Acceptance

| ID | File | Root Cause | Fix |
|---|---|---|---|
| **LUCI-ACC-01** | `luci-app-routex/.../dpi_lab.js` | Missing Copy JSON / Copy Text Report buttons for TSPU diagnostic results; long error/evidence text lacked wrap rules | Added `copyTextToClipboard()`, `formatDiagnosticTextReport()`, `Copy JSON` & `Copy Text Report` buttons, and `word-break:break-word;overflow-wrap:anywhere` |
| **LUCI-ACC-02** | `luci-app-routex/.../dpi_lab.js` | Real LuCI `E()` (`dom.create`) treated `disabled: null` as setting the `disabled` attribute on `trStartBtn`, `mpStartBtn`, `ndStartBtn`, and `chkCt` | Removed `disabled: ... ? ... : null` from `E()` attributes; set `btn.disabled = true` imperatively only when `activeJob` is truthy (or `!caps.nf_conntrack`) |
| **LUCI-ACC-03** | `luci-app-routex/.../dpi_lab.js` | `startPolling()` `setInterval` lacked an in-flight guard and queried all 4 endpoints on every 2.5s tick | Added `state.pollInFlight` guard and selective polling of only the active diagnostic job kind |
| **LUCI-ACC-04** | `luci-app-routex/.../dpi_lab.js`, `routex/.../dpi_lab/lab.uc` | `loadData()` fired 10 simultaneous `/cgi-bin/cgi-exec` calls exceeding OpenWrt `uhttpd max_requests=3`; `spawn_worker()` did not detach `stdin` | Batched `loadData()` into 4 waves of 2–3 requests; added `</dev/null` in `lab.uc` `spawn_worker()` |

---

## 6. Post-Fix Regressions & Cleanup

- `node --check dpi_lab.js` + `tests/test_luci_dpi_lab.mjs` + `tests/test_luci_security.mjs`: **PASS**
- `tests/test_acl.sh`, `tests/test_dpi_lab_chaos_fixes.sh`, `tests/test_dpi_lab_foundation.sh`, `tests/test_dpi_lab_transport.sh`, `tests/test_dpi_lab_media_nodes.sh`: **PASS**
- Disposable QEMU VMs terminated and temporary files removed (`QEMU_CLEAN=0`).
- **Remaining `not_tested` items (unchanged by scope):** Task 6 (skipped by user) and Task 8 (`ByeDPI` compatibility, skipped by user).
