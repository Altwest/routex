# Резервная установка RouteX: зеркала, GitHub-прокси и offline-dir

Этот документ описывает установку и обновление RouteX на OpenWrt при недоступности или блокировке GitHub провайдером, а также подготовку официального HTTPS-зеркала и полностью автономную установку через `--offline-dir`.

---

## 1. Поддерживаемые источники загрузки и их статус готовности

Установщик `install.sh` поддерживает 6 источников (все они используют одинаковые подписанные артефакты RouteX):

| Источник (`--source`) | Статус готовности | Назначение | Требует доп. параметров |
| :--- | :--- | :--- | :--- |
| `github` | **Рабочий при доступности** | GitHub напрямую | нет |
| `mirror` | **Рабочее после публикации подписанных файлов** | Официальное HTTPS-зеркало RouteX | `--mirror URL` или `ROUTEX_MIRROR_URL` |
| `gh-proxy` | **Экспериментальный сторонний источник** | Прокси `https://gh-proxy.com/` | нет |
| `ghfast` | **Экспериментальный сторонний источник** | Прокси `https://ghfast.top/` | нет |
| `jsdelivr` | **Не готов для production** (требует отдельной ветки с артефактами; пока проверен только через локальный mock) | CDN `https://cdn.jsdelivr.net/gh/` | нет (см. ограничение ниже) |
| `offline` | **Рабочий при наличии полного подписанного каталога** | Локальный каталог на роутере (без сети и DNS) | `--offline-dir PATH` или `ROUTEX_OFFLINE_DIR` |

Дополнительно можно передать список пользовательских GitHub-прокси через переменную окружения `ROUTEX_PROXY_MIRRORS` (через запятую или пробел).

> **Важно про текущий публичный релиз (`3.2.13`):** на момент подготовки этого документа публичный релиз `3.2.13` на GitHub **не содержит `SHA256SUMS.sig`**. При включённой строгой проверке подписи (наличие доверенного ключа `/etc/routex/release-signing.pub`, `ROUTEX_SIGNING_PUBKEY` или `ROUTEX_REQUIRE_SIGNATURE=1`) установка из публичных источников будет **намеренно остановлена**. Это корректное и ожидаемое безопасное поведение до публикации первого подписанного релиза с `SHA256SUMS.sig` (см. Этап 1 в [RELEASE_SIGNING.md](./RELEASE_SIGNING.md)).

---

## 2. Подтверждённые URL-форматы источников

Репозиторий по умолчанию: `Altwest/routex` (переопределяется `ROUTEX_REPO`).

### GitHub (`github`)
- Последняя версия: `https://github.com/Altwest/routex/releases/latest/download/release.json` (fallback: `https://api.github.com/repos/Altwest/routex/releases/latest`)
- Артефакты релиза: `https://github.com/Altwest/routex/releases/download/<VERSION>/<FILE>`

### jsDelivr (`jsdelivr`)
- Первичный формат для тега: `https://cdn.jsdelivr.net/gh/Altwest/routex@<VERSION>/<FILE>`
- Совместимый каталог артефактов (ветка/ref `ROUTEX_JSDELIVR_REF`, по умолчанию `releases`):
  - Последняя версия: `https://cdn.jsdelivr.net/gh/Altwest/routex@<REF>/latest/release.json`
  - Артефакты релиза: `https://cdn.jsdelivr.net/gh/Altwest/routex@<REF>/releases/<VERSION>/<FILE>`

> **Подтверждённое ограничение jsDelivr:** проверка на реальном репозитории `Altwest/routex` (тег `3.2.13`) показала, что `cdn.jsdelivr.net/gh/Altwest/routex@3.2.13/install.sh` возвращает **HTTP 200**, но файлы GitHub Releases (`release.json`, `SHA256SUMS`, `SHA256SUMS.sig`, `routex_<VERSION>.ipk`) не входят в Git-дерево тега и возвращают **HTTP 404**.
>
> **Текущий статус:** `jsdelivr` **нельзя считать готовым production-источником** до публикации отдельной Git-ветки с подписанными артефактами и её прямой проверки. На данном этапе работа адаптера `jsdelivr` подтверждена только через локальный HTTPS mock-сервер. Для публикации артефактов в совместимом формате (`releases/<VERSION>/<FILE>` и `latest/release.json`) используется `scripts/prepare-mirror.sh`. Адаптер `jsdelivr` в `install.sh` сначала пробует `@<VERSION>/<FILE>`, а при `HTTP 404` автоматически обращается к `@<ROUTEX_JSDELIVR_REF>/releases/<VERSION>/<FILE>`.

