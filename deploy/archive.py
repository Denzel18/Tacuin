"""
File archiving (for now: test sessions and server backups). One interface, several destinations:

    store = make_store(config, base)          # config = dict read from .env
    where = store.put(Path("session.zip"), "sessions/2026/11/session.zip")

Destinations (ARCHIVE_BACKEND in .env):
- local (default): copy into a folder (ARCHIVE_DIR, default logs/archive)
- s3: any S3-compatible service (AWS, MinIO, Cloudflare R2, Backblaze B2, Wasabi...).
      Standard library only: AWS Signature V4 is implemented here, no boto3 to install.
- gcs: Google Cloud Storage from a Google VM, WITHOUT keys: uses the VM identity (service account)
      by asking the metadata server for a token. The «Storage Object Creator» role on the bucket is enough.

To add another destination: a class with .name and .put(path, key) and one line in make_store().
"""
import datetime
import hashlib
import hmac
import json
import os
import shutil
import ssl
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path


class ArchiveError(RuntimeError):
    pass


class LocalStore:
    name = "local"

    def __init__(self, folder):
        self.root = Path(folder)

    def put(self, path, key):
        dest = self.root / key
        dest.parent.mkdir(parents=True, exist_ok=True)
        tmp = dest.with_name(dest.name + ".tmp")
        shutil.copyfile(path, tmp)
        tmp.replace(dest)
        return str(dest.resolve())


class S3Store:
    """Upload with one signed PUT (Signature V4, «path-style» URL: works with every S3-compatible service)."""
    name = "s3"

    def __init__(self, endpoint, bucket, access_key, secret_key, region="us-east-1", prefix="", ssl_ctx=None):
        if not (endpoint and bucket and access_key and secret_key):
            raise ArchiveError("S3: S3_ENDPOINT, S3_BUCKET, S3_ACCESS_KEY and S3_SECRET_KEY are required in .env")
        self.endpoint = endpoint.rstrip("/")
        if "://" not in self.endpoint:
            self.endpoint = "https://" + self.endpoint
        self.bucket, self.ak, self.sk = bucket, access_key, secret_key
        self.region = region or "us-east-1"
        self.prefix = prefix.strip("/")
        self.ctx = ssl_ctx or ssl.create_default_context()

    def _sign(self, method, url, headers, payload_hash, now):
        u = urllib.parse.urlsplit(url)
        day, stamp = now.strftime("%Y%m%d"), now.strftime("%Y%m%dT%H%M%SZ")
        headers = {**{k.lower(): v for k, v in headers.items()}, "host": u.netloc, "x-amz-date": stamp, "x-amz-content-sha256": payload_hash}
        names = sorted(headers)
        canonical = "".join(f"{k}:{str(headers[k]).strip()}\n" for k in names)
        signed = ";".join(names)
        request = "\n".join([method, u.path, u.query, canonical, signed, payload_hash])  # path already encoded by put()
        scope = f"{day}/{self.region}/s3/aws4_request"
        to_sign = "\n".join(["AWS4-HMAC-SHA256", stamp, scope, hashlib.sha256(request.encode()).hexdigest()])
        k = ("AWS4" + self.sk).encode()
        for part in (day, self.region, "s3", "aws4_request"):
            k = hmac.new(k, part.encode(), hashlib.sha256).digest()
        signature = hmac.new(k, to_sign.encode(), hashlib.sha256).hexdigest()
        headers["Authorization"] = f"AWS4-HMAC-SHA256 Credential={self.ak}/{scope}, SignedHeaders={signed}, Signature={signature}"
        return headers

    def put(self, path, key):
        body = Path(path).read_bytes()
        key = "/".join(p for p in (self.prefix, key.strip("/")) if p)
        url = f"{self.endpoint}/{self.bucket}/{urllib.parse.quote(key, safe='/~')}"
        h = self._sign("PUT", url, {"content-type": "application/zip" if key.endswith(".zip") else "application/octet-stream"},
                       hashlib.sha256(body).hexdigest(), datetime.datetime.now(datetime.timezone.utc))
        h.pop("host")
        req = urllib.request.Request(url, data=body, method="PUT", headers=h)
        try:
            with urllib.request.urlopen(req, timeout=120, context=self.ctx if url.startswith("https") else None) as r:
                r.read()
        except urllib.error.HTTPError as e:
            detail = e.read()[:300].decode("utf-8", "replace")
            raise ArchiveError(f"S3 rejected the upload ({e.code}): {detail}")
        except (urllib.error.URLError, OSError) as e:
            raise ArchiveError(f"S3 not reachable: {getattr(e, 'reason', e)}")
        return f"s3://{self.bucket}/{key}"


class GCSStore:
    """Upload to Google Cloud Storage with the VM service account token (no keys to look after)."""
    name = "gcs"
    META = os.getenv("GCE_METADATA_URL", "http://metadata.google.internal/computeMetadata/v1")
    API = os.getenv("GCS_API_URL", "https://storage.googleapis.com")

    def __init__(self, bucket, prefix=""):
        if not bucket:
            raise ArchiveError("GCS: the bucket name is required")
        self.bucket, self.prefix = bucket, prefix.strip("/")

    def _token(self):
        req = urllib.request.Request(self.META + "/instance/service-accounts/default/token", headers={"Metadata-Flavor": "Google"})
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                return json.loads(r.read())["access_token"]
        except Exception as e:
            raise ArchiveError(f"GCS: VM token not available ({e}); is this running on a Google VM with a service account?")

    def put(self, path, key):
        body = Path(path).read_bytes()
        key = "/".join(p for p in (self.prefix, key.strip("/")) if p)
        url = (f"{self.API}/upload/storage/v1/b/{urllib.parse.quote(self.bucket, safe='')}/o?uploadType=media&name="
               + urllib.parse.quote(key, safe=""))
        req = urllib.request.Request(url, data=body, method="POST", headers={
            "Authorization": "Bearer " + self._token(), "Content-Type": "application/octet-stream"})
        try:
            with urllib.request.urlopen(req, timeout=120, context=None if url.startswith("http:") else ssl.create_default_context()) as r:
                r.read()
        except urllib.error.HTTPError as e:
            raise ArchiveError(f"GCS rejected the upload ({e.code}): {e.read()[:300].decode('utf-8', 'replace')}")
        except (urllib.error.URLError, OSError) as e:
            raise ArchiveError(f"GCS not reachable: {getattr(e, 'reason', e)}")
        return f"gs://{self.bucket}/{key}"


def make_store(cfg, base):
    """cfg = values from .env (dict). base = project folder, for relative paths."""
    kind = (cfg.get("ARCHIVE_BACKEND") or "local").strip().lower()
    if kind == "local":
        folder = Path(cfg.get("ARCHIVE_DIR") or Path(cfg.get("TEST_LOG_DIR") or "logs") / "archive")
        return LocalStore(folder if folder.is_absolute() else base / folder)
    if kind == "s3":
        return S3Store(cfg.get("S3_ENDPOINT", ""), cfg.get("S3_BUCKET", ""), cfg.get("S3_ACCESS_KEY", ""),
                       cfg.get("S3_SECRET_KEY", ""), cfg.get("S3_REGION", ""), cfg.get("S3_PREFIX", ""))
    if kind == "gcs":
        return GCSStore(cfg.get("GCS_BUCKET", ""), cfg.get("GCS_PREFIX", ""))
    raise ArchiveError(f"ARCHIVE_BACKEND={kind} not recognised (use local, s3 or gcs)")
