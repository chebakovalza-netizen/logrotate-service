#!/bin/bash
# @file generate_logs.sh
# @brief Генератор непрерывного потока фейковых лог-записей для нагрузочного тестирования.
# @author Студенты Малеваный В.М. и Чебакова Е.С (malevanyi@sfedu.ru; echebakova@sfedu.ru)
# @date 2025-06-06
# @version 1.1.0
#
# @details
# Данный сценарий автоматизирует выполнение следующих этапов:
# 1. Инициализация целевого файла лога и параметров генерации.
# 2. Генерация структурированных лог-записей в форматах INFO/WARN/ERROR.
# 3. Регулировка скорости записи через переменную LOG_GENERATOR_RATE_MB.
# 4. Корректная обработка сигналов завершения контейнера (SIGTERM).
# 5. Периодическое логирование прогресса (объём записанных данных).
#
# Переменные окружения:
#   LOG_GENERATOR_TARGET   — путь к целевому файлу лога
#   LOG_GENERATOR_RATE_MB  — скорость генерации в МБ/сек (по умолчанию: 1)
#   LOG_GENERATOR_SERVICES — список имён сервисов для генерации (через запятую)
#
# @license GNU GPLv3 <https://www.gnu.org/licenses/gpl-3.0.html&gt;

set -euo pipefail

# ==============================================================================
# ПАРАМЕТРЫ ПО УМОЛЧАНИЮ
# ==============================================================================

LOG_GENERATOR_TARGET="${LOG_GENERATOR_TARGET:-/var/log/app/test-service.log}"
LOG_GENERATOR_RATE_MB="${LOG_GENERATOR_RATE_MB:-1}"
LOG_GENERATOR_SERVICES="${LOG_GENERATOR_SERVICES:-auth-service,api-gateway,db-proxy,cache-service}"

# ==============================================================================
# ГЛОБАЛЬНЫЕ ПЕРЕМЕННЫЕ
# ==============================================================================

# Флаг продолжения генерации (устанавливается в false при SIGTERM)
RUNNING=true

# Счётчик записанных байт
TOTAL_BYTES=0

# Массив имён сервисов для реалистичных логов
IFS=',' read -r -a SERVICES <<< "${LOG_GENERATOR_SERVICES}"

# Массив уровней логирования с весами вероятности
LOG_LEVELS=("INFO" "INFO" "INFO" "INFO" "INFO" "WARN" "WARN" "ERROR" "DEBUG")

# Массив типичных сообщений для каждого уровня
INFO_MESSAGES=(
    "Запрос обработан успешно. Статус: 200 OK. Время: %dms"
    "Пользователь аутентифицирован. ID: user-%05d. Сессия создана."
    "Кэш обновлён. Ключ: cache-key-%08x. TTL: 3600s"
    "Метрики экспортированы. Точек данных: %d. Временная метка: %s"
    "Соединение с БД установлено. Пул: %d/%d. Latency: %dms"
    "Задача выполнена. Job-ID: job-%06d. Длительность: %d секунд."
)

WARN_MESSAGES=(
    "Высокая загрузка CPU: %.1f%%. Порог: 80%%."
    "Медленный запрос к БД. Время выполнения: %dms. SQL: SELECT * FROM logs WHERE..."
    "Повторная попытка подключения #%d к сервису %s. Предыдущая ошибка: timeout."
    "Очередь задач заполнена на %.0f%%. Текущий размер: %d."
)

ERROR_MESSAGES=(
    "Ошибка подключения к базе данных: connection refused (порт: 5432)."
    "Превышен лимит запросов: 429 Too Many Requests. IP: 10.%d.%d.%d."
    "Исключение в обработчике: NullPointerException в строке %d."
    "Не удалось записать в файл. Ошибка: Permission denied: /var/data/storage."
)

# ==============================================================================
# ФУНКЦИИ
# ==============================================================================

# @brief Обработчик сигнала завершения для graceful shutdown.
# @description Устанавливает флаг RUNNING=false при получении SIGTERM/SIGINT.
# @return Не имеет кода возврата.
shutdown_handler() {
    echo "[$(date -Iseconds)] INFO [generate_logs] Получен сигнал завершения. Остановка генератора..." \
        | tee -a "${LOG_GENERATOR_TARGET}"
    RUNNING=false
}

trap shutdown_handler SIGTERM SIGINT SIGQUIT

