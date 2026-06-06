#!/bin/bash
# @file bootstrap.sh
# @brief Скрипт первичной подготовки чистой ОС Linux перед развёртыванием подсистемы логирования.
# @author Студенты Малеваный В.М. и Чебакова Е.С (malevanyi@sfedu.ru; echebakova@sfedu.ru)
# @date 2025-06-06
# @version 1.0.0
#
# @details
# Данный сценарий автоматизирует выполнение следующих этапов:
# 1. Валидация прав суперпользователя и версии дистрибутива (Ubuntu 22.04/24.04 LTS).
# 2. Обновление системных пакетов и подключение официального репозитория Docker.
# 3. Установка Docker CE и Docker Compose Plugin.
# 4. Настройка UFW: политика «запрещено всё кроме явно разрешённого».
# 5. Применение параметров hardening ядра из config/sysctl.d/99-hardening.conf.
# 6. Копирование .env.example → .env с интерактивным подтверждением.
# 7. Настройка daemon.json для ограничения размера логов контейнеров.
# 8. Вывод инструкции по дальнейшему запуску.
#
# Использование:
#   sudo bash bootstrap.sh
#
# @license GNU GPLv3 <https://www.gnu.org/licenses/gpl-3.0.html&gt;
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License.

set -euo pipefail

# Подключение общей библиотеки функций
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck source=deploy/scripts/lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"

# ==============================================================================
# КОНСТАНТЫ
# ==============================================================================

# Минимально поддерживаемая версия Ubuntu
REQUIRED_OS="ubuntu"
REQUIRED_VERSION_MIN="22.04"

# Версия Docker Compose Plugin (фиксированная для воспроизводимости)
DOCKER_COMPOSE_VERSION="v2.29.2"

# ==============================================================================
# ФУНКЦИИ
# ==============================================================================

# @brief Проверка прав суперпользователя.
# @description Завершает выполнение если скрипт запущен не от root.
# @return 0 — права root подтверждены.
# @return 1 — скрипт запущен без прав root.
check_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        log_error "Скрипт должен быть запущен с правами суперпользователя: sudo bash ${BASH_SOURCE[0]}"
        return 1
    fi
    log_info "Права суперпользователя: OK"
    return 0
}

# @brief Проверка версии и дистрибутива ОС.
# @description Читает /etc/os-release и сравнивает с требуемыми значениями.
# @return 0 — ОС совместима.
# @return 1 — несовместимая ОС или версия.
check_os() {
    log_info "Проверка операционной системы..."

    if [[ ! -f /etc/os-release ]]; then
        log_error "Файл /etc/os-release не найден. Невозможно определить ОС."
        return 1
    fi

    # shellcheck source=/dev/null
    source /etc/os-release

    local os_id="${ID:-unknown}"
    local os_version="${VERSION_ID:-0.0}"

    log_info "Обнаружена ОС: ${PRETTY_NAME:-${os_id} ${os_version}}"

    if [[ "${os_id}" != "${REQUIRED_OS}" ]]; then
        log_error "Требуется Ubuntu LTS. Обнаружена: ${os_id}"
        return 1
    fi

    # Сравнение версий через sort -V
    local min_version="${REQUIRED_VERSION_MIN}"
    if [[ "$(printf '%s\n' "${min_version}" "${os_version}" | sort -V | head -n1)" != "${min_version}" ]]; then
        log_error "Требуется Ubuntu >= ${min_version}. Текущая версия: ${os_version}"
        return 1
    fi

    log_info "ОС совместима: ${PRETTY_NAME}"
    return 0
}

# @brief Обновление системных пакетов.
# @description Запускает apt-get update и upgrade для получения актуальных пакетов.
# @return 0 — обновление выполнено.
# @return 1 — ошибка обновления.
update_system() {
    log_info "Обновление системных пакетов..."
    apt-get update -y || {
        log_error "Не удалось обновить индекс пакетов."
        return 1
    }
    apt-get upgrade -y || {
        log_error "Не удалось обновить пакеты."
        return 1
}
    log_info "Системные пакеты обновлены."
    return 0
}

