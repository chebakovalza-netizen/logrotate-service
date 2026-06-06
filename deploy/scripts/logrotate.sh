#!/bin/bash
# @file logrotate.sh
# @brief Главный скрипт ротации, сжатия и архивации лог-файлов.
# @author Студенты Малеваный В.М. и Чебакова Е.С. (malevanyi@sfedu.ru; echebakova@sfedu.ru)
# @date 2025-06-06
# @version 1.2.0
#
# @details
# Данный сценарий автоматизирует выполнение следующих этапов:
# 1. Проверка прав доступа и наличия необходимых утилит.
# 2. Сканирование директории логов на предмет файлов, превысивших пороговый размер.
# 3. Бесшовная ротация: copytruncate или отправка SIGHUP процессу-владельцу.
# 4. Сжатие архивных логов алгоритмом zstd или gzip с датой в имени файла.
# 5. Опциональное шифрование архивов через GnuPG.
# 6. Удаление архивов старше RETENTION_DAYS дней.
# 7. Логирование всех действий через системный logger.
#
# Переменные окружения (из .env / docker-compose.yml):
#   LOG_PATH               — директория с лог-файлами
#   LOG_ARCHIVE_PATH       — директория для архивов
#   LOG_MAX_SIZE_MB        — максимальный размер файла в МБ
#   LOG_ROTATE_COUNT       — количество хранимых ротаций (для logrotate)
#   COMPRESSION_ALGORITHM  — алгоритм сжатия: zstd или gzip
#   ZSTD_COMPRESSION_LEVEL — уровень сжатия zstd (1-19)
#   GZIP_COMPRESSION_LEVEL — уровень сжатия gzip (1-9)
#   RETENTION_DAYS         — глубина хранения архивов в днях
#   ROTATE_METHOD          — метод ротации: copytruncate или sighup
#   SIGHUP_PROCESS         — имя процесса для отправки SIGHUP
#   ENCRYPT_ARCHIVES       — шифровать архивы: true/false
#   GPG_RECIPIENT          — получатель для шифрования GnuPG
#
# @license GNU GPLv3 <https://www.gnu.org/licenses/gpl-3.0.html&gt;
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License.

set -euo pipefail

# ==============================================================================
# ПОДКЛЮЧЕНИЕ ОБЩЕЙ БИБЛИОТЕКИ
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=deploy/scripts/lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

# ==============================================================================
# ЗНАЧЕНИЯ ПЕРЕМЕННЫХ ПО УМОЛЧАНИЮ
# ==============================================================================

LOG_PATH="${LOG_PATH:-/var/log/app}"
LOG_ARCHIVE_PATH="${LOG_ARCHIVE_PATH:-/var/log/archive}"
LOG_MAX_SIZE_MB="${LOG_MAX_SIZE_MB:-50}"
COMPRESSION_ALGORITHM="${COMPRESSION_ALGORITHM:-zstd}"
ZSTD_COMPRESSION_LEVEL="${ZSTD_COMPRESSION_LEVEL:-3}"
GZIP_COMPRESSION_LEVEL="${GZIP_COMPRESSION_LEVEL:-6}"
RETENTION_DAYS="${RETENTION_DAYS:-30}"
ROTATE_METHOD="${ROTATE_METHOD:-copytruncate}"
SIGHUP_PROCESS="${SIGHUP_PROCESS:-rsyslogd}"
ENCRYPT_ARCHIVES="${ENCRYPT_ARCHIVES:-false}"
GPG_RECIPIENT="${GPG_RECIPIENT:-}"
DRY_RUN="${DRY_RUN:-false}"

# ==============================================================================
# ФЛАГИ РЕЖИМА РАБОТЫ
# ==============================================================================

# Обработка аргументов командной строки
for arg in "$@"; do
    case "${arg}" in
        --dry-run)
            DRY_RUN=true
            log_info "Режим --dry-run активирован. Реальные изменения выполнены не будут."
            ;;
        --help|-h)
            cat <<EOF
Использование: $(basename "$0") [ОПЦИИ]

Опции:
  --dry-run    Режим симуляции: показывает действия без их выполнения.
  --help, -h   Показать эту справку.

