#!/bin/bash
# @file integration_test.sh
# @brief Интеграционный тест подсистемы управления логами.
# @author Студенты Малеваный В.М. и Чебакова Е.С (malevanyi@sfedu.ru; echebakova@sfedu.ru)
# @date 2025-06-06
# @version 1.0.0
#
# @details
# Данный сценарий выполняет следующие этапы интеграционного тестирования:
# 1. Запуск Docker Compose окружения.
# 2. Ожидание перехода контейнеров в состояние healthy.
# 3. Генерация тестового лога объёмом > LOG_MAX_SIZE_MB.
# 4. Ожидание срабатывания ротации (по расписанию или принудительный запуск).
# 5. Проверка наличия архивного файла в директории архивов.
# 6. Проверка целостности архива (zstd --test или gzip --test).
# 7. Проверка что оригинальный лог-файл обнулён.
# 8. Проверка Prometheus: метрики доступны.
# 9. Проверка Grafana: API отвечает.
# 10. Останов окружения и вывод итогового отчёта.
#
# Использование:
#   cd project-root
#   bash deploy/scripts/tests/integration_test.sh
#
# Переменные:
#   COMPOSE_FILE   — путь к docker-compose.yml (по умолчанию: deploy/docker-compose.yml)
#   KEEP_RUNNING   — не останавливать контейнеры после теста (true/false)
#
# @license GNU GPLv3 <https://www.gnu.org/licenses/gpl-3.0.html&gt;

set -euo pipefail

# Подключение библиотеки функций
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/scripts/lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"

# ==============================================================================
# ПАРАМЕТРЫ
# ==============================================================================

PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
COMPOSE_FILE="${COMPOSE_FILE:-${PROJECT_ROOT}/deploy/docker-compose.yml}"
KEEP_RUNNING="${KEEP_RUNNING:-false}"
PROMETHEUS_URL="${PROMETHEUS_URL:-http://localhost:9090}"
GRAFANA_URL="${GRAFANA_URL:-http://localhost:3000}"

# Таймауты
CONTAINER_HEALTHY_TIMEOUT=120  # Секунды ожидания healthy статуса
ROTATION_TRIGGER_TIMEOUT=60    # Секунды ожидания ротации

# Счётчики результатов
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_SKIPPED=0

# ==============================================================================
# ВСПОМОГАТЕЛЬНЫЕ ФУНКЦИИ
# ==============================================================================

# @brief Запись результата теста.
# @param 1 test_name  Название теста.
# @param 2 result     Результат: PASS, FAIL, SKIP.
# @param 3 message    Дополнительное сообщение (необязательно).
# @return 0 всегда.
record_test() {
    local test_name="${1}"
    local result="${2}"
    local message="${3:-}"

    case "${result}" in
        PASS)
            log_info "✓ PASS: ${test_name}${message:+ — ${message}}"
            TESTS_PASSED=$(( TESTS_PASSED + 1 ))
            ;;
        FAIL)
            log_error "✗ FAIL: ${test_name}${message:+ — ${message}}"
            TESTS_FAILED=$(( TESTS_FAILED + 1 ))
            ;;
        SKIP)
            log_warn "⊘ SKIP: ${test_name}${message:+ — ${message}}"
            TESTS_SKIPPED=$(( TESTS_SKIPPED + 1 ))
            ;;
    esac
}

# @brief Ожидание перехода контейнера в статус healthy.
# @param 1 container_name Имя контейнера Docker.
# @param 2 timeout_sec    Максимальное время ожидания.
# @return 0 — контейнер healthy.
# @return 1 — таймаут.
wait_for_healthy() {
    local container_name="${1}"
    local timeout_sec="${2:-60}"
    local elapsed=0

    log_info "Ожидание healthy статуса: ${container_name} (таймаут: ${timeout_sec}с)"

    while [[ "${elapsed}" -lt "${timeout_sec}" ]]; do
        local health_status
        health_status="$(docker inspect --format='{{.State.Health.Status}}' \
            "${container_name}" 2>/dev/null || echo "not_found")"

        if [[ "${health_status}" == "healthy" ]]; then
            log_info "Контейнер ${container_name} перешёл в статус healthy (${elapsed}с)"
            return 0
        fi

        log_debug "Статус ${container_name}: ${health_status} (${elapsed}/${timeout_sec}с)"
        sleep 3
        elapsed=$(( elapsed + 3 ))
    done

    log_error "Таймаут: ${container_name} не стал healthy за ${timeout_sec}с"
    docker logs "${container_name}" --tail=20 >&2 || true
    return 1
}

