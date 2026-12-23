# Running `moonbit-runtime-verify.yml` on a GCP Spot VM Runner

`moonbit-runtime-verify.yml` supports opting into a self-hosted GCP Spot VM runner (labels: `self-hosted`, `linux`, `x64`, `gcp-spot`) while keeping `ubuntu-24.04` as the safe default.

This lets you spend monthly Google Cloud credits (e.g., \$10/month included with Google AI Pro) on 16-vCPU Spot instances instead of waiting 90–125 minutes per job on standard hosted runners.

## What Changed in the Workflow

1. **Runner toggle with fork-PR guard (`plan-ci`)**
   - Default remains `ubuntu-24.04`.
   - Set repository variable `GCP_SPOT_RUNNER_ENABLED=true` to route same-repo PRs and `workflow_dispatch` runs to `[self-hosted, linux, x64, gcp-spot]`.
   - External fork PRs are **always** kept on `ubuntu-24.04` to avoid untrusted code execution on self-hosted runners.
   - Manual runs (`workflow_dispatch`) can override the target with `use_gcp_spot` (`auto` / `true` / `false`).

2. **Matrix split (`fast` vs `full`)**
   - Regular PR pushes run `fast` (2 representative profiles): `cute-moonbit-minimal` (`executable`) and `cute-emoon-dsh` (`libnode-static` + SDK adoption artifact).
   - Add the `ci:full-matrix` label to a PR (or dispatch with `profile_set=full`) to run all 4 profiles (`cute-moonbit-minimal`, `cute-moonbit-diagnostics`, `cute-moonbit-libnode`, `cute-emoon-dsh`).

3. **Shared `ccache` & persistent disk support**
   - Enables `CCACHE_COMPRESS=1`, `CCACHE_COMPRESSLEVEL=6`, and `CCACHE_BASEDIR=/tmp/node-src`.
   - Hosted runner cache keys now include shared `restore-keys` across profiles (`ccache-moonbit-v26.15.0-gcc13-shared-<patch_hash>-`) so patch updates reuse object files across profiles.
   - On self-hosted runners with `/mnt/nodecute-cache/ccache` mounted and writable, the workflow skips `actions/cache` and uses the local persistent disk with `CCACHE_MAXSIZE=12G`.

## Minimal GCP Setup (Ubuntu 24.04, GCC 13.3)

### 1. Create a Spot VM with a single low-cost disk

Persistent disks are still billed while a VM is stopped. Using a single `pd-standard` boot disk (80GB ≈ \$3.20/month in `us-central1` at \$0.04/GB) avoids burning a \$10/month credit on idle storage (two `pd-balanced` disks totaling 110GB would cost ~\$11/month even when stopped).

```bash
PROJECT_ID="<your-gcp-project-id>"
ZONE="us-central1-a"
VM_NAME="nodecute-ci-spot"

gcloud compute instances create "$VM_NAME" \
  --project="$PROJECT_ID" \
  --zone="$ZONE" \
  --machine-type=n2d-highcpu-16 \
  --provisioning-model=SPOT \
  --instance-termination-action=STOP \
  --image-family=ubuntu-2404-lts-amd64 \
  --image-project=ubuntu-os-cloud \
  --boot-disk-type=pd-standard \
  --boot-disk-size=80GB
```

> Cost tip: Add the idle auto-shutdown timer in Step 3b below so the VM stops automatically when no job is running (CPU/memory billing drops to \$0 while stopped). If you want \$0/month idle storage instead, delete the VM/disk after runs and store `ccache` in Cloud Storage Standard (\$0.02/GB/month).

### 2. Create cache directory & install build toolchain (inside the VM)

```bash
sudo mkdir -p /mnt/nodecute-cache/ccache
sudo chown -R "$USER:$USER" /mnt/nodecute-cache

sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  ninja-build ccache python3 g++ g++-13 gcc-13 binutils curl git
```

### 3. Register the GitHub Actions runner

In GitHub: **Settings → Actions → Runners → New self-hosted runner** (Linux x64), and register it with the label `gcp-spot`:

