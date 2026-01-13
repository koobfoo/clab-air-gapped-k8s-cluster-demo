#!/bin/sh

# Safety confirmation
printf "⚠️  WARNING: This will DESTROY the lab environment and DELETE all persistent data.\n"
printf "⚠️  No responsibility is taken for data loss or system state.\n\n"
printf "Are you sure you want to proceed? Type YES to continue: "
read -r response

if [ "$response" != "YES" ]; then
    echo "❌ Cleanup cancelled."
    exit 1
fi

echo "🧹 Cleaning up environment..."

# 1. Destroy Containerlab topology
if [ -f air-gapped-cluster.clab.yaml ]; then
    sudo clab destroy -t air-gapped-cluster.clab.yaml --cleanup || true
fi

# 2. Remove host bridge
echo "🌉 Removing host bridge (cluster-net)..."
sudo ip link delete cluster-net 2>/dev/null || true

# 3. Remove node data directories (Preserving the artifacts)
echo "🗑️ Removing node data..."
sudo rm -rf ./data/c1 ./data/w1

# 4. Remove generated files if they exist
echo "files..."
for f in controlplane.yaml worker.yaml talosconfig talos-kubeconfig; do
    if [ -f "$f" ]; then
        rm "$f"
        echo "   Deleted $f"
    fi
done

echo "✅ Cleanup complete."
