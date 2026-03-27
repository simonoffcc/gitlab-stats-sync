#!/bin/bash
set -e

# Переходим в директорию, где лежит скрипт
cd "$(dirname "$0")"

# Функция для красивого логирования с датой и временем
log() {
    echo "[$(date +'%Y-%m-%d %H:%M:%S')] $1"
}

# Проверяем наличие .env
if [ ! -f .env ]; then
    log "Ошибка: файл .env не найден. Скопируйте .env.example в .env и заполните."
    exit 1
fi

# Загружаем переменные
set -a; source .env; set +a

# Локальная настройка Git
git config user.name "$GITHUB_USERNAME"
git config user.email "$GITHUB_EMAIL"

# По умолчанию запрашиваем данные только за последние 7 дней (чтобы не нагружать API каждый час)
# Команда поддерживает и Linux (GNU date), и macOS (BSD date)
DEFAULT_SINCE=$(date -d "7 days ago" +%Y-%m-%d 2>/dev/null || date -v-7d +%Y-%m-%d 2>/dev/null || echo "")
FETCH_AFTER="$DEFAULT_SINCE"

# Обработка аргументов командной строки
while [[ "$#" -gt 0 ]]; do
    case $1 in
        --since) FETCH_AFTER="$2"; shift ;;
        --all) FETCH_AFTER="all" ;;
        *) log "Неизвестный параметр: $1. Используйте --since YYYY-MM-DD или --all"; exit 1 ;;
    esac
    shift
done

# Формируем параметры запроса
URL_PARAMS="action=pushed&per_page=100"
if [ -n "$FETCH_AFTER" ] && [ "$FETCH_AFTER" != "all" ]; then
    URL_PARAMS="${URL_PARAMS}&after=${FETCH_AFTER}"
    log "Запрос данных из $GITLAB_URL начиная с $FETCH_AFTER..."
else
    log "Запрос данных из $GITLAB_URL за всё время (скачиваем до упора)..."
fi

if [ -n "$IGNORE_PROJECT_IDS" ]; then
    log "Игнорируем контрибьюты из проектов с ID: $IGNORE_PROJECT_IDS"
fi

DATES=""
PAGE=1

# Цикл загрузки страниц
while true; do
  curl -s --header "PRIVATE-TOKEN: $GITLAB_TOKEN" \
    "$GITLAB_URL/api/v4/users/$GITLAB_USER_ID/events?${URL_PARAMS}&page=$PAGE" > temp_events.json
  
  # Проверка на ошибку API
  if grep -q "message" temp_events.json; then
      log "Ошибка API GitLab:"
      cat temp_events.json
      rm -f temp_events.json
      exit 1
  fi

  # Прерываем цикл, если вернулся пустой массив
  if [ "$(cat temp_events.json)" == "[]" ] || [ "$(cat temp_events.json)" == "" ]; then
    break
  fi

  # Фильтрация и извлечение дат
  DATES+="$(jq -r --arg ign ",${IGNORE_PROJECT_IDS// /}," '
    .[] | select($ign | contains("," + (.project_id | tostring) + ",") | not) | .created_at
  ' temp_events.json)"$'\n'
  
  PAGE=$((PAGE+1))
  
  # Предохранитель от бесконечного цикла
  if [ "$PAGE" -gt 200 ]; then
      log "Достигнут лимит в 200 страниц, прерываем загрузку..."
      break
  fi
done

rm -f temp_events.json

# Очищаем пустые строки и сортируем по времени
DATES=$(echo "$DATES" | sed '/^$/d' | sort)
EXISTING_DATES=$(git log --format="%aI" || echo "")
NEW_COMMITS=0

for DATE in $DATES; do
  if ! echo "$EXISTING_DATES" | grep -q "$DATE"; then
    GIT_AUTHOR_DATE=$DATE GIT_COMMITTER_DATE=$DATE git commit --allow-empty -m "GitLab contribution: $DATE"
    NEW_COMMITS=$((NEW_COMMITS+1))
  fi
done

if [ "$NEW_COMMITS" -gt 0 ]; then
  log "Создано коммитов: $NEW_COMMITS. Отправка на GitHub..."
  git push origin main -q
else
  log "Новой активности не найдено."
fi