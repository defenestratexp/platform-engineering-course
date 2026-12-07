# jenkins-shared-lib

A Jenkins shared pipeline library that pushes build status to an
[ntfy](https://ntfy.sh) server. Pipelines call it from `post { always {} }`.

## Steps

| Step | Purpose |
|------|---------|
| `notifyNtfy(topic:, title:, message:, tags:, priority:, server:, credentialsId:)` | Lowest-level publish helper. |
| `notifyJenkinsBuild(topic:, onlyOnStatusChange:, context:)` | Drop-in for `post { always {} }`. Formats job name, status, duration and build URL. By default it skips green-after-green builds. `context` leads the title with what the build actually did. |
| `notifyOnFailure(topic:)` | Strict variant: only notifies when the build is not SUCCESS, with no recovery pings. |

`notifyJenkinsBuild` and `notifyOnFailure` also accept `server:` and `credentialsId:` and pass
them through. Each step has a `vars/<step>.txt` help page shown in Jenkins' Pipeline Syntax
reference.

Result mapping (`src/com/example/platform/Ntfy.groovy`):

| Result | Tag | Priority | Sent by `notifyJenkinsBuild` |
|--------|-----|----------|------------------------------|
| SUCCESS | `white_check_mark` | default | only when the previous build was not SUCCESS |
| UNSTABLE | `warning` | default | always |
| FAILURE | `x` | high | always |
| ABORTED | `no_entry_sign` | default | always |

With `onlyOnStatusChange: false` every result is sent.

## Setup (once, in Jenkins)

1. Add a **Secret text** credential with ID `ntfy-admin-token` holding the ntfy bearer token.
2. Manage Jenkins → System → Global Pipeline Libraries → Add: name `jenkins-shared-lib`,
   default version `main`, Git retrieval from this repository.

## Using it

```groovy
@Library('jenkins-shared-lib') _

pipeline {
    agent any
    stages {
        stage('Build') { steps { sh 'echo do work' } }
    }
    post {
        always { notifyJenkinsBuild() }
    }
}
```

## Local testing

There is no unit-test scaffolding yet. The steps are thin wrappers and get exercised by the
real pipelines.
