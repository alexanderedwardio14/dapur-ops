# dapur-ops

[![Lint](https://github.com/alexanderedwardio14/dapur-ops/actions/workflows/lint.yml/badge.svg)](https://github.com/alexanderedwardio14/dapur-ops/actions/workflows/lint.yml)

A small, production-minded platform on one Ubuntu server, built in stages: from a fresh machine to a monitored
Kubernetes cluster with tested database backups.

*Dapur* is Indonesian for "kitchen". The playbooks are the recipes, K3s is the kitchen, and Grafana watches the oven.

## Status

| Part | What it covers | Status |
| --- | --- | --- |
| 1 | Ansible server setup and hardening | Built and tested |
| 2 | K3s, installed and checked by the same playbook | Built and tested |
| 3 | Argo CD, deploying the applications in this repository | Built and tested |
| 4 | Prometheus and Grafana, deployed by Argo CD | Built and tested |
| 5 | PostgreSQL with a nightly backup that is restored as a test | Built and tested |
| 6 | Checks for code, manifests, alert rules, leaked secrets and the whole server | Built |
| - | Alert messages, backups outside the server, public access with HTTPS | Planned |

**What is tested on every pull request that touches the setup:** GitHub creates new Ubuntu 22.04 and 24.04 machines,
runs both playbooks and checks that:

- a second run changes nothing, root and password logins are refused, and only SSH is reachable from outside;
- Argo CD deploys every application, applies a change from Git, undoes a manual change and refuses dangerous apps;
- Prometheus collects all metrics, and an alert fires when a metric source stops;
- a backup is made and restored, and brings back a deleted table.

**What was tested by hand:** on virtual machines made from Ubuntu's official images, the hardening and K3s storage
survived a reboot, and a server with deliberately broken SSH settings restored access by itself (with a shorter timer of
75 seconds). In a local K3s container, the database and monitoring history survived a restart, and the data stayed when
the database folder was removed from Git.

**What was not tested:** a server at a hosting provider, a server with only 4 GB of memory running everything, Argo CD
reading this repository from GitHub, the nightly schedule itself, upgrades of K3s or Argo CD, and Ubuntu releases newer
than 24.04, which the playbook accepts.

## What the playbooks do

`bootstrap.yml` runs once with the account your provider gave you. It creates one regular user with sudo and installs
your public key. It disables nothing.

`site.yml` runs as that user, as often as you like:

1. **base**: upgrades packages and enables automatic security updates.
2. **firewall**: allows SSH, then denies other incoming traffic.
3. **ssh_hardening**: turns off root login and password login, with the lockout protection below.
4. **k3s**: installs a pinned K3s release and waits until its system components run.
5. **database_secret**: creates a random database password on the server, once. It never leaves the cluster.
6. **argocd**: installs a pinned Argo CD release and points it at this repository.
7. **monitoring_host**: installs the server metrics exporter and gives Prometheus read access to the node.

Argo CD then deploys Prometheus and Grafana from `kubernetes/apps/monitoring/`, and PostgreSQL with its backup job from
`kubernetes/apps/database/`.

### How SSH lockout is prevented

1. `site.yml` logs in as the new user. If that user cannot log in, nothing runs.
2. Before SSH is changed, a new connection that may use only the key must succeed, and sudo must work in it.
3. A timer starts on the server. It restores the old SSH settings after three minutes unless it is cancelled.
4. The new settings are checked and loaded, and the key-only login is tested again.
5. Only a successful login cancels the timer.

### What K3s exposes

Nothing. The Kubernetes API is not opened in the firewall, the built-in ingress and load balancer are off, and NodePorts
listen only on the server itself. Public access will be added on purpose in a later part.

The reasons behind these and other choices are in [docs/decisions.md](docs/decisions.md).

## Usage

You need a fresh x86_64 Ubuntu server with at least 2 CPU cores and 4 GB of memory that you can reach over SSH, and a control machine with Linux, macOS or WSL and
Python 3.12 or newer.

**1. Install Ansible** on the control machine:

```bash
git clone https://github.com/alexanderedwardio14/dapur-ops.git
cd dapur-ops/ansible
python3 -m venv ../.venv
source ../.venv/bin/activate
pip install -r requirements.txt
```

**2. Create an SSH key**, if you do not have one. Set a passphrase, then load the key into your agent:

```bash
ssh-keygen -t ed25519
ssh-add ~/.ssh/id_ed25519
```

**3. Describe your server.** Put its address in `hosts.yml`, which git ignores:

```bash
cp inventory/hosts.example.yml inventory/hosts.yml
vi inventory/hosts.yml
```

The user is called `ops` by default. To change the name or the key path:

```bash
vi inventory/group_vars/all.yml
```

If your provider already created a regular user such as `ubuntu`, set `admin_user` to that name.

**4. Log in once by hand** and compare the host key fingerprint with the one your provider shows. Ansible refuses
unknown servers. Replace `SERVER_ADDRESS`:

```bash
ssh root@SERVER_ADDRESS
```

If this asks for a password, install your key first with `ssh-copy-id root@SERVER_ADDRESS`.

**5. Create the user:**

```bash
ansible-playbook playbooks/bootstrap.yml
```

If the first account is not root, add `-e bootstrap_user=ubuntu`. If its sudo needs a password, also add
`--ask-become-pass`.

**6. Configure and harden the server.** Keep the SSH session from step 4 open until this succeeds:

```bash
ansible-playbook playbooks/site.yml
```

**7. Set a password for console recovery.** The new user has none, so your provider's web console could not log in if
the network failed. SSH still accepts only the key:

```bash
ssh -t ops@SERVER_ADDRESS 'sudo passwd ops'
```

**8. Look at the cluster.** `kubectl` runs on the server and needs sudo, because the admin credentials are readable only
by root:

```bash
ssh ops@SERVER_ADDRESS 'sudo kubectl get nodes,pods --all-namespaces'
```

**9. Open Argo CD.** Read the generated admin password:

```bash
ssh ops@SERVER_ADDRESS 'sudo kubectl -n argocd get secret argocd-initial-admin-secret -o go-template="{{.data.password | base64decode}}"'
```

Keep this tunnel open, then visit <https://localhost:8080> and log in as `admin`. The browser warns about the
certificate because Argo CD made it itself:

```bash
ssh -L 8080:localhost:8080 ops@SERVER_ADDRESS 'sudo kubectl -n argocd port-forward service/argocd-server 8080:443'
```

Change the password under *User Info*, then delete the generated one:

```bash
ssh ops@SERVER_ADDRESS 'sudo kubectl -n argocd delete secret argocd-initial-admin-secret'
```

**10. Open Grafana.** Keep this tunnel open, then visit <http://localhost:3000>. There is no login: the dashboard is
read-only and only people with SSH access can reach it:

```bash
ssh -L 3000:localhost:3000 ops@SERVER_ADDRESS 'sudo kubectl -n monitoring port-forward service/grafana 3000:3000'
```

Alerts appear on the dashboard only. Nobody gets a message yet; that needs Alertmanager, which is not set up.

To change a dashboard or an alert, edit the files in `kubernetes/apps/monitoring/` and merge them to `main`.

### Backing up and restoring the database

Every night at 02:17 UTC a job dumps the database, restores the dump into an empty throwaway database and checks the
result. Only then does the file count as a backup. Verified backups are kept for seven days. If none succeeds for 26
hours, an alert appears in Grafana. On a new server that alert is active until the first backup, so make one now:

```bash
ssh ops@SERVER_ADDRESS 'sudo kubectl -n database create job first-backup --from=cronjob/postgres-backup'
```

**The backups are on the same server as the database.** They help against deleted data, not against losing the server.

To restore, list the backups first:

```bash
ssh ops@SERVER_ADDRESS 'sudo kubectl -n database exec deploy/postgres -c postgres -- ls -l /backups'
```

This puts every table in the backup back to that moment, so **newer changes in those tables are lost**. If anything
fails, nothing is changed. Replace `latest.dump` to use an older backup:

```bash
ssh ops@SERVER_ADDRESS 'sudo kubectl -n database exec deploy/postgres -c postgres -- pg_restore -U app -d app --clean --if-exists --single-transaction /backups/latest.dump'
```

### Adding an application

Create a folder in `kubernetes/apps/` with Kubernetes manifests and merge it to `main`. Argo CD deploys it into a
namespace with the folder's name. Pods that ask for risky rights, such as
privileged mode, are refused. `hello` is a small example.

Deleting the folder deletes the application **and its data**. Only volumes marked `Prune=false,Delete=false` stay: the
ones for the database, its backups and Prometheus.

Argo CD reads this repository without a login, so the repository must be public. For a fork, set `argocd_repo_url`:

```bash
vi roles/argocd/defaults/main.yml
```

An application that Argo CD refused can stay listed for about five minutes after you remove its folder, because Argo CD
finishes its retries first.

### Upgrading K3s

Change the version and the checksum together, moving one minor version at a time, then run `site.yml` again:

```bash
vi roles/k3s/defaults/main.yml
```

### If Argo CD stays unready after a failed upgrade

Kubernetes does not replace a broken application controller by itself. Delete it, then run `site.yml` again:

```bash
ssh ops@SERVER_ADDRESS 'sudo kubectl -n argocd delete pod argocd-application-controller-0'
```

### If the SSH step fails

Wait three minutes for the timer to restore the old settings, fix the cause, and run `site.yml` again.

## Repository layout

```text
.github/workflows/             Lint checks and the full server test
ansible/
  inventory/                   Example inventory and shared settings
  playbooks/                   bootstrap.yml and site.yml
  roles/                       admin_user, base, firewall, ssh_hardening, k3s, database_secret,
                               argocd, monitoring_host
kubernetes/apps/               One folder per application, deployed by Argo CD
tests/                         Sets up a whole disposable server and checks it
docs/decisions.md              Why it is built this way
```

## Run the checks locally

From the repository root, with the virtual environment active:

```bash
pip install -r requirements-dev.txt
```

```bash
yamllint --strict .
```

```bash
cd ansible && ansible-lint --offline --strict -c ../.ansible-lint.yml
```

With `kubectl` and [kubeconform](https://github.com/yannh/kubeconform) installed, this checks the Kubernetes manifests:

```bash
tests/manifests.sh
```

`tests/integration.sh` sets up a whole server and changes SSH and the firewall on the machine it runs on. Leave it to
GitHub Actions, or use a machine you can throw away.

## Secrets

No passwords, keys or real addresses belong in this repository. The real inventory is ignored by git, and the example
uses an address reserved for documentation.
