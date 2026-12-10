# Spec: deploy freeze windows

The platform's deploy API gets freeze windows: periods when routine deploys to a tier
are refused, with a break-glass path for emergencies. Owner: platform delivery team.

## Requirements

### REQ-1: Freeze windows block routine deploys

WHEN a deploy request arrives during an active freeze window for the service's tier,
THE SYSTEM SHALL reject it with status 423 and name the window.

- AC-1.1 (TestFreezeRejectsDeploy): a deploy to a frozen tier gets 423
- AC-1.2 (TestFreezeNamesWindow): the 423 body names the window and when it ends

### REQ-2: Break-glass deploys are possible and recorded

WHEN a deploy request carries an approved break-glass ticket during a freeze,
THE SYSTEM SHALL accept it AND write the ticket ID to the audit log.

- AC-2.1 (TestBreakGlassAllowed): a deploy with an approved ticket is accepted
- AC-2.2 (TestBreakGlassAudited): the audit entry holds the ticket ID and the approver

### REQ-3: The freeze calendar is configuration

WHEN the freeze calendar file changes, THE SYSTEM SHALL apply it within 60 seconds
without a restart.

- AC-3.1 (TestCalendarReload): a new window applies within 60s, no restart

## Design notes

Free text here is ignored by the runner: design.md would normally hold this.

## Tasks

### TASK-1: Calendar model and parser

- implements: REQ-3
- estimate: 2

### TASK-2: Freeze check in the deploy API

- implements: REQ-1
- covers: AC-1.1, AC-1.2
- depends: TASK-1
- estimate: 3

### TASK-3: Hot reload of the calendar

- implements: REQ-3
- covers: AC-3.1
- depends: TASK-1
- estimate: 2

### TASK-4: Break-glass path

A security boundary: a person approves this task before any agent starts it.

- implements: REQ-2
- covers: AC-2.1
- depends: TASK-2
- checkpoint: yes
- estimate: 2

### TASK-5: Audit record for overrides

- implements: REQ-2
- covers: AC-2.2
- depends: TASK-4
