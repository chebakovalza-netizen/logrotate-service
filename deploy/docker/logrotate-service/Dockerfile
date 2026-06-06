# deploy/docker/logrotate-service/Dockerfile
# Образ сервиса ротации логов.
# Использует Alpine Linux для минимального размера образа.
# Запускает supercronic от непривилегированного пользователя appuser.

# ==============================================================================
# ЭТАП 1: ЗАГРУЗКА SUPERCRONIC (отдельный этап для кэширования)
# ==============================================================================
FROM alpine:3.20 AS supercronic-downloader

# Установка curl для загрузки supercronic
RUN apk add --no-cache curl

# Загрузка supercronic — замена cron с корректной обработкой сигналов в контейнерах
ARG SUPERCRONIC_VERSION=0.2.33
ARG SUPERCRONIC_VERSION=0.2.33
RUN curl -fsSL "https://github.com/aptible/supercronic/releases/download/v${SUPERCRONIC_VERSION}/supercronic-linux-amd64" -o /usr/local/bin/supercronic && chmod +x /usr/local/bin/supercronic

# ==============================================================================
# ЭТАП 2: ФИНАЛЬНЫЙ RUNTIME-ОБРАЗ
# ==============================================================================
FROM alpine:3.20

# Метаданные образа
LABEL maintainer="student@university.example.com" \
      description="Сервис ротации, сжатия и архивации логов" \
      version="1.2.0"

# ==============================================================================
# УСТАНОВКА СИСТЕМНЫХ ЗАВИСИМОСТЕЙ
# ==============================================================================
# Установка всех необходимых пакетов в одном слое с очисткой кэша
RUN apk add --no-cache \
    bash \
    logrotate \
    gzip \
    zstd \
    gnupg \
    findutils \
    coreutils \
    util-linux && \
    rm -rf /var/cache/apk/*

# ==============================================================================
# КОПИРОВАНИЕ SUPERCRONIC ИЗ ЭТАПА ЗАГРУЗКИ
# ==============================================================================
COPY --from=supercronic-downloader /usr/local/bin/supercronic /usr/local/bin/supercronic

# ==============================================================================
# СОЗДАНИЕ НЕПРИВИЛЕГИРОВАННОГО ПОЛЬЗОВАТЕЛЯ
# ==============================================================================
# Запрет работы от root: создаём пользователя и группу appuser
RUN addgroup -S appgroup && \
    adduser -S -G appgroup -s /bin/bash -h /app appuser

# ==============================================================================
# ПОДГОТОВКА РАБОЧЕЙ ДИРЕКТОРИИ
# ==============================================================================
WORKDIR /app

# Создание директорий для логов и архивов с правильными правами
RUN mkdir -p /var/log/app /var/log/archive /tmp/logrotate-run && \
    chown -R appuser:appgroup /var/log/app /var/log/archive /tmp/logrotate-run /app

# ==============================================================================
# КОПИРОВАНИЕ ФАЙЛОВ ПРИЛОЖЕНИЯ
# ==============================================================================
# Копирование главного скрипта ротации
COPY --chown=appuser:appgroup deploy/scripts/logrotate.sh /app/logrotate.sh
COPY --chown=appuser:appgroup deploy/scripts/lib/common.sh /app/lib/common.sh

# Копирование скриптов жизненного цикла контейнера
COPY --chown=appuser:appgroup \
    deploy/docker/logrotate-service/scripts/entrypoint.sh /app/entrypoint.sh
COPY --chown=appuser:appgroup \
    deploy/docker/logrotate-service/scripts/healthcheck.sh /app/healthcheck.sh

# Копирование расписания supercronic
COPY --chown=appuser:appgroup \
    deploy/docker/logrotate-service/crontab.txt /app/crontab.txt

# Установка исполняемых прав
RUN chmod +x /app/logrotate.sh \
             /app/entrypoint.sh \
             /app/healthcheck.sh

# ==============================================================================
#ПЕРЕКЛЮЧЕНИЕ НА НЕПРИВИЛЕГИРОВАННОГО ПОЛЬЗОВАТЕЛЯ
# ==============================================================================
USER appuser

# ==============================================================================
# ПРОВЕРКА РАБОТОСПОСОБНОСТИ КОНТЕЙНЕРА
# ==============================================================================
HEALTHCHECK --interval=60s --timeout=10s --start-period=30s --retries=3 \
    CMD ["/app/healthcheck.sh"]

# ==============================================================================
# ТОЧКА ВХОДА
# ==============================================================================
ENTRYPOINT ["/app/entrypoint.sh"]
CMD ["supercronic", "/app/crontab.txt"]
