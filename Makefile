# 環境リポジトリの操作。CI(GitHub Actions と Tekton)も、ここのターゲットを呼ぶ。
SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

ENVS := $(notdir $(wildcard envs/*))
COMPONENTS := application status notification portal

# chart の取得元(例: docker.io/<namespace>)。make render で使う
REGISTRY ?=
CHART := loan-screening-application

# make promote に渡す値(scripts/promote.sh の先頭を参照)
export COMPONENT VERSION REF ENVIRONMENT AUTO_MERGE SOURCE DRY_RUN

# 道具。バージョンは training-pfe-workshop の versions.env に合わせる。CI でも同じものを使うために bin/ に入れる
YQ_VERSION := v4.54.3
GH_VERSION := v2.106.1
HELM_VERSION := v4.3.2
LOCALBIN := $(CURDIR)/bin
YQ := $(LOCALBIN)/yq-$(YQ_VERSION)
GH := $(LOCALBIN)/gh-$(GH_VERSION)
HELM := $(LOCALBIN)/helm-$(HELM_VERSION)
OS := $(shell uname -s | tr '[:upper:]' '[:lower:]')
ARCH := $(shell uname -m | sed -e 's/x86_64/amd64/' -e 's/aarch64/arm64/')

.PHONY: help
help: ## ターゲットの一覧を表示する
	@awk 'BEGIN {FS = ":.*##"} /^[a-zA-Z0-9_-]+:.*##/ { printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

.PHONY: show
show: $(YQ) ## 環境ごとの chart のバージョンとサービスのタグを表示する
	@printf '%-12s %-22s' environment chart; printf ' %-14s' $(COMPONENTS); echo
	@for env in $(ENVS); do \
	  printf '%-12s %-22s' "$$env" "$$($(YQ) .chartVersion envs/$$env/environment.yaml)"; \
	  for c in $(COMPONENTS); do printf ' %-14s' "$$($(YQ) .services.$$c.tag envs/$$env/values.yaml)"; done; \
	  echo; \
	done

.PHONY: lint
lint: $(YQ) ## 各環境のファイルに、必要な値がそろっているか確認する
	@for env in $(ENVS); do \
	  test "$$($(YQ) '.chartVersion // ""' envs/$$env/environment.yaml)" != "" || { echo "NG: envs/$$env/environment.yaml に chartVersion がありません" >&2; exit 1; }; \
	  for c in $(COMPONENTS); do \
	    test "$$($(YQ) ".services.$$c.tag // \"\"" envs/$$env/values.yaml)" != "" || { echo "NG: envs/$$env/values.yaml に services.$$c.tag がありません" >&2; exit 1; }; \
	  done; \
	  echo "OK: $$env"; \
	done

.PHONY: render
render: $(YQ) $(HELM) ## 各環境の chart を展開して、values が chart に合うか確認する(例: make render REGISTRY=docker.io/<namespace>)
	@test -n "$(REGISTRY)" || { echo "REGISTRY=<chart の取得元>(例: docker.io/<namespace>)を指定してください" >&2; exit 1; }
	@for env in $(ENVS); do \
	  version="$$($(YQ) .chartVersion envs/$$env/environment.yaml)"; \
	  $(HELM) template loan oci://$(REGISTRY)/$(CHART) --version "$$version" --namespace loan-screening-$$env \
	    --set image.registry=$(REGISTRY) -f envs/$$env/values.yaml > /dev/null; \
	  echo "OK: $$env($(CHART) $$version)"; \
	done

.PHONY: promote
promote: $(YQ) $(GH) ## 環境のタグかバージョンを書き換えて PR を出す(例: make promote ENVIRONMENT=staging COMPONENT=status VERSION=sha-xxxxxxx)
	YQ=$(YQ) GH=$(GH) bash scripts/promote.sh

$(YQ):
	mkdir -p $(LOCALBIN)
	curl -fsSLo $@ "https://github.com/mikefarah/yq/releases/download/$(YQ_VERSION)/yq_$(OS)_$(ARCH)"
	chmod +x $@

$(GH):
	mkdir -p $(LOCALBIN)
	curl -fsSL "https://github.com/cli/cli/releases/download/$(GH_VERSION)/gh_$(GH_VERSION:v%=%)_$(OS)_$(ARCH).tar.gz" \
	  | tar -xz -C $(LOCALBIN) --strip-components=2 "gh_$(GH_VERSION:v%=%)_$(OS)_$(ARCH)/bin/gh"
	mv $(LOCALBIN)/gh $@

$(HELM):
	mkdir -p $(LOCALBIN)
	curl -fsSL "https://get.helm.sh/helm-$(HELM_VERSION)-$(OS)-$(ARCH).tar.gz" \
	  | tar -xz -C $(LOCALBIN) --strip-components=1 "$(OS)-$(ARCH)/helm"
	mv $(LOCALBIN)/helm $@
