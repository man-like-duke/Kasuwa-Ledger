# 0003: Single-instance, single-AZ production stack

## Status

Accepted.

## Context

The product is a portfolio demo for a single shop with no real customer data. Production is created
for a recording/review session and destroyed afterwards (`docs/decisions/0004-ephemeral-prod.md`).
The natural architecture for a "real" deployment — multiple AZs, a load balancer, a NAT gateway,
private subnets, an Elastic IP — is both unnecessary and expensive for a host that exists for a few
hours at a time.

The choices that matter are therefore:

- one EC2 instance in one availability zone;
- a public subnet with a public IPv4 assigned directly to the instance (no EIP, no NAT, no load
  balancer);
- the API, Postgres and all monitoring co-located on that one host behind a single security group;
- a dynamic public IPv4 kept in sync with a DuckDNS domain rather than a paid static address.

## Decision

The production stack is a single `t3.micro` in one AZ:

- **Network** (`infra/modules/network`): one VPC, one public subnet pinned to the first AZ
  (`<region>a` via a zone-name filter), an internet gateway and a public route table. No NAT
  gateway, no private subnet. The VPC default security group is emptied.
- **Compute** (`infra/modules/compute`): one Ubuntu 24.04 instance with
  `associate_public_ip_address = true`, an encrypted gp3 root volume with
  `delete_on_termination = true`, IMDSv2 required, and an instance role scoped to SSM management,
  `/kasuwa/*` parameter reads and the backups bucket.
- **Security** (`infra/modules/security`): one security group allowing TCP 80/443 ingress and all
  egress, no SSH.
- **Co-location**: Postgres, the API, Prometheus, Grafana and node-exporter all run on that host
  via Docker Compose. Isolation comes from loopback port binds and the security group, not subnet
  segmentation.

## Consequences

- **Low cost**: no NAT gateway hourly charge, no Elastic IP, no load balancer, no extra EBS volumes.
  The only billable compute/network is the instance, its root volume and its public IPv4
  (see the Cost section of `README.md`).
- **Single point of failure**: an AZ outage or instance failure takes the whole service down, and
  there is no SSH fallback if the SSM agent breaks. Recovery is replacing the instance.
- **Dynamic public IP**: `associate_public_ip_address` does not guarantee a stable address; the
  DuckDNS timer corrects the record at boot and every five minutes. Clients that hardcode the IP
  break (documented in `docs/known-limitations.md`).
- **No private tier**: egress is unrestricted and the host is publicly addressed, so the security
  group and Docker loopback binds are the only network isolation.
- **Fit on 1 GB**: the compose services are memory-capped to sum to 704m so Docker, the kernel and
  page cache have the rest.

These consequences are accepted because production is session-scoped and destroyed; the trade-offs
are itemised in `docs/known-limitations.md`.

## Alternatives considered

- **Multi-AZ + load balancer + NAT + private subnets**: production-grade but carries NAT/LB/EIP
  hourly costs and far more moving parts for a demo host that is down most of the month. Rejected.
- **Stop the instance instead of destroying it**: keeps the root volume and (stale) certificates
  and still pays for EBS; does not exercise the clean-rebuild path. Rejected (see
  `docs/decisions/0004-ephemeral-prod.md`).
- **Elastic IP for a stable address**: adds a per-hour charge and an idle-EIP charge risk; the
  DuckDNS timer already handles the dynamic address for zero marginal cost. Rejected.
