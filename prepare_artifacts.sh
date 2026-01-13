#!/bin/sh

# Exit on error
set -e

echo "🌐 Starting Air-Gap Artifact Preparation (Online Phase)..."

# --- Configuration ---
K8S_VER="v1.35.0"
CILIUM_VER="v1.18.5"
GAPI_VER="v1.2.0"

# Host images for Docker cache
LAB_IMAGES="
ghcr.io/siderolabs/talos:latest
busybox:glibc
"

# OCI images to mirror
# Format: "source_image|destination_path|tag"
OCI_IMAGES="
registry.k8s.io/kube-apiserver|kube-apiserver|$K8S_VER
registry.k8s.io/kube-controller-manager|kube-controller-manager|$K8S_VER
registry.k8s.io/kube-scheduler|kube-scheduler|$K8S_VER
registry.k8s.io/kube-proxy|kube-proxy|$K8S_VER
registry.k8s.io/etcd|etcd|v3.6.7
registry.k8s.io/coredns/coredns|coredns/coredns|v1.13.2
registry.k8s.io/pause|pause|3.10.1
ghcr.io/siderolabs/kubelet|siderolabs/kubelet|$K8S_VER
ghcr.io/siderolabs/flannel|siderolabs/flannel|v0.27.4
quay.io/cilium/cilium|cilium/cilium|$CILIUM_VER
quay.io/cilium/operator-generic|cilium/operator-generic-generic|$CILIUM_VER
quay.io/cilium/cilium-envoy|cilium/cilium-envoy|v1.34.12-1765374555-6a93b0bbba8d6dc75b651cbafeedb062b2997716
nginx|library/nginx|latest
"

# Manifests to download
# Format: "URL|local_filename"
MANIFESTS="
https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/$GAPI_VER/config/crd/standard/gateway.networking.k8s.io_gatewayclasses.yaml|gapi-gatewayclasses.yaml
https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/$GAPI_VER/config/crd/standard/gateway.networking.k8s.io_gateways.yaml|gapi-gateways.yaml
https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/$GAPI_VER/config/crd/standard/gateway.networking.k8s.io_httproutes.yaml|gapi-httproutes.yaml
https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/$GAPI_VER/config/crd/standard/gateway.networking.k8s.io_referencegrants.yaml|gapi-referencegrants.yaml
https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/$GAPI_VER/config/crd/standard/gateway.networking.k8s.io_grpcroutes.yaml|gapi-grpcroutes.yaml
"

# --- Execution ---

# 1. Prepare Directory Structure
echo "📁 Preparing bundle directories..."
mkdir -p data/artifacts/oci data/artifacts/manifests

# 2. Pre-pull Lab Infrastructure Images
echo "🐳 Pre-pulling lab infrastructure images..."
for img in $LAB_IMAGES; do
    echo "📥 Pulling $img..."
    docker pull "$img"
done

# 3. Download Zot Binary
if [ ! -f data/artifacts/zot ]; then
    echo "📥 Downloading Zot binary..."
    curl -L https://github.com/project-zot/zot/releases/latest/download/zot-linux-amd64 -o data/artifacts/zot
    chmod +x data/artifacts/zot
else
    echo "✅ Zot binary already present."
fi

# 4. Mirror Images with Skopeo
echo "🛰️  Mirroring images..."
if ! command -v skopeo >/dev/null 2>&1; then
    echo "❌ Error: skopeo is not installed. Please install it with 'sudo apt install skopeo'."
    exit 1
fi

for entry in $OCI_IMAGES; do
    SRC=$(echo "$entry" | cut -d'|' -f1)
    DEST=$(echo "$entry" | cut -d'|' -f2)
    TAG=$(echo "$entry" | cut -d'|' -f3)

    # Ensure nested OCI directory exists
    mkdir -p "data/artifacts/oci/$(dirname "$DEST")"

    if [ ! -d "data/artifacts/oci/$DEST" ]; then
        echo "📥 Mirroring $SRC:$TAG -> $DEST:$TAG..."
        skopeo copy "docker://$SRC:$TAG" "oci:data/artifacts/oci/$DEST:$TAG"
    else
        echo "✅ Image $DEST already mirrored."
    fi
done

# 5. Download Offline Manifests
echo "📄 Downloading manifests..."
for entry in $MANIFESTS; do
    URL=$(echo "$entry" | cut -d'|' -f1)
    FILE=$(echo "$entry" | cut -d'|' -f2)
    OUT_FILE="data/artifacts/manifests/$FILE"

    if [ ! -f "$OUT_FILE" ]; then
        echo "📥 Fetching $FILE..."
        curl -sL "$URL" -o "$OUT_FILE"
    else
        echo "✅ Manifest $FILE already present."
    fi
done

# 6. Render Cilium manifest (Offline-ready)
echo "🐝 Rendering Cilium manifest (v$CILIUM_VER)..."
if ! command -v helm >/dev/null 2>&1; then
    echo "⚠️  Scale-down: Helm not found. Skipping manifest rendering."
else
    helm repo add cilium https://helm.cilium.io/ 2>/dev/null || true
    helm repo update > /dev/null

    # Render with air-gap registry overrides
    helm template cilium cilium/cilium \
        --version "$CILIUM_VER" \
        --namespace kube-system \
        --set image.repository="quay.io/cilium/cilium" \
        --set image.useDigest=false \
        --set operator.image.repository="quay.io/cilium/operator-generic" \
        --set operator.image.useDigest=false \
        --set envoy.image.repository="quay.io/cilium/cilium-envoy" \
        --set envoy.image.useDigest=false \
        --set ipam.mode=kubernetes \
        --set kubeProxyReplacement=true \
        --set securityContext.capabilities.ciliumAgent="{CHOWN,KILL,NET_ADMIN,NET_RAW,IPC_LOCK,SYS_ADMIN,SYS_RESOURCE,DAC_OVERRIDE,FOWNER,SETGID,SETUID}" \
        --set securityContext.capabilities.cleanCiliumState="{NET_ADMIN,SYS_ADMIN,SYS_RESOURCE}" \
        --set cgroup.autoMount.enabled=false \
        --set cgroup.hostRoot=/sys/fs/cgroup \
        --set k8sServiceHost=localhost \
        --set k8sServicePort=7445 \
        --set bgpControlPlane.enabled=true \
        --set gatewayAPI.enabled=true \
        --set gatewayAPI.enableAlpn=true \
        --set gatewayAPI.enableAppProtocol=true \
        > data/artifacts/manifests/cilium.yaml
    echo "✅ Cilium manifest rendered to data/artifacts/manifests/cilium.yaml"
fi

echo "🎉 Air-Gap Bundle COMPLETE in ./data/artifacts/"
echo "You can now run ./deploy_cluster.sh in a completely offline environment."