# @brief Установка Docker CE и Docker Compose Plugin.
# @description Добавляет официальный репозиторий Docker и устанавливает пакеты.
# @return 0 — Docker установлен успешно.
# @return 1 — ошибка установки.
install_docker() {
    if command -v docker &>/dev/null; then
        log_info "Docker уже установлен: $(docker --version)"
        return 0
    fi

    log_info "Установка Docker CE..."

    # Установка зависимостей
    apt-get install -y \
        ca-certificates \
        curl \
        gnupg \
        lsb-release || {
        log_error "Не удалось установить зависимости Docker."
        return 1
    }

    # Добавление GPG-ключа Docker
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
        -o /etc/apt/keyrings/docker.asc || {
        log_error "Не удалось загрузить GPG-ключ Docker."
        return 1
    }
    chmod a+r /etc/apt/keyrings/docker.asc

    # Добавление репозитория Docker
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
https://download.docker.com/linux/ubuntu \
$(. /etc/os-release && echo "${VERSION_CODENAME}") stable" \
        | tee /etc/apt/sources.list.d/docker.list > /dev/null

    apt-get update -y
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin || {
        log_error "Не удалось установить Docker CE."
        return 1
    }

    # Добавление текущего пользователя в группу docker
    if [[ -n "${SUDO_USER:-}" ]]; then
        usermod -aG docker "${SUDO_USER}"
        log_info "Пользователь ${SUDO_USER} добавлен в группу docker."
    fi

    systemctl enable --now docker
    log_info "Docker установлен: $(docker --version)"
    log_info "Docker Compose: $(docker compose version)"
    return 0
}

# @brief Настройка daemon.json для ограничения размера логов контейнеров.
# @description Создаёт /etc/docker/daemon.json с параметрами log-driver и log-opts.
# @return 0 — daemon.json настроен и Docker перезапущен.
configure_docker_daemon() {
    log_info "Настройка /etc/docker/daemon.json..."

    local docker_log_max_size="${DOCKER_LOG_MAX_SIZE:-10m}"
    local docker_log_max_file="${DOCKER_LOG_MAX_FILE:-3}"

    cat > /etc/docker/daemon.json <<EOF
{
    "log-driver": "json-file",
    "log-opts": {
        "max-size": "${docker_log_max_size}",
        "max-file": "${docker_log_max_file}"
    },
    "storage-driver": "overlay2"
}
EOF

    systemctl reload docker || systemctl restart docker
    log_info "daemon.json настроен: max-size=${docker_log_max_size}, max-file=${docker_log_max_file}"
    return 0
}

# @brief Настройка UFW — межсетевой экран по принципу «запрещено всё, кроме явно разрешённого».
# @description Включает UFW, запрещает все входящие соединения,
#              разрешает SSH (порт 22) и исходящие соединения.
# @return 0 — UFW настроен и активирован.
# @return 1 — ошибка настройки UFW.
configure_ufw() {
    log_info "Настройка межсетевого экрана UFW..."

    if ! command -v ufw &>/dev/null; then
        apt-get install -y ufw || {
            log_error "Не удалось установить UFW."
            return 1
        }
    fi

    # Сброс правил до значений по умолчанию
    ufw --force reset

    # Политика по умолчанию: запрещать все входящие, разрешать исходящие
    ufw default deny incoming
    ufw default allow outgoing

    # Разрешить SSH для управления сервером
    ufw allow 22/tcp comment 'SSH управление'

    # Разрешить Grafana (только с localhost — проброс через SSH-туннель)
    ufw allow from 127.0.0.1 to any port 3000 comment 'Grafana (только localhost)'

    # Разрешить Prometheus (только с localhost)
    ufw allow from 127.0.0.1 to any port 9090 comment 'Prometheus (только localhost)'

    # Активация UFW без интерактивного подтверждения
    ufw --force enable
    ufw status verbose

    log_info "UFW активирован. Политика: deny all incoming, allow SSH."
    return 0
}

