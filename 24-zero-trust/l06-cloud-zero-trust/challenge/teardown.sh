#!/usr/bin/env bash
# l06 teardown: removes what terraform generated in work/ (.terraform/, the lock file, any
# plan or state files). Your .tf files are kept, and so is .cache/ (terraform and the
# provider); delete .cache/ too if you want the space back. Nothing exists in any cloud.
set -uo pipefail
DRILL_DIR="$(cd "$(dirname "$0")" && pwd)"
W="${DRILL_DIR:?}/work"
[ -d "$W" ] || { echo "no work/ directory; nothing to clean."; exit 0; }
rm -rf "${W:?}/.terraform" "${W:?}/.terraform.lock.hcl"
rm -f "${W:?}"/*.tfplan "${W:?}"/terraform.tfstate*
echo "work/.terraform and generated files removed (your .tf files and .cache/ kept)."
