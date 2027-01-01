#!/usr/bin/env bash
# Runs both playbooks against the machine this script is on, then checks the result.
# It changes SSH, the firewall and more. Only use it on a disposable machine.
set -euo pipefail

if [ "${DISPOSABLE_MACHINE:-}" != "yes" ]; then
  echo "This reconfigures the whole machine. Set DISPOSABLE_MACHINE=yes to confirm." >&2
  exit 1
fi

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
address=$(hostname -I | awk '{print $1}')
branch=under-test

step() { printf '\n=== %s\n' "$*"; }
fail() { echo "FAILED: $*" >&2; exit 1; }
kubectl() { sudo /usr/local/bin/kubectl "$@"; }

# retry SECONDS DESCRIPTION COMMAND...
retry() {
  local end=$((SECONDS + $1)) what=$2
  shift 2
  until "$@" >"$work/retry.log" 2>&1; do
    if [ "$SECONDS" -ge "$end" ]; then
      cat "$work/retry.log"
      fail "$what"
    fi
    sleep 5
  done
  echo "ok: $what"
}

show_state() {
  local code=$?
  if [ "$code" -ne 0 ]; then
    step "State at the time of the failure"
    kubectl get pods --all-namespaces || true
    kubectl --namespace argocd get applications || true
    kubectl --namespace argocd get applications -o 'jsonpath={range .items[*]}{.metadata.name}: {.status.conditions}{"\n"}{end}' || true
    kubectl --namespace argocd logs deployment/argocd-repo-server --tail=200 | grep -i error | tail -n 10 || true
    echo "Git server:"
    tail -n 20 "$work/git-server.log" || true
    df -h / || true
    kubectl get events --all-namespaces --field-selector type=Warning | tail -n 30 || true
  fi
  if [ -n "${git_server:-}" ]; then kill "$git_server" || true; fi
  exit "$code"
}
trap show_state EXIT

step "Prepare a key, an SSH server and a Git server"
# GitHub's machines come with their own kubectl, which a fresh server would not have.
sudo rm -f /usr/local/bin/kubectl
sudo apt-get update -qq
sudo apt-get install -y -qq openssh-server >/dev/null
sudo systemctl start ssh
ssh-keygen -q -t ed25519 -N '' -f "$work/key"
sudo install -d -m 700 /root/.ssh
cat "$work/key.pub" | sudo tee -a /root/.ssh/authorized_keys >/dev/null
mkdir -p ~/.ssh
ssh-keyscan "$address" >>~/.ssh/known_hosts 2>/dev/null
mkdir "$work/git"
git clone -q --bare "$repo" "$work/git/dapur-ops.git"
git -C "$work/git/dapur-ops.git" branch -f "$branch" "$(git -C "$repo" rev-parse HEAD)"
# Argo CD cannot read a repository whose default branch does not exist.
git -C "$work/git/dapur-ops.git" symbolic-ref HEAD "refs/heads/$branch"
git clone -q --branch "$branch" "$work/git/dapur-ops.git" "$work/checkout"
git -C "$work/checkout" config user.name test
git -C "$work/checkout" config user.email test@example.invalid
python3 "$repo/tests/git-server.py" "$work/git" 9418 2>"$work/git-server.log" &
git_server=$!
login() { ssh -i "$work/key" -o BatchMode=yes "$@"; }

cat >"$work/vars.yml" <<EOF
ansible_host: $address
ansible_ssh_private_key_file: $work/key
admin_public_key_file: $work/key.pub
argocd_repo_url: http://$address:9418/dapur-ops.git
argocd_repo_branch: $branch
EOF
play() {
  (cd "$repo/ansible" && ansible-playbook -i inventory/hosts.example.yml -e "@$work/vars.yml" "$@") | tee "$work/play.log"
}

step "The repository in the settings can be read without a login"
settings=$repo/ansible/roles/argocd/defaults/main.yml
public_url=$(sed -n 's/^argocd_repo_url: //p' "$settings")
public_branch=$(sed -n 's/^argocd_repo_branch: //p' "$settings")
GIT_TERMINAL_PROMPT=0 git -C / -c credential.helper= ls-remote --exit-code "$public_url" "refs/heads/$public_branch" ||
  fail "Argo CD could not read $public_url"

step "Create the user"
play playbooks/bootstrap.yml

step "Configure the server"
play playbooks/site.yml

step "Run again: nothing may change"
play playbooks/site.yml
grep -Eq 'changed=0 .*failed=0' "$work/play.log" || fail "the second run changed something"

