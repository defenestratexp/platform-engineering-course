"""Test-case generator for p6-tf-module-policy.

Builds inputs only: one small module library per case. verify.sh holds the sha256 of the
expected output (and exit code) for each case, never the output. `python3 gen.py sample
<dir>` writes the practice library that setup.sh makes.

Don't read the case list below before you're done: it names every trap.
"""
import os
import sys

VERSIONS = '''terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "%s"
    }
  }
}
'''
VARIABLES = '''variable "name" {
  description = "Name prefix for every resource."
  type        = string
}

variable "tags" {
  description = "Tags merged into every resource."
  type        = map(string)
  default     = {}
}
'''
MAIN = '''resource "aws_s3_bucket" "this" {
  bucket = var.name
  tags   = merge(var.tags, { ManagedBy = "terraform" })
}
'''
OUTPUTS = '''output "id" {
  description = "Bucket name."
  value       = aws_s3_bucket.this.id
}
'''
README = "# module\n\nUsage goes here.\n"


def module(**over):
    files = {"versions.tf": VERSIONS % ">= 5.0, < 6.0", "variables.tf": VARIABLES, "main.tf": MAIN,
             "outputs.tf": OUTPUTS, "README.md": README}
    for k, v in over.items():
        k = k.replace("_tf", ".tf").replace("_md", ".md")
        if v is None:
            files.pop(k, None)
        else:
            files[k] = v
    return files


def lib_clean():
    return {"s3-bucket": module(), "vpc": module(versions_tf=VERSIONS % "~> 5.0")}


def lib_unbounded():
    return {"s3-bucket": module(versions_tf=VERSIONS % ">= 5.0.0"),
            "vpc": module(versions_tf=VERSIONS % "5.31.0"),
            "kms-key": module(versions_tf=VERSIONS % ">= 5.0, != 5.10.0")}


def lib_multi_provider():
    v = '''terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0, < 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.0"
    }
    tls = {
      source = "hashicorp/tls"
    }
  }
}
'''
    return {"rds-instance": module(versions_tf=v)}


def lib_missing():
    return {"efs": module(outputs_tf=None, README_md=None),
            "docs-only": {"README.md": "# not a module yet\n"},
            "_shared": {"notes.txt": "skipped: underscore\n"}}


def lib_required_version():
    v = (VERSIONS % "~> 5.0").replace('  required_version = ">= 1.5.0"\n\n', "")
    return {"sns-topic": module(versions_tf=v)}


def lib_provider_block():
    return {"alb": module(main_tf=MAIN + '\nprovider "aws" {\n  region = "us-east-1"\n}\n')}


def lib_variables():
    v = '''variable "name" {
  type = string
}

variable "settings" {
  type = object({
    description = string
    retention   = number
  })
}

variable "subnets" {
  description = "Subnet IDs."
  validation {
    condition     = length(var.subnets) > 0
    error_message = "Give at least one subnet."
  }
}

variable "ok" {
  description = <<-EOT
    A heredoc description,
    over two lines.
  EOT
  type        = bool
}
'''
    return {"ecs-service": module(variables_tf=v)}


def lib_comments():
    v = '''terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # version = ">= 5.0, < 6.0"
      // version = "~> 5.0"
      version = ">= 5.0" /* , < 6.0 */
    }
  }
}
'''
    o = '''output "arn" {
  # description = "ARN."
  value = "x"
}

/*
output "old" {
  value = "gone"
}
*/
'''
    return {"lambda": module(versions_tf=v, outputs_tf=o)}


def lib_many():
    libs = {}
    for i in range(60):
        name = f"m{i:02d}"
        libs[name] = module(versions_tf=VERSIONS % (">= 5.0.0" if i % 3 == 0 else "~> 5.0"))
    libs["m07"].pop("README.md")
    return libs


def lib_sample():
    return {"s3-bucket": module(),
            "sqs-queue": module(versions_tf=VERSIONS % ">= 5.0.0"),
            "iam-role": module(outputs_tf='output "arn" {\n  value = "x"\n}\n')}


CASES = [
    ("clean", "two good modules", lib_clean),
    ("unbounded", "open-ended and pinned constraints", lib_unbounded),
    ("multi-provider", "several providers in one module", lib_multi_provider),
    ("missing", "missing files, and directories that aren't modules", lib_missing),
    ("required-version", "no required_version", lib_required_version),
    ("provider-block", "a provider block inside a module", lib_provider_block),
    ("variables", "variables, nested types, validation, heredocs", lib_variables),
    ("comments", "commented-out lines", lib_comments),
    ("many", "60 modules", lib_many),
]


def write_lib(root, lib):
    for mod, files in lib.items():
        d = os.path.join(root, mod)
        os.makedirs(d, exist_ok=True)
        for f, body in files.items():
            with open(os.path.join(d, f), "w") as fh:
                fh.write(body)
    with open(os.path.join(root, "README.md"), "w") as fh:  # a file, not a module
        fh.write("# modules\n")


def cases(workdir):
    out = []
    for name, desc, fn in CASES:
        root = os.path.join(workdir, name, "modules")
        write_lib(root, fn())
        out.append({"name": name, "desc": desc, "args": [root], "exit_code": True})
    return out


def lib_library():
    """The module library setup.sh writes to work/tf-modules/aws/modules: mostly good
    modules, with vpc and two others still pinned open-ended (>= 5.0.0)."""
    lib = {}
    for name in ["alb", "ecs-service", "iam-role", "kms-key", "rds-postgres", "s3-bucket",
                 "sns-topic", "sqs-queue", "vpc", "vpc-flow-logs"]:
        lib[name] = module()
    for name in ["vpc", "vpc-flow-logs", "rds-postgres"]:
        lib[name] = module(versions_tf=VERSIONS % ">= 5.0.0")
    return lib


if __name__ == "__main__" and sys.argv[1:2] == ["sample"]:
    write_lib(sys.argv[2], lib_sample())
if __name__ == "__main__" and sys.argv[1:2] == ["library"]:
    write_lib(sys.argv[2], lib_library())
