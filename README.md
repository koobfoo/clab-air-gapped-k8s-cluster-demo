# Air-Gapped Kubernetes Blueprint

This repository provides a reference implementation for a fully air-gapped Kubernetes bootstrap. It demonstrates a zero-dependency deployment of Talos Linux and Cilium within a Containerlab environment, utilizing an OCI registry for all artifacts.

---

## Architecture

![Air-Gapped Architecture](./architecture.png)

- **Zot-Registry**: An OCI registry container (`busybox:glibc`) serving artifacts within the air-gapped network.
- **Talos Linux**: Security-first, immutable OS nodes configured to pull from local Zot registry.
- **Cluster-Net**: Linux Bridge networking.

---

## Prerequisites

Ensure you have the following tools installed:

*   **[Docker](https://docs.docker.com/engine/install/)**: Container runtime.
*   **[Containerlab](https://containerlab.dev/install/)**: For orchestration.
*   **[talosctl](https://docs.siderolabs.com/omni/getting-started/how-to-install-talosctl)**: To interact with Talos nodes.
*   **[kubectl](https://kubernetes.io/docs/tasks/tools/)**: Kubernetes command-line tool.
*   **[Helm](https://helm.sh/docs/intro/install/)**: For rendering manifests.
*   **[Skopeo](https://github.com/containers/skopeo/blob/main/install.md)**: For mirroring container images.
*   **curl**: For downloading binaries.

---

## Quick Start

### 1. Prepare Artifacts (Online Phase)

Start by cloning the repository:
```bash
git clone https://github.com/koobfoo/clab-air-gapped-k8s-cluster-demo.git
cd clab-air-gapped-k8s-cluster-demo
```

Run this on a machine with internet access. It downloads the Zot binary, mirrors OCI images, renders manifests, and pre-pulls Docker bases:
```bash
./prepare_artifacts.sh
```

Without looking into the script, here is a list of the images Zot will mirror:

* registry.k8s.io/kube-apiserver

* registry.k8s.io/kube-controller-manager

* registry.k8s.io/kube-scheduler

* registry.k8s.io/kube-proxy

* registry.k8s.io/etcd

* registry.k8s.io/coredns/coredns

* registry.k8s.io/pause

* ghcr.io/siderolabs/kubelet

* quay.io/cilium/cilium

* quay.io/cilium/operator-generic

* quay.io/cilium/cilium-envoy

* nginx

### 2. Deploy Cluster (Offline Phase)
Make sure you have now unplugged and run this in the air-gapped environment (requires existence of the `./data/artifacts` bundle):
```bash
./deploy_cluster.sh
```

This script will create the Zot Registry and mirror the container images on `172.16.1.3:5000`.

Next, it will configure Talos Linux to pull images from the Zot registry.

The Talos nodes will need a CNI to be `Ready`, therefore Cilium will be deployed via a `yaml` manifest that was created via the `prepare_artifacts.sh` script.

Finally, an NGINX deployment will be created as a smoke test.

### 3. Cleanup
To destroy the lab and clear node data (preserving the artifact bundle):
```bash
./cleanup_cluster.sh
```

---

## Validated Outcome

Upon completion, the deployment script automatically verifies the cluster health:
1. **Control Plane Readiness**: `talos-c1` initialized and healthy.
2. **Worker Registration**: `talos-w1` joined and Ready.
3. **CNI Connectivity**: Cilium v1.18.5 installed and healthy.
4. **Smoke Test**: An **Nginx** deployment is automatically pulled from the local registry, deployed, and verified as `Available`.

As always, the code is the documentation if you would like to know more.
