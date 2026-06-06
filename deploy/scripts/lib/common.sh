#!/bin/bash
# @file common.sh
# @brief Библиотека общих вспомогательных функций для скриптов подсистемы логирования.
# @author Студенты Малеваный В.М. и Чебакова Е.С (malevanyi@sfedu.ru; echebakova@sfedu.ru)
# @date 2025-06-06
# @version 1.0.0
#
# @details
# Данная библиотека предоставляет следующие утилитарные функции:
# 1. Функции структурированного логирования (log_info, log_warn, log_error, log_debug).
# 2. Функция проверки свободного дискового пространства (check_disk_space).
# 3. Функция проверки прав записи в директорию (check_write_permission).
# 4. Функция ожидания доступности сервиса (wait_for_service).
# 5. Функция форматирования размера в человекочитаемый вид (format_size).
#
# Подключение в других скриптах:
#   source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
#
# @license GNU GPLv3 <https://www.gnu.org/licenses/gpl-3.0.html&gt;

# Защита от повторного подключения библиотеки
if [[ "${COMMON_SH_LOADED:-false}" == "true" ]]; then
    return 0
fi
COMMON_SH_LOADED=true

# ==============================================================================
# НАСТРОЙКИ ЛОГИРОВАНИЯ
# ==============================================================================

# Уровень логирования: DEBUG, INFO, WARN, ERROR (по умолчанию INFO)
LOG_LEVEL="${LOG_LEVEL:-INFO}"

# Включение цветного вывода если терминал это поддерживает
if [[ -t 2 ]]; then
    COLOR_RESET='\033[0m'
    COLOR_RED='\033[0;31m'
    COLOR_YELLOW='\033[0;33m'
    COLOR_GREEN='\033[0;32m'
    COLOR_CYAN='\033[0;36m'
    COLOR_GRAY='\033[0;37m'
else
    COLOR_RESET=''
    COLOR_RED=''
    COLOR_YELLOW=''
    COLOR_GREEN=''
    COLOR_CYAN=''
    COLOR_GRAY=''
fi

# ==============================================================================
# ФУНКЦИИ ЛОГИРОВАНИЯ
# ==============================================================================

# @brief Вывод информационного сообщения в stderr.
# @description Форматирует сообщение с временной меткой, уровнем INFO и цветом.
# @param 1 message Текст сообщения.
# @return 0 всегда.
log_info() {
    local message="${1:-}"
    local timestamp
    timestamp="$(date '+%Y-%m-%d %H:%M:%S')"
    echo -e "${timestamp} ${COLOR_GREEN}INFO${COLOR_RESET}  [$(basename "${BASH_SOURCE[1]:-unknown}"):${BASH_LINENO[0]:-0}] ${message}" >&2
}

# @brief Вывод предупреждающего сообщения в stderr.
# @description Форматирует сообщение с временной меткой, уровнем WARN и жёлтым цветом.
# @param 1 message Текст сообщения.
# @return 0 всегда.
log_warn() {
    local message="${1:-}"
    local timestamp
    timestamp="$(date '+%Y-%m-%d %H:%M:%S')"
    echo -e "${timestamp} ${COLOR_YELLOW}WARN${COLOR_RESET}  [$(basename "${BASH_SOURCE[1]:-unknown}"):${BASH_LINENO[0]:-0}] ${message}" >&2
}

# @brief Вывод сообщения об ошибке в stderr.
# @description Форматирует сообщение с временной меткой, уровнем ERROR и красным цветом.
# @param 1 message Текст сообщения.
# @return 0 всегда.
log_error() {
    local message="${1:-}"
    local timestamp
    timestamp="$(date '+%Y-%m-%d %H:%M:%S')"
    echo -e "${timestamp} ${COLOR_RED}ERROR${COLOR_RESET} [$(basename "${BASH_SOURCE[1]:-unknown}"):${BASH_LINENO[0]:-0}] ${message}" >&2
}

# @brief Вывод отладочного сообщения (только если LOG_LEVEL=DEBUG).
# @param 1 message Текст сообщения.
# @return 0 всегда.
log_debug() {
    if [[ "${LOG_LEVEL}" != "DEBUG" ]]; then
        return 0
    fi
    local message="${1:-}"
    local timestamp
    timestamp="$(date '+%Y-%m-%d %H:%M:%S')"
    echo -e "${timestamp} ${COLOR_GRAY}DEBUG${COLOR_RESET} [$(basename "${BASH_SOURCE[1]:-unknown}"):${BASH_LINENO[0]:-0}] ${message}" >&2
}