### gh-proxy (`gh-proxy`)
- Последняя версия: `https://gh-proxy.com/https://github.com/Altwest/routex/releases/latest/download/release.json`
- Артефакты релиза: `https://gh-proxy.com/https://github.com/Altwest/routex/releases/download/<VERSION>/<FILE>`
- Подтверждено на реальном релизе `3.2.13`: HTTP 200 для `release.json`, `SHA256SUMS`, `routex_3.2.13.ipk` (редиректы на `release-assets.githubusercontent.com` проксируются автоматически).

### ghfast (`ghfast`)
- Последняя версия: `https://ghfast.top/https://github.com/Altwest/routex/releases/latest/download/release.json`
- Артефакты релиза: `https://ghfast.top/https://github.com/Altwest/routex/releases/download/<VERSION>/<FILE>`
- Подтверждено на реальном релизе `3.2.13`: HTTP 200 для `release.json`, `SHA256SUMS`, `routex_3.2.13.ipk`.

### Официальное HTTPS-зеркало (`mirror`)
Структура каталогов на сервере:

```text
<mirror>/
  latest/
    release.json
  releases/
    <VERSION>/
      release.json
      SHA256SUMS
      SHA256SUMS.sig
      install.sh
      routex_<VERSION>.ipk
      routex_<VERSION>.apk
      luci-app-routex_<VERSION>.ipk
      luci-app-routex_<VERSION>.apk
      luci-i18n-routex-ru_<VERSION>.ipk
      luci-i18n-routex-ru_<VERSION>.apk
```

- Последняя версия: `<mirror>/latest/release.json`
- Артефакты релиза: `<mirror>/releases/<VERSION>/<FILE>`

---

## 3. Режим `auto` и порядок failover

По умолчанию используется `--source auto` (`ROUTEX_SOURCE=auto`). Порядок перебора источников:

1. `--offline-dir` (если указан)
2. Официальное зеркало (`--mirror` / `ROUTEX_MIRROR_URL`, если указано)
3. `jsdelivr`
4. `gh-proxy`
5. `ghfast`
6. Дополнительные прокси из `ROUTEX_PROXY_MIRRORS` (если заданы)
7. `github`

**Правила переключения (failover) в режиме `auto`:**
- Переход к следующему источнику выполняется **только** при сетевых/транспортных ошибках: DNS-ошибка (`dns_error`), HTTP 4xx/5xx (`http_404`, `http_502`, `http_503` и т. д.), таймаут (`timeout`), ошибка соединения (`conn_failed`), ошибка TLS (`tls_error`) или неполный/пустой файл (`incomplete_file`).
- Переход к следующему источнику **строго запрещён** после криптографических ошибок (`invalid_signature`, `missing_pubkey`, `missing_entry`, `sha256_mismatch`). При любой ошибке подписи или SHA-256 установка прекращается немедленно.

Пример установки с официальным зеркалом и автоматическим fallback:

```sh
sh install.sh --mirror https://mirror.example.com/routex
```

---

## 4. Принудительный выбор источника (`--source`)

Если задан `--source <name>` (или `ROUTEX_SOURCE=<name>` с любым значением, кроме `auto`), установщик использует **исключительно** выбранный источник и никогда не обращается к другим источникам. При сбое установка завершается с понятной диагностикой.

Примеры:

```sh
# Только официальное зеркало
sh install.sh --source mirror --mirror https://mirror.example.com/routex

# Только gh-proxy
sh install.sh --source gh-proxy

# Только ghfast
sh install.sh --source ghfast

# Только jsDelivr
sh install.sh --source jsdelivr

# Только GitHub напрямую
sh install.sh --source github
```

---

## 5. Подготовка официального зеркала (`scripts/prepare-mirror.sh`)

Для локальной сборки и валидации дерева официального зеркала (и jsDelivr-совместимой ветки артефактов) используйте:

```sh
ROUTEX_SIGNING_PUBKEY=/path/to/release-signing.pub \
  scripts/prepare-mirror.sh <VERSION> <DIST_DIR> <MIRROR_DIR>
```

Что делает `scripts/prepare-mirror.sh`:
1. Проверяет наличие всех 10 обязательных артефактов релиза (`release.json`, `SHA256SUMS`, `SHA256SUMS.sig`, `install.sh`, `.ipk` и `.apk` для `routex`, `luci-app-routex`, `luci-i18n-routex-ru`).
2. Проверяет совпадение версии в `release.json` с аргументом `VERSION`.
3. Проверяет криптографическую подпись `SHA256SUMS.sig` доверенным ключом (`usign` или `openssl`).
4. Проверяет SHA-256 каждого обязательного файла по подписанному `SHA256SUMS`.
5. Атомарно формирует `<MIRROR_DIR>/releases/<VERSION>/` и обновляет `<MIRROR_DIR>/latest/release.json`.
6. Завершается с ненулевым кодом ошибки для неподписанного, неполного или повреждённого набора артефактов, не оставляя частично скопированных каталогов.
7. Работает строго локально и ничего не публикует в интернет.

---

