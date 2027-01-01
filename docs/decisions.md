# Decisions

Each entry gives the choice, the reason, and what it costs.

## Two playbooks instead of one

**Choice:** `bootstrap.yml` creates the user. `site.yml` does everything else, connected as that user.

**Why:** Root login gets disabled, so a single playbook that starts as root would fail on its second run. Splitting
them keeps `site.yml` repeatable. It also means hardening cannot start unless the new user can already log in.

**Cost:** One extra command on a new server.

## Test the key on a new connection

**Choice:** Before and after the SSH change, Ansible logs in with `ControlPath=none` and public key authentication only.

**Why:** Ansible normally reuses an open connection. That connection survives an SSH reload, so an ordinary task would
succeed even when nobody new could log in. A password login could also hide a broken key.

## A rollback timer on the server

**Choice:** `systemd-run` schedules a restore of the old settings before the new ones are written. A successful login
cancels it.

**Why:** If the new settings block Ansible, Ansible cannot connect to undo them. The server has to recover by itself.
Network engineers use the same idea when a router change reverts unless it is confirmed.

**Cost:** More moving parts than simply editing a file. The timer covers only SSH settings, not the firewall. It also
does not survive a reboot, so do not reboot during those three minutes.

## SSH settings in a file starting with `00-`

**Choice:** Write `/etc/ssh/sshd_config.d/00-dapur-ops.conf` and leave the main file alone.

**Why:** For most settings, sshd keeps the first value it reads. Cloud images often ship `50-cloud-init.conf` with
passwords enabled, which would beat a file named `99-`. The playbook also reads `sshd -T`, which shows the settings in
effect, instead of trusting the file it wrote.

## Passwordless sudo for a key-only user

**Choice:** The user has no password and can use sudo without one.

**Why:** Automation needs no stored sudo password, so there is none to leak. Protection comes from the SSH key and its
passphrase.

**Cost:** Anyone who gets the key gets root. A team or a higher-risk server should require a sudo password or use
short-lived SSH certificates.

## Firewall: allow SSH first, and detect the port

**Choice:** ufw, with the SSH rule added before the default deny. The port comes from `SSH_CONNECTION`.

**Why:** The order avoids blocking ourselves. Reading the real port also works when SSH does not use port 22.
ufw is Ubuntu's standard tool and easy to read.

**Cost:** K3s needs an extra rule and can bypass ufw for published ports. See the K3s entries below.

## SSH stays on its current port

**Why:** Another port reduces log noise but does not stop an attacker, and recent Ubuntu versions take the port from a
systemd socket, which adds another way to get locked out.

## No fail2ban

**Why:** It mainly slows password guessing, and passwords are off. It could also ban the control machine.

## Automatic updates, manual reboots

**Choice:** Security updates install themselves. The playbook reports a pending reboot but does not perform it.

**Why:** With one server, a reboot is downtime, so a person should choose the moment.

**Cost:** Kernel fixes wait for that reboot.

## Pinned versions

**Choice:** Python tools have exact versions and GitHub Actions are pinned to commits.

**Why:** A check that passed yesterday should not fail today because a tool changed. A Git tag can be moved to different
code, but a commit cannot. The full `ansible` package bundles its collections, so one pin covers them all.

**Cost:** Updates must be made on purpose.

## K3s instead of full Kubernetes

**Why:** K3s is a certified Kubernetes distribution in one binary, with a small database and storage included. It fits one
small server, and the Kubernetes skills carry over.

**Cost:** One server is a single point of failure. If it is down, everything is down.

## K3s from a pinned, verified release

**Choice:** Ansible downloads one exact release and compares it with a checksum stored in this repository. The systemd
service is a file here too.

**Why:** The usual `curl | sh` installer runs whatever script the site serves that day, as root. Here, every change shows
up in a Git diff. The version comes from the previous minor release line because it has had more patch releases than the
newest one.

**Cost:** Upgrades are manual, and there is no uninstall script. Rebuilding the server is the clean way back.

## The Kubernetes API stays closed

