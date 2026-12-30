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

**Cost:** K3s needs extra rules for its pod and service networks. They will come with K3s in part 2.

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

## What the lint checks do and do not prove

**Choice:** yamllint, a syntax check, and ansible-lint with its strictest profile, `production`.

**Why:** They are quick and catch mistakes such as missing file modes or tasks that always report a change.

**Cost:** They never run the playbook on a server. Passing them does not prove that it works.
