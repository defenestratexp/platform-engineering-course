# sd10: GPU training cluster for a small ML team

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

A 10-person startup bought 8 on-premises GPU servers for model training, and also has burst access to cloud GPUs. Five engineers in two countries need to reserve GPUs, run training jobs and get results, while some customer data must stay under US control. Design networking, access and scheduling.

## Your answer must cover

- How engineers reach the cluster securely, and how access differs by person
- Scheduling and reservations, and preventing one person hogging it
- Data movement between cloud storage and the on-prem servers
- Bursting to cloud GPUs when the cluster is full
- Monitoring utilization and failures

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd10.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it with GKE GPU node pools, Dynamic Workload Scheduler and Cloud Interconnect or VPN.