**Choice:** No firewall rule for port 6443. `kubectl` runs over SSH with sudo.

**Why:** The admin credentials give full control of the cluster. SSH is already protected, so it is the only way in.

## One narrow firewall rule for pods

**Choice:** Allow traffic from the pod network only when it arrives on `cni0`, the bridge K3s creates for pods.

**Why:** Pods must reach the Kubernetes API and the kubelet on the server, and K3s recommends allowing the pod network
when ufw is on. Tying the rule to the bridge means outside traffic with a forged pod address does not match it.

**What testing showed:** Pods still got through with the rule removed, because K3s's network policy rules accept their
traffic before ufw sees it. The rule stays so that the setup does not depend on that internal detail.

**Cost:** ufw does not protect the server from its own pods. Limiting them needs Kubernetes network policies.

## Ingress and load balancer off, NodePorts local

**Choice:** Disable Traefik and ServiceLB, and limit NodePorts to `127.0.0.0/8`.

**Why:** Kubernetes forwards published ports before ufw's incoming rules see them. Testing confirmed it: without the
limit, a NodePort was reachable from outside while ufw reported that incoming traffic was denied.

**Cost:** There is no public access yet. A pod that asks for a `hostPort` could still bypass ufw.

## Encrypted Kubernetes Secrets

**Choice:** Turn on `secrets-encryption` from the first install.

**Why:** By default, Secrets are only base64-encoded in the database. Encryption protects a copied database file.

**Cost:** The key is on the same server, so this does not stop someone who has root.

## Check running pods, not the "Available" condition

**Choice:** The playbook waits with `kubectl rollout status`.

**Why:** Testing showed that waiting for `Available` passed while no pod was running. These components allow one
unavailable pod out of one, so Kubernetes calls them available even at zero.

## Ansible installs Argo CD, Argo CD installs the applications

**Choice:** Ansible sets up the server, K3s and Argo CD. Everything in `kubernetes/apps/` is deployed by Argo CD.

**Why:** Something has to install Argo CD before it can work, and Ansible already runs at that point. After that, Argo CD
pulls changes from Git, so no CI system needs the cluster's credentials. It also undoes manual changes in the cluster.

**Cost:** Two tools, with a boundary to remember. Upgrading Argo CD itself means running Ansible.

## One folder per application

**Choice:** An `ApplicationSet` creates one Argo CD application for each folder in `kubernetes/apps/`.

**Why:** Adding an application means adding a folder. The repository address is set in one place, which helps with forks.

**Cost:** Deleting a folder deletes the application and its data. The later database part needs extra protection.

## Limits on what applications may do

**Choice:** An Argo CD project allows only this repository, blocks the `argocd` and `kube-system` namespaces, and allows
no cluster-wide objects except namespaces.

**Why:** Argo CD has full control of the cluster. Without limits, anyone who can change this repository would have it too.

**Cost:** Later parts must widen the list on purpose, for example for the monitoring definitions.

## A smaller Argo CD

**Choice:** Leave out Dex (single sign-on) and the notifications controller.

**Why:** Neither is used, and each one costs memory and needs updates.

## Argo CD starts from stored images

**Choice:** Change `imagePullPolicy` from `Always` to `IfNotPresent`.

**Why:** The official release asks the registry every time a pod starts, so Argo CD could not restart while the registry
is down. Testing without registry access showed this. The version is pinned, so the stored image is the right one.

## The web interface stays private

**Choice:** Argo CD is reached through an SSH tunnel.

**Why:** Its admin account controls the cluster, so it should not have a public login page.

## Plain manifests instead of the big monitoring chart

**Choice:** Prometheus and Grafana as a few readable files, not the `kube-prometheus-stack` Helm chart.

**Why:** The chart is the usual choice for larger clusters. It also brings an operator, many cluster-wide definitions and
hundreds of rules. For one 4 GB server, a small setup is lighter and every line can be explained.

**Cost:** Fewer ready-made dashboards and alerts, and no per-pod details from kube-state-metrics.

