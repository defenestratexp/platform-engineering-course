# l02 ☁ cloud lab (EKS): a broken IRSA chain, for real

**☁ cloud · ☁ untested: validate only.** This Terraform has been checked with
`terraform init -backend=false`, `fmt -check` and `validate`, never applied. Expect to fix
small things on first run, and tell the course maintainers what you changed.

**Cost (estimate, as of 2026-12; check <https://aws.amazon.com/eks/pricing/> and
<https://aws.amazon.com/ec2/spot/pricing/>):**

| Item | Approx. per hour |
|---|---|
| EKS control plane (standard support) | $0.10 |
| 1 x t3.small Spot instance | about $0.01 |
| Public IPv4 address for the node | $0.005 |
| 20 GB gp2/gp3 root volume | well under $0.01 |
| S3 bucket with one object | negligible |
| **Total** | **about $0.12 per hour** |

Creating an EKS cluster takes 10-15 minutes and deleting it another 5-10; budget an hour of
cluster time. **Always run `./teardown.sh`.** No NAT gateway is created (it would cost more
than everything else); the node sits in a public subnet with a public IP.

## What it builds

`infra/` (Terraform, every taggable resource tagged `course=platform-engineering`): a VPC with
two public subnets, an EKS cluster (API authentication mode, your identity as admin), a managed
node group with one Spot `t3.small`, the cluster's IAM OIDC provider, a bucket with
`hello.txt`, and a `reader` role allowed `s3:GetObject` on it. `setup.sh` deploys a `reader`
workload in namespace `wi-lab` whose service account is annotated for that role. **One link
of the chain is broken.**

The Terraform is deliberately one flat root module so the whole chain is readable in one
place. In a real estate it would be split as in 08 [l02](../../../../../08-terraform/l02-module-design/)
(a cluster module, a workload-identity module called once per workload) and run per region as in
[l08](../../../../../08-terraform/l08-advanced-providers/).

## Run it

```bash
export AWS_PROFILE=YOUR_SANDBOX_PROFILE    # an account you can delete things in
./setup.sh
export KUBECONFIG=$PWD/.kubeconfig
kubectl -n wi-lab exec deploy/reader -- aws s3 cp s3://BUCKET/hello.txt -    # fails
```

Start with `aws sts get-caller-identity` inside the pod, then walk the chain (pod spec, OIDC
provider, trust policy, role policy). Fix it in `infra/` and re-apply. Remember what changes
reach running pods and what doesn't. `./verify.sh` passes when the pod reads the object as the
reader role.

Extra practice: add the `eks-pod-identity-agent` add-on and a Pod Identity association, remove
the annotation, and move the same workload to Pod Identity.

## Clean up

```bash
./teardown.sh     # terraform destroy, then lists anything still tagged course=platform-engineering
```

Needs: Terraform 1.9+, AWS CLI v2 with credentials, kubectl, and permission to create VPCs,
EKS clusters, IAM roles and OIDC providers, and S3 buckets.
