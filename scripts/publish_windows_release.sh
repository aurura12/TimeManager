#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
repo=aurura12/TimeManager
publish=true
case "$*" in
  '') ;;
  --build-only) publish=false ;;
  --help|-h) echo "用法：$0 [--build-only]（默认按 master 当前版本发布到 Gitee）"; exit 0 ;;
  *) echo "未知参数，请使用 --help" >&2; exit 2 ;;
esac
command -v gh >/dev/null || { echo '请先执行 brew install gh'; exit 1; }
gh auth status --hostname github.com >/dev/null
if [[ -n "$(git status --porcelain)" ]]; then
  echo '工作区有未提交的文件，请确认要发布的代码已提交并推送。' >&2
  exit 1
fi
sha=$(git rev-parse HEAD)
remote=$(gh api "repos/$repo/git/ref/heads/master" --jq .object.sha)
if [[ $sha != "$remote" ]]; then
  echo '本地提交与 GitHub master 不一致，请先同步。' >&2
  exit 1
fi
url=$(gh workflow run publish-windows.yml --repo "$repo" --ref master \
  -f "publish=$publish" -f "expected_sha=$sha")
echo "$url"
if [[ ! $url =~ /actions/runs/([0-9]+) ]]; then
  echo "已提交任务，请到 https://github.com/$repo/actions 查看结果。"
  exit 1
fi
id=${BASH_REMATCH[1]}
gh run watch "$id" --repo "$repo" --interval 10 --exit-status
if [[ $publish == true ]]; then
  version=$(sed -n 's/^version: *\([^+ ]*\).*/\1/p' pubspec.yaml)
  echo "https://gitee.com/zhou-jiaqi10/time_manager_releases/releases/tag/$version"
fi
