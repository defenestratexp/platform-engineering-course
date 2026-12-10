# l04 Cloud and Kubernetes SDKs: credentials, pagination, retries, patch and watch

By the end you can use the Google Cloud client libraries the way they're meant to be used
(Application Default Credentials, iterators that page for you, built-in retries and the
preconditions that make them safe), translate the same ideas to boto3, and drive a cluster
with the official Kubernetes Python client: load the right config inside and outside a pod,
list with label selectors and paging, change one field with the right kind of patch, and watch
for changes without missing any.

## Why it matters on a platform team

Most platform automation is "list some resources, decide, change a few": label every bucket,
clean up old disks, annotate Deployments, rotate a secret, report on node pools. The SDKs do
the hard parts (auth, paging, retries, typed errors) if you let them, and quietly do the wrong
thing if you don't: a list that stops after the first page, a retry that overwrites someone
else's change, a key file baked into an image. On a GKE platform the Kubernetes client and the
`google-cloud-*` libraries are the two you'll use every week.
[03 l06](../../03-go-devops-tooling/l06-cloud-apis/) covers the Go SDKs; the concepts carry
over one to one.

## Concepts

### Credentials: Application Default Credentials (ADC)

Google Cloud client libraries never take a password. When you create a client without
credentials, `google.auth.default()` looks, in order, for:

1. **`GOOGLE_APPLICATION_CREDENTIALS`**: a path to a credentials JSON file (a service-account
   key, or a workload identity federation config).
2. **The gcloud ADC file** written by `gcloud auth application-default login`
   (`~/.config/gcloud/application_default_credentials.json`): your own identity, for running
   tools from a laptop.
3. **The metadata server**: on GCE, Cloud Run, Cloud Functions and GKE with Workload Identity,
   the library asks `metadata.google.internal` for a short-lived token for the attached
   service account. No file exists at all.

So the same code runs on your laptop (as you), in CI (as a federated identity) and in a GKE
pod (as its Kubernetes service account mapped to IAM), and the code never mentions
credentials. The rules that follow: **never** construct credentials from a key file in code,
never bake a key into an image, and on GKE use Workload Identity rather than mounting a key.
The project usually comes the same way (`GOOGLE_CLOUD_PROJECT`, the gcloud config, or the
metadata server); pass `project=` explicitly in tools so it's obvious which project a run
touched.

### Two styles of Google Cloud client

```python
from google.cloud import storage                      # hand-written, "idiomatic" client
from google.cloud import compute_v1, container_v1     # generated (GAPIC) clients

gcs = storage.Client(project="acme-prod")
for bucket in gcs.list_buckets():                     # an iterator: pages are fetched as you go
    print(bucket.name, bucket.labels)

clusters = container_v1.ClusterManagerClient()
resp = clusters.list_clusters(parent="projects/acme-prod/locations/-")   # all locations
for c in resp.clusters:
    print(c.name, c.location, c.current_master_version)

instances = compute_v1.InstancesClient()
for zone, scoped in instances.aggregated_list(project="acme-prod"):     # pager over zones
    for vm in scoped.instances:
        print(zone, vm.name, vm.status)
```

- **Create one client and reuse it.** It holds the credentials, refreshes tokens and keeps
  connections open. Creating one per call wastes all of that.
- **Iterators and pagers page for you.** A `for` loop over `list_buckets()` or a GAPIC pager
  sends `pageToken` until the server stops returning one. `.pages` gives you page by page when
  you need it (progress logging, checkpointing). Taking only the first page, or slicing a page,
  is the most common silent bug.
- **Generated clients** take request fields as keyword arguments or a request object, and the
  `parent`/`name` strings follow resource-name patterns (`projects/P/locations/L/clusters/C`).
  Long-running operations (creating a cluster, resizing a node pool) return an operation
  object; `op.result(timeout=600)` waits for it.
- **Errors** are typed, from `google.api_core.exceptions`: `NotFound` (404), `Forbidden`
  (403), `Conflict` (409), `PreconditionFailed` (412), `TooManyRequests` (429),
  `ServiceUnavailable` (503), all subclasses of `GoogleAPICallError`. Catch the specific one
  you can handle.

### Retries, and why preconditions matter

The libraries retry transient failures for you, with exponential backoff, through
`google.api_core.retry.Retry`. You can tune it per call:

```python
from google.api_core.retry import Retry
from google.cloud.storage.retry import DEFAULT_RETRY

bucket.reload(retry=DEFAULT_RETRY.with_timeout(60))           # give up after 60 s in total
custom = Retry(initial=1.0, maximum=30.0, multiplier=2.0, timeout=120.0)
```

