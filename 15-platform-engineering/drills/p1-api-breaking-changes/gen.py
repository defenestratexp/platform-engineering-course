"""Test-case generator for p1-api-breaking-changes.

Builds inputs only: an old.json / new.json pair of OpenAPI 3.0 specs per case. verify.sh
holds the sha256 of the expected output (and exit code) for each case, never the output.
`python3 gen.py sample <dir>` writes the practice pair that setup.sh makes.

Don't read the case list below before you're done: it names every trap.
"""
import copy
import json
import os
import sys


def base(version="1.4.0"):
    ref = lambda n: {"$ref": f"#/components/schemas/{n}"}
    js = lambda s: {"content": {"application/json": {"schema": s}}}
    idp = {"name": "id", "in": "path", "required": True, "schema": {"type": "string"},
           "description": "Deployment ID."}
    return {
        "openapi": "3.0.3",
        "info": {"title": "Shipit Deploy API", "version": version,
                 "description": "Create and inspect deployments of internal services."},
        "paths": {
            "/deployments": {
                "get": {"summary": "List deployments",
                        "parameters": [
                            {"name": "service", "in": "query", "schema": {"type": "string"},
                             "description": "Only this service."},
                            {"name": "limit", "in": "query", "schema": {"type": "integer"},
                             "description": "Page size."}],
                        "responses": {"200": dict(description="OK", **js(ref("DeploymentList")))}},
                "post": {"summary": "Create a deployment",
                         "parameters": [{"name": "dry_run", "in": "query",
                                         "schema": {"type": "boolean"},
                                         "description": "Validate only."}],
                         "requestBody": dict(required=True, **js(ref("DeploymentRequest"))),
                         "responses": {"201": dict(description="Created", **js(ref("Deployment")))}},
            },
            "/deployments/{id}": {
                "get": {"summary": "Get a deployment", "parameters": [idp],
                        "responses": {"200": dict(description="OK", **js(ref("Deployment"))),
                                      "404": {"description": "Not found"}}},
                "delete": {"summary": "Cancel a deployment", "parameters": [idp],
                           "responses": {"204": {"description": "Cancelled"}}},
            },
        },
        "components": {"schemas": {
            "DeploymentRequest": {"type": "object", "required": ["service", "version"],
                                  "properties": {
                                      "service": {"type": "string", "description": "Service name."},
                                      "version": {"type": "string", "description": "Image tag."},
                                      "environment": ref("Environment"),
                                      "strategy": {"type": "string", "enum": ["rolling", "canary"]}}},
            "Deployment": {"type": "object", "properties": {
                "id": {"type": "string"},
                "service": {"type": "string"},
                "version": {"type": "string"},
                "environment": ref("Environment"),
                "status": ref("Status"),
                "created_at": {"type": "string", "description": "RFC 3339 time."}}},
            "DeploymentList": {"type": "object", "properties": {
                "items": {"type": "array"},
                "next_page": {"type": "string"}}},
            "Environment": {"type": "string", "enum": ["dev", "staging", "prod"]},
            "Status": {"type": "string", "enum": ["pending", "running", "succeeded", "failed"]},
        }},
    }


S = lambda spec: spec["components"]["schemas"]
P = lambda spec, path, m: spec["paths"][path][m]


def v(spec, version):
    spec["info"]["version"] = version
    return spec


def case_same():
    return base(), base()


def case_docs():
    new = v(base(), "1.4.1")
    P(new, "/deployments", "get")["summary"] = "List recent deployments"
    S(new)["Deployment"]["properties"]["created_at"]["description"] = "When it was created, RFC 3339."
    new["info"]["description"] = "Deployments of internal services."
    return base(), new


def case_additive():
    new = v(base(), "1.5.0")
    P(new, "/deployments", "get")["parameters"].append(
        {"name": "environment", "in": "query", "schema": {"type": "string"}})
    S(new)["Deployment"]["properties"]["commit_sha"] = {"type": "string"}
    new["paths"]["/deployments/{id}/rollback"] = {"post": {
        "summary": "Roll back", "parameters": [copy.deepcopy(P(new, "/deployments/{id}", "get")["parameters"][0])],
        "responses": {"202": {"description": "Accepted"}}}}
    return base(), new


def case_enum_ref():
    new = v(base(), "1.5.0")
    S(new)["Environment"]["enum"].append("perf")
    return base(), new


def case_required():
    new = v(base(), "2.0.0")
    S(new)["DeploymentRequest"]["required"].append("strategy")
    return base(), new


def case_removed():
    new = v(base(), "1.5.0")
    del new["paths"]["/deployments/{id}"]["delete"]
    del S(new)["Deployment"]["properties"]["created_at"]
    P(new, "/deployments", "post")["parameters"] = []
    return base(), new


def case_type_change():
    new = v(base(), "2.0.0")
    P(new, "/deployments", "get")["parameters"][1]["schema"] = {"type": "string"}
    S(new)["Status"]["enum"].remove("failed")
    return base(), new


def case_zero():
    old = base("0.3.2")
    new = v(base(), "0.4.0")
    rq = S(new)["DeploymentRequest"]
    rq["properties"]["owner"] = {"type": "string", "description": "Owning team."}
    rq["required"].append("owner")
    return old, new


def case_deprecate():
    new = v(base(), "1.4.1")
    P(new, "/deployments", "get")["deprecated"] = True
    S(new)["DeploymentList"]["properties"]["total"] = {"type": "integer"}
    return base(), new


def case_chained_ref():
    new = v(base(), "1.5.0")
    S(new)["StatusV2"] = {"type": "string",
                          "enum": ["pending", "running", "succeeded", "failed", "cancelled"]}
    S(new)["Status"] = {"$ref": "#/components/schemas/StatusV2"}
    return base(), new


def case_sample():
    new = v(base(), "1.5.0")
    S(new)["DeploymentRequest"]["properties"]["notes"] = {"type": "string"}
    S(new)["DeploymentRequest"]["properties"]["strategy"]["enum"].append("blue-green")
    P(new, "/deployments/{id}", "get")["summary"] = "Fetch one deployment"
    return base(), new


CASES = [
    ("same", "identical specs", case_same),
    ("docs", "wording changes only", case_docs),
    ("additive", "new param, property and operation", case_additive),
    ("enum-ref", "a shared enum gains a value", case_enum_ref),
    ("required", "an optional field becomes required", case_required),
    ("removed", "things go away; declared version is wrong", case_removed),
    ("type-change", "a type changes, an enum value goes", case_type_change),
    ("zero", "0.y.z versioning", case_zero),
    ("deprecate", "a deprecation; declared version is wrong", case_deprecate),
    ("chained-ref", "a $ref to a $ref", case_chained_ref),
]


def write_pair(d, pair):
    os.makedirs(d, exist_ok=True)
    for name, spec in zip(("old.json", "new.json"), pair):
        with open(os.path.join(d, name), "w") as fh:
            json.dump(spec, fh, indent=2)
            fh.write("\n")
    return [os.path.join(d, "old.json"), os.path.join(d, "new.json")]


def cases(workdir):
    out = []
    for name, desc, fn in CASES:
        args = write_pair(os.path.join(workdir, name, "in"), fn())
        out.append({"name": name, "desc": desc, "args": args, "exit_code": True})
    return out


if __name__ == "__main__" and sys.argv[1:2] == ["sample"]:
    write_pair(sys.argv[2], case_sample())
