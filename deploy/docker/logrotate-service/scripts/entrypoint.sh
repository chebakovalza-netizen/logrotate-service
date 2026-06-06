#!/bin/bash
# @file entrypoint.sh
# @brief Точка входа контейнера сервиса ротации логов.
# @author Студенты Малеваный В.М. и Чебакова Е.С. (malevanyi@sfedu.ru; echebakova@sfedu.ru)
# @date 2025-06-06
# @version 1.0.0
#
# @details
# Данный сценарий выполняет следующие этапы при запуске контейнера:
# 1. Проверку обязательных переменных окружения.
# 2. Инициальный прогон ротации (при первом запуске).
# 3. Запуск supercronic с переданным расписанием crontab.txt.
# 4. Корректную обработку сигналов завершения (SIGTERM, SIGINT).
#
# @license GNU GPLv3 <https://www.gnu.org/licenses/gpl-3.0.html&gt;

set -euo pipefail

# Подключение общей библиотеки
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/scripts/lib/common.sh
source "/app/lib/common.sh"

# ==============================================================================
# ПРОВЕРКА ПЕРЕМЕННЫХ ОКРУЖЕНИЯ
# ==============================================================================

# @brief Проверка наличия обязательных переменных окружения.
# @description Если критическая переменная не задана, завершает работу с кодом 1.
# @return 0 — все переменные заданы.
# @return 1 — одна или несколько переменных отсутствуют.
check_environment() {
    log_info "Проверка переменных окружения..."
    local missing=0

    for var in LOG_PATH LOG_ARCHIVE_PATH LOG_MAX_SIZE_MB COMPRESSION_ALGORITHM RETENTION_DAYS; do
        if [[ -z "${!var:-}" ]]; then
            log_error "Обязательная переменная окружения не задана: ${var}"
            missing=$((missing + 1))
        fi
    done

    if [[ "${missing}" -gt 0 ]]; then
        log_error "Обнаружено ${missing} незаданных переменных. Проверьте .env файл."
        return 1
    fi

    log_info "Все переменные окружения заданы."
    return 0
}

# ==============================================================================
# ИНИЦИАЛЬНЫЙ ПРОГОН РОТАЦИИ
# ==============================================================================

# @brief Выполнение начальной ротации при старте контейнера.
# @description Запускает logrotate.sh при первом запуске для проверки
#              работоспособности и обработки уже существующих больших логов.
# @return 0 — начальная ротация выполнена или пропущена.
run_initial_rotation() {
    local marker_file="/tmp/logrotate-run/initial_done"

    if [[ -f "${marker_file}" ]]; then
        log_info "Начальная ротация уже выполнялась. Пропускаем."
        return 0
    fi

    log_info "Выполнение начальной ротации при старте контейнера..."
    if /app/logrotate.sh; then
        touch "${marker_file}"
        log_info "Начальная ротация завершена успешно."
    else
        log_warn "Начальная ротация завершилась с ошибками. Контейнер продолжит работу."
    fi

    return 0
}

# ==============================================================================
# ОБРАБОТКА СИГНАЛОВ
# ==============================================================================

# @brief Обработчик сигналов завершения (graceful shutdown).
# @description Перехватывает SIGTERM и SIGINT, логирует получение сигнала
#              и корректно завершает работу supercronic.
cleanup() {
    log_info "Получен сигнал завершения. Остановка сервиса ротации логов..."
    # Ожидание завершения текущего задания если оно выполняется
    if [[ -n "${SUPERCRONIC_PID:-}" ]]; then
        wait "${SUPERCRONIC_PID}" 2>/dev/null || true
    fi
    log_info "Сервис ротации логов остановлен."
    exit 0
}

trap cleanup SIGTERM SIGINT SIGQUIT

# ==============================================================================
# ОСНОВНАЯ ТОЧКА ВХОДА
# ==============================================================================

# @brief Главная функция entrypoint.
# @description Проверяет окружение, выполняет начальную ротацию,
#              затем запускает supercronic как основной процесс.
# @return Код возврата supercronic.
main() {
    log_info "=== Запуск сервиса ротации логов ==="
    log_info "Версия: 1.0.0 | Пользователь: $(id)"
check_environment || exit 1
    run_initial_rotation

    log_info "Запуск supercronic с расписанием: /app/crontab.txt"
    log_info "Переменные политики ротации:"
    log_info "  LOG_PATH=${LOG_PATH}"
    log_info "  LOG_MAX_SIZE_MB=${LOG_MAX_SIZE_MB} МБ"
    log_info "  COMPRESSION_ALGORITHM=${COMPRESSION_ALGORITHM}"
    log_info "  RETENTION_DAYS=${RETENTION_DAYS} дней"
    log_info "  ROTATE_METHOD=${ROTATE_METHOD:-copytruncate}"

    # Запуск supercronic как основного процесса контейнера
    exec "$@" &
    SUPERCRONIC_PID=$!
    wait "${SUPERCRONIC_PID}"
}

main "$@"