The interesting part is **which** calls they retry. Reading is always safe to repeat. A write
might not be: if a `PATCH` timed out after the server applied it, repeating it blindly could
overwrite a change someone else made in between. Cloud Storage therefore retries mutating
calls only when they're made **conditional**:

- `bucket.patch(if_metageneration_match=bucket.metageneration)`: apply only if the bucket's
  metadata is still the version I read. If someone changed it, the server answers `412
  Precondition Failed` instead of silently overwriting. Because the request is now safe to
  repeat, the library's default policy retries it on `429` and `5xx`.
- `blob.upload_from_filename(..., if_generation_match=0)`: create only if the object doesn't
  exist. `if_generation_match=N`: replace only that exact version.

Without the precondition, the same `patch()` gets **no** automatic retry: a `503` is raised
to you as `ServiceUnavailable`. This is optimistic concurrency, the same idea as Kubernetes'
`resourceVersion`, and it's the right default for any tool that edits shared resources.

### Emulators and fakes

You don't want unit tests or local runs to need a cloud project. Options, from lightest:

- **Inject the client.** Write `def label_buckets(client, owners, apply)` and pass a real
  `storage.Client` from `main`; tests pass a small fake object with the few methods you use.
  [l05](../l05-testing-with-pytest/) covers where to draw that line.
- **Emulators.** The client libraries honour emulator variables: `STORAGE_EMULATOR_HOST`,
  `PUBSUB_EMULATOR_HOST`, `FIRESTORE_EMULATOR_HOST`, `BIGTABLE_EMULATOR_HOST`. With
  `STORAGE_EMULATOR_HOST=http://127.0.0.1:PORT` the real `storage.Client` sends its JSON API
  requests there and uses anonymous credentials. `gcloud` ships emulators for Pub/Sub,
  Firestore, Datastore, Bigtable and Spanner; for Cloud Storage the community
  `fake-gcs-server` is the usual choice. This lesson's challenge includes a tiny one.
- **For AWS**, `moto` fakes most services in-process or as a server, and LocalStack runs a
  larger emulation in a container.

### The same ideas in boto3

```python
import boto3
from botocore.config import Config
from botocore.exceptions import ClientError

session = boto3.Session(profile_name=None, region_name="us-east-1")  # default credential chain
s3 = session.client("s3", config=Config(retries={"mode": "standard", "max_attempts": 5}))

for page in s3.get_paginator("list_objects_v2").paginate(Bucket="acme-logs", Prefix="2026/"):
    for obj in page.get("Contents", []):
        print(obj["Key"], obj["Size"])

try:
    tags = s3.get_bucket_tagging(Bucket="acme-logs")["TagSet"]
except ClientError as e:
    if e.response["Error"]["Code"] != "NoSuchTagSet":
        raise
    tags = []
```

| Concept | Google Cloud (Python) | AWS (boto3) |
|---|---|---|
| Credential chain | ADC: `GOOGLE_APPLICATION_CREDENTIALS` → gcloud ADC file → metadata server | env vars → `~/.aws` profiles and SSO → container/IRSA/Pod Identity → instance metadata (IMDS) |
| Workload identity in Kubernetes | GKE Workload Identity (KSA → IAM principal) | EKS IRSA or Pod Identity |
| Paging | iterate the result; `.pages` | `client.get_paginator(op).paginate(...)` |
| Retries | `google.api_core.retry.Retry`, per call | `Config(retries={"mode": "standard" \| "adaptive"})`, per client |
| Errors | typed exceptions (`NotFound`, `PreconditionFailed`) | one `ClientError`; branch on `e.response["Error"]["Code"]` |
| Safe concurrent edits | `if_metageneration_match`, `if_generation_match`, etags | conditional writes (`IfMatch`/`IfNoneMatch` on S3 `PutObject`), DynamoDB condition expressions |
| Labels/tags | GCS `labels` are merged on `patch` | S3 `put_bucket_tagging` **replaces the whole tag set**: read, merge, write |

The last row is a classic: a boto3 tool that "adds" one tag with `put_bucket_tagging` deletes
every other tag on the bucket.

### The Kubernetes Python client: config

```python
from kubernetes import client, config


def load_config(context: str | None = None) -> None:
    try:
        config.load_incluster_config()        # in a pod: service-account token + KUBERNETES_SERVICE_HOST
    except config.ConfigException:
        config.load_kube_config(context=context)   # outside: ~/.kube/config or $KUBECONFIG
```

