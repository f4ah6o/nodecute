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
   - Enables `CCACHE_COMPRESS=1`, `CCACHE_COMPRESSLEVEL=1`, and `CCACHE_BASEDIR=$RUNNER_TEMP/node-src`.
   - Hosted runner cache keys now include shared `restore-keys` across profiles (`ccache-moonbit-v26.15.0-gcc13-shared-<patch_hash>-`) so patch updates reuse object files across profiles.
   - On self-hosted runners with `/mnt/nodecute-cache/ccache` mounted and writable, the workflow skips `actions/cache` and uses the local persistent disk with `CCACHE_MAXSIZE=12G`.

## Minimal GCP Setup (Ubuntu 24.04, GCC 13.3)

### 1. Create the Spot VM

Run the lifecycle script from the repository root. It provisions a
`c3d-standard-16` Spot VM with gVNIC, a 40 GB `pd-balanced` boot disk and
no attached service account. Disk charges continue while the VM is stopped.

```bash
export PROJECT_ID=<your-gcp-project-id>
export ZONE=us-central1-a
export VM_NAME=nodecute-ci-c3d
scripts/gcp_runner_vm.sh create
gcloud compute ssh "$VM_NAME" --project="$PROJECT_ID" --zone="$ZONE"
```

### 2. Check provisioning on the VM

Wait for the startup script to finish. It installs the compiler toolchain and
creates the local Git mirror and ccache parent directory for the dedicated
`nodecute` account. The first job populates both caches.

```bash
sudo journalctl -u google-startup-scripts.service -b --no-pager
df -h /
sudo -u nodecute test -w /mnt/nodecute-cache/ccache
```

### 3. Register the GitHub Actions runner

Use **Settings → Actions → Runners → New self-hosted runner** (Linux x64).
Download and verify the runner under `/home/nodecute/actions-runner` as
`nodecute`. Run the interactive configuration as that account and supply
the short-lived registration token at the prompt. Use the VM name and add
the `gcp-spot` label. From the runner directory, install the service as root:

```bash
sudo ./svc.sh install nodecute
sudo ./svc.sh start
```

The startup script installs a cron check every minute. It refreshes the
activity timestamp while `Runner.Worker` is running and shuts the VM down
after five minutes since the last observed activity. Allow for polling
and OS shutdown time. SSH sessions do not keep the VM running.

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
| `GCP_ZONE` / `GCP_VM_NAME` | set to `us-central1-a` / `nodecute-ci-c3d` (also used by the lifecycle script as defaults) |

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
