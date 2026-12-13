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
- Проверяется подпись `SHA256SUMS.sig` **как для целевого релиза (`VERSION` / `latest_version`), так и для rollback-бандла предыдущей версии (`old_ver` / `prev_version`)**.
- При отсутствии `SHA256SUMS.sig`, пустом ключе или подписи, битой подписи, изменённом манифесте или подписи чужим ключом обновление **останавливается до замены пакетов**.
- Явный аварийный обход возможен только при ручном вмешательстве администратора (`--allow-unverified` или `ROUTEX_REQUIRE_SIGNATURE=0` без `ROUTEX_SIGNING_PUBKEY`).

### Ротация ключа `K1 → K2` и автоматический откат (`/etc/routex/release-signing.prev.pub`)

1. Ни CLI (`install.sh`), ни LuCI (`action.uc`) **не заменяют** локальный ключ `/etc/routex/release-signing.pub` автоматически из файла `release-signing.pub` в релизе. Новый ключ `K2` попадает на роутер **только** после верификации переходного релиза `N+1` (подписанного `K1`) и установки его пакета `routex`.
2. Если после успешной установки верифицированного релиза `N+1` содержимое `/etc/routex/release-signing.pub` изменилось (`K1 → K2`), установщик (и LuCI self-update) автоматически сохраняет прежний ключ `K1` в `/etc/routex/release-signing.prev.pub` (путь переопределяется `ROUTEX_PREV_PUBKEY_PATH`).
3. **Разделение ролей ключей:**
   - **Целевые релизы (`N+2`, ...)** проверяются **строго активным ключом** (`/etc/routex/release-signing.pub` = `K2`). Файл `release-signing.prev.pub` для целевых релизов **никогда не используется** — новый релиз, подписанный старым `K1`, отклоняется.
   - **Rollback-бандл (`old_ver` / `prev_version`)** сначала проверяется активным ключом `K2`, и только при отказе (и без ручного `ROUTEX_SIGNING_PUBKEY`) допускает проверку по `/etc/routex/release-signing.prev.pub` (`K1`). Это позволяет выполнять штатный автоматический откат с `N+2` (`K2`) обратно на `N+1` (`K1`) без ручных переменных окружения, сохраняя отказ при поддельной подписи (`K3`) или подменённом пакете.
4. Как только постротационный релиз `N+2` (подписанный `K2`) успешно установлен и ключ больше не менялся, `/etc/routex/release-signing.prev.pub` автоматически удаляется (`K1` выводится из доверия).

## 3. Сборка подписанного релиза (`build.sh` и CI)

Локальная сборка с подписью:

```bash
ROUTEX_SIGNING_PUBKEY=/path/to/release-signing.pub \
ROUTEX_SIGNING_SECRET_KEY=/path/to/release-signing.sec \
./build.sh 3.2.12 dist/release
```

`build.sh` автоматически:
1. Определяет публичный ключ через `resolve_release_pubkey`: использует `ROUTEX_SIGNING_PUBKEY`, либо `routex/files/etc/routex/release-signing.pub`, либо для PEM-секрета автоматически выводит публичный ключ через `openssl pkey -pubout` (для `usign` требуется явный `.pub`).
2. Запрещает самопротиворечивую сборку: если ключ встраивается (`ROUTEX_EMBED_PUBKEY_IN_PACKAGE != 0`), но `ROUTEX_SIGNING_SECRET_KEY` не задан, сборка прерывается (иначе релиз не содержал бы `SHA256SUMS.sig`).
3. Кладёт `/etc/routex/release-signing.pub` (права `0644`) в пакет `routex` (если `ROUTEX_EMBED_PUBKEY_IN_PACKAGE != 0`), копирует `release-signing.pub` в каталог релиза и встраивает его в `dist/release/install.sh`.
4. Включает `release-signing.pub` в `SHA256SUMS`.
5. Подписывает `SHA256SUMS` → `SHA256SUMS.sig` (через `usign` из PATH/SDK или `openssl`) и **обязательно проверяет подпись** перед завершением сборки (для переходных релизов ротации `K1 → K2` поддерживается переменная `ROUTEX_SIGNING_VERIFY_PUBKEY=K1.pub`).

В `.github/workflows/build.yml` используются:
- Secret `ROUTEX_SIGNING_SECRET_KEY` — содержимое `release-signing.sec`.
- Repository Variable `ROUTEX_SIGNING_PUBKEY` — содержимое `release-signing.pub` (для переходного релиза — новый ключ `K2`).
- Repository Variable `ROUTEX_SIGNING_VERIFY_PUBKEY` — опционально, старый ключ `K1` для самопроверки переходного релиза при ротации.
- Repository Variable `ROUTEX_EMBED_PUBKEY_IN_PACKAGE` — опционально `0` на Этапе 1 (по умолчанию `1`).

## 4. Согласованный поэтапный план перехода (для одобрения владельцем)

Чтобы строгая проверка не заблокировала обновления на роутерах до появления подписанных релизов, переход разделён на 3 этапа:

| Этап | Действия владельца | Что публикуется | Эффект на роутерах |
| :--- | :--- | :--- | :--- |
| **Этап 1. Публикация подписанных артефактов** | Сгенерировать ключ `usign`, сохранить `ROUTEX_SIGNING_SECRET_KEY` (Secret), `ROUTEX_SIGNING_PUBKEY` (Variable) и временно задать `ROUTEX_EMBED_PUBKEY_IN_PACKAGE=0`. Выпустить релиз `N`. | Релиз `N` содержит `SHA256SUMS`, `SHA256SUMS.sig` и `release-signing.pub`. | Существующие роутеры обновляются без сбоев; подписанные манифесты уже доступны и могут проверяться при явном `ROUTEX_SIGNING_PUBKEY`. |
| **Этап 2. Включение строгой проверки по умолчанию** | После подтверждения, что релиз `N` и все актуальные теги имеют валидный `SHA256SUMS.sig`: закоммитить `routex/files/etc/routex/release-signing.pub` (или убрать `ROUTEX_EMBED_PUBKEY_IN_PACKAGE=0`). Выпустить релиз `N+1`. | Пакет `routex` содержит `/etc/routex/release-signing.pub`; `install.sh` содержит встроенный публичный ключ; `SHA256SUMS.sig` подписан доверенным ключом. | На всех роутерах с релизом `N+1` и при установке через `install.sh` строгая проверка подписи работает **по умолчанию** без ручных переменных окружения. |
| **Этап 3. Ротация ключа** | Выпустить промежуточный релиз, подписанный старым ключом, но уже содержащий новый `/etc/routex/release-signing.pub`; затем переключить `ROUTEX_SIGNING_SECRET_KEY` на новый ключ в следующем релизе. | Плавная смена доверенного ключа без разрыва цепочки доверия. | Роутеры принимают обновление промежуточного релиза по старому ключу, а все последующие — по новому. |

> **Требуется подтверждение владельца перед Этапом 2:** генерация production-ключа `usign`, загрузка `ROUTEX_SIGNING_SECRET_KEY` в GitHub Secrets и выпуск первого подписанного релиза (Этап 1). До этого момента в черновой ветке публичный production-ключ не коммитится, чтобы не привязать кодовую базу к временному тестовому ключу.