## Ansible gives Prometheus its access rights

**Choice:** The one cluster-wide role comes from Ansible. It allows finding the node and reading its metrics, nothing more.

**Why:** Letting Argo CD create cluster-wide roles would let anyone who can change this repository become cluster admin.

## The metrics exporter runs on the server, not in a pod

**Choice:** Install Ubuntu's `prometheus-node-exporter` package.

**Why:** As a pod it would need access to the server's own files and network. As a package, every application namespace
can refuse such pods, and Ubuntu keeps it updated.

## Risky pods are refused

**Choice:** Namespaces that Argo CD creates enforce the `restricted` Pod Security Standard.

**Why:** A privileged pod can take over the server, which would get around all the other limits.

**Cost:** Some ready-made applications will not run unchanged. It is also a safety net, not a wall: an application may
bring its own namespace definition with weaker labels, so changes still need a review.

## Grafana has no login

**Choice:** Everyone who can open Grafana sees it read-only. There is no admin account.

**Why:** Its dashboards come from Git, so nobody needs to edit them, and there is no password to store or leak. Opening
it takes SSH access and sudo, and a network policy keeps other pods away.

**Cost:** Not suitable for a public address or for several people with different rights.

## Monitoring data is limited and protected

**Choice:** Prometheus keeps 15 days or 5 GB, whichever comes first. Its volume is not deleted when it leaves Git.

**Why:** The storage that K3s includes does not enforce volume sizes, so a growing database could fill the whole disk.

**Cost:** If the server is down, so is its monitoring. Only something outside the server could notice that.

## A backup only counts after it has been restored

**Choice:** Every night one job dumps PostgreSQL, restores the dump into an empty throwaway database and looks for a mark
that it wrote just before the dump. Only then does the file get its final name.

**Why:** Many teams find out that their backups are broken on the day they need them. The mark proves that the data is
from this run. Old backups are deleted only after a newer one has passed.

**Cost:** The restore needs extra time, memory and disk every night. It proves that the dump can be restored, not that
every value in it is right.

## The backup reports success, and silence raises the alarm

**Choice:** Prometheus reads the time of the last verified backup and warns when it is older than 26 hours.

**Why:** A job that never starts cannot report its own failure. The age of the last success covers every kind of failure.

## The database password is made on the server

**Choice:** Ansible creates a random password directly in the cluster, once. It is never shown or copied.

**Why:** Nothing secret can end up in Git. K3s stores it encrypted.

**Cost:** A rebuilt server gets a new password. That is fine: backups do not depend on it.

## Backups are still on the same server

**Choice:** Keep seven days on a separate volume of the same disk for now.

**Why:** It covers the most common accident, deleted or changed data, without needing a paid account.

**Cost:** It does not cover losing the server. A copy somewhere else is the most important next step.

## A full server test on every change

**Choice:** GitHub builds a new Ubuntu 22.04 and 24.04 machine for each pull request that touches the setup, runs both
playbooks and checks the result, including attacks that must fail and a real restore.

**Why:** Lint checks cannot show that a server works. These machines are thrown away, so the test may change anything.

**Cost:** Each run takes far longer than the lint checks and uses the account's free minutes while the repository is
private. GitHub's machines also have more memory and preinstalled software than a small rented server.

## Leaked secrets are searched in the whole history

**Choice:** `gitleaks` reads every commit, not only the latest files.

**Why:** Deleting a password in a new commit does not remove it from Git. A leaked secret must be replaced.

## Updates arrive as pull requests

**Choice:** Dependabot looks for new versions monthly. K3s, Argo CD and new major versions of PostgreSQL and
Ansible stay manual.

**Why:** Pinned versions are safe only if someone updates them. The exceptions need steps beyond changing a
number.

## What the lint checks do and do not prove

**Choice:** yamllint, a syntax check, and ansible-lint with its strictest profile, `production`.

**Why:** They are quick and catch mistakes such as missing file modes or tasks that always report a change.

**Cost:** They never run the playbook on a server. Passing them does not prove that it works.
