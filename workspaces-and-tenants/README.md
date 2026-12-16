# Workspaces and Tenants

## OIDC group with view-only access to a single workspace

This example lets everyone in one identity provider (IdP) group sign in to NKP
and see a single workspace, read-only. They can browse the workspace's
clusters, applications, and projects in the NKP dashboard and run read-only
`kubectl` commands, but they can't change anything, and they can't see other
workspaces.

It is a common first step in a production rollout: tenant teams get
visibility into their own workspace before they are trusted with edit rights.

All files are in [`oidc-view-only/`](./oidc-view-only/) and are applied to
the **management cluster**.

| File | What it creates |
| --- | --- |
| [`01-dex-oidc-connector.yaml`](./oidc-view-only/01-dex-oidc-connector.yaml) | A Secret with the IdP client credentials and a Dex `Connector` that adds a login button for the IdP and passes its `groups` claim through |
| [`02-virtual-group.yaml`](./oidc-view-only/02-virtual-group.yaml) | A `VirtualGroup` that maps the IdP group to an NKP group |
| [`03-workspace-view-rolebinding.yaml`](./oidc-view-only/03-workspace-view-rolebinding.yaml) | A `VirtualGroupWorkspaceRoleBinding` that gives that group the workspace's built-in view role |

### How it fits together

```
IdP group "nkp-viewers"
  -> Dex connector (groups claim, NKP adds the "oidc:" prefix)  -> group "oidc:nkp-viewers"
  -> VirtualGroup "workspace-viewers-vg"                        (subject: Group oidc:nkp-viewers)
  -> VirtualGroupWorkspaceRoleBinding in the workspace namespace (role: kommander-workspace-view-xxxxx)
  -> read-only access in that workspace and on every cluster attached to it
```

The binding lives in one workspace's namespace, which is what limits access to
that workspace. NKP federates the role and binding to every cluster in the
workspace, including clusters attached later.

### Prerequisites

- An NKP management cluster and `kubectl` access to it as an admin.
- A workspace with at least one cluster in it. Create one in the dashboard
  (**Workspaces > Create Workspace**) or with the CLI, for example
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
   its own namespace and its own generated view role:

   ```sh
   kubectl get workspaces
   # NAME          DISPLAY NAME   WORKSPACE NAMESPACE   AGE
   # dev-team-a    dev-team-a     dev-team-a-abcde      3d

   kubectl get roles -n dev-team-a-abcde | grep kommander-workspace-view
   # kommander-workspace-view-fghij
   ```

   Put these in `03-workspace-view-rolebinding.yaml` as `metadata.namespace`
   and `spec.workspaceRoleRef.name`.

3. **Add the identity provider.** Skip this step if the Dex connector already
   exists, for example from
   [`cluster-manifests/01-mgmt-cluster/auth/dex-auth-connector.yaml`](../cluster-manifests/01-mgmt-cluster/auth/dex-auth-connector.yaml);
   just make sure it has `insecureEnableGroups: true` and the `groups` scope.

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
   create the same binding in the dashboard: **Administration > Identity Providers > Groups**
   for the group, then **Workspaces > dev-team-a > Access Control > Role
   Bindings** to give it the *Workspace View* role. The dashboard creates the
   same two objects, so either route gives the same result.

### Verify

1. Sign in to the NKP dashboard in a private browser window as the test user,
   using the new login button. You should see only the `dev-team-a`
   workspace, and create, edit, and delete actions should fail.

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
  workspace with a project role binding.
- **Clean up:** delete the files in reverse order:
  `kubectl delete -f workspaces-and-tenants/oidc-view-only/03-workspace-view-rolebinding.yaml`, then `02`, then `01`.
