#!/usr/bin/env bats
# @file test_logrotate.bats
# @brief Автоматические тесты BATS для скрипта ротации логов (logrotate.sh).
# @author Студенты Малеваный В.М. и Чебакова Е.С (malevanyi@sfedu.ru; echebakova@sfedu.ru)
# @date 2025-06-06
# @version 1.0.0
#
# @details
# Тестовые сценарии:
# 1. Ротация файла, превысившего пороговый размер (happy path).
# 2. Пропуск файла, не достигшего порога.
# 3. Проверка сжатия zstd (наличие архива с расширением .zst).
# 4. Проверка сжатия gzip (наличие архива с расширением .gz).
# 5. Удаление архивов старше RETENTION_DAYS.
# 6. Некорректный алгоритм сжатия → код возврата 2.
# 7. Недоступная директория логов → код возврата 1.
# 8. Режим --dry-run: файлы не изменяются.
# 9. Отсутствие прав на запись в директорию архивов.
# 10. Нехватка дискового пространства (мок).
#
# Запуск:
#   cd deploy && bats scripts/tests/test_logrotate.bats
#
# Требования: bats-core >= 1.10.0
#
# @license GNU GPLv3 <https://www.gnu.org/licenses/gpl-3.0.html&gt;

# ==============================================================================
# НАСТРОЙКА ТЕСТОВОГО ОКРУЖЕНИЯ
# ==============================================================================

# shellcheck disable=SC2034
BATS_TEST_TIMEOUT=60

# Определяем корневой каталог проекта относительно расположения теста
PROJECT_ROOT="$(cd "$(dirname "${BATS_TEST_FILENAME}")/../../../" && pwd)"
LOGROTATE_SCRIPT="${PROJECT_ROOT}/deploy/scripts/logrotate.sh"
COMMON_LIB="${PROJECT_ROOT}/deploy/scripts/lib/common.sh"

setup() {
    # Создание временных директорий для каждого теста
    TEST_TMP_DIR="$(mktemp -d)"
    TEST_LOG_DIR="${TEST_TMP_DIR}/logs"
    TEST_ARCHIVE_DIR="${TEST_TMP_DIR}/archive"
    mkdir -p "${TEST_LOG_DIR}" "${TEST_ARCHIVE_DIR}"

    # Базовые переменные окружения для тестов
    export LOG_PATH="${TEST_LOG_DIR}"
    export LOG_ARCHIVE_PATH="${TEST_ARCHIVE_DIR}"
    export LOG_MAX_SIZE_MB=1
    export COMPRESSION_ALGORITHM=zstd
    export ZSTD_COMPRESSION_LEVEL=1
    export RETENTION_DAYS=30
    export ROTATE_METHOD=copytruncate
    export ENCRYPT_ARCHIVES=false
    export DRY_RUN=false
    export LOG_LEVEL=DEBUG
}

teardown() {
    # Очистка временных файлов после каждого теста
    rm -rf "${TEST_TMP_DIR}" 2>/dev/null || true
    unset LOG_PATH LOG_ARCHIVE_PATH LOG_MAX_SIZE_MB COMPRESSION_ALGORITHM
    unset RETENTION_DAYS ROTATE_METHOD ENCRYPT_ARCHIVES DRY_RUN LOG_LEVEL
}

# @brief Вспомогательная функция: создание файла заданного размера.
# @param 1 file_path Путь к создаваемому файлу.
# @param 2 size_mb   Размер в МБ.
create_test_log() {
    local file_path="${1}"
    local size_mb="${2:-2}"
    dd if=/dev/urandom bs=1M count="${size_mb}" 2>/dev/null \
        | base64 >> "${file_path}"
}

# ==============================================================================
# ТЕСТ 1: Ротация при превышении размера (happy path)
# ==============================================================================

