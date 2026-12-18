"""Downloads every file of every Storage bucket (service key), keeping the paths.

    python3 storage_dump.py <supabase url> <target dir>    (env SERVICE_KEY)

Writes <target dir>/<bucket>/<path>; prints one line per bucket.
Used by scripts/backup-prod.sh.
"""
import json, os, sys, urllib.parse, urllib.request

base, target = sys.argv[1].rstrip("/"), sys.argv[2]
key = os.environ["SERVICE_KEY"]
headers = {"apikey": key, "Authorization": "Bearer " + key}

def call(path, body=None):
    req = urllib.request.Request(base + path, headers={**headers, "Content-Type": "application/json"},
                                 data=json.dumps(body).encode() if body is not None else None,
                                 method="POST" if body is not None else "GET")
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()

def walk(bucket, prefix):
    offset = 0
    while True:
        items = json.loads(call(f"/storage/v1/object/list/{bucket}",
                                {"prefix": prefix, "limit": 1000, "offset": offset,
                                 "sortBy": {"column": "name", "order": "asc"}}))
        for it in items:
            path = f"{prefix}{it['name']}"
            if it.get("id") is None:          # a folder
                yield from walk(bucket, path + "/")
            else:
                yield path
        if len(items) < 1000:
            return
        offset += 1000

for bucket in sorted(b["id"] for b in json.loads(call("/storage/v1/bucket"))):
    n = 0
    os.makedirs(os.path.join(target, bucket), exist_ok=True)
    for path in walk(bucket, ""):
        dest = os.path.join(target, bucket, path)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        with open(dest, "wb") as f:
            f.write(call(f"/storage/v1/object/{bucket}/" + urllib.parse.quote(path)))
        n += 1
    print(f"{bucket}: {n} files")
