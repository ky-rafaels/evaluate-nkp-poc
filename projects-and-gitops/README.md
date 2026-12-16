# Projects and GitOps: Deploy httpbin from Git with an NKP Project

This walkthrough shows how an application team uses an **NKP Project** and its
**Continuous Deployment (CD)** tab to deploy an app straight from Git. You will
create a Project in the NKP UI, point a GitOps Source at this repository's
[`sample-apps/httpbin`](../sample-apps/httpbin/) directory, and watch Flux roll
the app out to a workload cluster.

It mirrors how teams adopt NKP in production: the platform team owns
Workspaces and clusters, and each application team gets a Project (a
namespace that is federated across one or more clusters) that it fills from
its own Git repository, with no `kubectl apply` in the delivery path.

> Checked against the **NKP 2.19** documentation (Projects, Continuous
> Deployment, Creating the GitOps Source, Deploying a Sample Application from
> NKP GitOps). UI labels can shift slightly between releases. Where this guide
> goes beyond the Nutanix docs, it says so in a **Note (inferred)** callout.

## What you will build

```
GitHub: ky-rafaels/evaluate-nkp-poc (branch main)
   └── sample-apps/httpbin/workload-cluster-1   (Kustomize overlay, 4 replicas)
            │
            ▼  GitOps Source "httpbin-source" (CD tab of the Project)
NKP management cluster
   └── Workspace ──► Project "httpbin"  (namespace: httpbin)
            │  federates namespace + Flux GitRepository/Kustomization
            ▼
Workload cluster nkp-workload-1
   └── namespace httpbin: Deployment/httpbin (4 pods), Service/httpbin :8000
```

## How it works

| Object | Where it lives | Created by |
| --- | --- | --- |
| `Project` | Management cluster, in the Workspace namespace | You, in the UI |
| Project namespace (`httpbin`) | Every cluster selected by the Project | NKP (federated) |
| `GitopsRepository` (`dispatch.d2iq.io`) | Management cluster, Project namespace | NKP, when you save the GitOps Source |
| Flux `GitRepository` and `Kustomization` | Each attached cluster, Project namespace | NKP, from the GitopsRepository |
| `Deployment`, `Service`, `ServiceAccount` for httpbin | Each attached cluster, Project namespace | Flux, from Git |

The httpbin manifests in this repo don't set a namespace, so they land in the
Project namespace. This matches the Nutanix sample (podinfo), where
namespace-less manifests end up in the Project namespace.

## Prerequisites

- An NKP management cluster with Kommander installed, and access to the NKP UI
  (the dashboard URL and credentials come from `nkp get dashboard`).
- At least one workload cluster attached to a Workspace and showing **Active**.
  This guide calls it `nkp-workload-1`; see
  [`cluster-manifests/`](../cluster-manifests/README.md) for one way to build
  it.
- A kubeconfig for the management cluster and for the workload cluster, for
  the verification steps. For example:

  ```sh
  export MGMT_KUBECONFIG=~/.kube/mgmt.conf
  export WLC_KUBECONFIG=~/.kube/nkp-workload-1.conf
  ```

- The workload cluster can pull `docker.io/kennethreitz/httpbin` (or a mirror
  of it) and reach `https://github.com`.
