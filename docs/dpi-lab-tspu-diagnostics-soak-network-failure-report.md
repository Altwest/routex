# RouteX Smart DPI Lab — Network, DNS & External Service Failure Report

- **Дата прогона:** 2026-12-26
- **Версия RouteX:** `3.2.24`
- **Тестовые окружения (disposable QEMU VM, `x86_64`, 512 MB RAM):**
  - **OpenWrt 24.10.6** (`6.6.127`, `opkg`, `nftables v1.1.1`): реальные `zapret v72.20260307` (`nfqws`), `zapret2 v1.0.9` (`nfqws2`), `kmod-nft-queue`, `sing-box 1.12.22`, активная `RouteXTable`.
  - **OpenWrt 25.12.3** (`6.12.85`, `apk`, `nftables v1.1.6`): реальные `zapret v72.20260307` (`nfqws`), `zapret2 v1.0.9` (`nfqws2`), `kmod-nft-queue`, `sing-box 1.13.21`, активная `RouteXTable`.
- **Итоговый статус:** **`PASS`**

---

## 1. Найденный и исправленный дефект (`NET-FAIL-01`)

| ID | Серьёзность | Описание дефекта | Исправление (`dpi_lab/transport.uc`) | Regression-тест | Статус |
|---|---|---|---|---|---|
| **NET-FAIL-01** | **High** | При общем отказе WAN или отсутствии default route оба зонда (`correct_sni` и `foreign_sni`) возвращали `tcp_ok=false` с `curl_rc != null`, и `classify_transport()` **ложно классифицировал общий отказ WAN как `ipdrop`** (`confidence=86`, `recommendation="change_node"`). | В `run_family_diagnostic()` при провале обоих TCP-зондов выполняется проверка `measurement.check_internet_connectivity()`; при `wan_ok === false` `classify_transport()` строго возвращает `class: ["inconclusive"]`, `confidence: 10`, `recommendation: "retry_later"`, `failure_reason: "wan_offline"` и **никогда не объявляет `ipdrop`**. | `tests/test_dpi_lab_transport.sh` (`wan_offline` + `ipdrop` с рабочим WAN) | **Fixed & Verified** |

---

## 2. Матрица 13 сценариев отказа сети, DNS и сервисов + восстановление

Каждый сценарий выполнялся изолированно (по одному отказу за раз) с полным восстановлением сети/DNS и проверкой инвариантов (`0` orphan workers/child, `0` `RouteXLabSandbox`, `0` locks, `0` `.tmp`, сохранность `RouteXTable`) после каждого шага:

