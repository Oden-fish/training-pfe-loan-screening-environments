# training-pfe-loan-screening-environments

与信審査アプリの環境定義(dev / staging / production)

どの環境に、どのバージョンのアプリを出すかを、このリポジトリで決めます。Argo CD が `main` の内容をクラスターに反映します(GitOps)。環境を変えるときは、このリポジトリに PR を出します。

```
envs/
├── dev/
│   ├── environment.yaml     chart(loan-screening-application)のバージョン
│   ├── values.yaml          chart の values(4 つのサービスのタグ、ホスト名など)
│   ├── infrastructure.yaml  (任意)データサービスの XR(プラットフォームの API。Ch5)
│   └── infrastructure/      (任意)追加したデータサービスの XR。1 つのファイルに 1 つ(Backstage のテンプレートが PR で追加する)
├── staging/
└── production/
```

| 環境 | 名前空間 | URL | 更新のきっかけ |
|---|---|---|---|
| dev | `loan-screening-dev` | `http://dev.localhost:8080/` | 各サービスの `main` の CI が PR を出し、そのままマージする |
| staging | `loan-screening-staging` | `http://staging.localhost:8080/` | `release/*` の CI が PR を出す。レビューしてマージする |
| production | `loan-screening-production` | `http://production.localhost:8080/` | タグ `v*` の CI が PR を出す。レビューしてマージする |

## Argo CD との関係

Argo CD の設定(`ApplicationSet`)は、プラットフォームチームの `training-pfe-platform-gitops` にあります。`envs/<環境>/environment.yaml` があるディレクトリごとに、Application `loan-screening-<環境>` が作られます。

- chart は `oci://<レジストリ>/<名前空間>/loan-screening-application` から、`chartVersion` のバージョンを取得します。取得元はプラットフォームの設定で決まるので、このリポジトリには書きません。
- `values.yaml` は、chart の `values.yaml` を上書きします。イメージのタグは、chart の既定値に頼らず、4 つともここに書きます。このリポジトリを見れば、どの環境に何が出ているかが分かります。
- `infrastructure.yaml` と `infrastructure/*.yaml` があれば、そこに書いた XR(`Database`、`KeyValueStore`、`MessageBroker`)も入れます。XR は `training-pfe-platform-apis` の API で、Crossplane が DB や Kafka を作ります。そのときは `values.yaml` で chart のデータサービスを無効にし(`postgresql.enabled: false` など)、XR が返す接続先を書きます(`training-pfe-workshop` の Ch5-3)。
- Argo CD は、クラスターを直接変えても Git の内容に戻します(self-heal)。変更は必ず PR で行います。

## 使い方

`training-pfe-workshop` の Dev Container など、`make`、`git`、`curl` があるところで実行します。`yq`、`gh`、`helm`、`kyverno` は、初回に `bin/` に入ります。

```bash
make show                                   # 環境ごとの chart のバージョンとタグ
make lint                                   # 必要な値がそろっているか
make render REGISTRY=docker.io/<namespace>  # chart を展開して、values が chart に合うか
make policy REGISTRY=docker.io/<namespace>  # 環境に入るものが、Kyverno のルールを満たすか
```

### ルールの確認(make policy)

各環境の chart を展開し、クラスターの Kyverno と同じルール(`training-pfe-platform-policies`)で調べます。違反が 1 つでもあれば失敗します。PR の CI(GitHub Actions)でも `make lint policy` を実行するので、クラスターで止まる前に、PR で気づけます。

- ルールのバージョンは `Makefile` の `POLICIES_VERSION` です。クラスターに入っているバージョン(`training-pfe-platform-gitops` の `policies.revision`)に合わせます。
- CI では、イメージの取得元に、リポジトリの変数 `IMAGE_REGISTRY` と `IMAGE_NAMESPACE` を使います。`training-pfe-workshop` の `scripts/setup-ci.sh` で登録します。
- イメージの署名は、ここでは調べません。クラスターの Kyverno が、デプロイのときに調べます。
- dev を更新する PR は、CI の結果を待たずにマージされます(`AUTO_MERGE`)。違反したときは、クラスターの Kyverno が止めます。
- `infrastructure.yaml` から Crossplane が作るものは、ここでは調べません。クラスターの Kyverno が調べます。

### 環境を更新する(make promote)

CI(GitHub Actions と Tekton)は、イメージや chart を push した後に、次のように呼びます。手元でも同じことができます。

```bash
# release/1.0 の CI が、status のイメージ sha-1234567 を push した後
make promote REF=release/1.0 COMPONENT=status VERSION=sha-1234567
# 環境を直接指定する(例: staging で確かめたイメージを、手作業で production に出す)
make promote ENVIRONMENT=production COMPONENT=status VERSION=1.0.0
# ファイルを書き換えて差分を見るだけ
make promote ENVIRONMENT=staging COMPONENT=status VERSION=sha-1234567 DRY_RUN=true
```

| 値 | 内容 |
|---|---|
| `COMPONENT` | `application`、`status`、`notification`、`portal`(サービスのタグ)、`chart`(chart のバージョン) |
| `VERSION` | イメージのタグ(`sha-xxxxxxx`、`1.2.3`)か、chart のバージョン |
| `REF` | CI が動いたブランチかタグ。`main` → dev、`release/*` → staging、`v<x.y.z>` → production |
| `ENVIRONMENT` | 環境を直接指定する(`REF` より優先) |
| `AUTO_MERGE` | `true` のときは PR をそのままマージする。既定は dev だけ `true` |
| `SOURCE` | PR の本文に書く、変更の元(コミットの URL など) |
| `GH_TOKEN` | push と PR の作成に使うトークン。空のときは、手元の `git` と `gh` の認証を使う |

`make promote` は、最新の `main` からブランチ `promote/<環境>/<COMPONENT>` を作って 1 行だけ書き換え、PR を出します。同じ環境と対象の PR が開いていれば、それを新しい値で上書きします。

CI に渡すトークンは、このリポジトリだけを対象にした fine-grained personal access token(権限: **Contents** と **Pull requests** の Read and write)にします。登録の手順は `training-pfe-workshop` の Ch4 を参照してください。
