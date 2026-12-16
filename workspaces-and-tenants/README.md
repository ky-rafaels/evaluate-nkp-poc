# Workspaces and Tenants

## OIDC group with view-only access to a single workspace

This example lets everyone in one identity provider (IdP) group sign in to NKP
and see a single workspace, read-only. They can browse the workspace's
clusters, applications, and projects in the NKP dashboard and run read-only
`kubectl` commands, but they can't change anything, and they can't see other
workspaces.

It is a common first step in a production rollout: tenant teams get
visibility into their own workspace before they are trusted with edit rights.

> Checked against the **NKP 2.19** documentation (Identity Providers, Role
> Binding with VirtualGroup, Configuring Workspace Role Bindings, Limitation
> for Kommander Roles). Where a step goes beyond those pages, it says so in a
> **Note (inferred)** callout.

All files are in [`oidc-view-only/`](./oidc-view-only/) and are applied to
the **management cluster**.

| File | What it creates |
| --- | --- |
| [`01-dex-oidc-connector.yaml`](./oidc-view-only/01-dex-oidc-connector.yaml) | A Secret with the IdP client credentials and a Dex `Connector` that adds a login button for the IdP and passes its `groups` claim through |
| [`02-virtual-group.yaml`](./oidc-view-only/02-virtual-group.yaml) | A `VirtualGroup` that maps the IdP group to an NKP group |
| [`03-workspace-view-rolebinding.yaml`](./oidc-view-only/03-workspace-view-rolebinding.yaml) | A `VirtualGroupWorkspaceRoleBinding` that gives that group the workspace's built-in view role |
| [`04-nkp-ui-access.yaml`](./oidc-view-only/04-nkp-ui-access.yaml) | A `ClusterRoleBinding` to the `dkp-kommander-view` role so the group can open the NKP dashboard |

### How it fits together

```
IdP group "nkp-viewers"
  -> Dex connector (groups claim, NKP adds the "oidc:" prefix)  -> group "oidc:nkp-viewers"
  -> VirtualGroup "workspace-viewers-vg"                        (subject: Group oidc:nkp-viewers)
  -> VirtualGroupWorkspaceRoleBinding in the workspace namespace (WorkspaceRole: kommander-workspace-view...)
  -> read-only access in that workspace and on every cluster attached to it
  + ClusterRoleBinding to dkp-kommander-view                       (lets the group into the NKP UI at all)
```

The `oidc:` prefix applies to an identity provider configured for **All
Workspaces**, which is what this example does. If you configure the identity
provider for one **specific workspace** instead (multi-tenancy), NKP prefixes
groups with the workspace name too: IdP group `nkp-viewers` in workspace
`dev-team-a` becomes `oidc:dev-team-a:nkp-viewers`, and users become
`dev-team-a:<email>`. Use that form in the `VirtualGroup` and in the
`kubectl auth can-i` checks below.

The binding lives in one workspace's namespace, which is what limits access to
that workspace. NKP federates the role and binding to every cluster in the
workspace, including clusters attached later.

### Prerequisites

- An NKP management cluster and `kubectl` access to it as an admin.
- A workspace with at least one cluster in it. Create one in the dashboard
  from the workspace selection dropdown in the top menu bar
  (**Create Workspace**), or with the CLI, for example
  `nkp create workspace dev-team-a`.
- An OIDC application (client) in your IdP:
  - Redirect URI: `https://<nkp-dashboard-host>/dex/callback`. Get the host
    with `nkp get dashboard`.
  - Allowed scopes: `openid`, `profile`, `email`, `groups`.
  - The ID token must contain a `groups` claim listing the user's groups. Most
    IdPs need this switched on: in Okta add a Groups claim to the
    authorization server, in Entra ID set `groupMembershipClaims`, in Keycloak
    add a Group Membership mapper, and in Auth0 add a post-login Action that
    sets the claim.
  - A group, for example `nkp-viewers`, with a test user in it.

### Steps

1. **Fill in the placeholders.** Every value in angle brackets (`<...>`) must
   be replaced. Don't commit the real client secret to Git; in a real
   environment create the Secret from a secrets manager (Sealed Secrets,
   External Secrets, or SOPS) instead of a plain file.

2. **Look up the workspace namespace and its view role.** Each workspace has
   its own namespace, and `spec.workspaceRoleRef` points at a `WorkspaceRole`
   object in that namespace (not a plain Kubernetes `Role`):

   ```sh
   kubectl get workspaces
   # NAME          DISPLAY NAME   WORKSPACE NAMESPACE   AGE
   # dev-team-a    dev-team-a     dev-team-a-abcde      3d

   kubectl get workspaceroles -n dev-team-a-abcde | grep kommander-workspace-view
   ```

   Put these in `03-workspace-view-rolebinding.yaml` as `metadata.namespace`
   and `spec.workspaceRoleRef.name`.

   > **Note (inferred):** the NKP 2.19 docs list the workspace's built-in
   > roles as `kommander-workspace-admin`, `-edit` and `-view`
   > (`kubectl get kommanderworkspaceroles -n <workspace-namespace>`), but
   > don't show whether the generated `WorkspaceRole` names carry a random
   > suffix. Copy the exact name that `kubectl get workspaceroles` prints.