```bash
./config.sh \
  --url https://github.com/f4ah6o/nodecute \
  --token <RUNNER_REGISTRATION_TOKEN> \
  --labels gcp-spot \
  --name nodecute-ci-spot
```

Start the runner with `./run.sh` (or install as a service with `sudo ./svc.sh install && sudo ./svc.sh start`).

### 3b. Auto-shutdown when idle (optional, recommended)

Stop the VM automatically after 15 minutes with no active `Runner.Worker` process so CPU/memory billing only accrues during builds:

```bash
sudo tee /usr/local/bin/nodecute-idle-shutdown.sh > /dev/null << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
STAMP="/run/nodecute-runner-last-active"
IDLE_LIMIT_SEC=900
NOW=$(date +%s)
if pgrep -f "Runner.Worker" > /dev/null 2>&1 || [ ! -f "$STAMP" ]; then
  echo "$NOW" > "$STAMP"
  exit 0
fi
LAST=$(cat "$STAMP")
if [ $((NOW - LAST)) -ge "$IDLE_LIMIT_SEC" ]; then
  shutdown -h now "nodecute CI runner idle for ${IDLE_LIMIT_SEC}s"
fi
EOF
sudo chmod +x /usr/local/bin/nodecute-idle-shutdown.sh

echo '* * * * * root /usr/local/bin/nodecute-idle-shutdown.sh' | sudo tee /etc/cron.d/nodecute-idle-shutdown > /dev/null
```

### 4. Enable in repository settings

Set the GitHub Actions repository variable:

- `GCP_SPOT_RUNNER_ENABLED` = `true`

To fall back to GitHub-hosted `ubuntu-24.04` runners at any time, set `GCP_SPOT_RUNNER_ENABLED` to `false` (or remove it).

## Automation (VM script and auto-wake)

### VM lifecycle script

`scripts/gcp_runner_vm.sh` wraps VM creation (with a startup script that installs the toolchain, creates `/mnt/nodecute-cache/ccache`, and sets up idle shutdown), `start`, `stop`, `status`, and `delete`:

```bash
export PROJECT_ID=<your-gcp-project-id>
scripts/gcp_runner_vm.sh create
```

The runner registration (step 3) stays a one-time manual step. Install it as a service (`svc.sh install`) so it comes back after every VM start.

### Auto-start the VM from the workflow

The `wake-gcp-runner` job starts the stopped VM before the build job queues. It authenticates with Workload Identity Federation, so no long-lived key is stored. Set these repository variables:

| Variable | Example |
| --- | --- |
| `GCP_WIF_PROVIDER` | `projects/123/locations/global/workloadIdentityPools/github/providers/nodecute` |
| `GCP_WIF_SERVICE_ACCOUNT` | `ci-runner-starter@<project>.iam.gserviceaccount.com` |
| `GCP_PROJECT_ID` | `<project>` |
| `GCP_ZONE` / `GCP_VM_NAME` | optional (`us-central1-a` / `nodecute-ci-spot`) |

The service account needs only `compute.instances.get` and `compute.instances.start`. Grant them with a custom role on that single instance, and restrict the WIF provider with an attribute condition on `assertion.repository == 'f4ah6o/nodecute'`.

If `GCP_WIF_PROVIDER` is unset, the job is skipped and you must start the VM yourself.

## Installing and authenticating `gcloud` (macOS, Apple Silicon)

```bash
brew install --cask gcloud-cli
gcloud --version

gcloud auth login
gcloud config set project <your-gcp-project-id>
gcloud services enable compute.googleapis.com
```

Check that billing is enabled for the project. Then create the VM with `scripts/gcp_runner_vm.sh create`.

If Homebrew is not available, use the official installer from <https://cloud.google.com/sdk/docs/install> (choose the macOS ARM64 archive and run `./google-cloud-sdk/install.sh`).

## Restricting who can use the Spot runner

Runs go to the self-hosted runner only when the triggering user (`github.actor`) is in `GCP_RUNNER_ALLOWED_ACTORS`. Others fall back to `ubuntu-24.04`. The default is `f4ah6o,geminigithubmcp[bot]`. Override it with a comma-separated repository variable.