# @brief Применение параметров hardening ядра.
# @description Копирует 99-hardening.conf в /etc/sysctl.d/ и применяет параметры.
# @return 0 — параметры применены успешно.
# @return 1 — файл не найден или ошибка применения.
apply_kernel_hardening() {
    local hardening_conf="${PROJECT_ROOT}/config/sysctl.d/99-hardening.conf"

    if [[ ! -f "${hardening_conf}" ]]; then
        log_warn "Файл hardening не найден: ${hardening_conf}. Пропускаем."
        return 0
    fi

    log_info "Применение параметров hardening ядра..."
    cp "${hardening_conf}" /etc/sysctl.d/99-hardening.conf
    sysctl --system || {
        log_error "Ошибка применения sysctl параметров."
        return 1
    }
    log_info "Параметры ядра применены."
    return 0
}

# @brief Копирование .env.example → .env с интерактивным подтверждением.
# @description Если .env уже существует, предлагает перезаписать.
#              Выводит предупреждение о необходимости заполнить чувствительные данные.
# @return 0 — .env создан или пропущен.
setup_env_file() {
    local env_example="${PROJECT_ROOT}/.env.example"
    local env_file="${PROJECT_ROOT}/.env"

    if [[ ! -f "${env_example}" ]]; then
        log_error "Файл .env.example не найден: ${env_example}"
        return 1
    fi

    if [[ -f "${env_file}" ]]; then
        log_warn "Файл .env уже существует: ${env_file}"
        read -r -p "Перезаписать .env из .env.example? [y/N]: " answer
        if [[ "${answer}" != "y" && "${answer}" != "Y" ]]; then
            log_info ".env не перезаписан. Используется существующий файл."
            return 0
        fi
    fi

    cp "${env_example}" "${env_file}"
    log_info ".env создан из .env.example."
    log_warn "ВНИМАНИЕ: Откройте .env и заполните значения GRAFANA_ADMIN_PASSWORD и GPG_RECIPIENT."
    return 0
}

# @brief Вывод финальной инструкции по запуску.
# @description Показывает команды для запуска системы после успешной подготовки.
print_instructions() {
    cat <<EOF

========================================================================
  ПОДГОТОВКА ЗАВЕРШЕНА УСПЕШНО
========================================================================

  Для запуска подсистемы управления логами:

  1. Перейдите в директорию deploy:
     cd ${PROJECT_ROOT}/deploy

  2. Заполните .env файл (если не сделали):
     nano ${PROJECT_ROOT}/.env

  3. Запустите систему:
     docker compose up -d --build

  4. Проверьте статус контейнеров:
     docker compose ps

  5. Просмотр логов сервиса ротации:
     docker compose logs -f logrotate

  6. Доступ к Grafana:
     http://localhost:3000 (admin / пароль из .env)

  7. Запуск тестов:
     bash ${PROJECT_ROOT}/deploy/scripts/tests/integration_test.sh

========================================================================

EOF
}

# ==============================================================================
# ОСНОВНАЯ ТОЧКА ВХОДА
# ==============================================================================

# @brief Главная функция-оркестратор bootstrap-скрипта.
# @description Последовательно вызывает все этапы подготовки ОС.
# @return 0 — все этапы выполнены успешно.
# @return 1 — один из этапов завершился с ошибкой.
main() {
    log_info "=== Запуск bootstrap подсистемы управления логами ==="

    check_root          || exit 1
    check_os            || exit 1
    update_system       || exit 1
    install_docker      || exit 1
    configure_docker_daemon || exit 1
    configure_ufw       || exit 1
    apply_kernel_hardening || true  # Некритично
    setup_env_file      || exit 1
    print_instructions

    log_info "Bootstrap завершён успешно."
    exit 0
}

main "$@"
