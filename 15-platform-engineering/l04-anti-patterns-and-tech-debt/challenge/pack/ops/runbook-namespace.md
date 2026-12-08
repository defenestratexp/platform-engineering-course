# Runbook: new team namespace (PLAT ticket)

Target: 5 working days from ticket to reply.

1. Check the ticket names a cost centre and a team lead. If not, ask on the ticket.
2. `kubectl create namespace <team>-<env>` in the right cluster.
3. Copy the RoleBindings from a team with similar needs:
   `kubectl get rolebinding -n orders-prod -o yaml | sed ... | kubectl apply -f -`
4. Apply the default ResourceQuota from `ops/quota-default.yaml`, editing CPU by hand if
   the ticket asks for more.
5. Add labels if the requester asked for them.
6. Reply on the ticket with the namespace name and close it.

Repeat for staging. For databases, DNS names and certificates, see the matching runbooks.
