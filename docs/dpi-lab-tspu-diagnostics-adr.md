# ADR: Интеграция диагностических возможностей `tspu-class-test` в RouteX Smart DPI Lab

- **Статус:** Implemented (Задачи 1–6 выполнены и валидированы)
- **Дата:** 2026-12-25
- **Область:** `routex/files/usr/lib/routex/dpi_lab/*`, `routex/files/usr/bin/routex-read`, `routex/files/usr/bin/routex-config`, `luci-app-routex/htdocs/luci-static/resources/view/routex/dpi_lab.js`
- **Внешний референс:** [`saitkul/tspu-class-test`](https://github.com/saitkul/tspu-class-test) (v3.1, `tspu-test`, `ttcore.sh`, `ggc/*.awk`)

---

## 0. Контекст и ключевые инварианты

Текущий **RouteX Smart DPI Lab** (`routex/files/usr/lib/routex/dpi_lab/*.uc`) реализует:
- изолированную песочницу (`sandbox.uc`) с отдельной таблицей `inet RouteXLabSandbox`, очередями `4900` (`nfqws`) / `4950` (`nfqws2`), проверкой инкарнации PID (`starttime` + `/proc/<pid>/cmdline`), защитой `RouteXTable` и гарантированной очисткой (`cleanup_dirty.flag`);
- движок измерений (`measurement.uc`) с DNS/TCP/TLS/HTTP-пробами (через `service_check.service_check_probe`), повторяемостью и ресурсным контролем CPU/RAM;
- каталог и скоринг стратегий (`intelligence.uc`, `best_strategy.uc`) со шкалой `0..100` (`0.40*A + 0.25*S + 0.15*P + 0.10*L + 0.10*R`);
- безопасное применение с MD5-бэкапом и автооткатом (`recovery.uc` -> `doctor.backup.manager`);
- асинхронную job-модель (`lab.uc`), планировщик (`scheduler.uc`), историю (`history.uc`) и UI (`dpi_lab.js`) с разделением прав `routex-read` / `routex-config`.

**Ограничения текущего DPI Lab**, которые закрывает опыт `tspu-class-test`:
1. Нет диагностики **природы транспортной фильтрации** (`sni` / `freeze` / `ipdrop` / `tlsstall`): при IP-дропе или объёмной заморозке ~16–20 КБ лаборатория впустую перебирает стратегии `nfqws`/`nfqws2`.
2. `measurement.uc` тестирует только контрольные HTTPS-URL (например, `generate_204`), но не умеет проверять **data-фазу медиапотоков** (`videoplayback`, Range 256 КБ, TTFB, stall, честная обработка SABR/UMP).
3. Нет обнаружения реальных узлов `googlevideo` и отличия собственных IP Google от кэша провайдера (GGC) и `fake-IP` (`198.18.0.0/15`, `2001:2::/48`).
4. Все HTTP/TLS-пробы идут стандартным `curl` (mbedTLS на OpenWrt), без поддержки **uTLS-профилей** браузеров/устройств.
5. `sandbox.uc` (`setup_nft_sandbox`) и `measurement.uc` (`resolve_service_ips`) работают только с **IPv4**, без проверки наличия глобального IPv6 и без IPv6-таргетов.

### Ненарушаемые архитектурные инварианты

1. **Transport-класс не смешивается со `score` стратегий.** Вердикт транспортной диагностики (`transport_class`) хранится и отображается как независимая диагностическая ось; формула `score_measurement()` (`0..100`) и логика `best_strategy.uc` остаются неизменными.
2. **Неразрушающий режим по умолчанию.** В отличие от `tspu-test` / `ttcore.sh`, RouteX DPI Lab **не останавливает** боевой `zapret`/`zapret2` и **не модифицирует** `/etc/config/routex` или `inet RouteXTable` при выполнении диагностики.
3. **Архитектурная переносимость (`PKGARCH:=all`).** Пакет `routex` не зависит от предсобранных бинарей конкретной архитектуры (`aarch64` `utlscurl`/`ytsniff` из `tspu-class-test` не вендорятся). Вся базовая логика пишется на `ucode` + штатных утилитах OpenWrt с явным fallback.

---

## 1. Какие функции `tspu-class-test` переносим

| Область | Что переносим из `tspu-class-test` | Адаптация под RouteX |
| --- | --- | --- |
| **Transport Diagnostics** (`do_transport`, `sniprobe_cli`, `tls_err_class`) | Лайт-матрица транспорта: контроль WAN (РФ + зарубежный TLS), DoH-резолв мимо `fake-IP`, дискриминатор **SNI-фильтр vs IP-дроп** (целевой SNI vs чужой SNI `www.cloudflare.com` на тот же IP + классификация ошибок TLS `RST`/`EOF`/`TLS_TO`/`A-*`/`CERT`), проба **объёмной заморозки** (Range до 3 МБ по зарубежным зеркалам с подтверждением 2-й попыткой при 5–100 КБ), итоговые классы `sni`, `freeze`, `ipdrop`, `tlsstall`, `open`, `inconclusive` и их комбинации (`sni+ipdrop`, `sni+freeze`, и т.д.). | Реализация в `dpi_lab/transport.uc` на `ucode`. Без принудительной остановки Zapret/Zapret2 по умолчанию; поддержка флага `probe_via_active` для двухпутевой перепроверки «мёртвых» узлов через активный обход. Хранение результата отдельно от `score` стратегий. |
| **Media / Video Probe** (`do_video`) | Проба `videoplayback` с `Range: bytes=0-262143` (256 КБ), `--speed-limit 20000 --speed-time 8`, измерение `ttfb_ms`, `connect_ms`, `tls_ms`, `total_ms`, `speed_kbps`, `goodput_kbps`, `content_range`, детекция `stall` / `short` / `slow` / `inconclusive` (HTTP 200 на Range), проверка `expire=<unix>`, честная трактовка **SABR/UMP** (`sabr=1`, `rqh=1`, `ump=1`, `vnd.yt-ump`), SSRF-allowlist доменов и запрет редиректов (без `-L`). | Реализация в `dpi_lab/media_probe.uc` на `ucode`. Асинхронный запуск через job-модель `lab.uc` (8–90 с), секрет-скраббинг query-параметров в истории/логах. |
| **Поиск узлов `googlevideo` и GGC Live Snapshot** (`ttcore.sh:do_nodes`, `precheck_nodes`, `ggc/google.awk`, `ct_live_*.awk`) | Классификация IP по префиксам Google (IPv4 + IPv6 из `google.awk`), выделение `fake-IP` (`198.18.0.0/15`, `2001:2::/48`) и кэша провайдера (GGC), дедупликация `rrN---sn-xxx` -> семейство `sn-xxx`, precheck узлов по всем A-записям (до 3–4 IP) с 2 попытками на первом адресе, чтение `/proc/net/nf_conntrack` для live-среза потоков TCP/443 (`healthy`/`stalling`/`offload`/`fake_only`). | Реализация в `dpi_lab/nodes.uc` на чистом `ucode` (без `awk`-цепочек и без `jq`). Источники узлов по приоритету: (1) опциональный `ytsniff` или `tcpdump` SNI-сниффинг (если доступны), (2) `/proc/net/nf_conntrack` + локальный DNS-кэш / ручной ввод. |
| **uTLS-профили** (`profile_get`/`profile_hello`, `UTLS_HELLO`) | Выбор профиля отпечатка: `chrome`, `android` (алиас `chrome`), `ios`, `safari`, `firefox`, `edge`. Самотест бинаря `utlscurl` (при наличии) на фиксированном контрольном узле (`iana.org`). | Реализация в `dpi_lab/utls.uc`. Профиль хранится в `/etc/routex/dpi-lab/settings.json`. Если совместимый `utlscurl` отсутствует или не проходит самотест — прозрачный fallback на `curl` с явным полем `client_engine: "curl_fallback"` и предупреждением в отчёте. |
| **IPv4 / IPv6 обработка** (`system_has_ipv6`, `IPVS`) | Проверка доступности IPv6 до прогона, раздельные метрики/диагностика по семействам IPv4 и IPv6, предупреждение при активном IPv6 без IPv6-обхода. | Уточнённая проверка IPv6: исключаем ULA (`fc00::/7`) и link-local (`fe80::/10`), требуем наличие `default` IPv6-маршрута и global unicast (`2000::/3`). Опциональная поддержка `lab_targets_v6` в `sandbox.uc` и AAAA-резолва в `measurement.uc`. |
| **Cleanup и Recovery** (watchdog, защита от зависания и гонок) | Сторожевой таймер (`stall_timeout`) для фоновых задач, защита от параллельного запуска конфликтующих задач, гарантированное завершение дочерних утилит при `stop`/`cancel`/аварии. | Интеграция в существующий механизм `lab.uc` (`terminate_pid_tree`, проверка `starttime` + `cmdline`) и `sandbox.uc` (`cleanup_all_stale`, `cleanup_dirty.flag`). |

---

## 2. Какие функции `tspu-class-test` НЕ переносим

1. **Запуск `blockcheck2.sh` и остановка `/etc/init.d/zapret2` (`ttcore.sh:do_run`, `tspu-test:do_run`, `inet ztest`, `inet blockcheck2-*`).**
   - *Причина:* В RouteX уже реализован собственный изолированный движок `sandbox.uc` (`RouteXLabSandbox`, очереди `4900`/`4950`), который тестирует стратегии без отключения боевого трафика роутера и поддерживает одновременно `zapret` и `zapret2`.
2. **Генерация и запись `circular`-блоков в `/etc/config/zapret2` (`ttcore.sh:analyze`, `make_list`).**
   - *Причина:* Конфигурация RouteX живёт в `/etc/config/routex` и применяется исключительно через `recovery.uc` (`safe_apply` + `doctor.backup.manager`). Прямая мутация `/etc/config/zapret2` нарушит модель управления RouteX.
3. **Вендоринг предсобранных Go-бинарей `utlscurl` и `ytsniff` (`aarch64` ELF) в пакет `routex`.**
   - *Причина:* `routex` собирается как `PKGARCH:=all` для всех платформ OpenWrt (`x86_64`, `aarch64`, `mips`, `arm`). Встраивание `aarch64`-бинарей сломает совместимость и раздует пакет (размер flash на роутерах ограничен). Вместо этого — опциональный автопоиск установленного бинаря + self-test + fallback.
4. **Автоматический GGC-ремап через запись `address=/.../IP` в `dnsmasq` (`remap_*`, `/etc/tspu-ggc-remap.list`).**
   - *Причина:* В RouteX DNS-цепочка управляется связкой `dnsmasq` + `sing-box` + `RouteXGuard` (включая `fake-IP` и rule-sets). Несогласованный статический пиннинг IP в `dnsmasq` способен сломать маршрутизацию и создать утечки/устаревшие записи. При необходимости может быть вынесен в отдельный RFC.
5. **Постоянный фоновый демон «Канарейка» (`_canary`), «Прод-проба» (`_prod`), отдельная Lua/HTML-страница «Устройства» (`device.htm`) и десктоп-клиенты Windows/Linux/macOS.**
   - *Причина:* В RouteX уже есть `service_check` и `dpi_lab/scheduler.uc`, а веб-интерфейс полностью построен на client-side LuCI JS (`dpi_lab.js`) без Lua-контроллеров (`luci.controller.*`).
6. **Смешивание `transport_class` с рейтингом стратегий (`score`).**
   - *Причина:* Прямое требование архитектуры — `score` отражает качество конкретной стратегии на сервисе, а `transport_class` отражает ограничения транспортного уровня провайдера.

---

## 3. Архитектура новых модулей

Все новые модули размещаются в `routex/files/usr/lib/routex/dpi_lab/` и переиспользуют `dpi_lab.common`, `service_check.service_check_probe` и существующий механизм `lab.uc`.

```mermaid
flowchart TD
    UI["LuCI dpi_lab.js"] --> READ["/usr/bin/routex-read (read-only whitelist)"]
    UI --> WRITE["/usr/bin/routex-config (mutating actions)"]
    READ --> LAB["dpi_lab/lab.uc (Dispatcher & Async Job Runner)"]
    WRITE --> LAB

    LAB --> SBX["dpi_lab/sandbox.uc (RouteXLabSandbox IPv4/IPv6)"]
    LAB --> MEAS["dpi_lab/measurement.uc (Strategy Bench)"]
    LAB --> INTEL["dpi_lab/intelligence.uc & best_strategy.uc (Score 0..100)"]

    LAB --> TR["dpi_lab/transport.uc (Transport Matrix)"]
    LAB --> MP["dpi_lab/media_probe.uc (Video Range 256KB + SABR)"]
    LAB --> ND["dpi_lab/nodes.uc (googlevideo Discovery + GGC Conntrack)"]

    TR --> UTLS["dpi_lab/utls.uc (Profile Manager + curl fallback)"]
    MP --> UTLS
    MEAS --> UTLS
    TR --> ND
    TR --> IP6["dpi_lab/ipv6.uc (Global IPv6 Detector)"]
    SBX --> IP6
    MEAS --> IP6
    TR --> COMM["dpi_lab/common.uc (Atomic JSON, PID/Watchdog, Scrub)"]
    MP --> COMM
    ND --> COMM
    UTLS --> COMM
```

### Ответственность модулей

1. **`dpi_lab/ipv6.uc`**:
   - `detect_capability(opts)`: проверяет `ip -6 route show default` (с fallback на `/proc/net/ipv6_route`) и `/proc/net/if_inet6`, отфильтровывает `lo`, link-local (`fe80::/10`), ULA (`fc00::/7`, т.е. `fc*`/`fd*`), возвращает `{ schema_version: 1, supported, status: "supported"|"not_configured"|"unsupported"|"error", has_global_address, has_default_route, ula_only, global_addresses, reason }`.
   - `is_ipv4`, `is_ipv6`, `is_ula_ipv6`, `is_link_local_ipv6`, `is_loopback_ipv6`, `is_global_unicast_ipv6`, `is_fakeip_v4`, `is_fakeip_v6`, `split_ips_by_family`.
2. **`dpi_lab/utls.uc`**:
   - Поддерживаемые профили (фиксированный allowlist): `chrome`, `android` (алиас `chrome`), `ios`, `safari`, `firefox`, `edge`. Неизвестные профили и произвольные shell-параметры строго отклоняются.
   - `get_capability()`: проверяет наличие и исполняемость `/usr/bin/utlscurl`, возвращает `{ schema_version: 1, available, status: "available"|"unsupported", binary, profiles, fallback: "curl" }`.
   - `resolve_client(profile)`: валидирует профиль и прозрачно переключается на `curl` при отсутствии `utlscurl`.
3. **`dpi_lab/transport.uc`** (~320 строк `ucode`):
   - `classify_tls_error(stderr, curl_rc)`: маппинг ошибок (`RST`, `EOF`, `TLS_TO`, `A-HSFLR`, `A-PROTO`, `A-NOALPN`, `A-NOAPP`, `A-ILLEG`, `A-XX`, `CERT`, `DRP`, `TLS_ERR`, `OK`).
   - `doh_resolve(host, family)`: DoH-запрос (Google `dns.google/resolve` -> Cloudflare `cloudflare-dns.com/dns-query` с `Accept: application/dns-json`, парсинг нативным `json()` в `ucode` без `jq`), fallback на `dig`/`nslookup` с маркировкой `fakeip`.
   - `run_sni_discriminator(ip, target_host, family)`: проба целевого SNI -> при провале проба чужого SNI (`www.cloudflare.com`) на тот же IP -> вердикт `open` / `sni` / `tlsstall` / `ipdrop`.
   - `run_volume_freeze_probe(opts)`: Range `0-2999999` с `--speed-limit 1000 --speed-time 5` по пулу зарубежных зеркал (OVH, Hetzner, Tele2), подтверждение 2-й попыткой при `5000 <= bytes < 100000`.
   - `run_transport_matrix(opts)`: контроль WAN (РФ `ya.ru` + зарубежный TLS `cloudflare`/`wikipedia`/`iana`), проверка до 6 узлов (`googlevideo` из `nodes.uc` или заданные домены), опциональная 2-я проверка «мёртвых» узлов через активный обход, расчёт `transport_class` и рекомендаций.
4. **`dpi_lab/media_probe.uc`** (~220 строк `ucode`):
   - Валидация URL: только `https://`, без пробелов/метасимволов, запрет IP-литералов, строгий allowlist доменов (`googlevideo.com`, `youtube.com`, `ytimg.com`, `youtu.be`, `ggpht.com` и их поддомены), запрет редиректов (без `-L`).
   - Парсинг `sabr=1|rqh=1|ump=1|vnd.yt-ump`, `mime=video/mp4`, `expire=<unix>`.
   - Выполнение Range `0-262143` с `--speed-limit 20000 --speed-time 8`, парсинг заголовков (`Content-Range`, `Content-Type`) и метрик `curl`, классификация `ok` / `sabr_info` / `inconclusive` / `stall` / `short` / `slow` / `expired` / `error`.
5. **`dpi_lab/nodes.uc`** (~260 строк `ucode`):
   - `classify_ip(ip)`: возвращает `google` | `fakeip` | `ggc_isp` | `other`.
   - `normalize_family(host)`: `rr4---sn-abc.googlevideo.com` -> `sn-abc.googlevideo.com`.
   - `read_conntrack_snapshot(host_map)`: чтение `/proc/net/nf_conntrack` на `ucode` (TCP dport=443, reply-IP, счётчики байт/пакетов, признаки `offload`/`fake_only`), агрегация по узлу/IP.
   - `discover_nodes(opts)`: сбор кандидатов из:
     - пассивного SNI-сниффинга (`ytsniff`, если доступен; иначе опциональный `tcpdump` с ограниченным окном и BPF `tcp dst port 443`, если установлен);
     - `/proc/net/nf_conntrack` (обнаружение активных Google IPv4/IPv6 соединений);
     - сохранённого списка `/etc/routex/dpi-lab/nodes.json`.
   - `precheck_nodes(nodes)`: проверка всех A (и при наличии IPv6 — AAAA) записей (до 3–4 на узел, 2 попытки на первый адрес), фильтрация мёртвых адресов без ложного IP-дропа.

---

## 4. JSON-контракты

Все контракты содержат `schema_version: 1`, `timestamp` (Unix) и `timestamp_iso` (UTC), и проходят через `common.scrub_object()`.

### 4.1. Transport Diagnostics (`transport_result`)

Хранилище последнего результата: `/etc/routex/dpi-lab/transport_last.json` (актуальное состояние задачи — в `/var/run/routex/dpi-lab/jobs/<job_id>.json`).

```json
{
  "schema_version": 1,
  "job_id": "lab_1766690000_0001",
  "timestamp": 1766690025,
  "timestamp_iso": "2026-12-25 19:13:45 UTC",
  "mode": "non_destructive",
  "active_bypass": {
    "zapret_running": false,
    "zapret2_running": true
  },
  "ipv6": {
    "available": false,
    "has_default_route": false,
    "ula_only": true,
    "probed": false
  },
  "wan_control": {
    "ru_ok": true,
    "foreign_tls_ok": true,
    "icmp_ok": true,
    "targets": [
      { "host": "ya.ru", "ok": true, "ms": 22 },
      { "host": "www.cloudflare.com", "ok": true, "ms": 48 }
    ]
  },
  "nodes": [
    {
      "host": "rr2---sn-4g5e6ns7.googlevideo.com",
      "family": "sn-4g5e6ns7.googlevideo.com",
      "ip": "74.125.103.71",
      "ip_family": "ipv4",
      "ip_class": "google",
      "resolved_via": "doh",
      "fakeip": false,
      "icmp_ok": true,
      "target_http_code": 0,
      "target_curl_rc": 35,
      "target_tls_class": "RST",
      "foreign_sni_connected": true,
      "foreign_sni_curl_rc": 60,
      "foreign_sni_tls_class": "CERT",
      "via_active_ok": true,
      "node_class": "sni"
    }
  ],
  "volume_freeze": {
    "probed": true,
    "detected": false,
    "confirmed": false,
    "mirror_host": "proof.ovh.net",
    "attempt1_bytes": 2621440,
    "attempt2_bytes": 0,
    "http_code": 206
  },
  "summary": {
    "probed_nodes": 1,
    "open_count": 0,
    "sni_count": 1,
    "tlsstall_count": 0,
    "ipdrop_count": 0
  },
  "transport_class": "sni",
  "transport_classes": [ "sni" ],
  "recommendation": {
    "tunnel_required": false,
    "nfqws_applicable": true,
    "summary_key": "transport_sni_only",
    "notes": [ "SNI filtering detected; Zapret / Zapret 2 strategies are applicable." ]
  }
}
```

Допустимые значения `transport_classes`: `"open"`, `"sni"`, `"tlsstall"`, `"ipdrop"`, `"freeze"`, `"inconclusive"`. Поле `transport_class` — каноническая строка (например, `"sni"`, `"sni+ipdrop"`, `"freeze"`, `"inconclusive"`).

### 4.2. Media / Video Probe (`media_probe_result`)

Хранилище последнего результата: `/etc/routex/dpi-lab/media_probe_last.json`.

```json
{
  "schema_version": 1,
  "job_id": "lab_1766690100_0002",
  "timestamp": 1766690112,
  "timestamp_iso": "2026-12-25 19:15:12 UTC",
  "target": {
    "host": "rr2---sn-4g5e6ns7.googlevideo.com",
    "ip": "74.125.103.71",
    "has_videoplayback": true,
    "sabr": false,
    "ump": false,
    "mime_video_mp4": true,
    "expire_ts": 1766711700,
    "expired": false,
    "expire_left_sec": 21588
  },
  "client_engine": "curl",
  "utls_profile": "chrome",
  "request": {
    "range": "0-262143",
    "expected_bytes": 262144,
    "timeout_sec": 20,
    "speed_limit_bps": 20000,
    "speed_time_sec": 8
  },
  "metrics": {
    "curl_rc": 0,
    "http_code": 206,
    "content_type": "video/mp4",
    "content_range": "bytes 0-262143/15843210",
    "got_bytes": 262144,
    "connect_ms": 42,
    "tls_ms": 95,
    "ttfb_ms": 148,
    "total_ms": 390,
    "speed_kbps": 656,
    "goodput_kbps": 1057,
    "stall": false
  },
  "state": "ok",
  "verdict_key": "media_ok",
  "verdict_message": "Stream is stable (656 KB/s, 256 KB in 0.39s)."
}
```

Допустимые значения `state`: `"ok"`, `"sabr_info"`, `"stall"`, `"slow"`, `"short"`, `"inconclusive"`, `"expired"`, `"tls_error"`, `"connect_error"`, `"http_error"`, `"validation_error"`.

### 4.3. Node Discovery и GGC Live Snapshot (`node_discovery_result`, `ggc_live_snapshot`)

Хранилище узлов: `/etc/routex/dpi-lab/nodes.json`.

```json
{
  "schema_version": 1,
  "updated_at": 1766690200,
  "updated_at_iso": "2026-12-25 19:16:40 UTC",
  "source": "conntrack+manual",
  "sniff_backend": "none",
  "nodes": [
    {
      "host": "rr2---sn-4g5e6ns7.googlevideo.com",
      "family": "sn-4g5e6ns7.googlevideo.com",
      "ips": [ "74.125.103.71" ],
      "ip_class": "google",
      "fakeip": false,
      "connections_seen": 14,
      "precheck": {
        "checked_at": 1766690205,
        "direct_ok": false,
        "via_active_ok": true,
        "selected_ip": "74.125.103.71",
        "flaky": false,
        "status": "via_only"
      }
    }
  ]
}
```

Live-срез `/proc/net/nf_conntrack` (`action: "ggc_snapshot"`):

```json
{
  "schema_version": 1,
  "timestamp": 1766690210,
  "conntrack_available": true,
  "source": "/proc/net/nf_conntrack",
  "hidden_non_youtube_flows": 12,
  "flows": [
    {
      "host": "sn-4g5e6ns7.googlevideo.com",
      "ip": "74.125.103.71",
      "ip_class": "google",
      "fakeip": false,
      "flow_count": 4,
      "bytes_total": 1843200,
      "state": "healthy"
    }
  ]
}
```

### 4.4. uTLS Profiles (`utls_status` и `utls_probe_meta`)

```json
{
  "schema_version": 1,
  "selected_profile": "chrome",
  "effective_hello": "chrome",
  "available_profiles": [
    { "id": "chrome", "label": "Chrome (Desktop)", "hello": "chrome" },
    { "id": "android", "label": "Android / Cronet (Chrome approx.)", "hello": "chrome" },
    { "id": "ios", "label": "iOS (Safari/WKWebView)", "hello": "ios" },
    { "id": "safari", "label": "Safari (macOS)", "hello": "safari" },
    { "id": "firefox", "label": "Firefox", "hello": "firefox" },
    { "id": "edge", "label": "Edge", "hello": "edge" }
  ],
  "binary": {
    "path": "/usr/bin/utlscurl",
    "installed": false,
    "runnable": false,
    "fallback_engine": "curl"
  }
}
```

---

## 5. Изменения в job-модели и LuCI

### 5.1. Job-модель (`dpi_lab/lab.uc`)

Для полной обратной совместимости с текущими тестами и UI:
- В объект job добавляется обратно совместимое поле `job_kind`:
  - `"strategy_test"` (значение по умолчанию для `start_test`, поведение полностью сохраняется);
  - `"transport_diagnostic"` (лайт-матрица транспорта — Задача 3);
  - `"media_probe"` (видео-проба Range 256 КБ — Задача 4);
  - `"node_discovery"` (поиск узлов `googlevideo` + precheck — Задача 4).
- Единый lock активной задачи (`find_active_job()`): одновременно выполняется не более одной тяжёлой задачи DPI Lab, чтобы исключить конкуренцию за CPU/сеть/песочницу.
- Watchdog: для каждой задачи задаётся `max_duration_sec` и `heartbeat_at`; при зависании дочернего процесса (`curl`, `tcpdump`, `utlscurl`, `ytsniff`) `terminate_pid_tree()` корректно завершает дерево процессов и выставляет `status: "failed"`, `error: "job_timeout"`.
- `build_overview()` дополняется лёгкими summary-полями: `transport_summary` (последний `transport_class` и `timestamp_iso`), `media_probe_summary`, `utls` (статус профиля и fallback), `ipv6` (результат `detect_ipv6()`).

### 5.2. ACL и разделение read/write (`routex-read`, `routex-config`)

- В `/usr/bin/routex-read` (`dpi_lab_action` whitelist) добавляются **только read-only** действия:
  - `transport_status`, `media_probe_status`, `nodes_list`, `ggc_snapshot`, `utls_status`, `ipv6_status`.
- Через `/usr/bin/routex-config` (`dpi_lab_action`) вызываются мутирующие/запускающие действия:
  - `transport_start`, `media_probe_start`, `nodes_discover_start`, `nodes_save`, `nodes_precheck`, `utls_profile_set`.
- Временные входные данные (например, длинный `videoplayback` URL) передаются в JSON-пейлоаде в пределах лимита `routex-config` (64 КБ) и никогда не подставляются в shell без `shell_quote()` и валидации allowlist.

### 5.3. LuCI (`luci-app-routex/htdocs/luci-static/resources/view/routex/dpi_lab.js`)

- В навигацию (`renderNav`) добавляется вкладка **«ТСПУ и Транспорт» (`diagnostics`)** (сохраняя текущие 5 вкладок `Overview`, `Services`, `Comparison`, `History`, `Settings`).
- На вкладке **Overview**:
  - добавляется компактный KPI-индикатор **«Класс транспорта»** (отдельно от **«Общий рейтинг качества»**, визуально и семантически не связанный со `score`);
  - при наличии глобального IPv6 без IPv6-обхода показывается информационный баннер.
- На вкладке **«ТСПУ и Транспорт»**:
  1. **Транспортная матрица:** кнопка «Запустить проверку транспорта», таблица узлов (SNI vs IP-дроп, TLS-класс, ICMP, via-active), карточка volume-freeze и вердикт `transport_class` с рекомендацией (нужен ли туннель или применимы `nfqws`/`nfqws2`).
  2. **Видео-проба (`videoplayback`):** поле ввода URL + кнопка «Проверить Range 256 КБ» + карточка TTFB/goodput/stall + бейдж `SABR/UMP` (с честным пояснением).
  3. **Узлы `googlevideo` и GGC-срез:** таблица обнаруженных узлов (Google / GGC / fake-IP), кнопки «Найти узлы», «Precheck», «Обновить GGC-срез (conntrack)».
  4. **Профиль uTLS:** выпадающий список профилей (`Chrome`, `Android`, `iOS`, `Safari`, `Firefox`, `Edge`) + индикатор движка (`uTLS` или `curl fallback`).
- Все строки локализуются через существующий `tr()` / `RU_DICT` и `.po` каталоги.

---

## 6. Аудит окружений, зависимости и fallback

### 6.1. Фактический аудит окружений (Задача 1)

Проверены локальный хост валидации **Ubuntu 24.04 (WSL2)** и обе целевые **QEMU x86_64 VM** (`/opt/routex-3.2.22-validation/vm/24.10.6` и `/opt/routex-3.2.22-validation/vm/25.12`).

| Параметр / Пакет | Ubuntu 24.04 (WSL2 host) | OpenWrt 24.10.6 (QEMU VM, `opkg`) | OpenWrt 25.12.3 (QEMU VM, `apk`) |
| --- | --- | --- | --- |
| Ядро / ревизия | `Linux 5.10.16.3-WSL2 x86_64` | `Linux 6.6.127`, `r29141-81be8a8869` | `Linux 6.12.85`, `r32912-6639b15f62` |
| `ucode` | `/usr/local/bin/ucode` | `/usr/bin/ucode` | `/usr/bin/ucode` |
| `nft` | `/usr/sbin/nft` | `/usr/sbin/nft` (`v1.1.1`) | `/usr/sbin/nft` (`v1.1.6`) |
| `curl` | `/usr/bin/curl` (`8.5.0`) | `/usr/bin/curl` (`8.23.0`, mbedTLS `3.6.8`, nghttp2) | `/usr/bin/curl` (`8.23.0`, mbedTLS `3.6.8`, nghttp2) |
| `jq` | `/usr/bin/jq` (`1.7`) | **MISSING** | **MISSING** |
| `dig` | **MISSING** | `/usr/bin/dig` | `/usr/bin/dig` |
| `nslookup` | **MISSING** | `/usr/bin/nslookup` | `/usr/bin/nslookup` |
| `conntrack` (CLI) | **MISSING** | **MISSING** (но `/proc/net/nf_conntrack` **есть**) | **MISSING** (но `/proc/net/nf_conntrack` **есть**) |
| `tcpdump` | `/usr/bin/tcpdump` | **MISSING** | **MISSING** |
| Zapret (`nfqws`) | **MISSING** | **MISSING** | **MISSING** |
| Zapret2 (`nfqws2`) | **MISSING** | **MISSING** | **MISSING** |
| IPv6 | Нет default route, нет global IPv6 | Нет default route; только ULA `fdce:...` на `br-lan` | Нет default route; только ULA `fd3b:...` на `br-lan` |
| Память (Total / Avail) | `6262 MB` / `5985 MB` | `482 MB` / `406 MB` | `483 MB` / `411 MB` |
| Диск (`/` Avail / `/tmp` Avail) | `232 GB` avail (`3%` used) | `59.9 MB` / `240.8 MB` | `57.4 MB` / `241.2 MB` |

**Зафиксированные установки пакетов на Этапе 1:** `0` пакетов установлено (окружения и `/etc/config/routex` не изменялись).

> **Важная находка аудита IPv6:** на обоих OpenWrt 24.10.6 и 25.12.3 интерфейс `br-lan` по умолчанию имеет ULA-адрес (`fd...`) с `scope 00` в `/proc/net/if_inet6` при отсутствии IPv6-выхода в интернет. Простая проверка `scope == 00` из `tspu-test` даёт ложноположительный `ipv6=1`. Наш модуль `dpi_lab/ipv6.uc` обязан отфильтровывать `fc00::/7` и требовать наличие default route `ip -6 route show default`.

### 6.2. Матрица зависимостей и стратегия fallback

| Зависимость | Статус в `routex/Makefile` | Использование в новых модулях | Fallback при отсутствии |
| --- | --- | --- | --- |
| `ucode` (`fs`, `uci`, native `json`) | Обязательная (`+ucode`) | Вся бизнес-логика, парсинг JSON, `/proc/net/nf_conntrack` | Нет (базовая среда RouteX). `jq` **не требуется**. |
| `curl` + `ca-bundle` | Обязательная (`+curl`) | Transport matrix, DoH, Media probe, Precheck | Возврат `curl_unavailable`, пробы не запускаются. |
| `nftables` (`nft`) | Обязательная (`+nftables`) | Изолированная песочница `RouteXLabSandbox` (IPv4 + IPv6) | Транспорт/медиа/узлы работают без `nft`; песочница стратегий возвращает `nft_unavailable`. |
| `bind-dig` (`dig`) / `nslookup` | Обязательная (`+bind-dig`) | Системный DNS-резолв A/AAAA | DoH через `curl` -> `dig` -> `nslookup`; если все недоступны -> `dns_failure`. |
| `/proc/net/nf_conntrack` | В ядре OpenWrt (`nf_conntrack`) | GGC Live Snapshot и обнаружение активных Google IP | Если файл отсутствует — `conntrack_available: false`, пустой live-срез без ошибки; CLI `conntrack` **не требуется**. |
| `tcpdump` / `ytsniff` | Опциональная | Пассивный SNI-сниффинг имён `*.googlevideo.com` | Fallback на `/proc/net/nf_conntrack` + сохранённые/ручные узлы с пометкой `sniff_backend: "none"`. |
| `utlscurl` | Опциональная | TLS-пробы с браузерным отпечатком (`UTLS_HELLO`) | Автоматический fallback на системный `curl` с явной маркировкой `client_engine: "curl_fallback"`. |
| `nfqws` / `nfqws2` | Опциональная | Песочница стратегий и 2-й путь проверки `via_active` | Диагностика транспорта/медиа/узлов работает полностью автономно в direct-режиме. |
| `ip-full` (`ip`) | Обязательная (`+ip-full`) | Детекция `ip -6 route show default` | Fallback на чтение `/proc/net/ipv6_route` и `/proc/net/if_inet6`. |

---

## 7. План реализации следующих этапов

Каждый этап выполняется отдельной задачей, с unit/runtime-проверками и без поломки существующего функционала DPI Lab:

- **Задача 2 — Базовые примитивы (`ipv6.uc`, `utls.uc`), расширение job-модели и песочницы IPv6:**
  - Реализовать `dpi_lab/ipv6.uc` (корректная детекция global IPv6 без ложных ULA) и `dpi_lab/utls.uc` (профили + self-test + `curl` fallback).
  - Добавить `job_kind`, `heartbeat_at`, watchdog и расширение `settings.json` (`utls_profile`) в `lab.uc` и `scheduler.uc`.
  - Опционально поддержать `lab_targets_v6` в `sandbox.uc` и AAAA-резолв в `measurement.uc` при активном IPv6.
- **Задача 3 — Модуль Transport Diagnostics (`dpi_lab/transport.uc`):**
  - Реализовать DoH-резолв (без `jq`), `classify_tls_error`, дискриминатор SNI vs IP-дроп, пробу volume-freeze, контроль WAN и итоговый классификатор `transport_class`.
  - Подключить actions `transport_start` / `transport_status` в `lab.uc` и `routex-read`.
- **Задача 4 — Модули Media Probe (`dpi_lab/media_probe.uc`) и Node Discovery (`dpi_lab/nodes.uc`):**
  - Реализовать Range 256 КБ видео-пробу с SABR/UMP, `expire`, SSRF-allowlist и запретом редиректов.
  - Реализовать классификатор Google/GGC/fake-IP, парсер `/proc/net/nf_conntrack` на `ucode`, опциональный SNI-сниффер и двухпутевой precheck.
  - Подключить actions `media_probe_*`, `nodes_*`, `ggc_snapshot` в `lab.uc` и `routex-read`.
- **Задача 5 — LuCI UI (`dpi_lab.js`) и локализация:**
  - Добавить вкладку «ТСПУ и Транспорт» и независимый KPI «Класс транспорта» на Overview (без смешивания со `score`).
  - Обновить `RU_DICT` / `.po` переводы и проверки безопасности в `tests/test_luci_security.mjs` и `tests/test_acl.sh`.
- **Задача 6 — Комплексное тестирование и валидация на Ubuntu/QEMU VM, OpenWrt 24.10.6 и OpenWrt 25.12.3:**
  - Прогон полного набора регрессионных и новых тестов на всех трёх окружениях, фиксация отчёта.

---

## 8. План тестирования

### 8.1. Ubuntu 24.04 (host / локальные mock-тесты)

1. **Синтаксис и статический анализ:**
   - `ucode -c -o /dev/null` для всех `.uc` файлов (`routex/files/usr/lib/routex/dpi_lab/*.uc`).
   - `node --check` для `luci-app-routex/htdocs/luci-static/resources/view/routex/dpi_lab.js`.
   - `tests/test_acl.sh`, `tests/test_luci_security.mjs`.
2. **Новый unit/mock-набор `tests/test_dpi_lab_tspu.sh` (без длительных сетевых тестов):**
   - `ipv6.uc`: тест на ULA-only (`fd...` -> `available: false`) vs global unicast + default route (`available: true`).
   - `utls.uc`: выбор всех 6 профилей, fallback на `curl` при отсутствии `utlscurl`, корректный `client_engine`.
   - `transport.uc`: моки `curl` для всех веток (`open`, `sni`, `tlsstall`, `ipdrop`, `freeze`, `sni+ipdrop`, `inconclusive`), проверка неизменности `score_measurement()`.
   - `media_probe.uc`: SSRF-отклонение (`127.0.0.1`, `192.168.1.1`, `evil.example.com`, пробелы/метасимволы), `sabr=1` -> `sabr_info`, HTTP 200 на Range -> `inconclusive`, неполный 206 -> `stall`, истёкший `expire=` -> `expired`.
   - `nodes.uc`: классификация Google IPv4/IPv6 vs GGC vs `198.18.x.x` fake-IP, парсинг mock `/proc/net/nf_conntrack`, дедупликация `rrN---sn-*`.
   - Безопасность и cleanup: `routex-read` отклоняет `transport_start`, `media_probe_start`, `nodes_discover_start`, `utls_profile_set`; `cancel_test` и `stop_all` завершают mock-процессы без убийства чужих PID.

### 8.2. OpenWrt 24.10.6 (QEMU VM, `opkg`, Linux 6.6.127)

- Запуск `tests/test_openwrt_runtime.sh` + нового `tests/test_dpi_lab_tspu.sh` внутри VM.
- Проверка чтения реального `/proc/net/nf_conntrack` и `ip -6 route` / `/proc/net/if_inet6` (`ula_only: true`, `available: false`).
- Проверка работы `RouteXLabSandbox` с реальным `nftables v1.1.1` (IPv4 + откат/удаление таблицы, ноль изменений в `RouteXTable`).
- Проверка LuCI-статики и `routex-read`/`routex-config` на живом `uhttpd`/`rpcd`.
- При необходимости тестирования опционального сниффера — установка `tcpdump-mini` через `opkg` с фиксацией и откатом.

### 8.3. OpenWrt 25.12.3 (QEMU VM, `apk`, Linux 6.12.85)

- Полное повторение матрицы проверок из п. 8.2 под `apk` и `nftables v1.1.6` (`Linux 6.12.85`).
- Проверка совместимости `curl 8.23.0` (`mbedTLS/3.6.8`) с флагами `--resolve`, `--speed-limit`, `--speed-time`, `-r 0-262143` и `-w`.
- Проверка сохранности `/etc/config/routex` (checksum до и после всех проверок идентичен).
