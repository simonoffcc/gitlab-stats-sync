# GitLab to GitHub Activity Sync

A script to safely sync your work activity from GitLab to GitHub.

It does not copy source code, branch names, or commit messages. Instead, the script fetches push events from the GitLab API and creates empty commits (`git commit --allow-empty`) with the original dates in a private fork on GitHub.

## Setup

1. Create a private fork of this repository in your GitHub account (or make it private after creating the fork).
2. Enable private activity on your GitHub profile. Open your profile `Settings`, navigate to `Contributions`, and check the box for `Include private contributions on my profile`.

The script requires the `curl` and `jq` utilities. Install them if they are missing:
```bash
sudo apt update && sudo apt install jq curl -y

```

Clone your private fork and navigate to its directory:

```bash
git clone https://github.com/simonoffcc/gitlab-stats-sync.git
cd gitlab-stats-sync

```

Create a configuration file from the template:

```bash
cp .env.example .env

```

Edit the `.env` file and fill in the required details:

* `GITLAB_URL` — the URL of your GitLab instance.
* `GITLAB_TOKEN` — your Personal Access Token (requires `read_api` scope).
* `GITLAB_USER_ID` — your numeric GitLab user ID (can be found in your profile).
* `GITHUB_EMAIL` — your email address linked to your GitHub account.
* `SYNC_BRANCH` — the branch for commits (default is `meta`).
* `IGNORE_PROJECT_IDS` — GitLab project IDs to ignore (comma-separated, optional).

## Usage

Make the script executable and run it:

```bash
chmod +x sync.sh
./sync.sh

```

Supported flags:

* `./sync.sh` — syncs activity for the last 7 days.
* `./sync.sh --today` — syncs activity for today only.
* `./sync.sh --since YYYY-MM-DD` — syncs activity starting from the specified date.
* `./sync.sh --all` — full sync of all available history.

For automation, you can add the script to `cron` to run it automatically (e.g., every hour):

```cron
0 * * * * cd /PATH/TO/YOUR/FORK && ./sync.sh >> ~/.gitlab-sync.log 2>&1

```