Inside a pod, the client authenticates as the pod's ServiceAccount using the token mounted at
`/var/run/secrets/kubernetes.io/serviceaccount/`; what it may do is whatever RBAC grants that
ServiceAccount ([l06](../l06-shipping-python-tools/) runs a tool this way). Outside, it reads
your kubeconfig; pass `context=` explicitly in tools so a run never lands on whichever cluster
happened to be current.

### Listing, selecting, paging

```python
apps = client.AppsV1Api()                     # one class per API group and version
resp = apps.list_namespaced_deployment(
    "shop",
    label_selector="app.kubernetes.io/part-of=shop,tier!=batch",
    limit=100,                                # page size
)
for d in resp.items:                          # typed models with snake_case attributes
    print(d.metadata.name, d.metadata.labels, d.spec.replicas)
token = resp.metadata._continue               # non-empty: there are more pages
```

- `CoreV1Api` has Pods, Services, ConfigMaps, Namespaces; `AppsV1Api` Deployments,
  StatefulSets, DaemonSets; `BatchV1Api` Jobs and CronJobs; `CustomObjectsApi` everything
  defined by a CRD (as plain dicts).
- **Label selectors** are evaluated by the API server: `key=value`, `key!=value`,
  `key in (a,b)`, `!key` (label absent), comma means AND. **Field selectors** work for a few
  fields (`status.phase=Running`, `spec.nodeName=node-1`).
- **Paging**: pass `limit`, then `_continue=token` until the token is empty. Unlike the cloud
  libraries, the Kubernetes client does **not** page for you. With a few hundred objects you
  can skip it; with thousands of Pods across a cluster, don't.
- **`resp.metadata.resource_version`** on a list is the point in time the list represents.
  Keep it: a watch starts from there.
- Models convert to plain data with `obj.to_dict()` (snake_case keys), or to the API's own JSON
  shape with `client.ApiClient().sanitize_for_serialization(obj)` (camelCase keys).
- Errors are `client.ApiException` with `.status` (404, 409, 422...) and `.body` (the API's JSON
  error).

### Changing things: patch types

To change one field, send a **patch**, not the whole object. The client picks the patch type
from the body you pass:

| Body / option | Patch type | Meaning |
|---|---|---|
| a dict | strategic merge patch | merge into the object; lists of containers, ports etc. merge by their key (`name`) |
| a list of ops | JSON patch | `[{"op": "add", "path": "/metadata/labels/owner", "value": "web"}]`; precise, and `test` ops give you a precondition |
| a dict with `_content_type="application/merge-patch+json"` | JSON merge patch | plain recursive merge; lists are replaced whole; `None` deletes a key |
| a dict with `_content_type="application/apply-patch+yaml"`, `field_manager="labeler"` | server-side apply | declare the fields you own; conflicts with other managers are reported |

```python
apps.patch_namespaced_deployment("checkout", "shop", {"metadata": {"labels": {"owner": "payments"}}})
apps.patch_namespaced_deployment("checkout", "shop", {"metadata": {"labels": {"owner": "x"}}},
                                 dry_run="All")    # server-side dry run: validated, not stored
```

A label patch touches only that key. The alternative, read the object, change it, `replace`
it, sends everything back and fails with `409 Conflict` if anything changed in between (the
`resourceVersion` you read is a precondition), which is correct but noisier for a one-label
change. A patch that changes nothing (the label already has that value) is a no-op: the server
doesn't bump `resourceVersion`. Even so, an idempotent tool should decide *before* calling, so
its report and its log say "nothing to do".

### Watching

A **watch** is a long-lived request that streams changes after a given `resourceVersion`:

```python
from kubernetes import watch

resp = apps.list_namespaced_deployment("shop", label_selector=sel)
rv = resp.metadata.resource_version            # handle resp.items first, then:
w = watch.Watch()
for event in w.stream(apps.list_namespaced_deployment, "shop", label_selector=sel,
                      resource_version=rv, timeout_seconds=60):
    kind, obj = event["type"], event["object"]  # ADDED, MODIFIED, DELETED (and ERROR)
    rv = obj.metadata.resource_version
    print(kind, obj.metadata.name)
```

- **List, then watch from the list's `resourceVersion`.** That's the only way not to miss an
  event in the gap between the two calls. Watching without a `resource_version` starts "now"
  and can miss changes made a moment earlier; it also replays every existing object as
  `ADDED`.