3. **Add the identity provider.** Skip this step if an OIDC connector for
   your IdP already exists (`kubectl get connectors.dex.mesosphere.io -n kommander`);
   just make sure it has `insecureEnableGroups: true` and the `groups` scope.
   You can also add it in the dashboard: select the **Global** workspace, then
   **Administration > Identity Providers > Add Identity Provider**, and choose
   **All Workspaces** as the target.

   ```sh
   kubectl apply -f workspaces-and-tenants/oidc-view-only/01-dex-oidc-connector.yaml
   kubectl get connectors.dex.mesosphere.io -n kommander
   ```

   The NKP login page now shows a button with the connector's `displayName`.

4. **Create the group and the workspace binding.**

   ```sh
   kubectl apply -f workspaces-and-tenants/oidc-view-only/02-virtual-group.yaml
   kubectl apply -f workspaces-and-tenants/oidc-view-only/03-workspace-view-rolebinding.yaml
   ```

   If your NKP version rejects a field in the binding, compare it with the
   schema on your cluster:
   `kubectl explain virtualgroupworkspacerolebinding.spec`. You can also
   create the same objects in the dashboard: in the **Global** workspace,
   **Administration > Identity Providers > Groups > Create Group** for the
   group; then select the `dev-team-a` workspace, open **Administration >
   Access Control**, and on the **Cluster Role Bindings** tab choose **Add
   Roles** next to the group and pick the workspace view role.

   > **Note (inferred):** the NKP 2.19 *Role Binding with VirtualGroup* page
   > says a `VirtualGroup` must be in the same namespace as a workspace role
   > binding that uses it, while the 2.19 *Creating a VirtualGroup* example
   > creates it with no namespace. This example follows the second. If the
   > binding doesn't take effect, run `kubectl api-resources | grep -i virtualgroup`
   > to see whether `VirtualGroup` is namespaced on your cluster, and if it is,
   > add `metadata.namespace: <workspace-namespace>` to `02-virtual-group.yaml`.

5. **Let the group into the NKP UI.** Kommander roles control what the group
   can see, but the dashboard itself is protected by a separate NKP role. The
   NKP 2.19 docs require both:

   ```sh
   kubectl apply -f workspaces-and-tenants/oidc-view-only/04-nkp-ui-access.yaml
   ```

   This grants read access to the dashboard pages only. What the group sees
   in them is still limited by the workspace binding from step 4.

### Verify

1. Sign in to the NKP dashboard in a private browser window as the test user,
   using the new login button. You should see only the `dev-team-a`
   workspace, and create, edit, and delete actions should fail. On NKP 2.19
   the cluster's **Headlamp** dashboard (which replaces the Kubernetes
   Dashboard on new installs) also shows resources read-only for this user.

2. Check the permissions from `kubectl` by impersonating the group. Replace
   `test.user@example.com` and the namespaces with your own:

   ```sh
   AS="--as=test.user@example.com --as-group=oidc:nkp-viewers"

   kubectl auth can-i list clusters.cluster.x-k8s.io -n dev-team-a-abcde $AS   # yes
   kubectl auth can-i create clusters.cluster.x-k8s.io -n dev-team-a-abcde $AS # no
   kubectl auth can-i delete appdeployments.apps.kommander.d2iq.io -n dev-team-a-abcde $AS  # no
   kubectl auth can-i list clusters.cluster.x-k8s.io -n <other-workspace-namespace> $AS     # no
   ```

3. On a cluster in the workspace, run the same kind of check against its
   kubeconfig. Read-only commands such as `kubectl get pods -A` work, and
   anything that writes is refused.

### Going further

- **Edit or admin access:** point `workspaceRoleRef` at the workspace's
  `kommander-workspace-edit-*` or `kommander-workspace-admin-*` role instead.
- **More workspaces for the same group:** add one
  `VirtualGroupWorkspaceRoleBinding` in each workspace namespace. The
  `VirtualGroup` is shared.
- **Narrower access:** bind the group to a single project instead of the whole
  workspace with a `VirtualGroupProjectRoleBinding` in the project namespace
  (`spec.projectRoleRef`), or in the project's **Role Bindings** tab.
- **Clean up:** delete the files in reverse order:
  `kubectl delete -f workspaces-and-tenants/oidc-view-only/04-nkp-ui-access.yaml`,
  then `03`, `02`, and `01`.