# @brief Генерация одной структурированной лог-записи.
# @description Формирует строку в формате: TIMESTAMP LEVEL [SERVICE] MESSAGE
#              с псевдослучайными параметрами для реалистичности.
# @return Строка лог-записи выводится в stdout.
generate_log_entry() {
    local timestamp
    timestamp="$(date -Iseconds)"

    local level_index=$(( RANDOM % ${#LOG_LEVELS[@]} ))
    local level="${LOG_LEVELS[${level_index}]}"

    local service_index=$(( RANDOM % ${#SERVICES[@]} ))
    local service="${SERVICES[${service_index}]}"

    local message=""
    case "${level}" in
        INFO)
            local msg_index=$(( RANDOM % ${#INFO_MESSAGES[@]} ))
            # Форматирование с псевдослучайными числовыми параметрами
            # shellcheck disable=SC2059
            message="$(printf "${INFO_MESSAGES[${msg_index}]}" \
                $(( RANDOM % 500 )) \
                $(( RANDOM % 99999 )) \
                $(( RANDOM )) \
                $(( RANDOM % 1000 )) \
                $(date +%s) \
                $(( RANDOM % 100 )) \
                $(( RANDOM % 200 )) \
                $(( RANDOM % 50 )) \
                $(( RANDOM % 999999 )) \
                $(( RANDOM % 3600 )) 2>/dev/null || echo "Операция выполнена успешно.")"
            ;;
        WARN)
            local msg_index=$(( RANDOM % ${#WARN_MESSAGES[@]} ))
            # shellcheck disable=SC2059
            message="$(printf "${WARN_MESSAGES[${msg_index}]}" \
                "$(echo "scale=1; ${RANDOM} % 30 + 70" | bc)" \
                $(( RANDOM % 5000 + 1000 )) \
                $(( RANDOM % 5 + 1 )) \
                "${service}" \
                "$(echo "scale=0; ${RANDOM} % 30 + 70" | bc)" \
                $(( RANDOM % 10000 )) 2>/dev/null || echo "Предупреждение системы.")"
            ;;
        ERROR)
            local msg_index=$(( RANDOM % ${#ERROR_MESSAGES[@]} ))
            # shellcheck disable=SC2059
            message="$(printf "${ERROR_MESSAGES[${msg_index}]}" \
                $(( RANDOM % 254 + 1 )) \
                $(( RANDOM % 254 + 1 )) \
                $(( RANDOM % 254 + 1 )) \
                $(( RANDOM % 500 + 100 )) 2>/dev/null || echo "Критическая ошибка.")"
            ;;
        DEBUG)
            message="DEBUG: trace_id=$(( RANDOM ))$(( RANDOM )) | span_id=$(( RANDOM )) | Внутреннее состояние сервиса."
            ;;
    esac

    # Добавление случайного идентификатора запроса для реалистичности
    local request_id
    request_id="$(printf '%08x' $((RANDOM * RANDOM)))"

    echo "${timestamp} ${level} [${service}] [req-id: ${request_id}] ${message}"
}

# @brief Расчёт паузы между записями для соблюдения скоростного лимита.
# @description Вычисляет задержку в секундах на основе LOG_GENERATOR_RATE_MB
#              и среднего размера одной лог-записи (~200 байт).
# @param 1 rate_mb Целевая скорость записи в МБ/сек.
# @return Значение паузы в секундах (дробное) выводится в stdout.
calculate_sleep_interval() {
    local rate_mb="${1}"
    local avg_entry_size_bytes=250  # Средний размер строки лога в байтах
    local bytes_per_sec=$(( rate_mb * 1024 * 1024 ))
    local entries_per_sec=$(( bytes_per_sec / avg_entry_size_bytes ))

    if [[ "${entries_per_sec}" -le 0 ]]; then
        echo "1"
        return
    fi

    # Пауза между записями в секундах
    echo "scale=6; 1 / ${entries_per_sec}" | bc
}

# @brief Основной цикл генерации логов.
# @description Непрерывно генерирует лог-записи и записывает их в целевой файл.
#              Скорость регулируется через LOG_GENERATOR_RATE_MB.
# @return 0 — после получения сигнала завершения.
run_generator() {
    local sleep_interval
    sleep_interval="$(calculate_sleep_interval "${LOG_GENERATOR_RATE_MB}")"

    echo "[$(date -Iseconds)] INFO [generate_logs] Запуск генератора логов." \
        | tee -a "${LOG_GENERATOR_TARGET}"
    echo "[$(date -Iseconds)] INFO [generate_logs] Цель: ${LOG_GENERATOR_TARGET}" \
        | tee -a "${LOG_GENERATOR_TARGET}"
    echo "[$(date -Iseconds)] INFO [generate_logs] Скорость: ${LOG_GENERATOR_RATE_MB} МБ/сек | Интервал: ${sleep_interval}с" \
        | tee -a "${LOG_GENERATOR_TARGET}"

    local iteration=0
    local last_report_time
    last_report_time="$(date +%s)"

    while [[ "${RUNNING}" == "true" ]]; do
        local entry
        entry="$(generate_log_entry)"
        echo "${entry}" >> "${LOG_GENERATOR_TARGET}"
local entry_size=${#entry}
        TOTAL_BYTES=$(( TOTAL_BYTES + entry_size ))
        iteration=$(( iteration + 1 ))

        # Отчёт о прогрессе каждые 30 секунд
        local current_time
        current_time="$(date +%s)"
        if (( current_time - last_report_time >= 30 )); then
            local total_mb
            total_mb=$(( TOTAL_BYTES / 1024 / 1024 ))
            echo "[$(date -Iseconds)] INFO [generate_logs] Прогресс: записей=${iteration}, объём=${total_mb} МБ" \
                | tee -a "${LOG_GENERATOR_TARGET}"
            last_report_time="${current_time}"
        fi

        # Регулировка скорости записи
        if [[ "${sleep_interval}" != "0" ]]; then
            sleep "${sleep_interval}" || true
        fi
    done

    local total_mb=$(( TOTAL_BYTES / 1024 / 1024 ))
    echo "[$(date -Iseconds)] INFO [generate_logs] Генератор остановлен. Итого: записей=${iteration}, объём=${total_mb} МБ" \
        | tee -a "${LOG_GENERATOR_TARGET}"
}

# ==============================================================================
# ОСНОВНАЯ ТОЧКА ВХОДА
# ==============================================================================

# @brief Главная функция-оркестратор генератора логов.
# @description Создаёт целевую директорию и запускает основной цикл генерации.
# @return 0 — после корректного завершения.
main() {
    # Создание директории для целевого файла если не существует
    local target_dir
    target_dir="$(dirname "${LOG_GENERATOR_TARGET}")"
    mkdir -p "${target_dir}" 2>/dev/null || true

    run_generator
}

main "$@"
