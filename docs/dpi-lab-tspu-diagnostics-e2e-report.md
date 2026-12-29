# RouteX Smart DPI Lab — End-to-End LAN Client Traffic Report

- **Дата прогона:** 2026-12-26
- **Версия RouteX:** `3.2.24`
- **Тестовые окружения (disposable QEMU VM, `x86_64`, 512 MB RAM):**
  - **OpenWrt 24.10.6** (`6.6.127`, `opkg`, `nftables v1.1.1`): реальные `sing-box 1.12.22` (TPROXY `:12345`), `zapret v72.20260307` (`nfqws` queue `4000`), `zapret2 v1.0.9` (`nfqws2` queue `4300`), `kmod-nft-queue`, `kmod-nft-tproxy`, `kmod-veth`.
  - **OpenWrt 25.12.3** (`6.12.85`, `apk`, `nftables v1.1.6`): реальные `sing-box 1.13.21` (TPROXY `:12345`), `zapret v72.20260307` (`nfqws` queue `4000`), `zapret2 v1.0.9` (`nfqws2` queue `4300`), `kmod-nft-queue`, `kmod-nft-tproxy`, `kmod-veth`.
- **Итоговый статус:** **`PASS`** (с отметкой: `ByeDPI`/`ciadpi` не установлен → `not_tested`; пропущенная Задача 6 → `not_tested`)

---

## 1. Топология E2E-теста

```text
[LAN Client 1: netns lan_cli1]          [LAN Client 2: netns lan_cli2]
  192.168.155.11/24 (veth_c1)             192.168.155.12/24 (veth_c2)
              \                                       /
               +--------> [br-e2e: 192.168.155.1/24] <+
                                     |
                     OpenWrt Router (RouteX 3.2.24)
            +------------------------+------------------------+
            |                                                 |
  [RouteXTable (prerouting/mangle/proxy)]          [RouteXLabSandbox (output -155)]
   - @routex_subnets { 1.0.0.1 } -> TPROXY :12345   - @lab_targets_v4 (только тестовые IP)
   - sing-box TPROXY (:12345, mark 0x08000000)      - SANDBOX_BYPASS_MARK 0x10000000
   - policy route table 105 (fwmark 0x04000000)     - NFQUEUE 4900 (nfqws) / 4950 (nfqws2)
   - production nfqws (4000) & nfqws2 (4300)        - НЕ затрагивает prerouting/forward LAN!
            |                                                 |
            +------------------> [br-lan / WAN NAT] ----------+---> Internet
```

- **LAN Client 1 (`lan_cli1`):** отправляет реальный HTTPS-трафик на `https://1.0.0.1/` (перехватывается `RouteXTable` → `sing-box` TPROXY `:12345`) и обычный HTTPS на `https://example.com/` (через DNS + NAT forward).
- **LAN Client 2 (`lan_cli2`):** отправляет реальный трафик на YouTube (`https://www.youtube.com/generate_204`) и `https://example.com/` через роутер.
- **DPI Lab (роутер):** параллельно запускает `media_probe` (`nfqws` 4900), `node_discovery`, `transport_diagnostic` (`nfqws2` 4950) и `strategy_test` (`nfqws` 4900 + `nfqws2` 4950).

---

## 2. Результаты E2E-сценариев (OpenWrt 24.10.6 & OpenWrt 25.12.3)

