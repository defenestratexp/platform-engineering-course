# sd06: Secure intake for export-controlled files

**Time:** 45 minutes out loud, then 15 minutes to write up.

## The problem

Customers upload CAD drawings and specs (up to 2 GB each, about 5,000 a day) that are export-controlled. Files must be malware-scanned, stored encrypted, viewable only by authorized US-person staff and specific suppliers, and every access must be audited. Design the intake, storage and access system.

## Your answer must cover

- The upload path and where untrusted bytes are isolated
- Scanning, quarantine, and what happens when the scanner is down
- Encryption and key ownership
- Authorization for staff and for outside suppliers
- The audit trail, and how you'd answer an auditor's question about one file

The interviewer has answers ready for reasonable clarifying questions. If you
work alone, write down your assumptions and use them consistently.

## Deliver

- One diagram (paper photo or Excalidraw export), saved next to your notes as `sd06.png`.
- A one-page write-up in `MY-NOTES.md`: requirements, numbers, design,
  trade-offs (with the option you didn't pick), failure modes, security, cost.
- Your rubric self-score (see `README.md`) before asking for a critique.

## GCP version (after week 3)

Do it with Cloud Storage, Cloud KMS, VPC Service Controls and Cloud Audit Logs.
