#!/bin/bash
# ==============================================================================
# GitOps Nexus - GCP Compute Engine Startup Bootstrap Script
# ==============================================================================
# Runs automatically as root on VM boot. Guarded by /var/log/startup_complete.flag
# because GCP re-runs metadata_startup_script on every reboot.
# ==============================================================================

set -euxo pipefail

FLAG_FILE="/var/log/startup_complete.flag"
if [ -f "$FLAG_FILE" ]; then
    echo "Startup provisioning already completed ($FLAG_FILE exists). Skipping."
    exit 0
fi

# Output all logs to console, syslog, and a persistent logfile
exec > >(tee -a /var/log/gitops-startup.log | logger -t gitops-startup -s 2>/dev/console) 2>&1

echo "=============================================================================="
echo " Starting GitOps Nexus GCP Host Provisioning: $(date -u)"
echo "=============================================================================="

# ------------------------------------------------------------------------------
# 1. Automated Swapfile Configuration (OOM Safety Buffer)
# ------------------------------------------------------------------------------
SWAP_SIZE_GB="${swap_size_gb}"
if [ -z "$SWAP_SIZE_GB" ]; then
    SWAP_SIZE_GB=2
fi

if ! grep -q '/swapfile' /etc/fstab; then
    echo "Creating a $${SWAP_SIZE_GB}GB swapfile..."
    fallocate -l "$${SWAP_SIZE_GB}G" /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=$((SWAP_SIZE_GB * 1024))
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    echo '/swapfile none swap sw 0 0' >> /etc/fstab

    sysctl vm.swappiness=10
    echo 'vm.swappiness=10' >> /etc/sysctl.d/99-swap.conf
    sysctl vm.vfs_cache_pressure=50
    echo 'vm.vfs_cache_pressure=50' >> /etc/sysctl.d/99-swap.conf
    echo "Swapfile initialized successfully."
else
    echo "Swapfile already exists. Skipping creation."
fi

# ------------------------------------------------------------------------------
# 2. System Package Updates & Utilities
# ------------------------------------------------------------------------------
echo "Updating system package repositories..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get upgrade -y
apt-get install -y \
    ca-certificates \
    curl \
    gnupg \
    lsb-release \
    git \
    wget \
    htop \
    ufw \
    net-tools \
    unzip

# ------------------------------------------------------------------------------
# 3. Docker Engine & Docker Compose Plugin Installation
# ------------------------------------------------------------------------------
echo "Installing Docker Engine and Docker Compose Plugin..."
if ! command -v docker &> /dev/null; then
    curl -fsSL https://get.docker.com -o get-docker.sh
    sh get-docker.sh
    rm -f get-docker.sh
    apt-get install -y docker-compose-plugin
fi

systemctl enable docker
systemctl start docker

SSH_USER="${ssh_username}"
if [ -z "$SSH_USER" ]; then
    SSH_USER="ubuntu"
fi

if ! id -u "$SSH_USER" &>/dev/null; then
    useradd -m -s /bin/bash "$SSH_USER"
fi
usermod -aG docker "$SSH_USER"

# ------------------------------------------------------------------------------
# 4. Host Firewall Hardening (UFW)
# ------------------------------------------------------------------------------
echo "Configuring UFW Firewall..."
ufw default deny incoming
ufw default allow outgoing

ufw allow 22/tcp comment 'SSH Access'
ufw allow 80/tcp comment 'HTTP (Certbot & Web)'
ufw allow 443/tcp comment 'HTTPS (TLS Proxy)'
# Allow all Docker bridge subnets (172.16.0.0/12 covers 172.17-172.31) to reach K3s API
ufw allow from 172.16.0.0/12 to any port 6443 comment 'Allow Docker bridges to K3s'

ufw --force enable

# ------------------------------------------------------------------------------
# 5. K3s Installation (Lightweight Kubernetes)
# ------------------------------------------------------------------------------
echo "Installing K3s Kubernetes Engine..."
curl -sfL https://get.k3s.io | sh -s - --disable traefik --disable local-storage

export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
echo "Waiting for K3s API server to become ready..."
for i in $(seq 1 30); do
    if kubectl get nodes &>/dev/null; then
        echo "K3s is ready!"
        break
    fi
    sleep 2
done

# Create sandbox namespace, ResourceQuota, LimitRange, and RBAC
cat <<'EOF' | kubectl apply -f -
apiVersion: v1
kind: Namespace
metadata:
  name: gitops-sandboxes
  labels:
    app.kubernetes.io/part-of: gitops-nexus
    environment: sandbox
---
apiVersion: v1
kind: ResourceQuota
metadata:
  name: sandbox-quota
  namespace: gitops-sandboxes
spec:
  hard:
    pods: "20"
    requests.cpu: "4"
    requests.memory: "4Gi"
    limits.cpu: "8"
    limits.memory: "8Gi"
---
apiVersion: v1
kind: LimitRange
metadata:
  name: sandbox-limit-range
  namespace: gitops-sandboxes
spec:
  limits:
    - type: Container
      default:
        cpu: "500m"
        memory: "512Mi"
      defaultRequest:
        cpu: "100m"
        memory: "128Mi"
      max:
        cpu: "2"
        memory: "2Gi"
      min:
        cpu: "50m"
        memory: "64Mi"
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: gitops-sandbox-controller
  namespace: gitops-sandboxes
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: gitops-sandbox-manager
  namespace: gitops-sandboxes
rules:
  - apiGroups: [""]
    resources: ["pods", "pods/log", "pods/exec", "pods/status"]
    verbs: ["get", "list", "watch", "create", "delete", "patch"]
  - apiGroups: [""]
    resources: ["events"]
    verbs: ["get", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: gitops-sandbox-manager-binding
  namespace: gitops-sandboxes
subjects:
  - kind: ServiceAccount
    name: gitops-sandbox-controller
    namespace: gitops-sandboxes
roleRef:
  kind: Role
  name: gitops-sandbox-manager
  apiGroup: rbac.authorization.k8s.io
EOF

# ------------------------------------------------------------------------------
# 6. Application Directory & Docker-accessible Kubeconfig
# ------------------------------------------------------------------------------
APP_DIR="${app_dir}"
if [ -z "$APP_DIR" ]; then
    APP_DIR="/opt/gitops-nexus"
fi

echo "Creating application directory at $APP_DIR..."
mkdir -p "$APP_DIR"
chown -R "$SSH_USER:$SSH_USER" "$APP_DIR"

# Replace 127.0.0.1 with 172.17.0.1 (Docker bridge gateway) so containers can reach K3s
cp /etc/rancher/k3s/k3s.yaml "$APP_DIR/k3s-docker.yaml"
sed -i 's/127.0.0.1/172.17.0.1/g' "$APP_DIR/k3s-docker.yaml"
chmod 644 "$APP_DIR/k3s-docker.yaml"

# ------------------------------------------------------------------------------
# 7. Completion Flag
# ------------------------------------------------------------------------------
touch "$FLAG_FILE"
echo "=============================================================================="
echo " Host Provisioning Complete at $(date -u)"
echo " Server is ready for GitOps Nexus deployment."
echo "=============================================================================="