Переменные окружения:
  LOG_PATH               Директория с лог-файлами (по умолчанию: /var/log/app)
  LOG_ARCHIVE_PATH       Директория архивов (по умолчанию: /var/log/archive)
  LOG_MAX_SIZE_MB        Порог ротации в МБ (по умолчанию: 50)
  COMPRESSION_ALGORITHM  Алгоритм сжатия: zstd|gzip (по умолчанию: zstd)
  RETENTION_DAYS         Глубина хранения в днях (по умолчанию: 30)
  ROTATE_METHOD          Метод ротации: copytruncate|sighup (по умолчанию: copytruncate)
  ENCRYPT_ARCHIVES       Шифровать архивы: true|false (по умолчанию: false)
EOF
            exit 0
            ;;
        *)
            log_warn "Неизвестный аргумент: ${arg}"
            ;;
    esac
done

# ==============================================================================
# ГЛОБАЛЬНЫЕ ПЕРЕМЕННЫЕ
# ==============================================================================

# Метка времени для имён архивных файлов
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"

# Счётчики для итогового отчёта
ROTATED_COUNT=0
DELETED_COUNT=0
ERRORS_COUNT=0

# ==============================================================================
# ФУНКЦИИ
# ==============================================================================

# @brief Проверка наличия всех необходимых внешних утилит.
# @description Проверяет, установлены ли find, du, pkill и утилита сжатия.
#              При отсутствии критической утилиты завершает работу с кодом 2.
# @return 0 — все утилиты доступны.
# @return 2 — одна или несколько критических утилит отсутствуют.
check_dependencies() {
    log_info "Проверка зависимостей..."
    local missing=0

    for cmd in find du cp mv rm; do
        if ! command -v "${cmd}" &>/dev/null; then
            log_error "Обязательная утилита не найдена: ${cmd}"
            missing=$((missing + 1))
        fi
    done

    if [[ "${COMPRESSION_ALGORITHM}" == "zstd" ]]; then
        if ! command -v zstd &>/dev/null; then
            log_error "Утилита zstd не установлена. Установите пакет zstd."
            missing=$((missing + 1))
        fi
    elif [[ "${COMPRESSION_ALGORITHM}" == "gzip" ]]; then
        if ! command -v gzip &>/dev/null; then
            log_error "Утилита gzip не установлена."
            missing=$((missing + 1))
        fi
    else
        log_error "Неизвестный алгоритм сжатия: ${COMPRESSION_ALGORITHM}. Допустимые: zstd, gzip."
        missing=$((missing + 1))
    fi

    if [[ "${ENCRYPT_ARCHIVES}" == "true" ]]; then
        if ! command -v gpg &>/dev/null; then
            log_error "Шифрование включено, но утилита gpg не найдена."
            missing=$((missing + 1))
        fi
        if [[ -z "${GPG_RECIPIENT}" ]]; then
            log_error "Шифрование включено, но GPG_RECIPIENT не задан."
            missing=$((missing + 1))
        fi
    fi

    if [[ "${missing}" -gt 0 ]]; then
        log_error "Обнаружено ${missing} отсутствующих зависимостей. Выход."
        return 2
    fi

    log_info "Все зависимости присутствуют."
    return 0
}

# @brief Проверка и создание необходимых директорий.
# @description Проверяет существование LOG_PATH и LOG_ARCHIVE_PATH.
#              Создаёт LOG_ARCHIVE_PATH если он отсутствует.
# @return 0 — директории доступны.
# @return 1 — LOG_PATH не существует или недоступен для чтения.
check_directories() {
    log_info "Проверка директорий..."

    if [[ ! -d "${LOG_PATH}" ]]; then
        log_error "Директория логов не существует: ${LOG_PATH}"
        return 1
    fi

    if [[ ! -r "${LOG_PATH}" ]]; then
        log_error "Директория логов недоступна для чтения: ${LOG_PATH}"
        return 1
    fi

    if [[ ! -d "${LOG_ARCHIVE_PATH}" ]]; then
        log_info "Директория архивов не существует, создаём: ${LOG_ARCHIVE_PATH}"
        if [[ "${DRY_RUN}" == "false" ]]; then
            mkdir -p "${LOG_ARCHIVE_PATH}" || {
                log_error "Не удалось создать директорию архивов: ${LOG_ARCHIVE_PATH}"
                return 1
            }
        fi
    fi

    check_disk_space "${LOG_ARCHIVE_PATH}" 100 || {
        log_error "Недостаточно дискового пространства для архивов."
        return 1
    }

    log_info "Директории проверены. LOG_PATH=${LOG_PATH}, LOG_ARCHIVE_PATH=${LOG_ARCHIVE_PATH}"
    return 0
}