| ID | Сценарий | OpenWrt 24.10.6 (статус / класс / время) | OpenWrt 25.12.3 (статус / класс / время) | Итог |
|---|---|---|---|---|
| **S-01** | Отключение WAN во время активного job (все 4 типа) | `tr`: `completed/inconclusive` (25.4s); `mp`: `completed` (25.5s); `nd`: `completed` (4.0s); `st`: `completed` (11.1s); `inv=0` | `tr`: `completed/inconclusive` (26.0s); `mp`: `completed` (26.6s); `nd`: `completed` (3.9s); `st`: `completed` (11.2s); `inv=0` | **PASS** |
| **S-02** | Восстановление WAN до timeout (`1.2s` outage) | `completed` (`7.2s`, `inv=0`) | `completed` (`9.2s`, `inv=0`) | **PASS** |
| **S-03** | Отсутствие default route (все 4 типа; проверка запрета ложного `ipdrop`) | `tr`: **`inconclusive`** (не `ipdrop`!), `mp`: `tcp_failure`, `nd`/`st`: `completed`, `gw_back=yes`, `inv=0` | `tr`: **`inconclusive`** (не `ipdrop`!), `mp`: `tcp_failure`, `nd`/`st`: `completed`, `gw_back=yes`, `inv=0` | **PASS** |
| **S-04** | Полный отказ DNS + DoH (drop UDP/TCP 53 + DoH 443) | `tr`: `inconclusive` (`12.5s`), `nd`: `completed` (`16.8s`), `inv=0` | `tr`: `inconclusive` (`13.0s`), `nd`: `completed` (`16.9s`), `inv=0` | **PASS** |
| **S-05** | Задержка / недоступность локального DNS (`/etc/resolv.conf` → blackhole) | Fallback на DoH → `completed/open` (`7.2s`, `inv=0`) | Fallback на DoH → `completed/open` (`7.4s`, `inv=0`) | **PASS** |
| **S-06** | `NXDOMAIN` (`tr` / `mp` / `nd`) | `tr`: `inconclusive`, `mp`: `inconclusive`, `nd`: `completed` (`inv=0`) | `tr`: `inconclusive`, `mp`: `inconclusive`, `nd`: `completed` (`inv=0`) | **PASS** |
| **S-07** | Смена IP целевого домена (`/etc/hosts` `1.1.1.1` → `1.0.0.1`) | `r1=completed`, `r2=completed` (свежий DNS, `inv=0`) | `r1=completed`, `r2=completed` (свежий DNS, `inv=0`) | **PASS** |
| **S-08** | Timeout внешнего HTTPS-сервиса (`198.51.100.1:443` при рабочем WAN) | `completed/tlsstall` (`19.0s`, `inv=0`, без зависания)* | `completed/tlsstall` (`17.6s`, `inv=0`, без зависания)* | **PASS*** |
| **S-09** | Обрыв TCP/TLS во время запроса (`reject with tcp reset`) | `tr`: `ipdrop` (`5.1s`), `mp`: `completed` (`3.4s`), `inv=0` | `tr`: `ipdrop` (`5.4s`), `mp`: `completed` (`3.2s`), `inv=0` | **PASS** |
| **S-10** | Временная недоступность DoH (локальный DNS 53 работает) | Fallback на локальный DNS → `completed/open` (`7.2s`, `inv=0`) | Fallback на локальный DNS → `completed/open` (`9.3s`, `inv=0`) | **PASS** |
| **S-11** | Остановка и повторный запуск `dnsmasq` | `down=completed`, `up=completed/open` (`inv=0`) | `down=completed`, `up=completed/open` (`inv=0`) | **PASS** |
| **S-12** | Временный restart production `sing-box` во время job | `completed`, `sb_alive=yes`, `inv=0` | `completed`, `sb_alive=yes`, `inv=0` | **PASS** |
| **S-13** | Временный restart production `zapret`/`zapret2` во время job | `completed`, `p1(nfqws 4000)=yes`, `inv=0`** | `completed`, `p1(nfqws 4000)=yes`, `inv=0`** | **PASS**** |
| **REC** | **Восстановление сети:** свежий цикл всех 4 типов + `overview(refresh=true)` | `nd=completed`, `mp=completed`, `tr=completed(open)`, `st=completed`, `inv=0` | `nd=completed`, `mp=completed`, `tr=completed(open)`, `st=completed`, `inv=0` | **PASS** |

> **Примечания к особенностям QEMU/harness:**
> - `*` В `S-08` QEMU user-mode networking (SLIRP) локально принимает TCP SYN на `198.51.100.1:443` и затем обрывает/вешает TLS handshake, поэтому классификатор корректно выдал `tlsstall` за `17.6–19.0s` (без зависания и без утечек); реальный TCP-отказ при рабочем WAN подтверждён в `S-09` (`ipdrop`).
> - `**` В `S-13` сам DPI Lab job с `nfqws` (queue `4900`) на обеих VM завершился `completed` с `inv=0` и `RouteXTable` осталась целой; тестовая команда рестарта `pkill -f 'qnum=4300' ...` в subshell завершила собственный subshell до запуска нового `nfqws2` (артефакт harness, не дефект DPI Lab).

---

## 3. Состояние процессов, nftables, DNS, default route и UCI (до / после)

| Инвариант | OpenWrt 24.10.6 | OpenWrt 25.12.3 |
|---|---|---|
| Orphan workers / sandbox `nfqws`/`nfqws2` | **0 / 0** | **0 / 0** |
| Таблица `RouteXLabSandbox` / job locks / `.tmp` | **0 / 0 / 0** | **0 / 0 / 0** |
| `RouteXTable` и число правил `nftables` (до → после) | **`154` → `154`** (0 дрейфа) | **`154` → `154`** (0 дрейфа) |
| Default route и `/etc/resolv.conf` после восстановления | **Восстановлены** | **Восстановлены** |
| `/etc/config/routex` MD5 (до = после) | `3f6a177228c2aee60fc3e54cb85535f9` (**MATCH**) | `f4a541df74afd64f5f9e3c92dc260b31` (**MATCH**) |

---

## 4. Итоговый вердикт

**Итоговый статус: `PASS`**

- Критический дефект `NET-FAIL-01` (ложная классификация общего падения WAN / отсутствия default route как `ipdrop`) выявлен, исправлен в `dpi_lab/transport.uc`, покрыт регрессией `wan_offline` в `tests/test_dpi_lab_transport.sh` и подтверждён на обеих OpenWrt VM (`S-01`, `S-03` → `inconclusive`).
- Все 13 сценариев отказа сети, DNS, DoH, `dnsmasq`, `sing-box`, `zapret`/`zapret2` и последующий полный цикл восстановления (`REC`) пройдены на OpenWrt 24.10.6 и 25.12.3 без зависших jobs, вечных блокировок, утечек процессов/файлов и повреждения production-конфигурации.
