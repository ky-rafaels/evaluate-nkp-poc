# Persistent Storage

When NKP builds a cluster on Nutanix AHV, it also installs the Nutanix CSI
driver and a default StorageClass named `nutanix-volume`. Any
`PersistentVolumeClaim` (PVC) that names that class, or names no class at all,
gets a block volume carved out of a Nutanix storage container, as a Volume
Group in Prism Central. This walkthrough explains what that class contains and
then mounts a volume into a Pod to prove that data outlives the Pod.

| File | What it creates |
| --- | --- |
| [`nutanix-volume/namespace.yaml`](./nutanix-volume/namespace.yaml) | The `storage-demo` namespace |
| [`nutanix-volume/pvc.yaml`](./nutanix-volume/pvc.yaml) | A 1Gi `ReadWriteOnce` PVC from `nutanix-volume` |
| [`nutanix-volume/pod.yaml`](./nutanix-volume/pod.yaml) | A busybox Pod that mounts the PVC at `/data` and logs each start, with its node, to it |
| [`nutanix-volume/kustomization.yaml`](./nutanix-volume/kustomization.yaml) | Applies all three |

> Checked against the **NKP 2.19** documentation (Storage: Default Storage
> Providers, Enabling Expansion of Storage Volumes, Change or Manage Multiple
> StorageClasses) and the **Nutanix CSI Volume Driver 3.x** documentation
> (Creating a Storage Class, Creating a Persistent Volume Claim, Hypervisor
> Attached Nutanix Volumes). NKP 2.19 lists `nutanix-csi-driver` 3.9.0 as the
> Nutanix provisioner. Anything the docs don't state is marked
> **(inferred)**.

## Before you start

- A workload cluster (or the management cluster) running on Nutanix AHV,
  for example one built in the
  [Cluster yaml manifests and CAPI walkthrough](../cluster-manifests/README.md).
- `kubectl` pointed at it, for example with `--kubeconfig $WLC_KUBECONFIG`.
- Optional: Prism Central access, to see the Volume Group the PVC creates.

## Step 1: Inspect the default StorageClass

List the classes. `nutanix-volume` should be marked `(default)`:

```sh
kubectl get storageclass
```

```text
NAME                       PROVISIONER       RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION   AGE
nutanix-volume (default)   csi.nutanix.com   Delete          WaitForFirstConsumer   true                   20d
```

Then look at the whole object:

```sh
kubectl get storageclass nutanix-volume -o yaml
```

On NKP 2.19 the class looks like this (from the NKP docs, with
`creationTimestamp`, `uid` and `resourceVersion` removed):

```yaml
allowVolumeExpansion: true
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  annotations:
    storageclass.kubernetes.io/is-default-class: "true"
  name: nutanix-volume
parameters:
  csi.storage.k8s.io/controller-expand-secret-name: nutanix-csi-credentials
  csi.storage.k8s.io/controller-expand-secret-namespace: ntnx-system
  csi.storage.k8s.io/fstype: ext4
  csi.storage.k8s.io/node-publish-secret-name: nutanix-csi-credentials
  csi.storage.k8s.io/node-publish-secret-namespace: ntnx-system
  csi.storage.k8s.io/provisioner-secret-name: nutanix-csi-credentials
  csi.storage.k8s.io/provisioner-secret-namespace: ntnx-system
  description: CSI StorageClass nutanix-volume for <cluster-name>
  flashMode: DISABLED
  hypervisorAttached: ENABLED
  storageContainer: <storage-container-name>
  storageType: NutanixVolumes
provisioner: csi.nutanix.com
reclaimPolicy: Delete
volumeBindingMode: WaitForFirstConsumer
```

### What each field means

| Field | Value | What it does |
| --- | --- | --- |
| `provisioner` | `csi.nutanix.com` | The Nutanix CSI driver handles every PVC for this class. |
| `storageclass.kubernetes.io/is-default-class` | `"true"` | PVCs with no `storageClassName` get this class. |
| `storageType` | `NutanixVolumes` | Each PV is a Nutanix Volume Group (block storage). The other type, `NutanixFiles`, serves NFS shares from Nutanix Files and needs its own class. |
| `storageContainer` | the container chosen at cluster creation | The Prism Element storage container the Volume Groups are created in. Its replication factor, compression and dedup settings apply to every PV. If Prism Central manages several Prism Elements used for volumes, each needs a container with this name. |
| `csi.storage.k8s.io/fstype` | `ext4` | File system the driver formats each volume with. The driver also supports `xfs`. |
| `hypervisorAttached` | `ENABLED` | Attaches the Volume Group to the worker VM through AHV, over the hypervisor's internal network, instead of an in-guest iSCSI session to the Data Services IP. Nutanix describes it as more secure than iSCSI. NKP enables it by default, and the NKP CLI and UI let you turn it off. |
| `flashMode` | `DISABLED` | When `ENABLED`, pins the volume to the flash tier for higher performance. |
| `description` | `CSI StorageClass nutanix-volume for <cluster>` | Text stamped on each Volume Group the driver creates. |
| `csi.storage.k8s.io/*-secret-name` / `-namespace` | `nutanix-csi-credentials` in `ntnx-system` | The Prism Central credentials the driver uses to create, attach and expand volumes. NKP creates this Secret from the credentials you gave at cluster creation. |
| `reclaimPolicy` | `Delete` | Deleting the PVC deletes the PV **and the Volume Group in Nutanix**. Use a class with `Retain` for data that must outlive its claim. |
| `volumeBindingMode` | `WaitForFirstConsumer` | The volume is not created until a Pod using the PVC is scheduled, so the PVC shows `Pending` until then. This is expected. |
| `allowVolumeExpansion` | `true` | Lets you grow a PVC by raising `spec.resources.requests.storage`. Volumes can grow but never shrink. |

