#!/bin/sh

# Exit on error
set -e

echo "🚀 Starting Full Cluster Deployment..."

# --- 0. Validation Phase ---
# Ensure Air-Gap bundle is present and not empty
echo "🔍 Validating Air-Gap bundle..."
BUNDLE_READY=true

if [ ! -f data/artifacts/zot ]; then
    echo "❌ Missing: Zot binary"
    BUNDLE_READY=false
fi

if [ ! -d data/artifacts/oci ] || [ -z "$(ls -A data/artifacts/oci 2>/dev/null)" ]; then
    echo "❌ Missing or Empty: OCI image directory"
    BUNDLE_READY=false
fi

# Ensure base images exist in Docker cache
for img in "busybox:glibc" "ghcr.io/siderolabs/talos:latest"; do
    if ! docker image inspect "$img" >/dev/null 2>&1; then
        echo "❌ Missing: Docker image $img from local cache"
        BUNDLE_READY=false
    fi
done

if [ "$BUNDLE_READY" = "false" ]; then
    echo "⚠️  Air-Gap bundle is incomplete in ./data/artifacts/"
    echo "Please run ./prepare_artifacts.sh on a machine with internet access first."
    exit 1
fi
echo "✅ Bundle validation passed."

# --- 1. Infrastructure Setup ---
echo "📁 Preparing directories and configs..."
# Create host bridge for the internal cluster network (Shared L2)
echo "🌉 Creating host bridge (cluster-net)..."
sudo ip link add cluster-net type bridge || true
sudo ip link set cluster-net up

for node in c1 w1; do
    for dir in run system tmp state var cni kube kube-libexec opt; do
        mkdir -p "data/$node/$dir"
    done
done

# Note: Consolidation for air-gap bundle
mkdir -p data/artifacts/oci

# Always write/update the config to ensure paths are correct
cat <<EOF > data/artifacts/config.json
{
    "distSpecVersion": "1.1.0",
    "storage": { "rootDirectory": "/opt/zot/oci" },
    "http": { "address": "0.0.0.0", "port": "5000" },
    "extensions": {
        "ui": { "enable": false }
    },
    "log": { "level": "debug" }
}
EOF

echo "🌐 Deploying Containerlab topology..."
sudo clab deploy -t air-gapped-cluster.clab.yaml --reconfigure

# --- 2. Services Configuration (Zot Registry) ---
echo "⚙️ Setting up Registry (Zot)..."

docker exec clab-air-gapped-cluster-zot-registry sh -c '
    # Set IP for secondary network (Shared eth1)
    ip addr add 172.16.1.3/24 dev eth1 || true
    ip link set eth1 up
    # Ensure any old process is killed
    killall zot 2>/dev/null || true
    # Start Zot in the background
    /opt/zot/zot serve /opt/zot/config.json > /opt/zot/zot.log 2>&1 &
'

echo "⏳ Waiting for Zot Registry to be healthy..."
# We use the fixed mgmt IP for the initial health check
ZOT_IP="172.20.20.20"
until curl -s "http://$ZOT_IP:5000/v2/" > /dev/null 2>&1; do
    printf "."
    sleep 2
done
echo "✅ Zot is healthy at $ZOT_IP:5000"

# --- 3. Kubernetes Bootstrap ---
echo "☸️ Bootstrapping Kubernetes (Talos)..."

# Fixed IPs as defined in clab.yaml
export TALOS_C1="172.20.20.10"
export TALOS_W1="172.20.20.11"

echo "📍 Static IPs: Control Plane=$TALOS_C1, Worker=$TALOS_W1"

echo "⚙️ Generating Talos configurations..."
# Generate base config
talosctl gen config air-gapped-cluster "https://$TALOS_C1:6443" --force

echo "☁️ Applying configuration to nodes with specific patches..."
talosctl apply-config --insecure --nodes "$TALOS_C1" --file controlplane.yaml --config-patch @talos-c1-patch.yaml
talosctl apply-config --insecure --nodes "$TALOS_W1" --file worker.yaml --config-patch @talos-w1-patch.yaml

echo "🛠️ Bootstrapping the cluster..."
until talosctl bootstrap --nodes "$TALOS_C1" --endpoints "$TALOS_C1" --talosconfig ./talosconfig > /dev/null 2>&1; do
    printf "."
    sleep 2
done
echo "✅ Bootstrap initiated."

echo "⏳ Waiting for Kubernetes API to be healthy..."
until talosctl kubeconfig ./talos-kubeconfig --nodes "$TALOS_C1" --endpoints "$TALOS_C1" --talosconfig ./talosconfig > /dev/null 2>&1; do
    printf "."
    sleep 5
done
echo "✅ Kubeconfig retrieved."

export KUBECONFIG=./talos-kubeconfig

echo "⏳ Waiting for nodes to join..."
until [ "$(kubectl get nodes --no-headers 2>/dev/null | wc -l)" -ge 2 ]; do
    printf "."
    sleep 5
done
echo "✅ Nodes joined."

echo "🛰️ Installing Gateway API CRDs (OFFLINE)..."
kubectl apply -f data/artifacts/manifests/gapi-gatewayclasses.yaml
kubectl apply -f data/artifacts/manifests/gapi-gateways.yaml
kubectl apply -f data/artifacts/manifests/gapi-httproutes.yaml
kubectl apply -f data/artifacts/manifests/gapi-referencegrants.yaml
kubectl apply -f data/artifacts/manifests/gapi-grpcroutes.yaml

echo "🐝 Installing Cilium v1.18.5 (OFFLINE)..."
# We now use the manifest rendered by 'helm template' during the online phase
kubectl apply -f data/artifacts/manifests/cilium.yaml

echo "⏳ Waiting for Cilium to be Ready..."
kubectl wait --for=condition=Ready pod --all -n kube-system --timeout=300s

echo "🧪 Running Smoke Test (Nginx)..."
kubectl create deployment nginx --image=nginx:latest --port=80 || true
kubectl expose deployment nginx --type=NodePort --port=80 || true

echo "⏳ Waiting for Nginx to be Ready..."
kubectl wait --for=condition=Available deployment/nginx --timeout=120s

echo "🎉 Deployment & Smoke Test Complete!"
kubectl get nodes -o wide
kubectl get pods -A
