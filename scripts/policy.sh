#!/usr/bin/env bash
#
# 各環境に入るもの(chart を values で展開した結果)を、クラスターと同じ Kyverno のルールで調べる。
# make policy が呼ぶ。1 つでも違反があれば失敗する(クラスターが記録だけの設定(Audit)でも、ここでは失敗にする)。
#
# 使い方: policy.sh <環境>...
#
# 環境変数:
#   REGISTRY       chart とイメージの取得元(例: docker.io/<namespace>)
#   CHART          chart の名前
#   POLICIES_DIR   training-pfe-platform-policies のディレクトリ
#   YQ、HELM、KYVERNO  コマンド
set -euo pipefail

: "${CHART:?}" "${POLICIES_DIR:?}" "${YQ:?}" "${HELM:?}" "${KYVERNO:?}"
if [[ -z "${REGISTRY:-}" ]]; then
  echo "REGISTRY=<chart とイメージの取得元>(例: docker.io/<namespace>)を指定してください。" \
    "GitHub Actions では、training-pfe-workshop の scripts/setup-ci.sh で変数を登録します" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# ルールが読む ConfigMap を、取得元を入れて用意する(クラスターでは Argo CD が同じことをする)
{
  echo "apiVersion: cli.kyverno.io/v1alpha1"
  echo "kind: Context"
  echo "metadata: { name: context }"
  echo "spec:"
  echo "  resources:"
  REGISTRY="$REGISTRY" "$YQ" '.data.appRegistry = strenv(REGISTRY) | [.]' "$POLICIES_DIR/baseline/settings.yaml" | sed 's/^/    /'
} > "$work/context.yaml"

failed=()
for env in "$@"; do
  namespace="loan-screening-$env"
  version="$("$YQ" .chartVersion "envs/$env/environment.yaml")"
  echo "== $env($CHART $version)"
  # helm template は名前空間を書かないので、足す(ルールは名前空間で対象を決めるため)
  "$HELM" template loan "oci://$REGISTRY/$CHART" --version "$version" --namespace "$namespace" \
    --set image.registry="$REGISTRY" -f "envs/$env/values.yaml" 2> "$work/helm.log" > "$work/chart.yaml" \
    || { cat "$work/helm.log" >&2; exit 1; }
  NAMESPACE="$namespace" "$YQ" 'select(. != null) | .metadata.namespace = strenv(NAMESPACE)' "$work/chart.yaml" > "$work/$env.yaml"
  "$KYVERNO" apply "$POLICIES_DIR"/baseline/*.yaml --resource "$work/$env.yaml" \
    --context-file "$work/context.yaml" --crd-paths "$POLICIES_DIR/crds/rollout.yaml" --remove-color || failed+=("$env")
done

if [[ ${#failed[@]} -gt 0 ]]; then
  echo "NG: ルールを満たしていない環境があります: ${failed[*]}" >&2
  exit 1
fi
echo "OK: すべての環境がルールを満たしています"