# ==============================================================================
# ФУНКЦИИ ПРОВЕРКИ РЕСУРСОВ
# ==============================================================================

# @brief Проверка свободного дискового пространства.
# @description Проверяет, что в указанной директории доступно не менее min_mb МБ.
# @param 1 directory Путь к директории для проверки.
# @param 2 min_mb    Минимально необходимое свободное место в МБ.
# @return 0 — пространства достаточно.
# @return 1 — пространства недостаточно или директория недоступна.
check_disk_space() {
    local directory="${1}"
    local min_mb="${2:-100}"

    if [[ ! -d "${directory}" ]]; then
        log_warn "Директория не существует для проверки диска: ${directory}"
        return 0  # Некритично, директория будет создана
    fi

    local available_mb
    available_mb="$(df -m "${directory}" | awk 'NR==2 {print $4}')"

    log_debug "Свободное место в ${directory}: ${available_mb} МБ (требуется: ${min_mb} МБ)"

    if [[ "${available_mb}" -lt "${min_mb}" ]]; then
        log_error "Недостаточно дискового пространства в ${directory}: ${available_mb} МБ < ${min_mb} МБ"
        return 1
    fi

    log_debug "Дисковое пространство: OK (${available_mb} МБ >= ${min_mb} МБ)"
    return 0
}

# @brief Проверка прав на запись в директорию.
# @description Проверяет, что текущий пользователь может создавать файлы в директории.
# @param 1 directory Путь к директории.
# @return 0 — права на запись есть.
# @return 1 — прав на запись нет.
check_write_permission() {
    local directory="${1}"

    if [[ ! -d "${directory}" ]]; then
        log_debug "Директория не существует: ${directory}"
        return 1
    fi

    if [[ ! -w "${directory}" ]]; then
        log_error "Нет прав на запись в директорию: ${directory} (пользователь: $(id -un))"
        return 1
    fi

    log_debug "Права на запись в ${directory}: OK"
    return 0
}

# @brief Ожидание доступности сервиса по TCP-адресу.
# @description Пытается подключиться к host:port в течение timeout_sec секунд.
#              Использует /dev/tcp для проверки без внешних утилит.
# @param 1 host        Имя хоста или IP-адрес.
# @param 2 port        Номер порта.
# @param 3 timeout_sec Максимальное время ожидания в секундах (по умолчанию: 30).
# @return 0 — сервис доступен.
# @return 1 — сервис недоступен по истечении таймаута.
wait_for_service() {
    local host="${1}"
    local port="${2}"
    local timeout_sec="${3:-30}"
    local elapsed=0

    log_info "Ожидание доступности ${host}:${port} (таймаут: ${timeout_sec}с)..."

    while [[ "${elapsed}" -lt "${timeout_sec}" ]]; do
        if (echo >/dev/tcp/"${host}"/"${port}") 2>/dev/null; then
            log_info "Сервис ${host}:${port} доступен (через ${elapsed}с)."
            return 0
        fi
        sleep 1
        elapsed=$(( elapsed + 1 ))
    done

    log_error "Сервис ${host}:${port} недоступен после ${timeout_sec} секунд."
    return 1
}

# @brief Форматирование размера в байтах в человекочитаемый вид.
# @description Преобразует число байт в строку вида: 1.5 GB, 250 MB, 10 KB.
# @param 1 bytes Размер в байтах.
# @return Строка с форматированным размером выводится в stdout.
format_size() {
    local bytes="${1:-0}"
    local gb=$(( bytes / 1024 / 1024 / 1024 ))
    local mb=$(( bytes / 1024 / 1024 ))
    local kb=$(( bytes / 1024 ))

    if [[ "${gb}" -ge 1 ]]; then
        echo "${gb} ГБ"
    elif [[ "${mb}" -ge 1 ]]; then
        echo "${mb} МБ"
    elif [[ "${kb}" -ge 1 ]]; then
        echo "${kb} КБ"
    else
        echo "${bytes} Б"
    fi
}

# @brief Проверка, запущен ли скрипт с правами root.
# @return 0 — текущий пользователь root (EUID=0).
# @return 1 — нет прав root.
is_root() {
    if [[ "${EUID}" -eq 0 ]]; then
        return 0
    fi
    return 1
}

# @brief Генерация случайной строки заданной длины.
# @description Используется для генерации уникальных идентификаторов.
# @param 1 length Длина строки (по умолчанию: 16).
# @return Строка из случайных hex-символов выводится в stdout.
random_string() {
    local length="${1:-16}"
    head -c "$(( length / 2 + 1 ))" /dev/urandom | xxd -p | head -c "${length}"
}
