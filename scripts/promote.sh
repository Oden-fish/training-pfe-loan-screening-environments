#!/usr/bin/env bash
#
# ある環境の、サービスのイメージのタグ(または chart のバージョン)を書き換えて、PR を出す。
# CI(GitHub Actions と Tekton)が、イメージや chart を push した後に make promote で呼ぶ。手元でも実行できる。
#
# 環境変数:
#   COMPONENT    書き換える対象。application、status、notification、portal(サービス)か chart
#   VERSION      イメージのタグ(sha-xxxxxxx、1.2.3)か、chart のバージョン
#   REF          CI が動いたブランチかタグ。環境は次のように決まる
#                  main          → dev(PR をそのままマージする)
#                  release/*     → staging
#                  v<x.y.z>      → production
#   ENVIRONMENT  環境を直接指定する(REF より優先)
#   AUTO_MERGE   true のときは PR をそのままマージする(既定: dev では true、それ以外は false)
#   SOURCE       PR の本文に書く、変更の元(コミットの URL など)。省略できる
#   DRY_RUN      true のときは、ファイルを書き換えて差分を表示するだけにする(commit、push、PR をしない)
#   GH_TOKEN     環境リポジトリに push し、PR を作るトークン。権限は Contents と Pull requests の書き込み。
#                空のときは、git と gh にすでに設定されている認証を使う(手元で実行するとき)
#   YQ、GH       yq と gh のコマンド(既定: PATH にあるもの)
set -euo pipefail

cd "$(dirname "$0")/.."

YQ="${YQ:-yq}"
GH="${GH:-gh}"

: "${COMPONENT:?COMPONENT=<application|status|notification|portal|chart> を指定してください}"
: "${VERSION:?VERSION=<イメージのタグか chart のバージョン> を指定してください}"
if [[ ! "$VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then
  echo "VERSION の形式が正しくありません: $VERSION" >&2
  exit 1
fi

if [[ -z "${ENVIRONMENT:-}" ]]; then
  case "${REF:-}" in
    main) ENVIRONMENT=dev ;;
    release/*) ENVIRONMENT=staging ;;
    v[0-9]*.[0-9]*.[0-9]*) ENVIRONMENT=production ;;
    *)
      echo "REF=${REF:-(空)} に対応する環境がありません(main、release/*、v<x.y.z>)。ENVIRONMENT で指定してください" >&2
      exit 1
      ;;
  esac
fi
if [[ ! -d "envs/$ENVIRONMENT" ]]; then
  echo "環境 $ENVIRONMENT がありません(envs/ の下にあるもの: $(cd envs && echo */))" >&2
  exit 1
fi
AUTO_MERGE="${AUTO_MERGE:-$([[ "$ENVIRONMENT" == dev ]] && echo true || echo false)}"
DRY_RUN="${DRY_RUN:-false}"

case "$COMPONENT" in
  application | status | notification | portal)
    file="envs/$ENVIRONMENT/values.yaml"
    path=".services.$COMPONENT.tag"
    ;;
  chart)
    file="envs/$ENVIRONMENT/environment.yaml"
    path=".chartVersion"
    ;;
  *)
    echo "COMPONENT には application、status、notification、portal、chart のどれかを指定してください: $COMPONENT" >&2
    exit 1
    ;;
esac

# リモートに接続する git コマンド。GH_TOKEN があれば、それで認証する。
# トークンはコマンドの引数や .git/config に残さず、環境変数(GIT_CONFIG_*)で渡す
git_remote() {
  if [[ -n "${GH_TOKEN:-}" ]]; then
    local basic
    basic="$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')"
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader GIT_CONFIG_VALUE_0="Authorization: Basic $basic" git "$@"
  else
    git "$@"
  fi
}

branch="promote/$ENVIRONMENT/$COMPONENT"
title="deploy($ENVIRONMENT): $COMPONENT を $VERSION にする"

# 最新の main から始める(前に出した PR のブランチがあっても、作り直す)。
# 終わったら元のブランチに戻る(手元で実行したとき)
if [[ "$DRY_RUN" != true ]]; then
  original="$(git branch --show-current)"
  if [[ -n "$original" ]]; then
    trap 'git switch --quiet "$original"' EXIT
  fi
  git_remote fetch --quiet origin '+refs/heads/main:refs/remotes/origin/main'
  git switch --quiet --force-create "$branch" origin/main
fi

current="$("$YQ" "$path" "$file")"
if [[ "$current" == "$VERSION" ]]; then
  echo "$ENVIRONMENT の $COMPONENT は、すでに $VERSION です。変更しません"
  exit 0
fi
VERSION="$VERSION" "$YQ" -i "$path = strenv(VERSION)" "$file"
echo "$ENVIRONMENT の $COMPONENT: $current → $VERSION($file)"
git --no-pager diff -- "$file"
if [[ "$DRY_RUN" == true ]]; then
  exit 0
fi

message=(-m "$title")
if [[ -n "${SOURCE:-}" ]]; then
  message+=(-m "元: $SOURCE")
fi
git add "$file"
git -c user.name="${GIT_AUTHOR_NAME:-loan-screening-ci}" -c user.email="${GIT_AUTHOR_EMAIL:-loan-screening-ci@users.noreply.github.com}" \
  commit --quiet "${message[@]}"
git_remote push --quiet --force origin "HEAD:refs/heads/$branch"

# gh に渡すリポジトリ(<ホスト>/<Owner>/<名前>)。origin の URL から作る
repo="$(git remote get-url origin | sed -E -e 's#^[a-z]+://##' -e 's#^[^@/]*@##' -e 's#:#/#' -e 's#\.git$##')"
body="$(
  cat <<EOF
$ENVIRONMENT 環境の \`$COMPONENT\` を \`$VERSION\` にします(変更前: \`$current\`)。
${SOURCE:+
元: $SOURCE
}
CI(\`make promote\`)が作った PR です。マージすると、Argo CD が $ENVIRONMENT 環境に反映します。
EOF
)"

# 同じ環境と対象の PR が開いていれば、それを更新する(ブランチは上で push し直している)
number="$("$GH" pr list --repo "$repo" --head "$branch" --state open --json number --jq '.[0].number // empty')"
if [[ -z "$number" ]]; then
  "$GH" pr create --repo "$repo" --base main --head "$branch" --title "$title" --body "$body"
else
  "$GH" pr edit "$number" --repo "$repo" --title "$title" --body "$body"
fi

if [[ "$AUTO_MERGE" == true ]]; then
  "$GH" pr merge "$branch" --repo "$repo" --squash
  echo "マージしました: $title"
fi
