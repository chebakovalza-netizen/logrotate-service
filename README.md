# Подсистема управления логами с ротацией, сжатием и архивацией

> **Курсовой проект** по дисциплине «Администрирование ОС Linux»  
> Тема №44 | Стек: Logrotate, Bash, Gzip/Zstd, Rsyslog, Docker Compose

[![PR Validation](https://github.com/chebakovalza-netizen/logrotate-service/actions/workflows/pr-validation.yml/badge.svg)](https://github.com/chebakovalza-netizen/logrotate-service/actions/workflows/pr-validation.yml)
[![Deploy Docs](https://github.com/chebakovalza-netizen/logrotate-service/actions/workflows/deploy-docs.yml/badge.svg)](https://github.com/chebakovalza-netizen/logrotate-service/actions/workflows/deploy-docs.yml)

---

## 📋 Описание проекта

Автономная контейнеризированная служба управления лог-файлами, гарантирующая стабильную работу дисковой подсистемы Linux-сервера в условиях высокой нагрузки. Реализует:

- **Ротацию по размеру** (порог: `LOG_MAX_SIZE_MB`, по умолчанию 50 МБ)
- **Ротацию по времени** (ежедневно/еженедельно через supercronic)
- **Сжатие** архивов алгоритмами zstd или gzip с датой в имени файла
- **Бесшовную ротацию** методами `copytruncate` или `SIGHUP`
- **Автоматическое удаление** архивов старше `RETENTION_DAYS` дней
- **Шифрование** архивов через GnuPG (опционально)
- **Мониторинг** через Prometheus + Grafana

---

## 👥 Состав команды и матрица распределения ролей

| Роль | Обязанности | Исполнитель |
|------|-------------|-------------|
| **Инженер по автоматизации инфраструктуры (DevOps/IaC)** | Проектирование архитектуры репозитория, Docker Compose, Dockerfile, bootstrap.sh, sysctl.d | Студент Чебакова Елизавета Сергеевна |
| **Системный администратор / SRE** | Разработка logrotate.sh, конфигурация политик ротации, интеграционные тесты, healthcheck | Студенты Малеваный Владислав Максимович и Чебакова Елизавета Сергеевна |
| **Инженер по мониторингу и безопасности** | Prometheus, Grafana, дашборды, UFW, GPG-шифрование, CI/CD линтеры | Студент Малеваный Владислав Максимович |

---

## 🛠️ Технологический стек

| Компонент | Технология | Версия |
|-----------|-----------|--------|
| Контейнеризация | Docker CE | 27.x |
| Оркестрация | Docker Compose | v2.29.x |
| Базовый образ | Alpine Linux | 3.20 |
| Ротация логов | Logrotate + Bash | 3.21 |
| Сжатие | Zstd / Gzip | 1.5.6 / 1.13 |
| Планировщик | Supercronic | 0.2.33 |
| Мониторинг | Prometheus + Grafana | 2.54 / 11.2 |
| Тестирование | BATS | 1.10+ |
| CI/CD | GitHub Actions | — |

---

## 🚀 Быстрый старт

### Требования
- Ubuntu 22.04 LTS или 24.04 LTS
- Docker CE >= 24.0
- Docker Compose Plugin >= v2.20

### 1. Клонирование репозитория
```bash
git clone https://github.com/chebakovalza-netizen/logrotate-service.git
cd logrotate-service
```

### 2. Подготовка ОС (первый запуск)
```bash
sudo bash deploy/scripts/bootstrap.sh
```

Скрипт автоматически установит Docker, настроит UFW и создаст `.env`.

### 3. Настройка переменных окружения
```bash
cp .env.example .env
nano .env  # Заполните GRAFANA_ADMIN_PASSWORD и другие параметры
```

### 4. Запуск системы
```bash
cd deploy
docker compose up -d --build
```

### 5. Проверка статуса
```bash
docker compose ps
docker compose logs -f logrotate
```

### 6. Доступ к интерфейсам
- **Grafana:** http://localhost:3000 (логин: admin / пароль из `.env`)
- **Prometheus:** http://localhost:9090

---

## 🧪 Тестирование

### Юнит-тесты (BATS)
```bash
bats deploy/scripts/tests/test_logrotate.bats
```

### Интеграционные тесты
```bash
bash deploy/scripts/tests/integration_test.sh
```

### Ручная проверка ротации
```bash
# Принудительный запуск с нулевым порогом (ротировать все файлы)
docker exec logrotate-service bash -c "LOG_MAX_SIZE_MB=0 /app/logrotate.sh"

# Просмотр созданных архивов
docker exec logrotate-service find /var/log/archive -type f
```

### Режим симуляции (dry-run)
```bash
docker exec logrotate-service bash -c "DRY_RUN=true /app/logrotate.sh"
```

---

## 🛑 Остановка системы

```bash
cd deploy
docker compose down          # Остановить, сохранить volumes
docker compose down -v       # Остановить и удалить все volumes
(ОСТОРОЖНО!)
```

---

## 📁 Структура репозитория
log-management/
├── .github/                    # GitHub Actions и шаблоны
│   ├── workflows/              # CI/CD конвейеры
│   └── linters/                # Конфигурации линтеров
├── config/sysctl.d/            # Параметры ядра Linux
├── deploy/
│   ├── docker/                 # Dockerfile для каждого сервиса
│   ├── scripts/                # Bash-скрипты автоматизации
│   │   ├── lib/common.sh       # Общие утилитарные функции
│   │   └── tests/              # BATS-тесты и интеграционные тесты
│   └── docker-compose.yml      # Оркестрация сервисов
├── docs/                       # Техническая документация (MkDocs)
├── thesis/                     # Академические материалы (ГОСТ)
├── .env.example                # Шаблон переменных окружения
└── README.md                   # Этот файл 
---

## 📚 Документация

Полная техническая документация доступна на GitHub Pages:  
**https://chebakovalza-netizen.github.io/logrotate-service**

- [Архитектура системы](docs/architecture.md)
- [Инструкция по развёртыванию](docs/deployment.md)

---

## 📄 Лицензирование

Данный проект содержит артефакты под **двумя лицензиями**:

| Тип артефакта | Лицензия |
|---------------|----------|
| Исходный код (скрипты, Dockerfile, конфигурации инфраструктуры) | **GNU GPLv3** |
| Документация (README, docs/, thesis/) | **CC BY-SA 4.0** |

Полный текст лицензии GPLv3: [`LICENSE.txt`](LICENSE.txt)  
Лицензия CC BY-SA 4.0: https://creativecommons.org/licenses/by-sa/4.0/
