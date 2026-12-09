# Подпись релизов RouteX и переход к строгой проверке по умолчанию

Этот документ описывает выпуск подписанного манифеста `SHA256SUMS.sig`, доставку доверенного публичного ключа на роутеры OpenWrt и поэтапный порядок включения строгой проверки подписей по умолчанию (без ручного `ROUTEX_REQUIRE_SIGNATURE=1`) для CLI (`install.sh`) и LuCI (`action.uc`).

## 1. Формат подписи и ключевая пара

Для OpenWrt предпочтителен встроенный инструмент **`usign`** (Ed25519; присутствует в стандартных образах OpenWrt и в OpenWrt SDK). В качестве альтернативы поддерживается PEM-ключ OpenSSL (`openssl dgst -sha256`).

Создание ключевой пары (выполняется владельцем проекта один раз в защищённой среде):

```sh
usign -G -p release-signing.pub -s release-signing.sec -c "RouteX release signing key"
chmod 0600 release-signing.sec
chmod 0644 release-signing.pub
```

> Приватный ключ `release-signing.sec` **никогда** не коммитится в репозиторий и хранится только в GitHub Actions Secret (`ROUTEX_SIGNING_SECRET_KEY`) и офлайн-бэкапе владельца.

## 2. Доставка доверенного публичного ключа

Поддерживается детерминированный приоритет источников доверенного ключа:

1. **Явное переопределение окружением**: `ROUTEX_SIGNING_PUBKEY=/path/to/key.pub` (работает в `install.sh` и `action.uc`).
2. **Установленный пакетный ключ на роутере**: `/etc/routex/release-signing.pub` (устанавливается пакетом `routex` автоматически при сборке `build.sh` с ключом).
3. **Встроенный ключ в релизном `install.sh`**: `ROUTEX_EMBEDDED_SIGNING_PUBKEY` (автоматически подставляется `build.sh` в артефакт `dist/release/install.sh` для первичной установки на «чистый» роутер).
4. **Артефакт релиза `release-signing.pub`**: публикуется рядом с пакетами и `SHA256SUMS` для ручной сверки отпечатка владельца.

### Поведение проверки по умолчанию

И в `install.sh`, и в `routex/files/usr/lib/routex/components/action.uc`:

- Как только на роутере присутствует `/etc/routex/release-signing.pub` (или ключ встроен в `install.sh`), **строгая проверка `SHA256SUMS.sig` активна автоматически** — без передачи `ROUTEX_REQUIRE_SIGNATURE=1` и без ручного `ROUTEX_SIGNING_PUBKEY`.
- При отсутствии `SHA256SUMS.sig`, битой подписи или подписи чужим ключом обновление **останавливается до замены пакетов**.
- Явный аварийный обход возможен только при ручном вмешательстве администратора (`--allow-unverified` или `ROUTEX_REQUIRE_SIGNATURE=0` без `ROUTEX_SIGNING_PUBKEY`).

## 3. Сборка подписанного релиза (`build.sh` и CI)

Локальная сборка с подписью:

```bash
ROUTEX_SIGNING_PUBKEY=/path/to/release-signing.pub \
ROUTEX_SIGNING_SECRET_KEY=/path/to/release-signing.sec \
./build.sh 3.2.10 dist/release
```

`build.sh` автоматически:
1. Кладёт `/etc/routex/release-signing.pub` (права `0644`) в пакет `routex` (если `ROUTEX_EMBED_PUBKEY_IN_PACKAGE != 0`).
2. Копирует `release-signing.pub` в каталог релиза и встраивает его в `dist/release/install.sh`.
3. Включает `release-signing.pub` в `SHA256SUMS`.
4. Подписывает `SHA256SUMS` → `SHA256SUMS.sig` (через `usign` из PATH/SDK или `openssl`) и **сразу проверяет подпись** перед завершением сборки.

В `.github/workflows/build.yml` используются:
- Secret `ROUTEX_SIGNING_SECRET_KEY` — содержимое `release-signing.sec`.
- Repository Variable `ROUTEX_SIGNING_PUBKEY` — содержимое `release-signing.pub`.
- Repository Variable `ROUTEX_EMBED_PUBKEY_IN_PACKAGE` — опционально `0` на Этапе 1 (по умолчанию `1`).

## 4. Согласованный поэтапный план перехода (для одобрения владельцем)

Чтобы строгая проверка не заблокировала обновления на роутерах до появления подписанных релизов, переход разделён на 3 этапа:

| Этап | Действия владельца | Что публикуется | Эффект на роутерах |
| :--- | :--- | :--- | :--- |
| **Этап 1. Публикация подписанных артефактов** | Сгенерировать ключ `usign`, сохранить `ROUTEX_SIGNING_SECRET_KEY` (Secret), `ROUTEX_SIGNING_PUBKEY` (Variable) и временно задать `ROUTEX_EMBED_PUBKEY_IN_PACKAGE=0`. Выпустить релиз `N`. | Релиз `N` содержит `SHA256SUMS`, `SHA256SUMS.sig` и `release-signing.pub`. | Существующие роутеры обновляются без сбоев; подписанные манифесты уже доступны и могут проверяться при явном `ROUTEX_SIGNING_PUBKEY`. |
| **Этап 2. Включение строгой проверки по умолчанию** | После подтверждения, что релиз `N` и все актуальные теги имеют валидный `SHA256SUMS.sig`: закоммитить `routex/files/etc/routex/release-signing.pub` (или убрать `ROUTEX_EMBED_PUBKEY_IN_PACKAGE=0`). Выпустить релиз `N+1`. | Пакет `routex` содержит `/etc/routex/release-signing.pub`; `install.sh` содержит встроенный публичный ключ; `SHA256SUMS.sig` подписан доверенным ключом. | На всех роутерах с релизом `N+1` и при установке через `install.sh` строгая проверка подписи работает **по умолчанию** без ручных переменных окружения. |
| **Этап 3. Ротация ключа** | Выпустить промежуточный релиз, подписанный старым ключом, но уже содержащий новый `/etc/routex/release-signing.pub`; затем переключить `ROUTEX_SIGNING_SECRET_KEY` на новый ключ в следующем релизе. | Плавная смена доверенного ключа без разрыва цепочки доверия. | Роутеры принимают обновление промежуточного релиза по старому ключу, а все последующие — по новому. |

> **Требуется подтверждение владельца перед Этапом 2:** генерация production-ключа `usign`, загрузка `ROUTEX_SIGNING_SECRET_KEY` в GitHub Secrets и выпуск первого подписанного релиза (Этап 1). До этого момента в черновой ветке публичный production-ключ не коммитится, чтобы не привязать кодовую базу к временному тестовому ключу.