**Access modes.** Nutanix Volumes are block devices, so use `ReadWriteOnce`
(read-write from one node), which is what almost every database and stateful
app expects. The CSI docs also list `ReadOnlyMany`. For `ReadWriteMany`
(many Pods on many nodes writing the same files), create a separate
`NutanixFiles` StorageClass backed by Nutanix Files; `nutanix-volume` can't
provide it.

> **Note (inferred):** the NKP 2.19 expansion page says `allowVolumeExpansion`
> is `true` by default on Nutanix AHV, but the YAML example on the same page
> shows `false`. Check your own cluster with the command above. If it is
> `false`, turn it on with
> `kubectl patch sc nutanix-volume -p '{"allowVolumeExpansion":true}'`, and,
> as the NKP docs say, set the matching `allowExpansion` in the `Cluster`
> object's CSI `storageClassConfigs` so the next reconcile does not undo it.

> **Note (inferred):** the StorageClass is generated from the CSI section of
> the cluster's topology variables
> (`addons.csi.providers.nutanix.storageClassConfigs.volume`). The upstream
> Cluster API extension that builds it defaults the file system to `xfs` in
> newer releases, while the NKP 2.19 docs show `ext4`. Trust what
> `kubectl get sc nutanix-volume -o yaml` shows on your cluster.

You can also check the driver itself:

```sh
kubectl get csidriver csi.nutanix.com
kubectl get pods -n ntnx-system          # CSI controller and node Pods
kubectl get secret -n ntnx-system nutanix-csi-credentials
```

## Step 2: Create the PVC and the Pod

```sh
kubectl apply -k storage/nutanix-volume
```

Watch the claim. It is `Pending` until the Pod is scheduled, then it binds:

```sh
kubectl get pvc -n storage-demo -w
```

```text
NAME        STATUS    VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS     AGE
demo-data   Pending                                                                        nutanix-volume   2s
demo-data   Bound     pvc-5b0c...                                1Gi        RWO            nutanix-volume   9s
```

If it stays `Pending` after the Pod is scheduled,
`kubectl describe pvc -n storage-demo demo-data` shows the provisioner's
events. The usual causes are a wrong `storageContainer` name or Prism Central
credentials that expired.

## Step 3: Verify the volume is mounted

```sh
kubectl get pod -n storage-demo storage-demo            # STATUS Running
kubectl exec -n storage-demo storage-demo -- df -h /data
kubectl exec -n storage-demo storage-demo -- cat /data/starts.log
```

`df` shows a roughly 1Gi file system on `/data`, and `starts.log` has one
line. The PV behind the claim names the Nutanix volume:

```sh
kubectl get pv $(kubectl get pvc -n storage-demo demo-data -o jsonpath='{.spec.volumeName}') -o yaml
```

In Prism Central, under **Storage > Volume Groups**, you'll find a Volume
Group for this PV. The CSI driver tags each one with the
`KubernetesClusterUUID` category, so you can filter by cluster. Don't edit its
description: the driver keeps its own metadata there.

## Step 4: Prove the data persists

Delete the Pod, keep the PVC, and create the Pod again:

```sh
kubectl delete pod -n storage-demo storage-demo
kubectl apply -k storage/nutanix-volume
kubectl wait -n storage-demo --for=condition=Ready pod/storage-demo --timeout=3m
kubectl exec -n storage-demo storage-demo -- cat /data/starts.log
```

The log now has two lines, so the file written by the first Pod survived.
Each line names the worker node the Pod ran on. If the two differ, the driver
detached the volume from the first node and attached it to the second, which
is what happens to a stateful app during a node drain or upgrade.

## Step 5 (optional): Expand the volume

Grow the claim from 1Gi to 2Gi:

```sh
kubectl patch pvc -n storage-demo demo-data \
  -p '{"spec":{"resources":{"requests":{"storage":"2Gi"}}}}'
kubectl get pvc -n storage-demo demo-data -w            # CAPACITY becomes 2Gi
kubectl exec -n storage-demo storage-demo -- df -h /data
```

> **Note (inferred):** the CSI driver grows the Volume Group and then the file
> system. If `df` still shows the old size after the PVC reports 2Gi, check
> `kubectl describe pvc -n storage-demo demo-data` for a
> `FileSystemResizePending` condition; deleting and recreating the Pod (as in
> Step 4) completes the resize.

## Going further

- **A class per workload type.** Keep `nutanix-volume` as the default and add
  classes for special cases, for example `reclaimPolicy: Retain` for
  databases, `flashMode: ENABLED` for latency-sensitive apps, or a different
  `storageContainer` with other replication or compression settings. Copy the
  parameters from Step 1 (including the three secret pairs) into a new
  StorageClass with a new name. NKP's docs cover this under "Change or Manage
  Multiple StorageClasses".
- **StatefulSets.** Production databases usually use a StatefulSet with
  `volumeClaimTemplates`, so each replica gets its own `nutanix-volume` PVC.
- **Snapshots and clones.** The Nutanix CSI driver supports `VolumeSnapshot`
  and PVC cloning for Nutanix Volumes, which backup tools build on.

## Clean up

```sh
kubectl delete -k storage/nutanix-volume
```

Because the class's `reclaimPolicy` is `Delete`, removing the PVC also deletes
the PV and its Volume Group in Nutanix, so the data is gone. Check that
nothing is left:

```sh
kubectl get pv | grep storage-demo/demo-data || echo "PV removed"
```