@test "Ротация файла при превышении порога размера" {
    # Подготовка: создать лог-файл больше LOG_MAX_SIZE_MB
    local test_log="${TEST_LOG_DIR}/test-service.log"
    create_test_log "${test_log}" 2  # 2 МБ > 1 МБ (порог)

    # Запуск скрипта ротации
    run bash "${LOGROTATE_SCRIPT}"

    # Проверка: скрипт завершился успешно
    [ "${status}" -eq 0 ]

    # Проверка: в директории архивов появился файл .zst
    local archive_count
    archive_count="$(find "${TEST_ARCHIVE_DIR}" -name "*.zst" | wc -l)"
    [ "${archive_count}" -ge 1 ]

    # Проверка: оригинальный лог-файл существует (copytruncate сохраняет файл)
    [ -f "${test_log}" ]

    # Проверка: оригинальный файл обнулён (размер 0 или очень мал)
    local current_size
    current_size="$(du -m "${test_log}" | cut -f1)"
    [ "${current_size}" -eq 0 ]
}

# ==============================================================================
# ТЕСТ 2: Файл меньше порога — ротация не выполняется
# ==============================================================================

@test "Файл меньше порога — ротация не выполняется" {
    # Подготовка: создать файл МЕНЬШЕ LOG_MAX_SIZE_MB
    local test_log="${TEST_LOG_DIR}/small-service.log"
    echo "Тестовая строка лога" > "${test_log}"  # < 1 МБ

    run bash "${LOGROTATE_SCRIPT}"

    [ "${status}" -eq 0 ]

    # Архивов быть не должно
    local archive_count
    archive_count="$(find "${TEST_ARCHIVE_DIR}" -name "*.zst" -o -name "*.gz" | wc -l)"
    [ "${archive_count}" -eq 0 ]
}

# ==============================================================================
# ТЕСТ 3: Сжатие алгоритмом zstd
# ==============================================================================

@test "Сжатие архива алгоритмом zstd создаёт файл .zst" {
    export COMPRESSION_ALGORITHM=zstd
    local test_log="${TEST_LOG_DIR}/app.log"
    create_test_log "${test_log}" 2

    run bash "${LOGROTATE_SCRIPT}"

    [ "${status}" -eq 0 ]

    # Должен существовать файл с расширением .zst
    local zst_count
    zst_count="$(find "${TEST_ARCHIVE_DIR}" -name "*.zst" | wc -l)"
    [ "${zst_count}" -ge 1 ]

    # Файл должен быть валидным zstd архивом
    local first_archive
    first_archive="$(find "${TEST_ARCHIVE_DIR}" -name "*.zst" | head -n1)"
    run zstd --test "${first_archive}"
    [ "${status}" -eq 0 ]
}

# ==============================================================================
# ТЕСТ 4: Сжатие алгоритмом gzip
# ==============================================================================

@test "Сжатие архива алгоритмом gzip создаёт файл .gz" {
    export COMPRESSION_ALGORITHM=gzip
    local test_log="${TEST_LOG_DIR}/nginx-access.log"
    create_test_log "${test_log}" 2

    run bash "${LOGROTATE_SCRIPT}"

    [ "${status}" -eq 0 ]

    # Должен существовать файл с расширением .gz
    local gz_count
    gz_count="$(find "${TEST_ARCHIVE_DIR}" -name "*.gz" | wc -l)"
    [ "${gz_count}" -ge 1 ]

    # Файл должен быть валидным gzip архивом
    local first_archive
    first_archive="$(find "${TEST_ARCHIVE_DIR}" -name "*.gz" | head -n1)"
    run gzip --test "${first_archive}"
    [ "${status}" -eq 0 ]
}

# ==============================================================================
# ТЕСТ 5: Удаление архивов старше RETENTION_DAYS
# ==============================================================================

@test "Удаление архивов старше RETENTION_DAYS" {
    export RETENTION_DAYS=1

    # Создание "старого" архива (mtime = 3 дня назад)
    local old_archive="${TEST_ARCHIVE_DIR}/old_service_20230101_120000.zst"
    echo "fake archive" > "${old_archive}"
    touch -d "3 days ago" "${old_archive}"

    # Создание "свежего" архива
    local new_archive="${TEST_ARCHIVE_DIR}/new_service_20250101_120000.zst"
    echo "fake archive new" > "${new_archive}"

    # Лог-файл не превышает порог, но триггерим очистку
    echo "small log" > "${TEST_LOG_DIR}/app.log"

    run bash "${LOGROTATE_SCRIPT}"

    [ "${status}" -eq 0 ]

    # Старый архив должен быть удалён
    [ ! -f "${old_archive}" ]

    # Новый архив должен остаться
    [ -f "${new_archive}" ]
}