step "SSH"
[ "$(login "ops@$address" id -un)" = ops ] || fail "key login"
if login "root@$address" true 2>/dev/null; then fail "root can log in"; fi
login -o PubkeyAuthentication=no -o PreferredAuthentications=password "ops@$address" true 2>"$work/ssh.log" && fail "login without key"
grep -q 'Permission denied (publickey)' "$work/ssh.log" || fail "passwords are still offered"
echo "ok: only the key works"

step "Applications arrive from Git"
refresh() {
  kubectl --namespace argocd annotate --overwrite applicationset apps argocd.argoproj.io/application-set-refresh=true >/dev/null
  # Only saves waiting time. It fails if Argo CD removes an application at the same moment.
  kubectl --namespace argocd annotate --overwrite applications --all argocd.argoproj.io/refresh=normal >/dev/null || true
}
push() { git -C "$work/checkout" add -A && git -C "$work/checkout" commit -qm "$1" && git -C "$work/checkout" push -q && refresh; }
healthy() { kubectl --namespace argocd get application "$1" --no-headers | grep -E 'Synced +Healthy' >/dev/null; }
for app in "$repo"/kubernetes/apps/*/; do
  retry 900 "$(basename "$app") is healthy" healthy "$(basename "$app")"
done
page() { curl -sf -m 5 "http://$(kubectl --namespace hello get service hello -o 'jsonpath={.spec.clusterIP}')"; }
page_shows() { page | grep "$1" >/dev/null; }
page_shows 'kitchen is open' || fail "hello page"

step "Manual changes are undone, changes in Git are applied"
kubectl --namespace hello scale deployment hello --replicas=0 >/dev/null
one_replica() { [ "$(kubectl --namespace hello get deployment hello -o 'jsonpath={.spec.replicas}')" = 1 ]; }
retry 180 "manual change undone" one_replica
sed -i 's/The kitchen is open/Second version/' "$work/checkout/kubernetes/apps/hello/hello.yaml"
push "Change the page"
retry 300 "new page served" page_shows 'Second version'

step "Dangerous applications are refused"
mkdir -p "$work"/checkout/kubernetes/apps/{evil,kube-system}
cat >"$work/checkout/kubernetes/apps/evil/admin.yaml" <<'EOF'
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata: {name: evil}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: ClusterRole, name: cluster-admin}
subjects: [{kind: ServiceAccount, name: default, namespace: evil}]
EOF
printf 'apiVersion: v1\nkind: ConfigMap\nmetadata: {name: evil}\n' >"$work/checkout/kubernetes/apps/kube-system/evil.yaml"
push "Add dangerous applications"
app_says() { kubectl --namespace argocd get application "$1" -o jsonpath='{.status}' | grep "$2" >/dev/null; }
retry 300 "cluster admin rights refused" app_says evil 'not permitted in project'
retry 300 "system namespace refused" app_says kube-system 'do not match any of the allowed destinations'
if kubectl get clusterrolebinding evil 2>/dev/null; then fail "evil role was created"; fi
if kubectl --namespace kube-system get configmap evil 2>/dev/null; then fail "evil configmap was created"; fi
if kubectl --namespace hello run bad --image=busybox --privileged --dry-run=server 2>"$work/pod.log"; then fail "privileged pod allowed"; fi
grep -q 'violates PodSecurity' "$work/pod.log" || fail "privileged pod refused for another reason"
echo "ok: privileged pod refused"
rm -r "$work"/checkout/kubernetes/apps/{evil,kube-system}
push "Remove dangerous applications"
app_gone() { ! kubectl --namespace argocd get application "$1" 2>/dev/null; }
# Argo CD first finishes its retries of the refused deployment, which takes five minutes.
retry 600 "removed folder removes the application" app_gone evil

step "Only SSH is reachable from outside"
# A separate network namespace acts as another computer.
sudo ip netns add outside
sudo ip link add dapur0 type veth peer name dapur1 netns outside
sudo ip addr add 192.0.2.1/24 dev dapur0
sudo ip link set dapur0 up
sudo ip -n outside addr add 192.0.2.2/24 dev dapur1
sudo ip -n outside link set dapur1 up
reachable() { sudo ip netns exec outside timeout 5 bash -c "exec 3<>/dev/tcp/192.0.2.1/$1" 2>/dev/null; }
reachable 22 || fail "SSH is not reachable"
for port in 80 443 6443 9100 10250; do
  if reachable "$port"; then fail "port $port is open"; fi
done
echo "ok: 22 open; 80, 443, 6443, 9100 and 10250 closed"

for check in "$repo"/tests/checks/*.sh; do
  # shellcheck source=/dev/null
  source "$check"
done

step "All checks passed"
kubectl get pods --all-namespaces
kubectl top pods --all-namespaces --sum || true
