# Аудит потоковой загрузки крупных списков в nftables (RouteX)

Дата: 2026-12-20  
Задача: потоковая загрузка IPv4/IPv6 CIDR в nftables без `E2BIG` и превышения `argv`.

---

## 1. Обнаруженные проблемы в исходной реализации

В `routex/files/usr/lib/routex/nft/apply.uc`:
1. `nft_add_set_elements()` вызывал `nft_write(["nft", "add", "element", ..., "{ " + elements + " }"])`, передавая список элементов через CLI `argv` при `nft_transaction == null`, что на списках > 128 КБ (`MAX_ARG_STRLEN`) приводит к ошибке `E2BIG`.
2. `nft_add_chunks_to_set()` имел две проблемы:
   - при `length(chunks) == 1` вызывал `nft_add_set_elements()` через `argv`;
   - при большом количестве чанков делал промежуточный `transaction.commit()` каждые 64 КБ, что при сбое на последующем чанке оставляло **частично заполненный set**.
3. `nft_add_file_chunks_to_set()` читал весь файл в память `ucode` (`nft_trimmed_lines(path)`), создавая два полных массива на 57 000+ элементов.

---

## 2. Изменённые и добавленные функции

### `routex/files/usr/lib/routex/nft/stream_load.sh` *(новый модуль)*
- Однопроходный потоковый генератор на BusyBox `awk` (`emit_stream`):
  - отдельно валидирует IPv4 (`valid_v4`, префикс `0..32`, одиночные IPv4) и IPv6 (`valid_v6`, префикс `0..128`, `::`, IPv4-mapped `::ffff:a.b.c.d`, одиночные IPv6);
  - удаляет `\r`, пробелы, пустые строки, комментарии `#` и `//`, отбрасывает повреждённые строки и дедуплицирует элементы в один проход (`seen[elem]++`);
  - поддерживает `--flush` для очистки set перед повторной загрузкой в той же транзакции;
  - поддерживает `--mirror <guard_table> <guard_set>` для атомарного зеркалирования в таблицу `block_leaks` / Guard.
- Режим `load`: потоково передаёт все batch-команды в единый процесс `nft -f -` через stdin с проверкой кодов выхода и `awk`, и `nft`.
- Режим `emit`: выдаёт поток batch-команд в stdout (используется внутри существующей `nft.transaction` в `apply.uc`).

### `routex/files/usr/lib/routex/nft/apply.uc`
- `nft_add_set_elements()` — переведён на `nft -f -` (через `nft.transaction`) даже вне внешней транзакции (полностью исключает `E2BIG`).
- `nft_stream_file_to_set()` — делегирует загрузку IP/CIDR файлов в `nft/stream_load.sh` (`load` или `emit` в активную транзакцию).
- `nft_guard_mirror_args()` — при включённом `block_leaks` (`settings.block_leaks='1'` или `ROUTEX_BLOCK_LEAKS=1`) и наличии guard-таблицы (`RouteXGuard` / `ROUTEX_GUARD_TABLE`) автоматически добавляет `--mirror` в тот же `nft -f -` поток.
- `nft_add_chunks_to_set()` — убран `argv`-путь и промежуточный commit; весь набор чанков коммитится в одной атомарной транзакции `nft -f -`.
- `nft_add_file_chunks_to_set()` — использует `nft_stream_file_to_set()` для `kind == "ips"` (IPv4 и IPv6 раздельно).

---

## 3. Формат batch-команд и выбранный размер batch

- **Формат stdin для `nft -f -`**:
  ```nft
  flush set inet RouteXTable routex_subnets
  add element inet RouteXTable routex_subnets { 1.0.0.0/16, 1.1.0.0/16, ... }
  add element inet RouteXTable routex_subnets { 4.236.0.0/16, ... }
  ```
  При включённом `--mirror RouteXGuard guard_subnets` каждый batch зеркалируется в ту же транзакцию:
  ```nft
  flush set inet RouteXGuard guard_subnets
  add element inet RouteXGuard guard_subnets { 1.0.0.0/16, ... }
  ```
