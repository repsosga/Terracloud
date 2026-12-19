#!/usr/bin/env python3
"""
Push every tagged image of an OCI image layout to an Azure Container Registry,
using only the registry HTTP API (Docker Registry HTTP API v2).

Why: the L9 export stores Docker v2 manifests inside an OCI layout (kept
byte for byte to preserve the digests); skopeo's `oci:` transport refuses to
read them back. This script pushes every blob as is, then every manifest byte
for byte with its own media type, so the digests are identical to the export.
It checks the digest returned by the registry for every manifest.

Usage: push-oci-layout.py <layout dir> <registry name> <repository>
       e.g. push-oci-layout.py /tmp/x/images-oci lptcdgwc001de4d93ee terracloud-api
Auth: the Azure CLI session (az acr login --expose-token), exchanged for a
registry access token limited to pull and push on this repository.
"""
import hashlib
import json
import os
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request


def stop(message):
    sys.exit(f"STOP: {message}")


if len(sys.argv) != 4:
    stop(f"usage: {sys.argv[0]} <layout dir> <registry name> <repository>")
layout, acr, repo = sys.argv[1:4]
host = f"{acr}.azurecr.io"
base = os.environ.get("REGISTRY_BASE", f"https://{host}")   # override for tests only

if "REGISTRY_BASE" in os.environ:
    token = "test"
else:
    refresh = subprocess.run(["az", "acr", "login", "-n", acr, "--expose-token", "--query", "accessToken", "-o", "tsv"],
                             capture_output=True, text=True, check=True).stdout.strip()
    form = urllib.parse.urlencode({"grant_type": "refresh_token", "service": host,
                                   "scope": f"repository:{repo}:pull,push", "refresh_token": refresh}).encode()
    with urllib.request.urlopen(urllib.request.Request(f"{base}/oauth2/token", data=form)) as r:
        token = json.load(r)["access_token"]


def call(method, url, body=None, headers=None):
    url = url if url.startswith("http") else base + url
    request = urllib.request.Request(url, data=body, method=method,
                                     headers={"Authorization": f"Bearer {token}", **(headers or {})})
    try:
        return urllib.request.urlopen(request)
    except urllib.error.HTTPError as e:
        stop(f"{method} {url.split('?')[0]} -> HTTP {e.code}: {e.read()[:300]!r}")


def read(digest):
    algo, value = digest.split(":", 1)
    with open(os.path.join(layout, "blobs", algo, value), "rb") as f:
        data = f.read()
    if "sha256:" + hashlib.sha256(data).hexdigest() != digest:
        stop(f"blob {digest} is corrupt in the layout")
    return data


pushed = set()


def push_blob(digest):
    if digest in pushed:
        return
    location = call("POST", f"/v2/{repo}/blobs/uploads/").headers["Location"]
    separator = "&" if "?" in location else "?"
    call("PUT", f"{location}{separator}digest={urllib.parse.quote(digest)}", read(digest),
         {"Content-Type": "application/octet-stream"})
    pushed.add(digest)


def push_manifest(descriptor, reference):
    body = read(descriptor["digest"])
    doc = json.loads(body)
    media_type = doc.get("mediaType") or descriptor.get("mediaType")
    if not media_type:
        stop(f"no media type for manifest {descriptor['digest']}")
    if "manifests" in doc:                        # index or manifest list: children first
        for child in doc["manifests"]:
            push_manifest(child, child["digest"])
    else:
        for leaf in [doc["config"], *doc.get("layers", [])]:
            push_blob(leaf["digest"])
    response = call("PUT", f"/v2/{repo}/manifests/{reference}", body, {"Content-Type": media_type})
    returned = response.headers.get("Docker-Content-Digest")
    if returned != descriptor["digest"]:
        stop(f"registry returned digest {returned} for {reference}, expected {descriptor['digest']}")
    return returned


index = json.load(open(os.path.join(layout, "index.json")))
for entry in index["manifests"]:
    tag = (entry.get("annotations") or {}).get("org.opencontainers.image.ref.name")
    if not tag:
        stop(f"manifest {entry['digest']} has no tag in index.json")
    digest = push_manifest(entry, tag)
    print(f"OK {repo}:{tag} pushed, digest {digest[:19]}… equals the export")
print(f"{len(pushed)} blobs pushed")