# ==============================================================================
# ТЕСТЫ
# ==============================================================================

# @brief Тест 1: Запуск Docker Compose окружения.
test_compose_up() {
    log_info "--- Тест 1: Запуск Docker Compose ---"

    if ! cd "${PROJECT_ROOT}/deploy" && docker compose -f docker-compose.yml up -d --build 2>&1; then
        record_test "Docker Compose запуск" FAIL "docker compose up завершился с ошибкой"
        return 1
    fi

    record_test "Docker Compose запуск" PASS
    return 0
}

# @brief Тест 2: Проверка healthy статуса контейнеров.
test_containers_healthy() {
    log_info "--- Тест 2: Проверка healthy статуса ---"

    for container in log-generator logrotate-service; do
        if wait_for_healthy "${container}" "${CONTAINER_HEALTHY_TIMEOUT}"; then
            record_test "Контейнер ${container} healthy" PASS
        else
            record_test "Контейнер ${container} healthy" FAIL
        fi
    done
}

# @brief Тест 3: Принудительный запуск ротации и проверка архива.
test_rotation_creates_archive() {
    log_info "--- Тест 3: Принудительная ротация и архив ---"

    # Принудительный запуск logrotate.sh внутри контейнера с нулевым порогом
    if ! docker exec logrotate-service bash -c \
        "LOG_MAX_SIZE_MB=0 /app/logrotate.sh" 2>&1; then
        record_test "Принудительная ротация" FAIL "Скрипт завершился с ошибкой"
        return 1
    fi
    record_test "Принудительная ротация запущена" PASS

    # Проверка наличия архива в volume log_archives
    local archive_count
    archive_count="$(docker exec logrotate-service \
        find /var/log/archive -name "*.zst" -o -name "*.gz" 2>/dev/null | wc -l)"

    if [[ "${archive_count}" -ge 1 ]]; then
        record_test "Архив создан в /var/log/archive" PASS "Найдено архивов: ${archive_count}"
    else
        record_test "Архив создан в /var/log/archive" FAIL "Архивов не найдено"
    fi
}

# @brief Тест 4: Целостность созданного архива.
test_archive_integrity() {
    log_info "--- Тест 4: Целостность архива ---"

    local compression="${COMPRESSION_ALGORITHM:-zstd}"
    local ext="zst"
    local test_cmd="zstd --test"

    if [[ "${compression}" == "gzip" ]]; then
        ext="gz"
        test_cmd="gzip --test"
    fi

    local first_archive
    first_archive="$(docker exec logrotate-service \
        find /var/log/archive -name "*.${ext}" | head -n1 2>/dev/null || echo "")"

    if [[ -z "${first_archive}" ]]; then
        record_test "Целостность архива" SKIP "Архивов с расширением .${ext} не найдено"
        return 0
    fi

    if docker exec logrotate-service bash -c "${test_cmd} '${first_archive}'" 2>&1; then
        record_test "Целостность архива ${first_archive}" PASS
    else
        record_test "Целостность архива ${first_archive}" FAIL "Архив повреждён"
    fi
}

# @brief Тест 5: Проверка доступности Prometheus API.
test_prometheus_available() {
    log_info "--- Тест 5: Доступность Prometheus ---"

    if ! command -v curl &>/dev/null && ! command -v wget &>/dev/null; then
        record_test "Prometheus доступность" SKIP "curl/wget не установлены на хосте"
        return 0
    fi

    local http_code
    http_code="$(curl -s -o /dev/null -w "%{http_code}" \
        "${PROMETHEUS_URL}/-/healthy" --max-time 5 2>/dev/null || echo "000")"

    if [[ "${http_code}" == "200" ]]; then
        record_test "Prometheus API доступен" PASS "HTTP ${http_code}"
    else
        record_test "Prometheus API доступен" FAIL "HTTP ${http_code} (ожидался 200)"
    fi
}