## 6. Offline-установка (`--offline-dir`)

Для установки на роутер без доступа к GitHub, зеркалам и DNS скопируйте подписанный каталог релиза на роутер (поддерживаются пути с пробелами):

```sh
sh install.sh --offline-dir "/path/with spaces/routex-3.2.9" --version 3.2.9
```

Гарантии offline-режима:
- При передаче `--offline-dir` без явного `--source auto` автоматически включается строгий режим `offline`.
- Не выполняются DNS-запросы и обращения к GitHub, зеркалам, прокси или `opkg update`/`apk update`.
- Используются только локальные файлы из `--offline-dir`.
- Обязательно проверяются `SHA256SUMS` и `SHA256SUMS.sig` доверенным ключом.
- Перед обновлением уже установленного RouteX проверяется наличие подписанного комплекта отката для предыдущей версии:
  - `<offline-dir>/releases/<OLD_VERSION>/...` (структура зеркала), или
  - соседний каталог `<parent>/routex-<OLD_VERSION>/...` / `<parent>/release-<OLD_VERSION>/...`.
- Если комплект отката отсутствует, установка прерывается до изменения системы.

---

## 7. Безопасность и проверка подписей

Все прокси-зеркала (`jsdelivr`, `gh-proxy`, `ghfast`, `ROUTEX_PROXY_MIRRORS`) и HTTPS-зеркала считаются **недоверенными каналами доставки**. HTTPS защищает только транспорт, но не доказывает подлинность пакетов.

Для **любого** источника обязательно выполняются шаги:
1. Наличие непустого манифеста `SHA256SUMS`.
2. Наличие непустой подписи `SHA256SUMS.sig` и её проверка доверенным ключом RouteX (`ROUTEX_SIGNING_PUBKEY`, `/etc/routex/release-signing.pub` или встроенный ключ релиза `ROUTEX_EMBEDDED_SIGNING_PUBKEY`).
3. Наличие записи в `SHA256SUMS` для каждого скачанного обязательного пакета.
4. Совпадение вычисленного SHA-256 каждого пакета со значением из подписанного `SHA256SUMS`.
5. Немедленная остановка установки при любой ошибке проверки.

`--allow-unverified` **никогда** не включается автоматически.

Подробнее о ключевых парах и ротации ключей `K1 -> K2`: см. [RELEASE_SIGNING.md](./RELEASE_SIGNING.md).

---

## 8. Механизм отката (Rollback)

Перед обновлением RouteX (из любого источника, включая `--offline-dir` и зеркала):
1. Скачивается (или копируется локально) и криптографически проверяется комплект предыдущей версии (`routex`, `luci-app-routex`, `luci-i18n-routex-ru`, `SHA256SUMS`, `SHA256SUMS.sig`).
2. Сохраняется резервная копия `/etc/config/routex` и маркеров выбранного ядра.
3. Если установка пакетов, перезапуск `/etc/init.d/routex` или проверка состояния (`verify_service_health`, включая таблицу `inet RouteXTable`) завершается ошибкой, установщик автоматически откатывает пакеты и конфигурацию к предыдущей версии и возвращает код выхода `3` (ошибка установки) или `4` (ошибка запуска/health-check).

---

## 9. Диагностика и маскировка секретов

Установщик выводит структурированные диагностические строки в `stderr` и журнал `/tmp/routex-install.log`:

```text
source=gh-proxy stage=download file=SHA256SUMS error=http_502
source=ghfast stage=signature file=SHA256SUMS.sig result=verified
source=ghfast stage=checksum file=routex_3.2.9.ipk result=verified
```

Все сообщения в `stdout`, `stderr` и `/tmp/routex-install.log` проходят санитизацию:
- учётные данные в URL (`https://user:pass@host`) заменяются на `https://***@host`;
- параметры запросов (`token`, `access_token`, `auth`, `key`, `api_key`, `secret`, `password`, `sig`, `jwt`) маскируются как `***`;
- заголовки `Authorization: Bearer/Basic ...` и PEM-блоки приватных ключей вырезаются;
- содержимое пользовательских конфигураций не выводится.

---

## 10. Ограничения публичных прокси

- **Доступность и стабильность:** публичные прокси (`gh-proxy.com`, `ghfast.top`) управляются третьими лицами, могут иметь лимиты скорости, временные ошибки 502/503 или блокироваться провайдерами.
- **jsDelivr:** не проксирует GitHub Release Assets напрямую (только файлы из Git-репозитория/тегов/веток); имеет лимиты CDN на размер файла (20 МБ) и кэширование веток. Для предсказуемой работы рекомендуется использовать официальное HTTPS-зеркало или `--offline-dir`.
- **Доверие:** ни один публичный прокси не является доверенным источником — безопасность обеспечивается исключительно криптографической проверкой `SHA256SUMS.sig` + `SHA256SUMS`.
