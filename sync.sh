#!/bin/bash
set -euo pipefail

# Переходим в директорию, где лежит скрипт
cd "$(dirname "$0")"

log() {
    echo "[$(date +'%Y-%m-%d %H:%M:%S')] $1"
}

if [ ! -f .env ]; then
    log "Ошибка: файл .env не найден. Скопируйте .env.example в .env и заполните."
    exit 1
fi

set -a
# shellcheck disable=SC1091
source .env
set +a

: "${GITLAB_URL:?GITLAB_URL не задан в .env}"
: "${GITLAB_TOKEN:?GITLAB_TOKEN не задан в .env}"
: "${GITLAB_USER_ID:?GITLAB_USER_ID не задан в .env}"
: "${GITHUB_USERNAME:?GITHUB_USERNAME не задан в .env}"
: "${GITHUB_EMAIL:?GITHUB_EMAIL не задан в .env}"

SYNC_BRANCH="${SYNC_BRANCH:-meta}"
IGNORE_PROJECT_IDS="${IGNORE_PROJECT_IDS:-}"

git config user.name "$GITHUB_USERNAME"
git config user.email "$GITHUB_EMAIL"

# По умолчанию — последние 7 дней (GNU date / BSD date)
DEFAULT_SINCE=$(date -d "7 days ago" +%Y-%m-%d 2>/dev/null || date -v-7d +%Y-%m-%d 2>/dev/null || echo "")
FETCH_AFTER="$DEFAULT_SINCE"

while [[ $# -gt 0 ]]; do
    case $1 in
        --since)
            if [[ -z "${2:-}" ]]; then
                log "Ошибка: --since требует дату YYYY-MM-DD"
                exit 1
            fi
            FETCH_AFTER="$2"
            shift
            ;;
        --all)
            FETCH_AFTER="all"
            ;;
        --today)
            # GitLab after= exclusive по календарному дню → берём вчера, чтобы включить сегодня
            FETCH_AFTER=$(date -d "yesterday" +%Y-%m-%d 2>/dev/null || date -v-1d +%Y-%m-%d 2>/dev/null || echo "")
            if [[ -z "$FETCH_AFTER" ]]; then
                log "Ошибка: не удалось вычислить вчерашнюю дату для --today"
                exit 1
            fi
            ;;
        *)
            log "Неизвестный параметр: $1. Используйте --since YYYY-MM-DD, --today или --all"
            exit 1
            ;;
    esac
    shift
done

PREV_BRANCH=$(git branch --show-current || true)
PREV_BRANCH="${PREV_BRANCH:-develop}"
EVENTS_FILE=""

restore_branch() {
    if [[ -n "${PREV_BRANCH:-}" && "$PREV_BRANCH" != "$SYNC_BRANCH" ]]; then
        git checkout "$PREV_BRANCH" --quiet 2>/dev/null || true
    fi
}

cleanup() {
    rm -f "${EVENTS_FILE:-}" temp_events.json
    restore_branch
}
trap cleanup EXIT

# Ветка только для метакоммитов. Создаём от текущего HEAD (не orphan),
# чтобы в рабочем дереве остались sync.sh и .env для cron.
ensure_sync_branch() {
    git fetch origin --quiet 2>/dev/null || true

    if git show-ref --verify --quiet "refs/heads/$SYNC_BRANCH"; then
        git checkout "$SYNC_BRANCH" --quiet
    elif git show-ref --verify --quiet "refs/remotes/origin/$SYNC_BRANCH"; then
        git checkout -b "$SYNC_BRANCH" "origin/$SYNC_BRANCH" --quiet
    else
        log "Ветка $SYNC_BRANCH не найдена — создаём от текущего HEAD..."
        git checkout -b "$SYNC_BRANCH" --quiet
    fi

    current=$(git branch --show-current)
    if [[ "$current" != "$SYNC_BRANCH" ]]; then
        log "Ошибка: ожидалась ветка $SYNC_BRANCH, сейчас $current"
        exit 1
    fi
}

ensure_sync_branch

URL_PARAMS="action=pushed&per_page=100"
if [[ -n "$FETCH_AFTER" && "$FETCH_AFTER" != "all" ]]; then
    URL_PARAMS="${URL_PARAMS}&after=${FETCH_AFTER}"
    log "Запрос данных из $GITLAB_URL начиная с $FETCH_AFTER..."
else
    log "Запрос данных из $GITLAB_URL за всё время (скачиваем до упора)..."
fi

if [[ -n "$IGNORE_PROJECT_IDS" ]]; then
    log "Игнорируем контрибьюты из проектов с ID: $IGNORE_PROJECT_IDS"
fi

EVENTS_FILE=$(mktemp)
: > "$EVENTS_FILE"
PAGE=1

while true; do
    curl -sS --header "PRIVATE-TOKEN: $GITLAB_TOKEN" \
        "$GITLAB_URL/api/v4/users/$GITLAB_USER_ID/events?${URL_PARAMS}&page=$PAGE" > temp_events.json

    if ! jq -e 'type == "array"' temp_events.json >/dev/null 2>&1; then
        log "Ошибка API GitLab (ожидался JSON-массив):"
        cat temp_events.json
        exit 1
    fi

    if [[ "$(jq 'length' temp_events.json)" -eq 0 ]]; then
        break
    fi

    # Важно: внутри `$ign | …` точка — это строка ignore, не событие.
    # project_id берём через as, иначе: Cannot index string with string "project_id"
    jq -r --arg ign ",${IGNORE_PROJECT_IDS// /}," '
      .[]
      | . as $e
      | ($e.project_id | tostring) as $pid
      | select(
          ($ign == ",," or $ign == ",")
          or (($ign | contains("," + $pid + ",")) | not)
        )
      | "\($e.id)\t\($e.created_at)"
    ' temp_events.json >> "$EVENTS_FILE"

    PAGE=$((PAGE + 1))
    if [[ "$PAGE" -gt 200 ]]; then
        log "Достигнут лимит в 200 страниц, прерываем загрузку..."
        break
    fi
done

mapfile -t EXISTING_ID_LIST < <(git log --format=%s 2>/dev/null | sed -n 's/^GitLab contribution: \([0-9][0-9]*\) .*/\1/p' | sort -u || true)
declare -A EXISTING_IDS=()
for id in "${EXISTING_ID_LIST[@]+"${EXISTING_ID_LIST[@]}"}"; do
    [[ -n "$id" ]] && EXISTING_IDS["$id"]=1
done

NEW_COMMITS=0
while IFS=$'\t' read -r EVENT_ID CREATED_AT; do
    [[ -z "${EVENT_ID:-}" || -z "${CREATED_AT:-}" ]] && continue
    if [[ -n "${EXISTING_IDS[$EVENT_ID]:-}" ]]; then
        continue
    fi
    GIT_AUTHOR_DATE=$CREATED_AT GIT_COMMITTER_DATE=$CREATED_AT \
        git commit --allow-empty -m "GitLab contribution: $EVENT_ID $CREATED_AT" --quiet
    EXISTING_IDS["$EVENT_ID"]=1
    NEW_COMMITS=$((NEW_COMMITS + 1))
done < <(sort -t $'\t' -k2,2 "$EVENTS_FILE")

if [[ "$NEW_COMMITS" -gt 0 ]]; then
    log "Создано коммитов: $NEW_COMMITS. Отправка в origin/$SYNC_BRANCH..."
    git push -u origin "$SYNC_BRANCH" -q
else
    log "Новой активности не найдено."
fi