- This repository is public, so **no Git secret is needed**. If you fork it
  into a private repository, see [Optional: private repositories](#optional-private-repositories).

## Step 1: Pick the Workspace

1. Log in to the NKP UI.
2. In the Workspace selector at the top of the page, select the Workspace that
   contains `nkp-workload-1`. Projects always belong to exactly one Workspace,
   and can only target clusters in that Workspace.

> **Note (inferred):** if you completed the
> [Workspaces and Tenants](../workspaces-and-tenants/) exercise, use that
> Workspace so the RBAC you configured there applies to this Project.

## Step 2: Create the Project

1. In the left menu, select **Projects**, then **Create Project**.
2. Fill in the fields:

   | Field | Value | Why |
   | --- | --- | --- |
   | **Project Name** | `httpbin` | Display name. |
   | **ID / Namespace** | `httpbin` | Namespace created on every cluster in the Project. If you leave it blank, NKP uses the project name plus five random characters (for example `httpbin-x7k2p`). Setting it to `httpbin` keeps the routes in [`ingress-and-certs/`](../ingress-and-certs/README.md) working, because both the Gateway API HTTPRoute and the Ingress live in the `httpbin` namespace. The name must not already exist on the target clusters. |
   | **Description** | `Sample httpbin app delivered by GitOps` | Optional. |
   | **Clusters** | `nkp-workload-1` | Pick the cluster manually, or define cluster labels (recommended in production, see below). |

3. Click **Create**.

**Or declare it in YAML.** A Project is a Kubernetes object on the
management cluster, so you can keep it in Git and apply it instead of using
the UI. Fill in the workspace name and namespace from `kubectl get workspaces`:

```yaml
apiVersion: workspaces.kommander.mesosphere.io/v1alpha1
kind: Project
metadata:
  name: httpbin
  namespace: <workspace-namespace>          # ex: dev-team-a-abcde
  annotations:
    kommander.mesosphere.io/display-name: httpbin
    kommander.mesosphere.io/description: Sample httpbin app delivered by GitOps
spec:
  workspaceRef:
    name: <workspace-name>                  # ex: dev-team-a
  namespaceName: httpbin
  placement:
    clusterSelector:
      matchLabels:
        env: dev                            # label your workload cluster with env=dev
```

**Manual selection or labels?** Nutanix recommends selecting clusters by
label. With labels, any cluster you add to the Workspace later that carries the
label joins the Project automatically, and the app deploys to it without
changing anything in Git. That is the pattern to use for fleets (for example
`env=dev`). For this exercise, manual selection is fine.

### Verify the Project

On the management cluster:

```sh
kubectl --kubeconfig $MGMT_KUBECONFIG get projects -A
```

On the workload cluster, the federated namespace should appear within a minute:

```sh
kubectl --kubeconfig $WLC_KUBECONFIG get namespace httpbin
```

## Step 3: Add the GitOps Source

1. Open the `httpbin` Project and select the **Continuous Deployment (CD)** tab.
2. Click **Add GitOps Source**. In the **Create GitOps Source** dialog, enter:

   | Field | Value |
   | --- | --- |
   | **ID (name)** | `httpbin-source` (must be unique in the Project; it can't be changed after saving) |
   | **Repository URL** | `https://github.com/ky-rafaels/evaluate-nkp-poc` |
   | **Git Ref Type** | `Branch` |
   | **Branch Name** | `main` (left blank, the repository's default branch is used) |
   | **Path** | `./sample-apps/httpbin/workload-cluster-1` |
   | **Primary Git Secret** | Leave empty (public repository) |

   > **Note (inferred):** the NKP 2.19 *Editing the GitOps Source* page also
   > lists a **Type** field that the create steps don't describe. Leave it at
   > its default.

3. Click **Save**.

**Which path?** `sample-apps/httpbin/` has two Kustomize directories:

- `base/`: one replica of httpbin.
- `workload-cluster-1/`: an overlay on `base/` that scales to **4 replicas**.

Using the overlay shows the usual production layout: one shared base and a
small per-cluster or per-environment overlay. To deploy the plain base instead,
set **Path** to `./sample-apps/httpbin/base`.

> **Note (inferred):** don't point **Path** at `./sample-apps/httpbin` itself.
> That directory has no `kustomization.yaml`, so Flux would generate one from
> every YAML file below it and apply both the base and the overlay. The two
> would fight over the same Deployment.

## Step 4: Verify the deployment

It takes a minute or two for NKP to reconcile the source and for Flux to
apply the manifests.

**1. Management cluster: the GitopsRepository synced.**

```sh
kubectl --kubeconfig $MGMT_KUBECONFIG -n httpbin \
  describe gitopsrepositories.dispatch.d2iq.io httpbin-source
```

Look for an event like `ManifestSyncSuccess ... manifests synced to bootstrap repo`.

**2. Workload cluster: Flux fetched the repository.**

```sh
kubectl --kubeconfig $WLC_KUBECONFIG -n httpbin get gitrepositories
```

`httpbin-source` should show `READY True` and
`stored artifact for revision 'main@sha1:...'` (older Flux versions
print `main/<sha>`).

**3. Workload cluster: Flux applied the Kustomization.**

```sh
kubectl --kubeconfig $WLC_KUBECONFIG -n httpbin get kustomizations
```

`httpbin-source` should show `READY True` and `Applied revision: main@sha1:...`.
You will also see Kustomizations named `project` and similar that NKP uses to
manage the Project itself.

**4. Workload cluster: the app is running.**

```sh
kubectl --kubeconfig $WLC_KUBECONFIG -n httpbin get deploy,pods,svc
```

Expect `deployment.apps/httpbin 4/4`, four `httpbin-...` pods `Running`, and
`service/httpbin` of type `ClusterIP` on port `8000`.

**5. Call the app.**

```sh
kubectl --kubeconfig $WLC_KUBECONFIG -n httpbin port-forward svc/httpbin 8000:8000
# in another terminal:
curl -s http://localhost:8000/get
curl -s http://localhost:8000/headers
```

httpbin echoes the request back as JSON. You can also open
`http://localhost:8000` in a browser for the httpbin UI.

## Step 5: Prove the GitOps loop

This is the part that matters in an evaluation: changes reach the cluster
through Git, and drift is corrected automatically.

**Change through Git.** In your fork or a branch, change `value: 4` to `2` in
[`sample-apps/httpbin/workload-cluster-1/kustomization.yaml`](../sample-apps/httpbin/workload-cluster-1/kustomization.yaml),
commit and push to the branch the GitOps Source watches. Then watch the
replicas follow:

```sh
kubectl --kubeconfig $WLC_KUBECONFIG -n httpbin get deploy httpbin -w
```

**Self-healing.** Scale the Deployment by hand and watch Flux put it back on
its next reconciliation:

```sh
kubectl --kubeconfig $WLC_KUBECONFIG -n httpbin scale deploy httpbin --replicas=1
kubectl --kubeconfig $WLC_KUBECONFIG -n httpbin get deploy httpbin -w
```

> **Note (inferred):** the NKP docs don't state the reconcile interval of the
> generated Kustomization. Check it with
> `kubectl -n httpbin get kustomization httpbin-source -o jsonpath='{.spec.interval}'`.
> If the `flux` CLI is installed, you can skip the wait with
> `flux reconcile kustomization httpbin-source -n httpbin --with-source`.

**Pause delivery.** In the CD tab, open the source's three-dot menu and
choose **Suspend** to stop syncing (for example during an incident, so you can
fix things with `kubectl` or `helm`), then **Resume** it to sync Git back to
the clusters. To change the branch, path or secret, select **GitOps Sources**
in the CD tab and edit the source. Treat the ID as fixed: the create dialog
says it can't be changed after saving.

## Optional: expose httpbin over HTTPS

Because the Project namespace is `httpbin`, both examples in
[`ingress-and-certs/`](../ingress-and-certs/README.md) can send traffic to this
deployment. Pick one, after updating the hostname in its overlay to your
Traefik IP (see that README):

```sh
# Gateway API (Gateway + HTTPRoute)
kubectl --kubeconfig $WLC_KUBECONFIG apply -k ingress-and-certs/gateway-api/workload-cluster-1

# or a classic Ingress with cert-manager annotations
kubectl --kubeconfig $WLC_KUBECONFIG apply -k ingress-and-certs/ingress/workload-cluster-1
```

> **Note (inferred):** in a production setup, put the route manifests in Git
> alongside the app so the Project's GitOps source delivers them too, rather
> than applying them with `kubectl`.

## Optional: private repositories

If your copy of this repo is private, create a secret before the GitOps Source:

1. In the Project, open the **Secrets** tab and create a secret, for example
   `httpbin-git`, with these key/value pairs:
   - `username`: your GitHub username
   - `password`: a GitHub personal access token with read access to the repo
2. In the GitOps Source, set **Primary Git Secret** to `httpbin-git`.

For SSH, the secret uses `identity`, `identity.pub` and `known_hosts`, and the
repository URL must be in the form `ssh://git@github.com/<org>/<repo>` (the
`git@github.com:org/repo` form isn't supported). For a Git server with a
self-signed certificate, add `caFile` to the HTTPS secret.

## Troubleshooting

| Symptom | Where to look |
| --- | --- |
| Nothing appears on the workload cluster | `kubectl -n httpbin describe gitopsrepositories.dispatch.d2iq.io httpbin-source` on the management cluster. Errors show in its events. |
| `GitRepository` not ready | Wrong URL or branch, no egress to GitHub, or a private repo without a secret. Check `kubectl -n httpbin describe gitrepository httpbin-source`. |
| `Kustomization` not ready | Wrong **Path** (it must be relative to the repo root), or invalid YAML. Check `kubectl -n httpbin describe kustomization httpbin-source`. |
| Pods stuck in `ImagePullBackOff` | The cluster can't reach Docker Hub, or is rate limited. Mirror the image and patch it in the overlay (there is a commented example in `workload-cluster-1/kustomization.yaml`). |
| Project creation fails on namespace | A namespace named `httpbin` already exists on the cluster. Delete it, or leave **ID / Namespace** blank. |
| Some objects from Git never appear | Project GitOps sources only accept namespaced objects in the Project namespace. Cluster-scoped objects (`Namespace`, `ClusterRole`, ...) and `HelmRelease` or `Kustomization` objects that target another namespace are not supported. |
| Anything else | Check the events and logs of `deployments/kommander-cm` in the `kommander` namespace on the management cluster. |

## Clean up

1. In the Project's CD tab, delete `httpbin-source`. NKP removes every
   manifest that source applied, so the httpbin Deployment, Service and
   ServiceAccount are deleted from the workload cluster.
2. Delete the `httpbin` Project. The federated namespace, and everything else
   in it, is removed from the attached clusters.

## References (Nutanix NKP 2.19 docs)

- [Projects](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-projects-c.html)
- [Creating a Project Using the CLI](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-create-a-project-using-cli-t.html)
- [Creating a Project Using the UI](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-create-a-project-using-ui-t.html)
- [Continuous Deployment](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-continuous-deployment-c.html)
- [Setting Up a Secret for Accessing GitOps](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-set-up-a-secret-for-accessing-gitops-t.html)
- [Creating the GitOps Source](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-create-gitops-source-t.html)
- [Suspending the GitOps Source](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-suspending-the-gitops-source-t.html)
- [Project Deployments Troubleshooting](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-project-deployments-troubleshooting-t.html)
- [Deploying a Sample Application from NKP GitOps](https://portal.nutanix.com/page/documents/details?targetId=Nutanix-Kubernetes-Platform-v2_19:top-deploy-a-sample-app-nkp-gitops-t.html)