# ==============================================================================
# ТЕСТ 6: Некорректный алгоритм сжатия → код возврата 2
# ==============================================================================

@test "Некорректный алгоритм сжатия завершает скрипт с кодом 2" {
    export COMPRESSION_ALGORITHM="brotli_unsupported"

    run bash "${LOGROTATE_SCRIPT}"

    [ "${status}" -eq 2 ]
}

# ==============================================================================
# ТЕСТ 7: Недоступная директория логов → код возврата 1
# ==============================================================================

@test "Недоступная директория логов завершает скрипт с кодом 1" {
    export LOG_PATH="/nonexistent/path/to/logs"

    run bash "${LOGROTATE_SCRIPT}"

    [ "${status}" -eq 1 ]
}

# ==============================================================================
# ТЕСТ 8: Режим --dry-run не изменяет файлы
# ==============================================================================

@test "Режим --dry-run не создаёт архивы и не обнуляет логи" {
    local test_log="${TEST_LOG_DIR}/production.log"
    create_test_log "${test_log}" 2
    local original_size
    original_size="$(du -m "${test_log}" | cut -f1)"

    run bash "${LOGROTATE_SCRIPT}" --dry-run

    [ "${status}" -eq 0 ]

    # Архивов быть не должно
    local archive_count
    archive_count="$(find "${TEST_ARCHIVE_DIR}" -name "*.zst" -o -name "*.gz" | wc -l)"
    [ "${archive_count}" -eq 0 ]

    # Оригинальный файл не изменился
    local current_size
    current_size="$(du -m "${test_log}" | cut -f1)"
    [ "${current_size}" -eq "${original_size}" ]
}

# ==============================================================================
# ТЕСТ 9: Нет прав на запись в директорию архивов
# ==============================================================================

@test "Нет прав на запись в архивную директорию — скрипт завершается с ошибкой" {
    # Этот тест не выполняется от root (root обходит проверки прав)
    if [[ "${EUID}" -eq 0 ]]; then
        skip "Тест не применим при запуске от root"
    fi

    local test_log="${TEST_LOG_DIR}/app.log"
    create_test_log "${test_log}" 2

    # Убрать права на запись с директории архивов
    chmod 000 "${TEST_ARCHIVE_DIR}"

    run bash "${LOGROTATE_SCRIPT}"

    # Восстанавливаем права для teardown
    chmod 700 "${TEST_ARCHIVE_DIR}"

    # Ожидаем ненулевой код возврата
    [ "${status}" -ne 0 ]
}

# ==============================================================================
# ТЕСТ 10: Передача --help не вызывает ошибку
# ==============================================================================

@test "Флаг --help выводит справку и завершается с кодом 0" {
    run bash "${LOGROTATE_SCRIPT}" --help

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Использование"* ]]
}

# ==============================================================================
# ТЕСТ 11: Несколько файлов — все ротируются
# ==============================================================================

@test "Ротация нескольких файлов в директории" {
    for svc in auth-service api-gateway db-proxy; do
        local test_log="${TEST_LOG_DIR}/${svc}.log"
        create_test_log "${test_log}" 2
    done

    run bash "${LOGROTATE_SCRIPT}"

    [ "${status}" -eq 0 ]

    # Должно быть создано 3 архива
    local archive_count
    archive_count="$(find "${TEST_ARCHIVE_DIR}" -name "*.zst" | wc -l)"
    [ "${archive_count}" -ge 3 ]
}

# ==============================================================================
# ТЕСТ 12: Пустой каталог логов — успешное завершение
# ==============================================================================

@test "Пустой каталог логов завершается без ошибок" {
    # LOG_DIR пуст (создан в setup)
    run bash "${LOGROTATE_SCRIPT}"

    [ "${status}" -eq 0 ]
}