# @brief Получение размера файла в мегабайтах.
# @param 1 file_path Полный путь к файлу.
# @return Размер файла в МБ (целое число), выводится в stdout.
get_file_size_mb() {
    local file_path="${1}"
    du -m "${file_path}" | cut -f1
}

# @brief Сжатие файла выбранным алгоритмом.
# @description Сжимает файл алгоритмом COMPRESSION_ALGORITHM.
#              Имя архива содержит оригинальное имя файла и временную метку.
# @param 1 source_file Полный путь к исходному файлу.
# @param 2 archive_name Имя файла архива без расширения.
# @return 0 — сжатие выполнено успешно.
# @return 1 — ошибка при сжатии.
compress_file() {
    local source_file="${1}"
    local archive_name="${2}"
    local output_path

    if [[ "${COMPRESSION_ALGORITHM}" == "zstd" ]]; then
        output_path="${LOG_ARCHIVE_PATH}/${archive_name}.zst"
        log_info "Сжатие zstd (уровень ${ZSTD_COMPRESSION_LEVEL}): ${source_file} -> ${output_path}"
        if [[ "${DRY_RUN}" == "false" ]]; then
            zstd -"${ZSTD_COMPRESSION_LEVEL}" --rm -o "${output_path}" "${source_file}" || {
                log_error "Ошибка сжатия zstd: ${source_file}"
                return 1
            }
        fi
    elif [[ "${COMPRESSION_ALGORITHM}" == "gzip" ]]; then
        output_path="${LOG_ARCHIVE_PATH}/${archive_name}.gz"
        log_info "Сжатие gzip (уровень ${GZIP_COMPRESSION_LEVEL}): ${source_file} -> ${output_path}"
        if [[ "${DRY_RUN}" == "false" ]]; then
            gzip -"${GZIP_COMPRESSION_LEVEL}" -c "${source_file}" > "${output_path}" || {
                log_error "Ошибка сжатия gzip: ${source_file}"
                return 1
            }
        fi
    fi

    echo "${output_path}"
    return 0
}

# @brief Шифрование архивного файла через GnuPG.
# @description Шифрует файл для получателя GPG_RECIPIENT.
#              Исходный незашифрованный файл удаляется после успешного шифрования.
# @param 1 archive_file Путь к файлу архива для шифрования.
# @return 0 — шифрование выполнено успешно.
# @return 1 — ошибка шифрования.
encrypt_archive() {
    local archive_file="${1}"
    local encrypted_file="${archive_file}.gpg"

    log_info "Шифрование архива для получателя ${GPG_RECIPIENT}: ${archive_file}"
    if [[ "${DRY_RUN}" == "false" ]]; then
        gpg --batch --yes --trust-model always \
            --recipient "${GPG_RECIPIENT}" \
            --output "${encrypted_file}" \
            --encrypt "${archive_file}" || {
            log_error "Ошибка шифрования: ${archive_file}"
            return 1
        }
        rm -f "${archive_file}"
        log_info "Незашифрованный архив удалён. Зашифрованный файл: ${encrypted_file}"
    fi
    return 0
}

# @brief Бесшовная ротация файла методом copytruncate.
# @description Копирует текущий лог-файл в архивную директорию,
#              затем обнуляет оригинальный файл без его удаления.
#              Процесс, пишущий в файл, продолжает работу без прерывания.
# @param 1 log_file Полный путь к лог-файлу для ротации.
# @return 0 — ротация выполнена успешно.
# @return 1 — ошибка при копировании или обнулении файла.
rotate_copytruncate() {
    local log_file="${1}"
    local base_name
    base_name="$(basename "${log_file}" .log)"
    local copy_path="/tmp/${base_name}_${TIMESTAMP}.log"

    log_info "Copytruncate: копирование ${log_file} -> ${copy_path}"
    if [[ "${DRY_RUN}" == "false" ]]; then
        cp "${log_file}" "${copy_path}" || {
            log_error "Не удалось скопировать файл: ${log_file}"
            return 1
        }
        # Обнуление оригинального файла (атомарная операция)
        truncate -s 0 "${log_file}" || {
            log_error "Не удалось обнулить файл: ${log_file}"
            rm -f "${copy_path}"
            return 1
        }
    fi

    # Сжатие скопированного файла
    local archive_name="${base_name}_${TIMESTAMP}"
    local compressed_file
    compressed_file="$(compress_file "${copy_path}" "${archive_name}")"

    if [[ "${ENCRYPT_ARCHIVES}" == "true" ]]; then
        encrypt_archive "${compressed_file}"
    fi

    return 0
}

