#!/usr/bin/env bash
# GCP Spot VM self-hosted runner の作成・起動・停止を一括で行う。
# 使い方: scripts/gcp_runner_vm.sh {create|start|stop|status|delete|relink-billing}
# relink-billing: 予算超過の自動停止(infra/budget-killswitch)で外れた課金を再接続する。
#   BILLING_ACCOUNT(例 0106BA-10F56E-E649A3)が必須。再接続後は VM を start する。
# 環境変数: PROJECT_ID(必須), ZONE(既定 us-central1-a), VM_NAME(既定 nodecute-ci-c3d)
#
# Why not: ランナー登録トークンはここで扱わない。短命トークンをスクリプトや
# startup-script メタデータに埋め込むと漏洩面が増えるため、登録は初回のみ手動
# (docs/ci-gcp-spot-runner.md の手順3)にし、以降は systemd サービスの自動起動に任せる。
set -euo pipefail

: "${PROJECT_ID:?PROJECT_ID を設定してください}"
ZONE="${ZONE:-us-central1-a}"
VM_NAME="${VM_NAME:-nodecute-ci-c3d}"
MACHINE_TYPE="${MACHINE_TYPE:-c3d-standard-16}"

# 起動ごとに冪等に実行される。ツールチェーンとキャッシュディレクトリを整える。
# shellcheck disable=SC2016  # Expand variables on the VM, not on the provisioning host.
STARTUP_SCRIPT='#!/usr/bin/env bash
set -eu
id nodecute >/dev/null 2>&1 || useradd -m -s /bin/bash nodecute
install -d -m 0750 -o nodecute -g nodecute /mnt/nodecute-cache /mnt/nodecute-cache/ccache
if ! command -v ninja >/dev/null 2>&1 || ! command -v ccache >/dev/null 2>&1; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends ninja-build ccache python3 g++ g++-13 gcc-13 binutils curl git
fi
cat >/usr/local/bin/nodecute-idle-shutdown.sh <<EOF
#!/usr/bin/env bash
set -euo pipefail
STAMP=/run/nodecute-runner-last-active
LIMIT=300
NOW=\$(date +%s)
# 起動直後の猶予: ジョブ到着前に止めないよう STAMP が無ければ現在時刻で初期化する
if pgrep -x Runner.Worker >/dev/null 2>&1 || [ ! -f "\$STAMP" ]; then echo "\$NOW" >"\$STAMP"; exit 0; fi
[ \$((NOW - \$(cat "\$STAMP"))) -ge \$LIMIT ] && shutdown -h now "nodecute runner idle"
exit 0
EOF
chmod +x /usr/local/bin/nodecute-idle-shutdown.sh
echo "* * * * * root /usr/local/bin/nodecute-idle-shutdown.sh" >/etc/cron.d/nodecute-idle-shutdown
'

case "${1:-}" in
  create)
    gcloud compute instances create "$VM_NAME" \
      --project="$PROJECT_ID" --zone="$ZONE" \
      --machine-type="$MACHINE_TYPE" --network-interface=network=default,nic-type=GVNIC --no-service-account --no-scopes \
      --provisioning-model=SPOT --instance-termination-action=STOP \
      --image-family=ubuntu-2404-lts-amd64 --image-project=ubuntu-os-cloud \
      --boot-disk-type=pd-balanced --boot-disk-size=40GB \
      --metadata=startup-script="$STARTUP_SCRIPT"
    echo "次の手順: VM に SSH し、GitHub の runner を --labels gcp-spot で登録して svc.sh install/start"
    ;;
  start|stop)
    gcloud compute instances "$1" "$VM_NAME" --project="$PROJECT_ID" --zone="$ZONE"
    ;;
  status)
    gcloud compute instances describe "$VM_NAME" --project="$PROJECT_ID" --zone="$ZONE" --format='value(status)'
    ;;
  relink-billing)
    : "${BILLING_ACCOUNT:?BILLING_ACCOUNT を設定してください}"
    gcloud billing projects link "$PROJECT_ID" --billing-account="$BILLING_ACCOUNT"
    echo "課金を再接続しました。必要なら: $0 start"
    ;;
  delete)
    gcloud compute instances delete "$VM_NAME" --project="$PROJECT_ID" --zone="$ZONE" --quiet
    ;;
  *)
    echo "usage: $0 {create|start|stop|status|delete|relink-billing}" >&2
    exit 2
    ;;
esac
