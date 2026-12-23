# RouteX 3.2.22 — Аудит матрицы совместимости ядер

## 1. Окружение и изоляция

- **Тестовое окружение:** отдельный изолированный WSL2-дистрибутив `<test-env>` на базе официального **OpenWrt `24.10.6` (`x86_64`, `r29141-81be8a8869`)** (SHA-256 rootfs: `01B2B505F32316B3061A457CD872DBAD5516BED06B4E731BF5B726F9A9E9C43B`).
- **Рабочий каталог артефактов:** `<validation-artifacts>` (все проверки и артефакты строго внутри `<validation-artifacts>`).
- **Статус `Ubuntu-24.04`:** дистрибутив `Ubuntu-24.04` **не изменялся** после остановки (не запускался, не удалялся, `wsl --unregister` не выполнялся).
- **Пользовательский роутер:** не подключался и не затрагивался.
- **Автотест:** [`tests/test_core_compatibility.sh`](../tests/test_core_compatibility.sh) (проходит `shellcheck -s dash` с 0 предупреждений).

---

## 2. Проверенные ядра, версии и SHA-256

Все 5 вариантов ядер реально загружены и проверены локально внутри `<test-env>` (`<validation-artifacts>/cores/`):

| Ядро | Версия | Источник | SHA-256 архива / пакета | SHA-256 бинарника |
| --- | --- | --- | --- | --- |
| **sing-box stable** | `1.12.22` | OpenWrt 24.10.6 `sing-box_1.12.22-r1_x86_64.ipk` | `d4966251bfcc04a83a613680879ee9a3362d53a8108ea1af28c7c54acc6938b3` | `1a82457c6185bc544782cad0456b4e1eedabe211094efe42668e7af570c8ad8e` |
| **sing-box tiny** | `1.12.22` | OpenWrt 24.10.6 `sing-box-tiny_1.12.22-r1_x86_64.ipk` | `f46e9d3cb890ca7c1676b32cd1da075307de59b9675de6b36d939cf2e7c8ca4c` | `367b2879dd9cbadb2c6a0f93c1daa27de9ea5df517d1310077fe0752d3b11835` |
| **sing-box extended** | `1.14.10-extended-2.7.6` | `shtorm-7/sing-box-extended` `linux-amd64.tar.gz` | `e3cb2e82a801ba95e293fab8437af7ee549bbed67cea91e89e8310ae6079e3b3` | `b118ea7955cb548dd3002464f18d7c3db1d031e30e108bbb84863678ae9ee04f` |
| **sing-box extended-compressed** | `1.14.10-extended-2.7.6` | `shtorm-7/sing-box-extended` `linux-amd64-compressed.tar.gz` | `dd86fc5705f62ac5e1f8a047206b06b786b4a28e9714a1ee614ed1752028b4a7` | `3c50e101c00a75b1ab321342b97bc3091ad6c0d0009388561b8543a39b65e051` |
| **tachyon-core** | `0.7.7` (`full`) | `Dushnilin/tachyon-core` `tachyon-core-x86_64-v0.7.7.ipk` | `112f8a6da9a39d9b700a1a5be5a84a43557ae260182c978e52222dd42f143b75` | `ccc7988423f9b309cd96a30817a7f41acea1028616bd83480ed685fbc48db4ab` |

---

## 3. Матрица совместимости RouteX 3.2.22

| Ядро | Версия | Конфиг | Community lists | Custom rulesets | DNS | IPv6 | Kill switch | nft streaming | Итог |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `sing-box stable` | `1.12.22` | PASS | PASS | PASS | PASS | PASS | PASS | PASS | **PASS** |
| `sing-box tiny` | `1.12.22` | PASS | PASS | PASS | PASS | PASS | PASS | PASS | **PASS** |
| `sing-box extended` | `1.14.10-extended-2.7.6` | PASS | PASS | PASS | PASS | PASS | PASS | PASS | **PASS** |
| `sing-box extended-compressed` | `1.14.10-extended-2.7.6` | PASS | PASS | PASS | PASS | PASS | PASS | PASS | **PASS** |
| `tachyon-core` | `0.7.7` | PASS | PASS | PASS | PASS | PASS | PASS | PASS | **PASS** |

Дополнительные сквозные сценарии (для всех 5 ядер):
- Региональное переключение (`legiz_ru_bundle -> russia_inside -> legiz_ru_bundle`): **PASS** (5/5)
- `restart` (идемпотентность генерации, `duplicate_tags = 0`): **PASS** (5/5)
- Недоступный / HTML ruleset URL (сохранение старого кэша `kept_previous = true`): **PASS** (5/5)
- Capability gating (отсутствие XHTTP на `stable`/`tiny` vs поддержка на `extended`/`extended-compressed`/`tachyon-core`): **PASS** (5/5)

---

## 4. Матрица возможностей (Capabilities) по результатам реальных `check -c`