# @brief Бесшовная ротация файла методом SIGHUP.
# @description Переименовывает лог-файл, затем отправляет сигнал SIGHUP
#              процессу-владельцу, чтобы он переоткрыл файл логирования.
# @param 1 log_file Полный путь к лог-файлу для ротации.
# @return 0 — ротация выполнена успешно.
# @return 1 — ошибка при переименовании или отправке SIGHUP.
rotate_sighup() {
    local log_file="${1}"
    local base_name
    base_name="$(basename "${log_file}" .log)"
    local rotated_path="${LOG_ARCHIVE_PATH}/${base_name}_${TIMESTAMP}.log"

    log_info "SIGHUP-ротация: переименование ${log_file} -> ${rotated_path}"
    if [[ "${DRY_RUN}" == "false" ]]; then
        mv "${log_file}" "${rotated_path}" || {
            log_error "Не удалось переименовать файл: ${log_file}"
            return 1
        }
        # Отправка SIGHUP процессу для переоткрытия файла
        if pkill -HUP "${SIGHUP_PROCESS}" 2>/dev/null; then
            log_info "SIGHUP отправлен процессу: ${SIGHUP_PROCESS}"
        else
            log_warn "Процесс не найден или SIGHUP не отправлен: ${SIGHUP_PROCESS}"
        fi
    fi

    # Сжатие переименованного файла
    local archive_name="${base_name}_${TIMESTAMP}"
    local compressed_file
    compressed_file="$(compress_file "${rotated_path}" "${archive_name}")"

    # Удаляем незапакованный rotated файл если сжатие прошло успешно
    if [[ "${DRY_RUN}" == "false" ]]; then
        rm -f "${rotated_path}" 2>/dev/null || true
    fi

    if [[ "${ENCRYPT_ARCHIVES}" == "true" ]]; then
        encrypt_archive "${compressed_file}"
    fi

    return 0
}

# @brief Обработка одного лог-файла: проверка размера и запуск ротации.
# @description Проверяет размер файла. Если он превышает LOG_MAX_SIZE_MB,
#              запускает ротацию выбранным методом (ROTATE_METHOD).
# @param 1 log_file Полный путь к лог-файлу.
# @return 0 — файл обработан (ротирован или пропущен по размеру).
# @return 1 — ошибка при ротации.
process_log_file() {
    local log_file="${1}"

    if [[ ! -f "${log_file}" ]]; then
        log_warn "Файл не существует или не является обычным файлом: ${log_file}"
        return 0
    fi

    if [[ ! -r "${log_file}" ]]; then
        log_warn "Нет прав на чтение файла: ${log_file}"
        ERRORS_COUNT=$((ERRORS_COUNT + 1))
        return 0
    fi

    local size_mb
    size_mb="$(get_file_size_mb "${log_file}")"

    log_info "Файл: ${log_file} | Размер: ${size_mb} МБ | Порог: ${LOG_MAX_SIZE_MB} МБ"

    if [[ "${size_mb}" -ge "${LOG_MAX_SIZE_MB}" ]]; then
        log_info "Порог превышен. Запуск ротации для: ${log_file}"

        if [[ "${ROTATE_METHOD}" == "copytruncate" ]]; then
            rotate_copytruncate "${log_file}" || {
                ERRORS_COUNT=$((ERRORS_COUNT + 1))
                return 1
            }
        elif [[ "${ROTATE_METHOD}" == "sighup" ]]; then
            rotate_sighup "${log_file}" || {
                ERRORS_COUNT=$((ERRORS_COUNT + 1))
                return 1
            }
        else
            log_error "Неизвестный метод ротации: ${ROTATE_METHOD}"
            ERRORS_COUNT=$((ERRORS_COUNT + 1))
            return 1
        fi

        ROTATED_COUNT=$((ROTATED_COUNT + 1))
        logger -t "logrotate-service" "Ротация выполнена: ${log_file} (${size_mb} МБ)"
    else
        log_info "Ротация не требуется: ${log_file} (${size_mb} МБ < ${LOG_MAX_SIZE_MB} МБ)"
    fi

    return 0
}

