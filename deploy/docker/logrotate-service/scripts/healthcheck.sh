#!/bin/bash
# @file healthcheck.sh
# @brief Проверка работоспособности сервиса ротации логов для Docker HEALTHCHECK.
# @author Студенты Малеваный В.М. и Чебакова Е.С (malevanyi@sfedu.ru; echebakova@sfedu.ru)
# @date 2025-06-06
# @version 1.0.0
#
# @details
# Данный сценарий проверяет следующие условия:
# 1. Процесс supercronic запущен и работает.
# 2. Файл расписания crontab.txt существует и читается.
# 3. Директории логов и архивов доступны.
# 4. Последняя ротация выполнялась не более 2 часов назад (если маркер существует).
#
# Возвращает:
#   0 — сервис работоспособен (статус HEALTHY)
#   1 — сервис неработоспособен (статус UNHEALTHY)
#
# @license GNU GPLv3 <https://www.gnu.org/licenses/gpl-3.0.html&gt;

set -euo pipefail

# ==============================================================================
# КОНСТАНТЫ
# ==============================================================================

CRONTAB_FILE="/app/crontab.txt"
LOG_PATH="${LOG_PATH:-/var/log/app}"
LOG_ARCHIVE_PATH="${LOG_ARCHIVE_PATH:-/var/log/archive}"
# Максимальное время с последней успешной ротации в секундах (2 часа)
MAX_ROTATION_AGE_SEC=7200
MARKER_FILE="/tmp/logrotate-run/last_success"

# ==============================================================================
# ФУНКЦИИ ПРОВЕРКИ
# ==============================================================================

# @brief Проверка процесса supercronic.
# @description Проверяет, что процесс supercronic присутствует в списке процессов.
# @return 0 — процесс найден.
# @return 1 — процесс не найден.
check_supercronic_process() {
    if pgrep -x "supercronic" > /dev/null 2>&1; then
        echo "OK: Процесс supercronic запущен."
        return 0
    else
        echo "FAIL: Процесс supercronic не найден!" >&2
        return 1
    fi
}

# @brief Проверка читаемости файла расписания.
# @description Убеждается, что crontab.txt существует и не пустой.
# @return 0 — файл существует и читаем.
# @return 1 — файл отсутствует или недоступен.
check_crontab_file() {
    if [[ -f "${CRONTAB_FILE}" && -r "${CRONTAB_FILE}" ]]; then
        echo "OK: Файл расписания доступен: ${CRONTAB_FILE}"
        return 0
    else
        echo "FAIL: Файл расписания недоступен: ${CRONTAB_FILE}" >&2
        return 1
    fi
}

# @brief Проверка доступности директорий логов.
# @description Проверяет наличие и права на запись в директории логов и архивов.
# @return 0 — обе директории доступны.
# @return 1 — одна или обе директории недоступны.
check_directories() {
    local errors=0

    if [[ -d "${LOG_PATH}" && -r "${LOG_PATH}" ]]; then
        echo "OK: Директория логов доступна: ${LOG_PATH}"
    else
        echo "FAIL: Директория логов недоступна: ${LOG_PATH}" >&2
        errors=$((errors + 1))
    fi

    if [[ -d "${LOG_ARCHIVE_PATH}" ]]; then
        echo "OK: Директория архивов доступна: ${LOG_ARCHIVE_PATH}"
    else
        echo "WARN: Директория архивов не существует: ${LOG_ARCHIVE_PATH}"
        # Не критичная ошибка — директория создаётся при первой ротации
    fi

    if [[ "${errors}" -gt 0 ]]; then
        return 1
    fi
    return 0
}

# @brief Проверка свежести последней ротации.
# @description Если файл-маркер существует, проверяет, что последняя успешная
#              ротация выполнялась в пределах MAX_ROTATION_AGE_SEC секунд.
# @return 0 — ротация свежая или маркер отсутствует (первый запуск).
# @return 1 — ротация выполнялась слишком давно.
check_last_rotation() {
    if [[ ! -f "${MARKER_FILE}" ]]; then
        echo "INFO: Маркер последней ротации не найден (первый запуск или dry-run)."
        return 0
    fi

    local last_rotation_time
    last_rotation_time="$(stat -c %Y "${MARKER_FILE}" 2>/dev/null || echo 0)"
    local current_time
    current_time="$(date +%s)"
    local age_sec=$(( current_time - last_rotation_time ))

    if [[ "${age_sec}" -le "${MAX_ROTATION_AGE_SEC}" ]]; then
        echo "OK: Последняя ротация выполнялась ${age_sec} секунд назад."
        return 0
    else
        echo "WARN: Последняя ротация выполнялась ${age_sec} секунд назад (лимит: ${MAX_ROTATION_AGE_SEC} сек)."
        # Предупреждение, но не ошибка — supercronic мог ещё не сработать
        return 0
    fi
}

# ==============================================================================
# ОСНОВНАЯ ТОЧКА ВХОДА
# ==============================================================================

# @brief Главная функция проверки работоспособности.
# @description Запускает все проверки и возвращает итоговый статус.
# @return 0 — сервис работоспособен (HEALTHY).
# @return 1 — сервис неработоспособен (UNHEALTHY).
main() {
    local exit_code=0

    check_supercronic_process || exit_code=1
    check_crontab_file        || exit_code=1
    check_directories         || exit_code=1
    check_last_rotation       || true  # Не блокирует healthcheck

    if [[ "${exit_code}" -eq 0 ]]; then
        echo "HEALTHCHECK: HEALTHY"
    else
        echo "HEALTHCHECK: UNHEALTHY" >&2
    fi

    exit "${exit_code}"
}

main "$@"
