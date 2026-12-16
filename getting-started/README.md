# Getting Started: Deploy a Bastion Host

Every walkthrough in this repo runs `nkp`, `kubectl`, `helm` and Docker from
one Linux machine with network access to Prism Central and the clusters. This
page builds that machine, a bastion host, as a Rocky Linux 9 VM in Prism
Central, configured on first boot by a cloud-init file.

| File | What it does |
| --- | --- |
| [`harbor-registry-mirror/`](./harbor-registry-mirror/README.md) | Optional: point NKP clusters at a Harbor registry, as a global image mirror and a private registry ([see below](#next-pull-images-through-harbor-optional)) |
| [`bastion-cloud-init.yaml`](./bastion-cloud-init.yaml) | Creates the `nutanix` user (password `Nutanix/4u`, SSH password login on), grows the root disk, and installs Docker CE, `kubectl` 1.36, `helm` 3 and the `nkp` v2.19.1 CLI |

> **Evaluation only.** `Nutanix/4u` is the well-known Nutanix lab default. Use
> it only for an evaluation. Anywhere else, change the password with `passwd`
> after the first login, or replace it with an SSH key in the cloud-init file
> and set `ssh_pwauth: false`.

## Before you start

- A Prism Central account that can upload images and create VMs on the AHV
  cluster you will use.
- A subnet for the bastion with DHCP (or IPAM) and outbound internet access,
  so cloud-init can reach `dl.rockylinux.org`, `download.docker.com`,
  `pkgs.k8s.io`, `raw.githubusercontent.com` and `get.helm.sh`. It also needs
  to reach Prism Central on port 9440 and, later, the cluster API endpoints.
- A Nutanix Support Portal login, to get the `nkp` CLI download link.

## Step 1: Get the nkp CLI download link

The `nkp` CLI is not on a public URL, so cloud-init needs a link from the
Nutanix Support Portal.

1. Sign in to the [Nutanix Support Portal](https://portal.nutanix.com) and
   open **Downloads > Nutanix Kubernetes Platform (NKP)**.
2. Select version **2.19.1** and find **NKP CLI for Linux**
   (`nkp_v2.19.1_linux_amd64.tar.gz`).
3. Use **Copy Download Link**. The link is signed and expires, so copy it
   shortly before you create the VM.

Open [`bastion-cloud-init.yaml`](./bastion-cloud-init.yaml) in an editor and
paste the link into this line, keeping the single quotes:

```bash
NKP_CLI_URL_DEFAULT='REPLACE_WITH_NUTANIX_PORTAL_DOWNLOAD_URL'
```

If you skip this, the VM still builds with everything except `nkp`, and
[Step 6](#step-6-optional-install-nkp-later) shows how to add it afterwards.

## Step 2: Upload the Rocky Linux 9 image

1. In Prism Central, open **Infrastructure** (on older releases, the main
   menu) and go to **Compute > Images**.
2. Click **Add Image**.
3. For **Image Source**, choose **URL** and enter:

   ```text
   https://dl.rockylinux.org/pub/rocky/9/images/x86_64/Rocky-9-GenericCloud-Base.latest.x86_64.qcow2
   ```

4. Click **Upload File** (or **Add URL**, depending on the release), then set:
   - **Image Name**: `Rocky-9-GenericCloud-Base`
   - **Type**: `Disk`
   - **Description**: optional, for example `Rocky Linux 9 cloud image for NKP bastion`
5. Click **Next**. Under **Placement**, choose **Place image directly on
   clusters** and pick the AHV cluster that will run the bastion.
6. Click **Save**. Prism Central downloads the image itself, so your laptop
   does not need to. Wait until the image's state is **Active** in the list.

## Step 3: Create the VM

1. Go to **Compute > VMs** and click **Create VM**.
2. **Configuration**:
   - **Name**: `nkp-bastion`
   - **Cluster**: the cluster from Step 2
   - **Number of VMs**: `1`
   - **vCPU(s)**: `4`, **Number of Cores per vCPU**: `1`
   - **Memory**: `16` GiB

   Click **Next**.
3. **Resources**:
   - **Disks**: click **Attach Disk**, then set **Type** `Disk`,
     **Operation** `Clone from Image`, **Image** `Rocky-9-GenericCloud-Base`,
     and **Capacity** `128` GiB. The image is only about 10 GiB; cloud-init
     grows the root filesystem to the size you set here. Click **Save**.
   - **Networks**: click **Attach to Subnet**, pick your subnet, and choose
     **Assign with DHCP** (or a static IP from the subnet's IPAM). Click
     **Save**.
   - **Boot Configuration**: leave **Legacy BIOS Mode** (UEFI also works with
     this image).

   Click **Next**.
4. **Management**:
   - **Guest Customization**: choose **Cloud-init (Linux)**, then
     **Custom Script**, and paste the whole contents of your edited
     `bastion-cloud-init.yaml`. Keep the first line, `#cloud-config`, exactly
     as it is.
   - Leave the other fields at their defaults.

   Click **Next**.
5. **Review** the settings and click **Create VM**.
6. Select `nkp-bastion` in the VM list and choose **Actions > Power On**.

### Why this sizing

| Resource | Value | Reason |
| --- | --- | --- |
| vCPU | 4 | `nkp create cluster` runs a temporary bootstrap (kind) cluster in Docker on the bastion |
| Memory | 16 GiB | Room for the bootstrap cluster plus Docker image pulls |
| Disk | 128 GiB | Docker images, and NKP air-gapped bundles if you use them, which are tens of GiB |

For a bastion that only runs `kubectl` and `helm` against existing clusters,
2 vCPU, 4 GiB and 40 GiB are enough.

## Step 4: SSH in

Find the VM's IP address in the **IP Addresses** column of the VM list (it
appears once the VM has booted), then:

```bash
ssh nutanix@<bastion-ip>
# password: Nutanix/4u
```

Cloud-init takes a few minutes to install everything after the first boot.
Wait for it to finish:

```bash
sudo cloud-init status --wait
```

```text
.....................
status: done
```

If it ends with `status: error`, read `/var/log/bastion-setup.log` and
`/var/log/cloud-init-output.log`. The most common cause is a subnet without
outbound internet access.

## Step 5: Verify the tools

Log out and back in once, so your session picks up the `docker` group and the
shell completion. Then:

```bash
docker run --rm hello-world
kubectl version --client
helm version
nkp version
```

You should see `Hello from Docker!`, a `kubectl` client version of `v1.36.x`,
a `helm` version of `v3.x`, and `nkp` reporting `v2.19.1`. The setup log
shows what each step did:

```bash
sudo cat /var/log/bastion-setup.log
```

The bastion is now ready for the
[walkthroughs in this repo](../README.md#how-to-use-this-repo). Clone the repo
onto it to have the manifests at hand:

```bash
git clone https://github.com/ky-rafaels/evaluate-nkp-poc.git
```

## Step 6 (optional): Install nkp later

If you did not set the download link before creating the VM, or the link had
expired, `nkp version` reports `command not found` and the setup log says
`Skipping nkp`. Copy a fresh link from the portal ([Step 1](#step-1-get-the-nkp-cli-download-link))
and run the setup script again. It skips the tools that are already installed:

```bash
sudo NKP_CLI_URL='<paste the portal link here>' /usr/local/bin/bastion-setup.sh
nkp version
```

Alternatively, download `nkp_v2.19.1_linux_amd64.tar.gz` on your laptop, copy
it over with `scp`, and install it by hand:

```bash
tar -xzf nkp_v2.19.1_linux_amd64.tar.gz
sudo install -m 0755 nkp /usr/local/bin/nkp
```

## Next: pull images through Harbor (optional)

If your clusters should pull images through a registry you run instead of
straight from the internet, set that up before you build them.
[Pull Cluster Images Through a Harbor Registry](./harbor-registry-mirror/README.md)
configures a Harbor proxy-cache project as the cluster's global image
registry mirror (`globalImageRegistryMirror`) and a private Harbor project as
an authenticated image registry (`imageRegistries`). It covers the Harbor
setup, the credential and CA `Secret`s, the `nkp create cluster` flags, and
how to add the settings to an exported or running cluster.