# @brief Сканирование директории логов и обработка всех .log файлов.
# @description Рекурсивно ищет файлы с расширением .log в LOG_PATH
#              и передаёт каждый в функцию process_log_file.
# @return 0 — сканирование завершено (даже если часть файлов вызвала ошибки).
scan_and_rotate() {
    log_info "Сканирование директории: ${LOG_PATH}"

    while IFS= read -r -d '' log_file; do
        process_log_file "${log_file}"
    done < <(find "${LOG_PATH}" -maxdepth 3 -type f -name "*.log" -print0)

    return 0
}

# @brief Удаление архивных логов, превысивших срок хранения.
# @description Находит в LOG_ARCHIVE_PATH файлы архивов (.zst, .gz, .gpg)
#              старше RETENTION_DAYS дней и удаляет их безвозвратно.
# @return 0 — очистка завершена успешно.

cleanup_old_archives() {
log_info "Удаление архивов старше ${RETENTION_DAYS} дней из: ${LOG_ARCHIVE_PATH}"

    if [[ ! -d "${LOG_ARCHIVE_PATH}" ]]; then
        log_warn "Директория архивов не существует: ${LOG_ARCHIVE_PATH}"
        return 0
    fi

    local deleted_files=0
    while IFS= read -r -d '' old_file; do
        log_info "Удаление устаревшего архива: ${old_file}"
        if [[ "${DRY_RUN}" == "false" ]]; then
            rm -f "${old_file}"
            logger -t "logrotate-service" "Удалён устаревший архив: ${old_file}"
        fi
        deleted_files=$((deleted_files + 1))
    done < <(find "${LOG_ARCHIVE_PATH}" -maxdepth 2 \
        \( -name "*.zst" -o -name "*.gz" -o -name "*.gpg" \) \
        -mtime +"${RETENTION_DAYS}" -print0)

    DELETED_COUNT="${deleted_files}"
    log_info "Удалено устаревших архивов: ${deleted_files}"
    return 0
}

# @brief Вывод итогового отчёта о выполненной ротации.
# @description Формирует сводку: количество ротированных файлов,
#              удалённых архивов, ошибок. Записывает в syslog.
# @return 0 всегда.
print_summary() {
    log_info "========================================"
    log_info "ИТОГОВЫЙ ОТЧЁТ РОТАЦИИ ЛОГОВ"
    log_info "Ротировано файлов:    ${ROTATED_COUNT}"
    log_info "Удалено архивов:      ${DELETED_COUNT}"
    log_info "Ошибок:               ${ERRORS_COUNT}"
    log_info "Режим dry-run:        ${DRY_RUN}"
    log_info "Алгоритм сжатия:      ${COMPRESSION_ALGORITHM}"
    log_info "Метод ротации:        ${ROTATE_METHOD}"
    log_info "Шифрование архивов:   ${ENCRYPT_ARCHIVES}"
    log_info "========================================"

    logger -t "logrotate-service" \
        "Завершено: ротировано=${ROTATED_COUNT}, удалено=${DELETED_COUNT}, ошибок=${ERRORS_COUNT}"

    if [[ "${ERRORS_COUNT}" -gt 0 ]]; then
        return 1
    fi
    return 0
}

# ==============================================================================
# ОСНОВНАЯ ТОЧКА ВХОДА
# ==============================================================================

# @brief Основная функция-оркестратор скрипта ротации логов.
# @description Последовательно вызывает все этапы: проверку зависимостей,
#              директорий, сканирование и ротацию, очистку устаревших архивов.
# @return 0 — все этапы выполнены без ошибок.
# @return 1 — один или несколько этапов завершились с ошибкой.
main() {
    log_info "Запуск подсистемы ротации логов. Версия 1.2.0"
    log_info "Временная метка: ${TIMESTAMP}"

    check_dependencies || exit 2
    check_directories  || exit 1
    scan_and_rotate    || true  # Продолжаем даже при частичных ошибках
    cleanup_old_archives || true

    print_summary
    local exit_code=$?
    exit "${exit_code}"
}

main "$@"