- **Размер batch**:
  - По умолчанию: **`1000` элементов** (~15–20 КБ на строку `add element` для IPv4, ~25–35 КБ для IPv6).
  - Верхняя граница (`MAX_BATCH_SIZE`): **`4096` элементов** (переопределяется через аргумент или `ROUTEX_NFT_BATCH_SIZE`, безопасно ограничивается сверху).
  - Вся загрузка одного set передаётся в **1 вызов `nft -f -`** — никаких поштучных вызовов `nft` и никакой передачи элементов в `argv`.

---

## 4. Поведение при ошибке и rollback

- `nft -f -` применяет весь stdin-скрипт как единую атомарную транзакцию ядра (на EOF).
- Если `nft` возвращает ненулевой код (ошибка синтаксиса, нехватка памяти, отсутствующий set и т.п.), изменения (включая `flush set` и предыдущие `add element` в этом потоке) **не применяются**, а предыдущее содержимое set сохраняется целиком.
- Коды возврата `stream_load.sh`:
  - `0` — успешная атомарная загрузка;
  - `2` — некорректные аргументы / идентификатор таблицы или set;
  - `3` — входной файл недоступен;
  - `4` — ошибка создания временного status-файла;
  - `5` — ошибка генерации потока `awk`;
  - код возврата `nft` — ошибка транзакции `nft -f -`.

---

## 5. Результаты проверок (`tests/test_nft_streaming.sh` и `tests/test_openwrt_runtime.sh`)

| Сценарий | Результат |
| --- | --- |
| 57 000 IPv4 CIDR (> 800 КБ, > 128 КБ `MAX_ARG_STRLEN`) | **PASS**: 1 вызов `nft -f -`, 57 batch-строк по 1000, 0 `E2BIG`, все 57 000 загружены |
| Максимальный batch-размер (`99999` -> cap `4096`) + `--flush` | **PASS**: 15 строк (`1 flush` + `14` батчей по 4096) |
| Крупный IPv6 список (5 000 CIDR) | **PASS**: 1 вызов `nft -f -`, все 5 000 загружены |
| Смешанный файл + дубли + пустые строки + комментарии + битые CIDR | **PASS**: IPv4 (`3` уник.) и IPv6 (`3` уник.) разделены, битые отброшены, повторная загрузка идемпотентна |
| `block_leaks` / зеркалирование в `RouteXGuard` (IPv4 + IPv6) | **PASS**: зеркалировано в `guard_subnets` / `guard_subnets6` в той же атомарной транзакции (`stream_load.sh` и `nft/apply.uc`) |
| Ошибка `nft` при загрузке 57k CIDR с `--flush` | **PASS**: ненулевой код выхода, предыдущее содержимое set полностью сохранено (rollback) |
| `shellcheck -s dash` (`stream_load.sh`, `test_nft_streaming.sh`) | **PASS** |
| BusyBox `awk` + OpenWrt 24.10.6 `ucode` (`nft/apply.uc`) | **PASS** |

---

## 6. Ограничения локального окружения

- В локальном WSL2 (`Linux 5.10.16.3-microsoft-standard-WSL2`) отсутствует рабочий модуль ядра `nft_tables`, а `dockerd` не запущен (`/var/run/docker.sock` отсутствует).
- Проверка потоковых команд `nft -f -`, атомарного rollback, `--flush` и зеркалирования выполнена с помощью stateful mock `nft` в `tests/test_nft_streaming.sh` и OpenWrt 24.10.6 `chroot` (реальный BusyBox `awk` + реальный `ucode`).
- Финальная проверка на реальном ядре OpenWrt с `nft_tables` выполняется на целевом роутере или в GitHub Actions (`openwrt-runtime-smoke`).