- **`timeout_seconds`** asks the server to end the stream after that long; your loop then
  re-watches from the last `rv` it saw. Streams also end for other reasons (the API server
  restarts, a proxy drops idle connections), so production watch loops always re-watch.
- **`410 Gone`**: the `resourceVersion` you asked for is too old (etcd compacted it). Relist
  and start again from the new list's version.
- An object **entering** your label selector arrives as `ADDED`; one leaving it as `DELETED`,
  even though neither was created or deleted.
- This list-then-watch loop is exactly what controllers do, via client-go's informers in Go
  ([module 13](../../13-extending-kubernetes/)). In Python, `kopf` is a framework that does it
  for you. For a periodic job, a plain list on a schedule is often enough.

## Try it

Run the [challenge](challenge/)'s `./setup.sh` first (it creates `.venv/` with the pinned
clients, the `m20-l04` namespaces and the fake Cloud Storage API). From `challenge/`:

```bash
.venv/bin/python - <<'EOF'
from kubernetes import client, config
config.load_kube_config(context="k3d-practice")
apps = client.AppsV1Api()
resp = apps.list_namespaced_deployment("m20-l04", label_selector="tier=backend", limit=4)
print([d.metadata.name for d in resp.items], "more:", bool(resp.metadata._continue))
resp = apps.list_namespaced_deployment("m20-l04", label_selector="tier=backend", limit=4,
                                       _continue=resp.metadata._continue)
print([d.metadata.name for d in resp.items])
d = apps.patch_namespaced_deployment("legacy-cron", "m20-l04",
                                     {"metadata": {"labels": {"owner": "nobody"}}}, dry_run="All")
print("dry run says:", d.metadata.labels.get("owner"))
print("stored:", apps.read_namespaced_deployment("legacy-cron", "m20-l04").metadata.labels.get("owner"))
EOF
```

You'll see four backend Deployments with `more: True`, the next four, then `dry run says:
nobody` and `stored: None`: the server validated and returned the change without saving it.

Now a watch. In one terminal:

```bash
.venv/bin/python - <<'EOF'
from kubernetes import client, config, watch
config.load_kube_config(context="k3d-practice")
apps = client.AppsV1Api()
rv = apps.list_namespaced_deployment("m20-l04").metadata.resource_version
for ev in watch.Watch().stream(apps.list_namespaced_deployment, "m20-l04",
                               resource_version=rv, timeout_seconds=20):
    print(ev["type"], ev["object"].metadata.name, ev["object"].metadata.labels.get("color"))