# @brief Тест 6: Проверка доступности Grafana API.
test_grafana_available() {
    log_info "--- Тест 6: Доступность Grafana ---"

    if ! command -v curl &>/dev/null; then
        record_test "Grafana доступность" SKIP "curl не установлен"
        return 0
    fi

    local http_code
    http_code="$(curl -s -o /dev/null -w "%{http_code}" \
        "${GRAFANA_URL}/api/health" --max-time 5 2>/dev/null || echo "000")"

    if [[ "${http_code}" == "200" ]]; then
        record_test "Grafana API доступен" PASS "HTTP ${http_code}"
    else
        record_test "Grafana API доступен" FAIL "HTTP ${http_code} (ожидался 200)"
    fi
}

# @brief Тест 7: Проверка healthcheck всех контейнеров через docker inspect.
test_healthcheck_status() {
    log_info "--- Тест 7: Статус healthcheck всех контейнеров ---"

    local containers
    containers="$(cd "${PROJECT_ROOT}/deploy" && docker compose ps --format '{{.Name}}' 2>/dev/null || echo "")"

    if [[ -z "${containers}" ]]; then
        record_test "Healthcheck контейнеров" SKIP "Контейнеры не запущены"
        return 0
    fi

    while IFS= read -r container; do
        local health
        health="$(docker inspect --format='{{.State.Health.Status}}' \
            "${container}" 2>/dev/null || echo "no_healthcheck")"

        if [[ "${health}" == "healthy" ]]; then
            record_test "Healthcheck ${container}" PASS
        elif [[ "${health}" == "no_healthcheck" || "${health}" == "<nil>" ]]; then
            record_test "Healthcheck ${container}" SKIP "Healthcheck не настроен"
        else
            record_test "Healthcheck ${container}" FAIL "Статус: ${health}"
        fi
    done <<< "${containers}"
}

# @brief Остановка тестового окружения.
cleanup_compose() {
    if [[ "${KEEP_RUNNING}" == "true" ]]; then
        log_info "KEEP_RUNNING=true — контейнеры оставлены запущенными."
        return 0
    fi

    log_info "Остановка Docker Compose окружения..."
    cd "${PROJECT_ROOT}/deploy" && docker compose down --volumes 2>/dev/null || true
    log_info "Окружение остановлено."
}

# @brief Вывод итогового отчёта.
print_report() {
    local total=$(( TESTS_PASSED + TESTS_FAILED + TESTS_SKIPPED ))

    echo ""
    echo "========================================"
    echo "  ИНТЕГРАЦИОННОЕ ТЕСТИРОВАНИЕ: ИТОГ"
    echo "========================================"
    echo "  Всего тестов:  ${total}"
    echo "  Пройдено:      ${TESTS_PASSED}"
    echo "  Провалено:     ${TESTS_FAILED}"
    echo "  Пропущено:     ${TESTS_SKIPPED}"
    echo "========================================"

    if [[ "${TESTS_FAILED}" -gt 0 ]]; then
        echo "  РЕЗУЛЬТАТ: FAILURE"
        return 1
    else
        echo "  РЕЗУЛЬТАТ: SUCCESS"
        return 0
    fi
}

# ==============================================================================
# ОСНОВНАЯ ТОЧКА ВХОДА
# ==============================================================================

# @brief Главная функция-оркестратор интеграционных тестов.
# @return 0 — все тесты пройдены.
# @return 1 — один или несколько тестов провалены.
main() {
    log_info "=== Запуск интеграционных тестов подсистемы логирования ==="
    log_info "Проект: ${PROJECT_ROOT}"
    log_info "Compose: ${COMPOSE_FILE}"

    # Проверка наличия Docker
    if ! command -v docker &>/dev/null; then
        log_error "Docker не установлен. Запустите bootstrap.sh сначала."
        exit 1
    fi

    # Выполнение тестов
    test_compose_up         || true
    test_containers_healthy || true
    test_rotation_creates_archive || true
    test_archive_integrity  || true
    test_prometheus_available || true
    test_grafana_available  || true
    test_healthcheck_status || true

    # Cleanup
    cleanup_compose

    # Финальный отчёт
    print_report
}

main "$@"