| Возможность | `sing-box stable` (1.12.22) | `sing-box tiny` (1.12.22) | `sing-box extended` (1.14.10) | `sing-box extended-compressed` (1.14.10) | `tachyon-core` (0.7.7) |
| --- | :---: | :---: | :---: | :---: | :---: |
| `rule_set` (local/remote) | Да | Да | Да | Да | Да |
| Source JSON rule-set (`v2`/`v3`) | Да | Да | Да | Да | Да |
| Binary `.srs` rule-set | Да (v1–v3) | Да (v1–v3) | Да (v1–v4) | Да (v1–v4) | Да (v1–v4) |
| `domain_suffix` / `domain_keyword` / `domain_regex` | Да | Да | Да | Да | Да |
| `ip_cidr` (IPv4 + IPv6) | Да | Да | Да | Да | Да |
| DNS routing (`dns.rules`, без `subnets-only`) | Да (схема `<1.14`) | Да (схема `<1.14`) | Да (схема `1.14+`) | Да (схема `1.14+`) | Да (схема `1.14+`) |
| TProxy inbound + `detour` + IPv6 | Да | Да | Да | Да | Да |
| VLESS Reality | Да | Да | Да | Да | Да |
| XHTTP transport | **Нет** | **Нет** | Да | Да | Да |
| Hysteria2 | Да | Да | Да | Да | Да |
| TUIC | Да | Да | Да | Да | Да |
| WireGuard endpoint | Да (`with_wireguard`) | **Нет** | Да (`with_wireguard`) | Да (`with_wireguard`) | Да |
| Tailscale | Да (`with_tailscale`) | **Нет** | Да (`with_tailscale`) | Да (`with_tailscale`) | Да |
| NaiveProxy outbound | **Нет** | **Нет** | **Нет** (`CGO=0`) | **Нет** (`CGO=0`) | **Да** |
| `fsnotify` / hot reload | Поддерживается ядром | Поддерживается ядром | Поддерживается ядром | Поддерживается ядром | `reload-plan` / `reload-preview` |

---

## 5. Поведение при отсутствии capability и предупреждения пользователю

- **XHTTP на `sing-box stable` / `sing-box tiny`:**
  - при ручной ссылке или приоритетной группе с XHTTP `singbox/generator.uc` **отклоняет генерацию** до создания невалидного конфига с явным сообщением: `"uses XHTTP transport, but sing-box-extended is not installed"`;
  - при наличии XHTTP-узлов внутри подписки они пропускаются с предупреждением (`"XHTTP requires sing-box-extended"`), а остальные узлы и правила продолжают работать;
  - прямой трафик (`direct`) вместо ожидаемого `proxy` не подставляется; старое рабочее состояние сохраняется.
- **Схема DNS (`1.12`/`1.13` vs `1.14+` / `tachyon-core`):**
  - `singbox/generator.uc` автоматически определяет ветку ядра (`sing_box_uses_legacy_independent_cache()`, `is_tachyon_core_version()`), адаптируя `independent_cache` vs `disable_cache` и `http_clients` (`download_detour` vs `http_client`), благодаря чему `check -c` проходит без ошибок на всех 5 ядрах.
- **IP-only списки (`legiz_rknasnblock`, `legiz_discord_voice`, `*-custom-subnets-ruleset.json`):**
  - для всех 5 ядер проверено `jq`-выборкой: число вхождений subnet-only списков в `dns.rules` равно **`0`** (`dns_leak=0`).
- **Недоступный или повреждённый URL (включая HTML с HTTP 200):**
  - `routing/custom_rulesets.uc` отклоняет ответ и сохраняет предыдущие валидные файлы кэша (`kept_previous = true`).

---

## 6. Известные ограничения

- В WSL2 (`5.10.16.3-microsoft-standard-WSL2`) отсутствует kernel-модуль `nft_tables`, поэтому потоковая загрузка `nft/stream_load.sh` проверялась через stateful mock `nft` (подтверждена передача batch-команд через `nft -f -`, `--flush`, `--mirror RouteXGuard`, отсутствие длинных `argv`). Реальный kernel `nft` проверяется в CI job `package-install-and-procd-smoke`.
- `sing-box stable` и `sing-box tiny` в репозитории OpenWrt 24.10.6 поставляются версии `1.12.22`: они корректно проходят все сценарии RouteX, но не поддерживают XHTTP и бинарные `.srs` версии 4+ (в OpenWrt 25.12.3 доступна версия `1.13.21`).
- `sing-box-extended` `1.14.10-extended-2.7.6` (`linux-amd64`, `CGO=disabled`) не включает `naive` outbound (требует сборки с `-tags with_naive_outbound`).

---

## 7. Рекомендация по ядру по умолчанию

- **Для большинства роутеров OpenWrt (включая устройства со 128 МБ RAM и ограниченным флешем):** **`tachyon-core`** (`0.7.7+`) — компактный Rust-бинарник, минимальное потребление RAM, полная поддержка `rule_set` v4, XHTTP, Hysteria2, TUIC, WireGuard, Tailscale, Reality и NaiveProxy.
- **Для пользователей, предпочитающих экосистему `sing-box`:** **`sing-box-extended`** (или **`sing-box-extended-compressed`** при нехватке флеша) версии **`1.14+`** — полная совместимость с новыми `.srs` rule-set (включая Legiz), XHTTP, Tailscale и современной схемой DNS `1.14+`.
- `sing-box stable` / `tiny` из штатных репозиториев OpenWrt 24.10 (`1.12.x`) полностью совместимы с RouteX `3.2.22` для базовых сценариев (без XHTTP и без WireGuard/Tailscale в `tiny`).
