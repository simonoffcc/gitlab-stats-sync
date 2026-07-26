# 🟩 GitLab to GitHub Activity Sync

Скрипт безопасно отражает рабочую активность из GitLab в GitHub.

Он **не читает и не копирует код**: только push-события из API GitLab и пустые коммиты (`git commit --allow-empty`) с теми же датами в **приватном** форке. Корпоративные репозитории, ветки и сообщения коммитов никуда не уходят.

Дополнительно можно игнорировать отдельные проекты GitLab по ID (тестовые репо, форки и т.п.).

## Как устроены ветки

| Ветка | Назначение |
|-------|------------|
| `develop` | Код скрипта, README, правки. Сюда идут PR и разработка. |
| `meta` (или `SYNC_BRANCH`) | Только contribution-коммиты. Сюда пишет `sync.sh`, сюда смотрит GitHub для статистики. |

Не мержите `meta` в `develop`: в `meta` накапливаются пустые коммиты под профиль.

Дедупликация — по **ID события GitLab** в сообщении коммита (`GitLab contribution: <id> <created_at>`), а не по timestamp. Повторный запуск с `--since` / `--all` не создаёт дубликаты.

## Требования

* Linux (Ubuntu, Debian) или WSL; macOS тоже подойдёт для ручного запуска.
* `curl` и `jq`:
  ```bash
  sudo apt update && sudo apt install jq curl -y
  ```
* Доступ к GitLab (для корпоративного инстанса — VPN).

## Быстрый старт (форк → private)

### 1. Форк и приватность

1. Нажмите **Fork** у этого репозитория (в свой аккаунт GitHub).
2. В форке: **Settings → Danger Zone → Change repository visibility → Private**.
   *Приватность обязательна: иначе история пустых коммитов видна всем.*
3. В профиле GitHub: **Settings → Contributions** → включите **"Include private contributions on my profile"**.

### 2. Токены и User ID в GitLab

1. **Personal Access Token:** GitLab → *Settings → Access Tokens*, scope `read_api`.
2. **User ID:** *Edit profile* — числовой ID под именем.

![user_id](assets/user_id.png)

### 3. Клон и `.env`

Клонируйте **свой** приватный форк (не upstream):

```bash
git clone https://github.com/ВАШ_ЮЗЕР/ВАШ_ФОРК.git
cd ВАШ_ФОРК
git checkout develop   # код скрипта; sync сам переключится на meta и вернётся обратно
cp .env.example .env
```

Заполните `.env`:

```env
GITLAB_URL="https://gitlab.rtc.ru"
GITLAB_TOKEN="glpat-ваш_токен"
GITLAB_USER_ID="179"
GITHUB_USERNAME="ваш_логин_github"
GITHUB_EMAIL="ваш_email@example.com"
SYNC_BRANCH="meta"
IGNORE_PROJECT_IDS="1100,102,8"
```

* `GITHUB_EMAIL` должен совпадать с **подтверждённым** email в GitHub.
* `IGNORE_PROJECT_IDS` — через запятую без пробелов; оставьте пустым, если фильтр не нужен.
* ID проекта в GitLab — на главной странице проекта под названием.

![project_id](assets/project_id.png)

### 4. Первый запуск

```bash
chmod +x sync.sh
./sync.sh
```

Скрипт создаст ветку `meta` (если её ещё нет), добавит недостающие коммиты и сделает `git push -u origin meta`. Через пару минут обновится contribution graph.

На сервере удобно держать checkout на `develop`: после работы sync возвращает исходную ветку.

## Флаги

| Команда | Поведение |
|---------|-----------|
| `./sync.sh` | События примерно за последние **7 дней** (по умолчанию). |
| `./sync.sh --today` | Только сегодняшний день (в API уходит `after=вчера`, т.к. `after` exclusive). |
| `./sync.sh --since YYYY-MM-DD` | С указанной даты. |
| `./sync.sh --all` | Вся доступная история (с пагинацией). |

Уже синхронизированные события (по GitLab `id`) пропускаются.

## Автозапуск на сервере (cron)

Cron переживает reboot, если служба **включена в systemd** (не только «сейчас запущена»).

### 1. Включить cron навсегда

Debian / Ubuntu:

```bash
sudo systemctl enable --now cron
systemctl status cron
```

На некоторых системах unit называется `crond`:

```bash
sudo systemctl enable --now crond
```

### 2. Задача в crontab

```bash
crontab -e
```

Пример — каждый час, лог в домашний каталог:

```cron
0 * * * * cd /ПОЛНЫЙ/ПУТЬ/К/ФОРКУ && ./sync.sh >> ~/.gitlab-sync.log 2>&1
```

Подставьте путь из `pwd` в клоне форка. После reboot crontab пользователя подхватывается снова, когда стартует служба `cron`.

### 3. Если после перезагрузки не бежит

1. `systemctl status cron` (или `crond`) — Active и enabled?
2. `crontab -l` — есть ли строка с `sync.sh`?
3. `tail -50 ~/.gitlab-sync.log` — ошибки API, git push, `.env`?
4. VPN / доступ к `GITLAB_URL` с сервера после boot.

### WSL (Windows)

Служба cron в WSL часто не стартует сама. Надёжнее **Планировщик заданий Windows**:

* Программа: `wsl.exe`
* Аргументы: `-e bash -c "cd ~/путь/к/форку && ./sync.sh"`
* Триггер: по расписанию (например, каждый час).

## Возможные проблемы

* **`Ошибка API GitLab (ожидался JSON-массив)`** — неверный токен, URL, User ID или ответ не-массив (`{"message":...}` / `{"error":...}`). Текст ответа печатается в лог.
* **Раньше: `jq: Cannot index string with string "project_id"`** — та же причина: в файл попадала ошибка API вместо массива; в текущей версии ответ проверяется через `jq type == "array"`.
* **`exit code 28` / Timeout** — нет доступа к GitLab (VPN, `GITLAB_URL`).
* **Коммиты есть, профиль не зеленеет** — `GITHUB_EMAIL` не совпадает с подтверждённым email; репозиторий не private contributions; коммиты не в том аккаунте / не запушены в `meta`.
* **Permission denied при push** — на сервере нужен SSH-ключ или credential helper для GitHub к вашему форку.
