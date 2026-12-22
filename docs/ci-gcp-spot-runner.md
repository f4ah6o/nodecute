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

### 1. Create a Spot VM with a persistent cache disk

```bash
PROJECT_ID="<your-gcp-project-id>"
ZONE="us-central1-a"
VM_NAME="nodecute-ci-spot"

gcloud compute disks create "${VM_NAME}-cache" \
  --project="$PROJECT_ID" \
  --zone="$ZONE" \
  --type=pd-balanced \
  --size=50GB

gcloud compute instances create "$VM_NAME" \
  --project="$PROJECT_ID" \
  --zone="$ZONE" \
  --machine-type=c4-highcpu-16 \
  --provisioning-model=SPOT \
  --instance-termination-action=STOP \
  --image-family=ubuntu-2404-lts-amd64 \
  --image-project=ubuntu-os-cloud \
  --boot-disk-size=60GB \
  --disk=name="${VM_NAME}-cache",device-name=nodecute-cache,mode=rw
```

> Cost tip: Stop the VM immediately when idle (or attach an idle-shutdown cron/systemd timer) so \$10/month lasts ~20–24 hours of active `c4-highcpu-16` / `c4-standard-16` Spot compute.

### 2. Mount cache disk & install build toolchain (inside the VM)

```bash
sudo mkfs.ext4 -m 0 -E lazy_itable_init=0,lazy_journal_init=0,discard /dev/disk/by-id/google-nodecute-cache
sudo mkdir -p /mnt/nodecute-cache/ccache
sudo mount -o discard,defaults /dev/disk/by-id/google-nodecute-cache /mnt/nodecute-cache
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

### 4. Enable in repository settings

Set the GitHub Actions repository variable:

- `GCP_SPOT_RUNNER_ENABLED` = `true`

To fall back to GitHub-hosted `ubuntu-24.04` runners at any time, set `GCP_SPOT_RUNNER_ENABLED` to `false` (or remove it).