| Сценарий | Описание | OpenWrt 24.10.6 | OpenWrt 25.12.3 | Итог |
|---|---|---|---|---|
| **Baseline** | Проверка LAN-клиентов до запуска DPI Lab (`cli1` TPROXY `1.0.0.1`, `cli1` HTTPS `example.com`, `cli2` YouTube `204`) | `tproxy=301`, `https=200`, `yt=204`, `tproxy_pkts=15`, `nft=160` | `tproxy=301`, `https=200`, `yt=204`, `tproxy_pkts=16`, `nft=160` | **PASS** |
| **E2E-01** | `lan_cli1` открывает обычный HTTPS (`example.com`) + TPROXY (`1.0.0.1`) во время активного `media_probe` (`nfqws` 4900) | `job=completed`, `cli1=4:0` (0 обрывов) | `job=completed`, `cli1=4:0` (0 обрывов) | **PASS** |
| **E2E-02** | `lan_cli2` использует YouTube (`generate_204`) во время `node_discovery` (`DNS + conntrack + TCP 443`) | `job=completed`, `cli2=4:0` (0 обрывов) | `job=completed`, `cli2=4:0` (0 обрывов) | **PASS** |
| **E2E-03** | **2 LAN-клиента одновременно** (`cli1` TPROXY `1.0.0.1` + `cli2` YouTube `204`) во время `transport_diagnostic` (`nfqws2` 4950) | `job=completed`, `cli1=4:0`, `cli2=4:0` (0 обрывов) | `job=completed`, `cli1=4:0`, `cli2=4:0` (0 обрывов) | **PASS** |
| **E2E-04** | Production `sing-box` TPROXY + `nfqws` (4000) + `nfqws2` (4300) работают во время `strategy_test` (`nfqws` 4900 + `nfqws2` 4950) | `job=completed`, `cli=5:0` (0 обрывов) | `job=completed`, `cli=5:0` (0 обрывов) | **PASS** |
| **E2E-05** | **Post-cleanup:** трафик обоих клиентов, счётчики TPROXY, `nftables`, процессы, UCI | `tproxy=301`, `yt=204`, `tproxy_pkts: 15→239`, `nft: 160→160`, `sbx=absent`, `orph=0`, `prod=sb/nfq1/nfq2` | `tproxy=301`, `yt=204`, `tproxy_pkts: 16→240`, `nft: 160→160`, `sbx=absent`, `orph=0`, `prod=sb/nfq1/nfq2` | **PASS** |

---

## 3. Счётчики nftables/TPROXY, процессы и сохранность конфигурации

| Инвариант | OpenWrt 24.10.6 | OpenWrt 25.12.3 |
|---|---|---|
| Пакеты LAN-клиента через реальный `sing-box` TPROXY (`:12345`) | **`15` → `239` (+224 пакета)** | **`16` → `240` (+224 пакета)** |
| Общее число правил `nftables` (до → после) | **`160` → `160`** (0 дрейфа) | **`160` → `160`** (0 дрейфа) |
| Таблица `RouteXLabSandbox` после cleanup | **отсутствует (`absent`)** | **отсутствует (`absent`)** |
| Orphan workers / sandbox `nfqws`/`nfqws2` (4900/4950) | **0** | **0** |
| Production `sing-box` / `nfqws` (4000) / `nfqws2` (4300) | **Все 3 живы** (`6553`, `6554`, `6555`) | **Все 3 живы** (`6470`, `6471`, `6472`) |
| Конфликты между production и sandbox | **Не обнаружено (0)** | **Не обнаружено (0)** |
| `/etc/config/routex` MD5 (до = после) | `3f6a177228c2aee60fc3e54cb85535f9` (**MATCH**) | `f4a541df74afd64f5f9e3c92dc260b31` (**MATCH**) |

---

## 4. Непроверенные элементы (`not_tested`)

- **`ByeDPI` (`ciadpi`):** бинарник `ciadpi` не установлен в тестовых VM — статус **`not_tested`** (статическая совместимость `mangle_output` UID-bypass подтверждена в Chaos Audit).
- **Задача 6 (пропущена по решению пользователя):** статус **`not_tested`**.

---

## 5. Итоговый вердикт

**Итоговый статус: `PASS`**

На обеих OpenWrt VM (24.10.6 и 25.12.3) подтверждено вживую на 2 изолированных LAN-клиентах (`lan_cli1`, `lan_cli2`), что параллельный запуск всех 4 типов DPI Lab jobs (`media_probe`, `node_discovery`, `transport_diagnostic`, `strategy_test` с реальными `nfqws` 4900 и `nfqws2` 4950) **не прерывает и не деградирует** пользовательский интернет (обычный HTTPS, YouTube, DNS и реальный `sing-box` TPROXY: `100%` успешных клиентских запросов, `239–240` TPROXY-пакетов), не изменяет `RouteXTable` (`160 → 160` правил), не затрагивает production `sing-box`/`nfqws`/`nfqws2` и оставляет `/etc/config/routex` без изменений.