EOF
```

and within 20 seconds, in another:

```bash
kubectl --context k3d-practice -n m20-l04 label deploy web color=blue
kubectl --context k3d-practice -n m20-l04 label deploy web color-
```

The watcher prints `MODIFIED web blue`, then `MODIFIED web None`, and exits after 20 seconds.
Finally, the real Cloud Storage client against the fake:

```bash
curl -s -X POST http://127.0.0.1:18340/_admin/reset
STORAGE_EMULATOR_HOST=http://127.0.0.1:18340 .venv/bin/python - <<'EOF'
from google.cloud import storage
gcs = storage.Client(project="demo-project")
print(type(gcs._credentials).__name__)
print([b.name for b in gcs.list_buckets()])
EOF
curl -s http://127.0.0.1:18340/_admin/log | python3 -c 'import json,sys; [print(r["method"], r["path"], r["query"].get("pageToken")) for r in json.load(sys.stdin)["requests"]]'
```

`AnonymousCredentials`, all eight buckets, and the request log shows three list requests: the
iterator followed `nextPageToken` for you. (`gcs._credentials` is a private attribute, used
here only to show what ADC picked.)

## Common mistakes

- **Taking the first page**: `list_namespaced_*` without following `_continue`, or one page of
  a cloud pager.
- **Key files**: `GOOGLE_APPLICATION_CREDENTIALS` pointing at a JSON key checked into a repo
  or baked into an image. Use ADC with workload identity.
- **No context**: `load_kube_config()` with no `context=` acts on whatever is current; the day
  that's production, the tool does too.
- **Replacing instead of patching**: a read-modify-`replace` that drops fields another
  controller set, or loses a race with `409 Conflict`.
- **`put_bucket_tagging` (or any "set" API) to add one tag**: the others disappear.
- **Mutations without preconditions**: either no retries on transient errors, or retries that
  overwrite someone else's change.
- **Watching without a `resource_version`**: events between list and watch are lost, and every
  object is replayed as `ADDED`.
- **No `timeout_seconds` and no re-watch**: the stream ends silently when the connection
  drops, and the tool sits there doing nothing.
- **Catching `Exception` around SDK calls**: a `403` (missing IAM role) gets logged as "error"
  and the run reports success. Catch the specific exception or fail.

## AWS ↔ GCP

See the table under "The same ideas in boto3". For Kubernetes the client is the same on GKE
and EKS; what differs is how a pod gets cloud credentials (Workload Identity vs IRSA/Pod
Identity) and how your kubeconfig authenticates (the `gke-gcloud-auth-plugin` vs `aws eks
get-token`).

## Check yourself

1. A tool works on your laptop and fails with `DefaultCredentialsError` in a CI job. What is
   ADC looking for, and what's the right fix for CI?
2. Why does `bucket.patch()` raise `ServiceUnavailable` on a `503` while
   `bucket.patch(if_metageneration_match=...)` succeeds after a retry?
3. Your Kubernetes tool lists 3,000 Pods with `limit=500`. What do you do with
   `resp.metadata._continue`, and what happens if you ignore it?
4. Why list first and then watch from the list's `resourceVersion`, instead of just watching?
5. You need to add one label to a Deployment. Compare a strategic merge patch with read,
   modify, `replace`.
6. A boto3 tool adds a `CostCenter` tag with `put_bucket_tagging`. What happens to the
   bucket's other tags, and how do you fix it?

<details>
<summary>Answers</summary>

1. ADC looks for `GOOGLE_APPLICATION_CREDENTIALS`, then the gcloud ADC file, then the metadata
   server. CI has none of them. The right fix is workload identity federation (the CI
   provider's OIDC token exchanged for Google credentials, configured through a credentials
   config file), not a service-account key stored as a secret.
2. A conditional PATCH is safe to repeat (if the first attempt was applied, the retry fails
   with `412` instead of overwriting anything), so the library's default retry policy retries
   it. An unconditional PATCH might not be safe to repeat, so the library doesn't retry it and
   raises the `503` to you.
3. Call the list again with `_continue=token` until the returned token is empty. Ignoring it,
   you process 500 Pods and believe there are only 500.
4. The list gives you the current state *and* the version it represents; watching from that
   version streams every change after it, so nothing is missed in between. A bare watch starts
   at "now", can miss changes, and replays all existing objects as `ADDED`.
5. The patch sends only the label and merges it on the server, touching nothing else and never
   conflicting. Read-modify-replace sends the whole object back with the `resourceVersion` you
   read, so it fails with `409` if anything changed meanwhile, and can overwrite fields you
   didn't mean to own. For one label, patch.
6. They're deleted: `put_bucket_tagging` replaces the entire tag set. Read the current tags
   with `get_bucket_tagging` (handling `NoSuchTagSet`), merge, then put the merged set.

</details>

## Further reading

- *Python for DevOps* (Gift, Behrman, Deza, Gheorghiu): ch. 9, "Cloud Computing", and ch. 12,
  "Container Orchestration: Kubernetes". The book drives GKE through Pulumi and `kubectl`; this
  lesson uses the client libraries directly.
- Google Cloud: [How Application Default Credentials works](https://cloud.google.com/docs/authentication/application-default-credentials),
  [Python client library for Cloud Storage](https://cloud.google.com/python/docs/reference/storage/latest),
  [Cloud Storage retry strategy](https://cloud.google.com/storage/docs/retry-strategy),
  [request preconditions](https://cloud.google.com/storage/docs/request-preconditions),
  [Workload Identity Federation for GKE](https://cloud.google.com/kubernetes-engine/docs/concepts/workload-identity).
- [google-api-core retry](https://googleapis.dev/python/google-api-core/latest/retry.html).
- [Kubernetes Python client](https://github.com/kubernetes-client/python) (README and
  `examples/`); Kubernetes docs: [API concepts](https://kubernetes.io/docs/reference/using-api/api-concepts/)
  (resource versions, watches, chunking), [labels and selectors](https://kubernetes.io/docs/concepts/overview/working-with-objects/labels/).
- boto3: [credentials](https://boto3.amazonaws.com/v1/documentation/api/latest/guide/credentials.html),
  [paginators](https://boto3.amazonaws.com/v1/documentation/api/latest/guide/paginators.html),
  [retries](https://boto3.amazonaws.com/v1/documentation/api/latest/guide/retries.html).
