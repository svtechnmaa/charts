#!/usr/bin/env python3
"""
Icinga2 config-master election: only the pod holding the Kubernetes Lease has the
/etc/icinga2/zones.d -> /opt/zones.d symlink (the shared config); the other master runs the config
synced from it.

- Election thread (kubernetes leaderelection lib): holding the lease -> desired role "leader";
  lib gave up renewing -> "follower" and the symlink is removed at once.
- Fence watchdog: a leader whose lease has not been confirmed for FENCE_AFTER seconds (< LEASE_DURATION,
  i.e. before the other pod may take the lease) removes the symlink, whatever the other threads do.
- Reconcile thread: applies the desired role. Promote = symlink + validate + reload, demote = remove
  symlink + reload; both reloads verified.
- Reload on request (leader only): the post-commit hook (Rundeck, rebalance) only writes
  RELOAD_REQUEST_FILE ("<epoch> <commit> <host>") into the shared /opt/zones.d. The leader reloads
  once that commit and its files reached this node (Syncthing), the content is stable and valid,
  and writes RELOAD_RESULT_FILE. A commit not confirmed on this node within RELOAD_SYNC_TIMEOUT is
  reported as sync-timeout and never reloaded in its place (the running config stays). Result "ok"
  means the leader reloaded and was verified (program_start changed, host count); the follower and
  the satellites are not checked. Reloads are at least RELOAD_MIN_INTERVAL apart. The follower and
  the satellites are never restarted from outside for a config change: they get it through the
  Icinga2 config sync and restart themselves once the copy is complete (an external restart during
  that copy leaves api/zones half-copied).
- READY_FILE: the entrypoint starts icinga2 once it exists; it holds the role (leader / follower, or
  *-no-content while zones.d is blocked, read by redis-check.sh). HEARTBEAT_FILE: liveness.
"""
import datetime
import glob
import hashlib
import json
import logging
import os
import re
import shutil
import subprocess
import threading
import time

import requests
import urllib3
from kubernetes import client, config
from kubernetes.client.rest import ApiException
from kubernetes.leaderelection import leaderelection, electionconfig
from kubernetes.leaderelection.leaderelectionrecord import LeaderElectionRecord

urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)

logging.basicConfig(level=logging.INFO,
                    format='%(asctime)s %(levelname)s [election] [%(threadName)s] %(message)s')
log = logging.getLogger(__name__)


# ---------------------------------------------------------------------------
# Lease lock
# ---------------------------------------------------------------------------
def _parse_time(value):
    """Parse the str(datetime) timestamps the leaderelection lib hands us
    back into an aware UTC datetime (API server rejects naive isoformat)."""
    if value is None or value == "None":
        return None
    try:
        dt = value if isinstance(value, datetime.datetime) else datetime.datetime.fromisoformat(value)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.astimezone()
    return dt.astimezone(datetime.timezone.utc)


class LeaseLock:
    """Resourcelock backed by a coordination.k8s.io/v1 Lease object."""

    def __init__(self, name, namespace, identity):
        self.api_instance = client.CoordinationV1Api()
        self.name = name
        self.namespace = namespace
        self.identity = str(identity)
        self.lease_reference = None

    def get(self, name, namespace):
        try:
            lease = self.api_instance.read_namespaced_lease(
                name, namespace, _request_timeout=LEASE_API_TIMEOUT)
            self.lease_reference = lease
            spec = lease.spec
            if spec is None or spec.holder_identity is None:
                return True, None
            record = LeaderElectionRecord(
                spec.holder_identity,
                str(spec.lease_duration_seconds),
                str(spec.acquire_time),
                str(spec.renew_time),
            )
            return True, record
        except ApiException as e:
            # The lib does json.loads(e.body)['code'] on what we return: a proxy / API server error
            # page (HTML, empty body, no "code") would raise there and crash its loop. A real API
            # error (e.g. 404 "not found") must reach the lib unchanged, it creates the lease then.
            try:
                json.loads(e.body)['code']
            except (TypeError, ValueError, KeyError):
                return False, _lock_error(e)
            return False, e
        except Exception as e:
            # Timeout / connection error (urllib3): the leaderelection lib only handles an
            # ApiException with a JSON body here, anything else would crash its loop.
            return False, _lock_error(e)

    def create(self, name, namespace, election_record):
        started = time.monotonic()
        lease = client.V1Lease(
            metadata=client.V1ObjectMeta(name=name, namespace=namespace),
            spec=client.V1LeaseSpec(
                holder_identity=election_record.holder_identity,
                lease_duration_seconds=int(float(election_record.lease_duration)),
                acquire_time=_parse_time(election_record.acquire_time),
                renew_time=_parse_time(election_record.renew_time),
            ),
        )
        try:
            self.lease_reference = self.api_instance.create_namespaced_lease(
                namespace, lease, _request_timeout=LEASE_API_TIMEOUT)
            self._confirm(election_record, started)
            return True
        except Exception as e:
            log.info(f"Failed to create lock as {e}")
            return False

    def update(self, name, namespace, updated_record):
        started = time.monotonic()
        try:
            self.lease_reference.spec.holder_identity = updated_record.holder_identity
            self.lease_reference.spec.lease_duration_seconds = int(float(updated_record.lease_duration))
            self.lease_reference.spec.acquire_time = _parse_time(updated_record.acquire_time)
            self.lease_reference.spec.renew_time = _parse_time(updated_record.renew_time)
            self.lease_reference = self.api_instance.replace_namespaced_lease(
                name=name, namespace=namespace, body=self.lease_reference,
                _request_timeout=LEASE_API_TIMEOUT)
            self._confirm(updated_record, started)
            return True
        except Exception as e:
            log.info(f"Failed to update lock as {e}")
            return False

    def _confirm(self, record, started):
        """The API server stored our record: we hold the lease. `started` (taken before the call)
        is a safe lower bound of the renew time the other pod counts LEASE_DURATION from.

        Also takes the leader role back after fencing: when a renew hung past FENCE_AFTER and then
        succeeded, the lib keeps renewing without calling onstarted_leading again."""
        if record.holder_identity != self.identity:
            return
        STATE.lease_confirmed_at = started   # before set_desired: the watchdog must not fence again
        set_desired("leader")


def _lock_error(e):
    """ApiException shaped like an API server error (try_acquire_or_renew does json.loads(body))."""
    err = ApiException(status=0, reason=f"{type(e).__name__}: {e}")
    err.body = '{"code": 0}'
    return err


# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------
def _env_int(name, default):
    return int(os.environ.get(name, default))


POD_NAME   = os.environ["POD_NAME"]
NAMESPACE  = os.environ["NAMESPACE"]
LEASE_NAME = os.environ["LEASE_NAME"]
OPT_ZONES  = os.environ["OPT_ZONES_DIR"]
ETC_ZONES  = os.environ["ETC_ZONES_DIR"]
API_URL    = os.environ.get("ICINGA2_API_URL", "https://localhost:5665")
API_USER   = os.environ.get("ICINGA2_API_USER", "icingaAdmin")
API_PASS   = os.environ.get("ICINGA2_API_PASSWORD", "icingaAdmin")

API_ZONES_DIR  = os.environ.get("ICINGA2_API_ZONES_DIR", "/var/lib/icinga2/api/zones")
READY_FILE     = os.environ.get("ELECTION_READY_FILE", "/tmp/icinga2-election/ready")
HEARTBEAT_FILE = os.environ.get("ELECTION_HEARTBEAT_FILE", "/tmp/icinga2-election/heartbeat")
# Optional: file written by the config pipeline once a complete config set has been pushed.
CONTENT_READY_MARKER = os.environ.get("CONTENT_READY_MARKER", "")

LEASE_DURATION = _env_int("LEASE_DURATION", 30)
RENEW_DEADLINE = _env_int("RENEW_DEADLINE", 20)
RETRY_PERIOD   = _env_int("RETRY_PERIOD", 5)
# The other pod may take the lease LEASE_DURATION after our last renew: drop zones.d before that.
# A flaky API server then costs a demote + promote reload; that is the price of one config master.
FENCE_AFTER    = _env_int("FENCE_AFTER", LEASE_DURATION - RETRY_PERIOD)
# Client timeout of every Lease call made by the election lib. The lib checks RENEW_DEADLINE only
# between calls, so without it one hung call (etcd: a GET lease took up to 25 s) has no bound.
# main() disables the urllib3 retries, otherwise one call may take (1 + 3 retries) x timeout.
LEASE_API_TIMEOUT = _env_int("LEASE_API_TIMEOUT", 10)

RECONCILE_INTERVAL       = _env_int("RECONCILE_INTERVAL", 10)
CONTENT_STABLE_SECONDS   = _env_int("CONTENT_STABLE_SECONDS", 15)
INITIAL_DECISION_TIMEOUT = _env_int("INITIAL_DECISION_TIMEOUT", LEASE_DURATION + 3 * RETRY_PERIOD)
STARTUP_MAX_WAIT         = _env_int("STARTUP_MAX_WAIT", 300)
RELOAD_VERIFY_TIMEOUT    = _env_int("RELOAD_VERIFY_TIMEOUT", 180)
VALIDATE_TIMEOUT         = _env_int("VALIDATE_TIMEOUT", 300)

# Reload on request (written by the post-commit hook, see the module docstring)
RELOAD_REQUEST_FILE = os.environ.get("RELOAD_REQUEST_FILE", os.path.join(OPT_ZONES, ".reload-request"))
RELOAD_RESULT_FILE  = os.environ.get("RELOAD_RESULT_FILE", os.path.join(OPT_ZONES, ".reload-result"))
# How long to wait for the requested commit and its files to reach this node. After that the
# request is reported once as sync-timeout (ERROR), icinga2 keeps its running config and the
# request stays pending.
RELOAD_SYNC_TIMEOUT = _env_int("RELOAD_SYNC_TIMEOUT", 300)
# Unverified reloads of one request before giving up on it (result "reload-failed"); every earlier
# unverified attempt writes the interim result "reload-retrying n/RELOAD_MAX_FAILURES".
RELOAD_MAX_FAILURES = _env_int("RELOAD_MAX_FAILURES", 3)
# Minimum gap after a reload attempt, verified or not, before the next requested one is handled
# (so the retries of an unverified reload are spaced as well, also the promote retries after a
# restart that was sent). A second reload while the follower /
# satellites still copy the first config sync restarts them in the middle of it. Keep it well
# below RELOAD_SYNC_TIMEOUT (the sync timeout counts from the request).
RELOAD_MIN_INTERVAL = _env_int("RELOAD_MIN_INTERVAL", 120)
GIT_TIMEOUT         = _env_int("GIT_TIMEOUT", 60)


# ---------------------------------------------------------------------------
# Shared state
# ---------------------------------------------------------------------------
class State:
    def __init__(self):
        self.lock = threading.Lock()
        self.started_at = time.monotonic()
        self.desired_role = None        # None | "leader" | "follower"
        self.desired_since = time.monotonic()
        self.applied_role = None        # role loaded by the running icinga2 process
        self.ready_written = False
        self.ready_role = None          # role last written to READY_FILE
        self.content_hash = None
        self.content_hash_since = 0.0
        self.failures = 0
        self.next_attempt = 0.0
        self.lease_confirmed_at = 0.0   # start of the last call that confirmed our lease (monotonic)
        self.handled_request = None     # content of RELOAD_REQUEST_FILE already loaded by icinga2
        self.pending_request = None     # request being processed
        self.pending_since = 0.0
        self.request_failures = 0
        self.sync_timeout_reported = None   # request whose sync-timeout result was written
        self.last_reload_at = None      # monotonic time of the last reload attempt (promote or request), verified or not
        self.loaded_commit = None       # last commit confirmed as loaded by a requested reload or a promote
        self.loaded_hash = None         # content hash (check_content) of the zones.d that loaded_commit was loaded with
        self.validate_failed = None     # (request, content hash) whose validate-failed was reported
        self.promote_failed_hash = None  # content hash whose last promote validate failed (back-off applies)
        self.transient_reported = None  # request whose validate-retrying result was written


STATE = State()
FS_LOCK = threading.Lock()   # every operation on the symlink / api/zones
WAKE = threading.Event()     # wakes the reconcile loop when the role changes
_last_log = {}


def log_throttled(key, level, msg, every=60):
    now = time.monotonic()
    if now - _last_log.get(key, -1e9) >= every:
        _last_log[key] = now
        log.log(level, msg)


def set_desired(role):
    with STATE.lock:
        if STATE.desired_role != role:
            log.info(f"Desired role: {STATE.desired_role} -> {role}")
            STATE.desired_role = role
            STATE.desired_since = time.monotonic()
            STATE.failures = 0
            STATE.next_attempt = 0.0
    WAKE.set()


def note_failure(msg):
    with STATE.lock:
        STATE.failures += 1
        delay = min(300, RECONCILE_INTERVAL * (2 ** min(STATE.failures, 5)))
        STATE.next_attempt = time.monotonic() + delay
        n = STATE.failures
    log.error(f"{msg} (failure #{n}, retry in {delay}s)")


def note_success():
    with STATE.lock:
        STATE.failures = 0
        STATE.next_attempt = 0.0


def write_small_file(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        f.write(text)
    os.replace(tmp, path)


def write_ready(role):
    """First call: the entrypoint may start icinga2. Later calls (verified role change, follower
    seeing zones.d blocked / unblocked) keep the role current for redis-check.sh, which accepts
    0 Hosts only while it says leader-no-content or follower-no-content."""
    first = not STATE.ready_written
    write_small_file(READY_FILE, f"{role} {datetime.datetime.now(datetime.timezone.utc).isoformat()}\n")
    STATE.ready_written = True
    STATE.ready_role = role
    log.info(f"READY_FILE written (role={role})"
             + (" -> entrypoint may start icinga2" if first else ""))


# ---------------------------------------------------------------------------
# /opt/zones.d content
# ---------------------------------------------------------------------------
SYNCTHING_TMP = re.compile(r"^(\.syncthing\..*\.tmp|~syncthing~.*\.tmp)$")
SYNC_CONFLICT = re.compile(r"\.sync-conflict-")
CONFLICT_PROBLEM = "Syncthing conflict file present"


def scan_content():
    """Return (list of .conf files, list of problems). Only a conflict copy that Icinga2 would load
    (non-hidden *.conf) is a problem; any other one (e.g. of the hidden .reload-request) is only
    logged."""
    files, problems = [], []
    if not os.path.isdir(OPT_ZONES):
        return files, [f"{OPT_ZONES} does not exist"]
    for root, dirs, names in os.walk(OPT_ZONES):
        # Skip hidden directories: .stfolder, .stversions, ...
        dirs[:] = sorted(d for d in dirs if not d.startswith("."))
        for n in sorted(names):
            p = os.path.join(root, n)
            if SYNCTHING_TMP.match(n):
                problems.append(f"Syncthing temp file present: {p}")
            elif SYNC_CONFLICT.search(n):
                if n.endswith(".conf") and not n.startswith("."):
                    problems.append(f"{CONFLICT_PROBLEM}: {p}")
                else:
                    log_throttled(f"conflict-ignored:{p}", logging.WARNING,
                                  f"Syncthing conflict copy ignored (not loaded by Icinga2), "
                                  f"delete it: {p}", every=3600)
            elif n.endswith(".conf") and not n.startswith("."):
                files.append(p)
    return files, problems


def resolve_link(p):
    """Real target of a symlink inside OPT_ZONES.

    icinga2-rebalance creates links like zone-satellite-N/x.conf -> /etc/icinga2/zones.d/all_config/x.conf,
    i.e. THROUGH the zones.d symlink managed by the election. Before that symlink exists (at startup,
    or on a follower) these links dangle, so map the ETC_ZONES prefix to OPT_ZONES."""
    target = os.readlink(p)
    if not os.path.isabs(target):
        target = os.path.join(os.path.dirname(p), target)
    etc = ETC_ZONES.rstrip("/")
    if target == etc or target.startswith(etc + "/"):
        target = OPT_ZONES.rstrip("/") + target[len(etc):]
    return target


def hash_files(files):
    h = hashlib.sha256()
    for p in files:
        h.update(os.path.relpath(p, OPT_ZONES).encode())
        h.update(b"\0")
        path = p
        if os.path.islink(p):
            path = resolve_link(p)
            h.update(b"-> " + os.readlink(p).encode() + b"\0")
            if not os.path.exists(path):
                # Really dangling link: hash only the target name; daemon --validate fails if Icinga needs the file.
                h.update(b"<dangling>\0")
                continue
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        h.update(b"\0")
    return h.hexdigest()


def check_content():
    """Return (ready, hash, reason). Called from the reconcile thread only."""
    if CONTENT_READY_MARKER and not os.path.exists(CONTENT_READY_MARKER):
        return False, None, f"marker {CONTENT_READY_MARKER} not present"
    files, problems = scan_content()
    if problems:
        # Conflict files first: they never go away by themselves (the caller logs them as ERROR),
        # temp files do.
        problems.sort(key=lambda p: not p.startswith(CONFLICT_PROBLEM))
        more = f" (+{len(problems) - 3} more)" if len(problems) > 3 else ""
        return False, None, "; ".join(problems[:3]) + more
    if not files:
        return False, None, f"no *.conf files in {OPT_ZONES} (only Syncthing metadata / README?)"
    try:
        h = hash_files(files)
    except OSError as e:  # file renamed/removed while Syncthing is writing
        return False, None, f"read error while hashing: {e}"
    now = time.monotonic()
    if h != STATE.content_hash:
        STATE.content_hash, STATE.content_hash_since = h, now
        return False, h, "content changed, waiting for it to settle"
    if now - STATE.content_hash_since < CONTENT_STABLE_SECONDS:
        return False, h, "waiting for content to settle"
    return True, h, f"{len(files)} .conf files"


def content_blocked():
    """True when the shared /opt/zones.d cannot be promoted for a long time: Syncthing conflict
    copies of a .conf file, no .conf file, or the CONTENT_READY_MARKER missing (temp files are transient and not
    counted). The leader then ends up as leader-no-content and syncs no config, so a follower
    that has none (new pod) stays at 0 Hosts as well: restarting it would not help."""
    if CONTENT_READY_MARKER and not os.path.exists(CONTENT_READY_MARKER):
        return True
    files, problems = scan_content()
    return not files or any(p.startswith(CONFLICT_PROBLEM) for p in problems)


def follower_ready_role():
    """follower-no-content while zones.d is blocked: the leader may then run without it and sync
    nothing, so 0 Hosts on this follower is expected and restarting icinga2 would not help."""
    return "follower-no-content" if content_blocked() else "follower"


# ---------------------------------------------------------------------------
# Icinga2: validate / API / reload
# ---------------------------------------------------------------------------
HOSTS_RE = re.compile(r"Instantiated (\d+) Hosts?\.")


def validate_config():
    """Return (ok, expected_hosts, output, definitive): the full output on failure (validate_detail
    picks the critical/config lines from it, callers truncate it for the log). definitive is True
    only when icinga2 ran and rejected the config: exit code > 0 and a critical/config line in the
    output. A timeout, an OSError, a process killed by a signal (negative code) or a failure
    without such a line (ENOSPC, permission denied, ...) says nothing about the config and is
    transient: it must not be cached as a config verdict until the content changes."""
    try:
        r = subprocess.run(["icinga2", "daemon", "--validate"],
                           capture_output=True, text=True, timeout=VALIDATE_TIMEOUT)
    except subprocess.TimeoutExpired:
        return False, None, f"validate timed out after {VALIDATE_TIMEOUT}s", False
    except OSError as e:
        return False, None, f"cannot run icinga2 daemon --validate: {e}", False
    out = (r.stdout or "") + (r.stderr or "")
    if r.returncode != 0:
        if r.returncode < 0:
            # The output is only the loader banner; say why first (detail and ERROR log start here).
            out = f"icinga2 killed by signal {-r.returncode}: {out}"
        return False, None, out, r.returncode > 0 and "critical/config" in out
    m = HOSTS_RE.findall(out)
    return True, (int(m[-1]) if m else 0), "", True


def _api(method, path, timeout=10):
    r = requests.request(method, f"{API_URL}{path}", auth=(API_USER, API_PASS), verify=False,
                         headers={"Accept": "application/json"}, timeout=timeout)
    r.raise_for_status()
    return r.json()


def program_start():
    """program_start of the running process, or None if the API is not ready."""
    try:
        d = _api("GET", "/v1/status/IcingaApplication")
        return d["results"][0]["status"]["icingaapplication"]["app"]["program_start"]
    except Exception:
        return None


def running_host_count():
    d = _api("GET", "/v1/objects/hosts?attrs=name", timeout=60)
    return len(d.get("results", []))


def reload_and_verify(expected_hosts):
    """Return (ok, message, attempted). attempted: restart-process was sent (the API answered), so
    a restart may be under way even if ok is False; callers start RELOAD_MIN_INTERVAL from there."""
    before = program_start()
    if before is None:
        return False, "Icinga2 API not reachable", False
    try:
        _api("POST", "/v1/actions/restart-process", timeout=60)
        log.info("restart-process accepted, waiting for the new process...")
    except Exception as e:
        # The connection may be cut by the process restart; program_start is still checked below.
        log.warning(f"restart-process call returned error ({e}); verifying anyway")

    deadline = time.monotonic() + RELOAD_VERIFY_TIMEOUT
    while time.monotonic() < deadline:
        time.sleep(3)
        now_start = program_start()
        if now_start is not None and now_start != before:
            break
    else:
        return False, "process did not restart in time (new config rejected? check icinga2 log)", True

    try:
        count = running_host_count()
    except Exception as e:
        return False, f"cannot count hosts after reload: {e}", True
    if expected_hosts and count < expected_hosts:
        return False, f"running hosts {count} < expected {expected_hosts}", True
    return True, f"running hosts={count}", True


# ---------------------------------------------------------------------------
# Filesystem
# ---------------------------------------------------------------------------
def symlink_ok():
    return os.path.islink(ETC_ZONES) and os.readlink(ETC_ZONES) == OPT_ZONES


def ensure_symlink():
    """Return True if the symlink was just created or fixed."""
    if os.path.islink(ETC_ZONES):
        current = os.readlink(ETC_ZONES)
        if current == OPT_ZONES:
            return False
        log.warning(f"Wrong symlink target {current}, fixing")
        os.remove(ETC_ZONES)
    elif os.path.isdir(ETC_ZONES):
        stray = [e for e in os.listdir(ETC_ZONES) if e != "README"]
        if stray:
            raise RuntimeError(f"{ETC_ZONES} is a non-empty directory: {stray[:5]}")
        shutil.rmtree(ETC_ZONES)
    elif os.path.exists(ETC_ZONES):
        raise RuntimeError(f"{ETC_ZONES} in unexpected state")
    os.symlink(OPT_ZONES, ETC_ZONES)
    log.info(f"Created symlink {ETC_ZONES} -> {OPT_ZONES}")
    return True


def remove_symlink():
    changed = False
    if os.path.islink(ETC_ZONES):
        os.remove(ETC_ZONES)
        changed = True
        log.info(f"Removed symlink {ETC_ZONES}")
    os.makedirs(ETC_ZONES, exist_ok=True)
    return changed


def clear_authority_markers(include_timestamp):
    """Remove the markers so that Icinga2 loads api/zones/* and accepts the config sync from the leader."""
    names = [".authoritative"] + ([".timestamp"] if include_timestamp else [])
    removed = []
    for name in names:
        for p in glob.glob(os.path.join(API_ZONES_DIR, "*", name)):
            try:
                os.remove(p)
                removed.append(p)
            except FileNotFoundError:
                pass
    if removed:
        log.info(f"Removed authority markers: {removed}")
    return removed


# ---------------------------------------------------------------------------
# Reconcile
# ---------------------------------------------------------------------------
def reconcile_leader(now):
    if STATE.applied_role == "leader" and symlink_ok():
        handle_reload_request(now)   # promote done: reload only when the post-commit hook asks
        return

    # Promote: start as leader, follower -> leader, completing leader-no-content, or a leader whose
    # symlink went missing (fenced then re-confirmed: icinga2 may have restarted without zones.d).
    ready, content_hash, reason = check_content()
    if not ready:
        if CONFLICT_PROBLEM in reason:
            # Never goes away by itself (unlike Syncthing temp files) and blocks every promote.
            # /opt/zones.d is shared: the other master sees the same files.
            log_throttled("conflict", logging.ERROR,
                          f"Leader, but promote BLOCKED by Syncthing conflict files: {reason}. "
                          f"Compare each *.sync-conflict-* file with its original, merge if needed, "
                          f"then delete it by hand from {OPT_ZONES}", every=300)
        else:
            log_throttled("content", logging.WARNING, f"Leader, but content not ready: {reason}")
        if not STATE.ready_written and now - STATE.desired_since > STARTUP_MAX_WAIT:
            log.error("Content still not ready after STARTUP_MAX_WAIT; starting icinga2 "
                      "without zones.d, will reload once content is ready")
            write_ready("leader-no-content")
        return
    if STATE.promote_failed_hash not in (None, content_hash):
        # The last promote failed validation (invalid start: leader-no-content; follower -> leader:
        # ready_role stays follower): content that differs from the one whose validate failed may be
        # the fix, so try it at once instead of waiting out the promote back-off (up to 300 s).
        # Keyed on the content, not on the reload request: a request that arrives before the files
        # of its commit (or one already answered) would reset the back-off for the old content.
        # Not before RELOAD_MIN_INTERVAL has passed since the last restart that was sent (an earlier
        # attempt may have restarted icinga2 and failed to verify): this must not bypass it.
        with STATE.lock:
            STATE.next_attempt = 0.0
            if STATE.last_reload_at is not None:
                STATE.next_attempt = STATE.last_reload_at + RELOAD_MIN_INTERVAL
    if now < STATE.next_attempt:
        return

    log.info("Leader reconcile needed: role change -> leader")
    try:
        with FS_LOCK:
            if STATE.desired_role != "leader":
                return
            created = ensure_symlink()
    except Exception as e:
        note_failure(f"Cannot prepare symlink: {e}")
        return

    ok, expected, out, definitive = validate_config()
    STATE.promote_failed_hash = None if ok else content_hash
    if not ok:
        # Drop the symlink only if no icinga2 process can have loaded it: icinga2 not started yet
        # (entrypoint waits for READY_FILE), or created in this pass on a non-leader. After a reload
        # that ran but was not verified, or on a leader that had zones.d, the running process may use
        # zones.d: removing the link would make the next external restart load an empty zones.d.
        if not STATE.ready_written or (created and STATE.applied_role != "leader"):
            with FS_LOCK:
                remove_symlink()
        if definitive:
            keeps = " (running process keeps old config)" if STATE.ready_written else ""
            note_failure(f"Config validation FAILED{keeps}:\n{out[-4000:]}")
            # A request for this commit gets its result too (the symlink is gone: lease check only).
            report_validate_failed_no_symlink(out, content_hash)
        else:
            # Timeout / cannot run icinga2 / killed / failed without a critical/config line: says
            # nothing about the config, no result is written.
            note_failure(f"Config validation did not complete (not a config error, will retry): "
                         f"{transient_detail(out)}")
        if not STATE.ready_written:
            # Without READY the entrypoint exits after ELECTION_READY_TIMEOUT and restarts into the
            # same invalid HEAD (and OrderedReady never creates the other master). Start icinga2
            # without zones.d instead (the symlink is gone): not Ready, no restart loop. The next
            # passes retry the promote with the backoff above and reload once a valid commit is here.
            log.error("Config invalid at start: starting icinga2 without zones.d "
                      "(leader-no-content); promote retried with backoff" if definitive else
                      "Config validation did not complete at start: starting icinga2 without zones.d "
                      "(leader-no-content); promote retried with backoff")
            write_ready("leader-no-content")
        return
    log.info(f"Config validation OK (expected hosts={expected})")

    started = False
    with FS_LOCK:
        if STATE.desired_role != "leader" or not symlink_ok():
            # Fenced during validate (symlink removed), maybe re-confirmed since: never reload or
            # start icinga2 without zones.d as leader. The next pass demotes or promotes again.
            log.warning("Lease lost during validate: promote dropped")
            return
        if not STATE.ready_written:
            # icinga2 not started yet (entrypoint waits for READY_FILE): it loads exactly this
            # config. Under FS_LOCK so that a fence cannot remove the symlink before READY.
            STATE.applied_role = "leader"
            note_success()
            write_ready("leader")
            started = True
    if started:
        # Outside FS_LOCK: it runs git (up to GIT_TIMEOUT per call) and the fence needs the lock.
        # icinga2 is only starting: the config is validated, the API is not up to verify anything.
        mark_requests_loaded(f"loaded on start as leader, validated (expected hosts={expected})",
                             content_hash, "not verified: icinga2 was starting")
        return

    # restart-process may have been accepted even if the verification fails: the running process
    # may then use zones.d. Not "follower" any more, so that a demote still reloads
    # (reconcile_follower sees transitioning) and the promote is retried.
    STATE.applied_role = "unknown"
    # An unverified restart may still have loaded this content: "already loaded" is answered only
    # for a hash that a verified load set (also below, for requested reloads).
    STATE.loaded_hash = None
    ok, msg, attempted = reload_and_verify(expected)
    if attempted:
        STATE.last_reload_at = time.monotonic()
    if ok:
        STATE.applied_role = "leader"
        note_success()
        write_ready("leader")   # replaces leader-no-content / follower
        mark_requests_loaded(f"loaded on promote, {msg}", content_hash)
        log.info(f"Leader reload verified: {msg}")
    else:
        note_failure(f"Leader reload NOT verified: {msg}")
        if attempted:
            # note_failure's back-off (20 s, 40 s, ...) alone would send the next restart before the
            # follower / satellites finished copying the sync this one started: RELOAD_MIN_INTERVAL
            # applies to the promote retries as well. Not when no restart was sent (API not
            # reachable): nothing to protect, and the first promote is never delayed.
            with STATE.lock:
                backoff = STATE.next_attempt - time.monotonic()
                STATE.next_attempt = max(STATE.next_attempt, STATE.last_reload_at + RELOAD_MIN_INTERVAL)
                wait = STATE.next_attempt - time.monotonic()
            if wait > backoff:
                log.info(f"Promote retry in {wait:.0f}s instead of {backoff:.0f}s: "
                         f"RELOAD_MIN_INTERVAL after the restart that was sent")


# ---------------------------------------------------------------------------
# Reload on request (leader only)
# ---------------------------------------------------------------------------
# Detail suffix of an "ok" result: the verification (program_start changed, host count) runs on the
# leader only; the follower and the satellites restart themselves after the config sync.
OK_SCOPE = "verified on leader only"


def read_request():
    """Content of RELOAD_REQUEST_FILE ("<epoch> <commit> <host>"), or None."""
    try:
        with open(RELOAD_REQUEST_FILE) as f:
            return f.read().strip() or None
    except OSError:
        return None


def resolve_target(commit):
    """(target, head): target is the commit a request is loaded as; head is HEAD as read here (None
    when not read), to pass to zones_synced. target: HEAD when HEAD is a descendant of the requested commit (a
    request for an older commit than HEAD: the newer commit contains it and is what is on disk),
    else the commit itself. A commit object that is not on this node (is-ancestor fails) keeps
    waiting as before."""
    if not commit or commit == "unknown":
        return commit, None
    rc, head = _git("rev-parse", "HEAD")
    if rc != 0:
        return commit, None
    if head == commit:
        return commit, head
    if _git("merge-base", "--is-ancestor", commit, head)[0] == 0:
        log_throttled(f"superseded:{commit}", logging.INFO,
                      f"request for {commit[:12]} superseded by HEAD {head[:12]}, loading HEAD",
                      every=60)
        return head, head
    return commit, head


def mark_requests_loaded(detail, content_hash, scope=OK_SCOPE):
    """A promote loads the whole zones.d on disk. The current request is done only if its commit
    is on this node (zones_synced): then write its result, a Rundeck job may be waiting for it
    (the leader may have restarted while the request waited for Syncthing). Otherwise the promote
    loaded an older tree: keep the request, handle_reload_request reloads once the commit is here
    (after RELOAD_SYNC_TIMEOUT it reports sync-timeout and keeps waiting). scope: what the "ok"
    detail says about the verification (OK_SCOPE, or "not verified" on start, before the API is up).
    content_hash: check_content hash of the zones.d that was loaded (STATE.loaded_hash).
    Always writes a result line, also when the result file already says "<commit> ok": a waiting
    tool (reload-master) looks for a line that differs from the one before its request, and the
    request may have been answered by the old leader before it failed over."""
    STATE.pending_request = None
    STATE.request_failures = 0
    # The process now runs content_hash, which loaded_commit may not name (request already
    # handled, or its commit not here yet): the old pairing must not survive. Set again below only
    # together with loaded_commit.
    STATE.loaded_hash = None
    req = read_request()
    if req is None or req == STATE.handled_request:
        return
    commit = (req.split() + ["", ""])[1]
    target, head = resolve_target(commit)
    synced, why = zones_synced(target, commit, head)
    if not synced:
        log.info(f"Promote loaded zones.d before the requested commit, request kept: {why}")
        return
    STATE.handled_request = req
    if target and target != "unknown":
        STATE.loaded_commit, STATE.loaded_hash = target, content_hash
    write_result_as_leader(req, "ok", f"{detail}; {scope}{_dirty_note(why)}", commit=target)


def write_result(req, status, detail, commit=None):
    """commit: the commit the result names (default: the one of the request; a request for an older
    commit than HEAD is loaded as HEAD and answered with HEAD)."""
    if commit is None:
        commit = (req.split() + ["", ""])[1]
    line = (f"{commit} {status} {datetime.datetime.now(datetime.timezone.utc).isoformat()} "
            f"{POD_NAME} {' '.join(str(detail).split())[:500]}\n")
    try:
        write_small_file(RELOAD_RESULT_FILE, line)
    except OSError as e:
        log.warning(f"Cannot write {RELOAD_RESULT_FILE}: {e}")


def _git(*args):
    """Read-only git in OPT_ZONES. GIT_OPTIONAL_LOCKS=0: never rewrite .git/index, which Syncthing
    shares between the nodes (a write would race with the other nodes: sync-conflict files).
    safe.directory: the repo belongs to another uid and ~/.gitconfig does not survive a restart.
    core.fileMode=false: every master start runs chmod 777 -R on /opt/zones.d, so a file committed
    as 100644 shortly before shows as modified (mode only) and zones_synced would wait for
    RELOAD_SYNC_TIMEOUT; the mode does not matter to icinga2."""
    try:
        r = subprocess.run(["git", "-c", "safe.directory=*", "-c", "core.fileMode=false",
                            "-C", OPT_ZONES, *args],
                           capture_output=True, text=True, timeout=GIT_TIMEOUT,
                           env={**os.environ, "GIT_OPTIONAL_LOCKS": "0"})
    except (OSError, subprocess.TimeoutExpired) as e:
        return 1, str(e)
    return r.returncode, (r.stdout if r.returncode == 0 else r.stderr).strip()


def write_result_as_leader(req, status, detail, commit=None, symlink=True):
    """write_result only while this node still holds the lease and zones.d: a result from a fenced
    node would describe a reload that the new leader may already have superseded. True if written.
    Never call it with FS_LOCK held. symlink=False: a leader-no-content promote that failed to
    validate has no zones.d symlink by design, the lease alone is checked."""
    with FS_LOCK:
        if STATE.desired_role != "leader" or (symlink and not symlink_ok()):
            log.warning(f"Lease lost: result '{status}' not written")
            return False
        write_result(req, status, detail, commit)
    return True


def report_validate_failed_no_symlink(out, content_hash):
    """Promote path (no zones.d symlink): a pending request whose commit is the HEAD on disk gets
    its validate-failed result, a fixing commit follows as a new request. Definitive failures only."""
    req = read_request()
    if req is None or req == STATE.handled_request or STATE.validate_failed == (req, content_hash):
        return
    commit = (req.split() + ["", ""])[1]
    target, head = resolve_target(commit)
    if not zones_synced(target, commit, head)[0]:
        return
    if write_result_as_leader(req, "validate-failed", validate_detail(out), commit=target,
                              symlink=False):
        STATE.validate_failed = (req, content_hash)


def _name_status(args):
    """(rc, [(status, path), ...]) of a `git diff` / `git diff-tree` run with -z --name-status."""
    rc, out = _git(*args)
    if rc != 0:
        return rc, out
    tokens = [t for t in out.split("\0") if t]
    return 0, list(zip(tokens[0::2], tokens[1::2]))


EARLIER_DIRTY = "tracked file of an earlier commit differs from HEAD, not blocking"


def _dirty_note(why):
    """"; <EARLIER_DIRTY: [...]>" when zones_synced reported such a file in why, else ""."""
    i = why.find(EARLIER_DIRTY)
    return f"; {why[i:]}" if i >= 0 else ""


def _git_status(paths):
    """(rc, [porcelain lines]) of the tracked files among paths that differ from HEAD. git status
    has no --pathspec-from-file, so the paths go on the command line in chunks."""
    lines = []
    for i in range(0, len(paths), 1000):
        rc, out = _git("status", "--porcelain", "--untracked-files=no", "--", *paths[i:i + 1000])
        if rc != 0:
            return rc, out
        lines += out.splitlines()
    return 0, lines


BLOB_ABSENT = "0" * 40   # object id git prints for the missing side of an added / deleted file


def _git_diff_paths(paths):
    """(rc, [path, ...]) of the tracked files among paths that differ from HEAD on disk, deleted
    ones included. --name-only -z, not porcelain: _git() strips its output, which would eat the
    first character of the first status line."""
    found = []
    for i in range(0, len(paths), 1000):
        rc, out = _git("diff", "--name-only", "-z", "HEAD", "--", *paths[i:i + 1000])
        if rc != 0:
            return rc, out
        found += [t for t in out.split("\0") if t]
    return 0, found


def _range_changes(base, target):
    """(rc, {path: (final blob id, {old blob ids})}) for every .conf path that ANY commit of
    base..target touched (not the net diff: a file changed by C4 and reverted by C5, or added by C4
    and deleted by C5, is in it). The old ids are the blobs the path had before each of those
    commits changed it (all zeros for an added file), the final id is the one in target (all
    zeros: deleted there). One git call; --topo-order so that the first record of a path is the
    newest one, -m: a merge counts per parent, --full-history: no pruning of side branches."""
    rc, out = _git("log", "-m", "--full-history", "--topo-order", "--format=", "--raw",
                   "--no-abbrev", "--no-renames", "-z", f"{base}..{target}")
    if rc != 0:
        return rc, out
    changes = {}
    # -z raw output: ":<mode> <mode> <old id> <new id> <status>" NUL "<path>" NUL, repeated
    meta = None
    for tok in (t for t in out.split("\0") if t):
        if meta is None:
            if tok.startswith(":"):
                meta = tok.split()
        else:
            if tok.endswith(".conf") and len(meta) >= 4:
                final, olds = changes.setdefault(tok, (meta[3], set()))
                olds.add(meta[2])
            meta = None
    return 0, changes


def _result_ok_commit():
    """Commit of the last line of RELOAD_RESULT_FILE when its status is ok, else None (missing,
    garbled, not a full commit id, unknown). The file is shared: the previous leader wrote it."""
    try:
        with open(RELOAD_RESULT_FILE) as f:
            words = f.read().split()
    except (OSError, ValueError):
        return None
    if len(words) >= 2 and words[1] == "ok" and re.fullmatch(r"[0-9a-f]{40}", words[0]):
        return words[0]
    return None


def _disk_blob(path):
    """Git blob id of the file on disk: sha1("blob <size>\\0" + content), the content of a symlink
    is its target; all zeros when the file is missing. Computed here, not by git hash-object: no
    git call per file. Assumes a SHA-1 repository and no clean/smudge filters (none are used)."""
    full = os.path.join(OPT_ZONES, path)
    try:
        if os.path.islink(full):
            data = os.fsencode(os.readlink(full))
        else:
            with open(full, "rb") as f:
                data = f.read()
    except FileNotFoundError:
        return BLOB_ABSENT
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()


def zones_synced(target, requested=None, head=None):
    """(True, why) once the commit to load (target) and the .conf files it needs are on this node:
    Syncthing may deliver the request file, .git and the config files in any order.
    requested: the commit the request names (default target); resolve_target makes target = HEAD
    when HEAD is a descendant of it. head: HEAD as resolve_target already read it (saves a git call).

    Only the files changed by the commit are compared, not the whole tree: master_zones.conf is
    rewritten by the master pods themselves on start (older charts also edited it on preStop) and
    config-ui commits single paths, so other tracked files may differ from HEAD for a long time
    and must not hold the reload for RELOAD_SYNC_TIMEOUT.

    Two sets: `own` (strict) = the .conf files changed by everything from the requested commit
    through the target: `diff-tree requested` plus `git diff requested target` (equal to the
    commit's own files when the request is not superseded). A superseded request must not be
    answered by a newer HEAD whose .git arrived before the files of the requested commit.
    `rng` = every .conf path that any commit of base..target touched, plus own. base = the last
    commit this process loaded (STATE.loaded_commit); without one (pod start, failover) the commit
    of the shared .reload-result when its status is ok (the previous leader loaded it); both only
    when an ancestor of target. It is only the base of this check: STATE.loaded_commit /
    loaded_hash are not set from it (this process did not load it). Without either, rng = own: an
    earlier commit that was never loaded (C1 then C2) is then not looked at, a limit.
    The paths come from the commits, not from the net diff base..target: a file changed by C4 and
    reverted by C5, or added by C4 and deleted by C5, is not in the net diff and would never be
    checked.
    - A path of rng that is absent from target must also be gone from disk: a deleted path is
      untracked, `git status --untracked-files=no` would not show it while it is still there.
    - A file of `own` that differs from HEAD blocks (not on this node yet, or edited locally).
    - A file of rng - own (base .. requested^, never requested) that differs from HEAD
      is either still in transit (Syncthing has not delivered it) or edited locally; git cannot
      say which, so the blob on disk is compared with the versions that the commits of
      base..target replaced: a match means an earlier commit's file has not arrived
      (an intermediate version counts too: C4 and C5 both change a2.conf, disk has C4's; so does
      the version a revert undid) and blocks, RELOAD_SYNC_TIMEOUT applies. A file equal to HEAD is
      never dirty. A file that matches none of them is a local edit: one
      file of a superseded commit that was modified on disk must not hold every later request,
      it is only reported (WARNING). A git or read error is never ok."""
    if not target or target == "unknown":
        return True, "no commit in the request"
    if not requested or requested == "unknown":
        requested = target
    if head is None:
        rc, head = _git("rev-parse", "HEAD")
        if rc != 0:
            return False, f"git rev-parse failed: {head}"
    if head != target:
        return False, f"HEAD {head[:12]} is not the requested commit {target[:12]} yet"
    # path -> status; a later entry (the span requested..target) is the net result and overrides
    # the commit's own entry (deleted in C2 and re-added in C3 is a file, not a delete).
    own = {}
    if requested != target:
        # Whole span; diff-tree of the target is part of `git diff requested target`.
        calls = (["diff-tree", "--no-commit-id", "--name-status", "--no-renames", "-r", "-z",
                  "--root", requested],
                 ["diff", "--name-status", "--no-renames", "-z", requested, target])
    else:
        calls = (["diff-tree", "--no-commit-id", "--name-status", "--no-renames", "-r", "-z",
                  "--root", target],)
    for args in calls:
        rc, changed = _name_status(args)
        if rc != 0:
            return False, f"git diff failed: {changed}"
        own.update({p: st for st, p in changed if p.endswith(".conf")})
    base = STATE.loaded_commit or _result_ok_commit()
    touched = {}
    if base and base != target and _git("merge-base", "--is-ancestor", base, target)[0] == 0:
        rc, touched = _range_changes(base, target)
        if rc != 0:
            return False, f"git log failed: {touched}"
    else:
        base = None
    rng = set(own) | set(touched)
    if not rng:
        return True, "commit changes no .conf file"
    # Absent from target: deleted by the requested span (own) or, for the other paths, the newest
    # change of the path in base..target deleted it.
    gone = [p for p in rng if (own[p].startswith("D") if p in own else touched[p][0] == BLOB_ABSENT)]
    stale = [p for p in gone if os.path.lexists(os.path.join(OPT_ZONES, p))]
    if stale:
        return False, f"deleted files still on this node: {stale[:3]}"
    own_paths = [p for p, st in own.items() if not st.startswith("D")]
    if own_paths:
        rc, dirty = _git_status(own_paths)
        if rc != 0:
            return False, f"git status failed: {dirty}"
        if dirty:
            return False, ("files of the commit not on this node yet or modified locally "
                           f"(tracked file differs from HEAD): {dirty[:3]}")
    why = f"commit and its {len(rng)} .conf file(s) present"
    earlier = [p for p in touched if p not in own and p not in gone]
    if earlier:
        rc, dirty = _git_diff_paths(earlier)
        if rc != 0:
            return False, f"git diff failed: {dirty}"
        if dirty:
            in_transit, edited = [], []
            for p in dirty:
                try:
                    blob = _disk_blob(p)
                except OSError as e:
                    return False, f"cannot read {p}: {e}"
                (in_transit if blob in touched.get(p, (None, ()))[1] else edited).append(p)
            if in_transit:
                return False, f"files of an earlier commit not on this node yet: {in_transit[:3]}"
            note = f"{EARLIER_DIRTY}: {edited[:3]}"
            log_throttled("earlier-dirty", logging.WARNING, note, every=300)
            why += f"; {note}"
    return True, why


DETAIL_LINE_MAX = 200   # 2 x (error + Location) must keep the first Location within the 500 chars
SUMMARY_RE = re.compile(r"critical/config: \d+ errors?$")


def validate_detail(out):
    """Short reason for the result file (write_result cuts it at 500 chars): each critical/config
    error line followed by the 'Location: in <file>: ...' line icinga2 prints after it (it has no
    critical/config prefix); the first two pairs. Each line is cut to DETAIL_LINE_MAX so that the
    first Location always fits. The last line is only 'critical/cli: Config validation failed.
    Exiting.' and the 'critical/config: N errors' summary has no Location."""
    lines = [ln.strip() for ln in out.splitlines() if ln.strip()]
    parts, errors = [], 0
    for i, ln in enumerate(lines):
        if "critical/config" not in ln or SUMMARY_RE.search(ln):
            continue
        parts.append(ln[:DETAIL_LINE_MAX])
        if i + 1 < len(lines) and lines[i + 1].startswith("Location:"):
            parts.append(lines[i + 1][:DETAIL_LINE_MAX])
        errors += 1
        if errors == 2:
            break
    if parts:
        return " | ".join(parts)
    return lines[-1] if lines else ""


GENERIC_CRITICAL = "critical/cli: Config validation failed"
TRANSIENT_HEAD_RE = re.compile(r"^(icinga2 killed by signal \d+|validate timed out after \d+s|cannot run icinga2 daemon --validate: [^\n]*)")


def transient_detail(out):
    """Short reason for a validate that did not complete (log and validate-retrying detail; the
    result is cut at 500 chars). Starts with what validate_config says itself (killed by signal /
    timeout / cannot run), then the critical/ lines of the output (the real cause, e.g. ENOSPC;
    the generic 'Config validation failed' line is skipped), else the last lines: the first lines
    of the output are only information/ lines of the loader."""
    head = ""
    m = TRANSIENT_HEAD_RE.match(out)
    if m:
        head, out = m.group(0), out[m.end():].lstrip(": ")
    lines = [ln.strip() for ln in out.splitlines() if ln.strip()]
    crit = [ln for ln in lines if "critical/" in ln and GENERIC_CRITICAL not in ln]
    parts = [ln[:DETAIL_LINE_MAX] for ln in (crit[:3] if crit else lines[-3:])]
    return " | ".join(([head] if head else []) + parts)[:500]


def handle_reload_request(now):
    req = read_request()
    if req is None or req == STATE.handled_request:
        return
    if req != STATE.pending_request:
        log.info(f"Reload requested: {req}")
        STATE.pending_request, STATE.pending_since, STATE.request_failures = req, now, 0
    if now < STATE.next_attempt:
        return
    if STATE.last_reload_at is not None:
        since = time.monotonic() - STATE.last_reload_at
        if since < RELOAD_MIN_INTERVAL:
            log_throttled("request-interval", logging.INFO,
                          f"Reload request waits {RELOAD_MIN_INTERVAL - since:.0f}s: the last reload "
                          f"was {since:.0f}s ago (RELOAD_MIN_INTERVAL)", every=30)
            return

    commit = (req.split() + ["", ""])[1]
    target, head = resolve_target(commit)   # a request for an older commit than HEAD loads HEAD
    synced, why = zones_synced(target, commit, head)
    if not synced:
        if now - STATE.pending_since < RELOAD_SYNC_TIMEOUT:
            log_throttled("request-sync", logging.INFO, f"Reload request waits for Syncthing: {why}", every=30)
            return
        # Never load a revision that is not the requested one (a stalled Syncthing transfer may
        # leave a valid but partial tree): keep the running config, report the timeout once and
        # keep the request pending; it reloads if the commit arrives later, a new commit replaces it.
        log_throttled("request-sync-timeout", logging.ERROR,
                      f"Requested config not on this node after {RELOAD_SYNC_TIMEOUT}s ({why}); "
                      "icinga2 NOT reloaded, keeps its running config", every=300)
        if STATE.sync_timeout_reported != req:
            if write_result_as_leader(req, "sync-timeout", why, commit=target):
                STATE.sync_timeout_reported = req
        return

    ready, content_hash, reason = check_content()
    if not ready:
        level = logging.ERROR if CONFLICT_PROBLEM in reason else logging.INFO
        log_throttled("request-content", level, f"Reload request waits for zones.d content: {reason}", every=60)
        return

    if (target and target != "unknown" and target == STATE.loaded_commit
            and content_hash == STATE.loaded_hash
            and not (req.split() + ["", "", ""])[2].endswith("-manual")):
        # A superseded request (R(C2) resolved to HEAD = C3) was answered and R(C3) follows: the
        # running process already has this commit, a second restart would only push another config
        # sync to the follower / satellites. The hash is required: icinga2_rebalance may run the
        # hook without a commit, and an extra .conf file must still be loaded. reload-master
        # (host ending in -manual) always restarts.
        STATE.handled_request, STATE.pending_request = req, None
        write_result_as_leader(req, "ok", f"already loaded, not restarted{_dirty_note(why)}", commit=target)
        log.info(f"Reload request for {target[:12]}: already loaded, not restarted")
        return

    if STATE.validate_failed == (req, content_hash):
        # Already reported for this request and exactly this content: validate again only when the
        # content changes (files still arriving, a fix), not every pass. A transient validate
        # failure (validate-retrying) never gets here, it is retried after the back-off.
        log_throttled("request-validate-failed", logging.INFO,
                      "Reload request pending: validation failed for this content, waiting for it to change",
                      every=300)
        return

    ok, expected, out, definitive = validate_config()
    if not ok:
        # The running process keeps the last valid config. The request stays pending; a new commit
        # (new request) replaces it.
        if not definitive:
            # Timeout / cannot run icinga2 / killed / failed without a critical/config line: not a
            # verdict on the config, so STATE.validate_failed stays unset and the next pass after
            # the back-off validates again. The interim result validate-retrying (once per
            # request, not final like reload-retrying) tells a waiting tool to keep waiting.
            note_failure(f"Requested reload: validate did not complete: {transient_detail(out)}")
            if STATE.transient_reported != req:
                if write_result_as_leader(req, "validate-retrying", transient_detail(out), commit=target):
                    STATE.transient_reported = req
            return
        # A config error is retried only once the content changes.
        log.error(f"Requested reload: config validation FAILED, icinga2 NOT reloaded:\n{out[-4000:]}")
        if write_result_as_leader(req, "validate-failed", validate_detail(out), commit=target):
            STATE.validate_failed = (req, content_hash)
        return
    STATE.validate_failed = None

    with FS_LOCK:
        if STATE.desired_role != "leader" or not symlink_ok():
            log.warning("Lease lost during validate: requested reload dropped")
            return
    STATE.loaded_hash = None   # only a verified ok sets it again; see reconcile_leader
    ok, msg, attempted = reload_and_verify(expected)
    if attempted:
        # Also after an unverified attempt: the retries are RELOAD_MIN_INTERVAL apart as well.
        STATE.last_reload_at = time.monotonic()
    if ok:
        note_success()
        if target and target != "unknown":
            STATE.loaded_commit, STATE.loaded_hash = target, content_hash
        STATE.handled_request, STATE.pending_request = req, None
        write_result_as_leader(req, "ok", f"{msg}; {OK_SCOPE}{_dirty_note(why)}", commit=target)
        log.info(f"Requested reload verified: {msg}")
        return
    STATE.request_failures += 1
    note_failure(f"Requested reload NOT verified: {msg}")
    if STATE.request_failures >= RELOAD_MAX_FAILURES:
        log.error(f"Giving up on reload request {req} after {STATE.request_failures} attempts")
        STATE.handled_request, STATE.pending_request = req, None
        write_result_as_leader(req, "reload-failed", msg, commit=target)
    else:
        # The final reload-failed comes after RELOAD_MAX_FAILURES x (verify timeout + backoff),
        # which can take longer than a wait script waits: report each failed attempt as interim
        # progress (a waiting tool keeps waiting, the request is still retried).
        write_result_as_leader(req, "reload-retrying",
                               f"{STATE.request_failures}/{RELOAD_MAX_FAILURES} {msg}", commit=target)


def reconcile_follower(now):
    transitioning = STATE.applied_role != "follower"
    with FS_LOCK:
        if STATE.desired_role != "follower":
            return
        link_removed = remove_symlink()
        markers = clear_authority_markers(include_timestamp=transitioning)
        STATE.loaded_hash = None   # a follower runs the synced config, not what this leader loaded

    if not STATE.ready_written:
        STATE.applied_role = "follower"
        write_ready(follower_ready_role())
        return

    if transitioning or link_removed:
        if now < STATE.next_attempt or program_start() is None:
            return
        ok, msg, _ = reload_and_verify(None)
        if ok:
            STATE.applied_role = "follower"
            note_success()
            write_ready(follower_ready_role())
            log.info(f"Follower reload verified ({msg}); waiting for config sync from leader")
        else:
            note_failure(f"Follower reload NOT verified: {msg}")
        return

    role = follower_ready_role()
    if role != STATE.ready_role:
        if role == "follower-no-content":
            log.warning(f"{OPT_ZONES} is blocked for every master (Syncthing conflict files / no "
                        "content): the leader may be unable to load zones.d, 0 hosts are accepted "
                        "by the redis probe until it is fixed")
        write_ready(role)

    if markers:
        # No reload here to avoid a loop; usually Director / a config package deployed to the follower.
        log_throttled("markers", logging.ERROR,
                      "Follower got .authoritative markers again - is something deploying "
                      "config packages (e.g. Director) to this node?")


def reconcile_once():
    now = time.monotonic()
    with STATE.lock:
        role = STATE.desired_role
    if role is None:
        if now - STATE.started_at < INITIAL_DECISION_TIMEOUT:
            log_throttled("deciding", logging.INFO, "Waiting for initial election result...", every=10)
            return
        log.info(f"Not leader after {INITIAL_DECISION_TIMEOUT}s -> follower")
        set_desired("follower")
        role = "follower"
    if role == "leader":
        reconcile_leader(now)
    else:
        reconcile_follower(now)


def reconcile_loop():
    while True:
        try:
            write_small_file(HEARTBEAT_FILE, f"{time.time():.0f}\n")
            reconcile_once()
        except Exception:
            log.exception("Reconcile iteration failed")
        WAKE.wait(RECONCILE_INTERVAL)
        WAKE.clear()


# ---------------------------------------------------------------------------
# Election callbacks
# ---------------------------------------------------------------------------
def on_started_leading():
    # Log only: _confirm already set the role, and the lib runs this on a thread that could start
    # after a quick on_stopped_leading (it must not make us leader without the lease).
    log.info(f"=== Acquired lease: {POD_NAME} is leader ===")


def demote_and_fence(reason):
    log.warning(f"=== {POD_NAME} stepping down: {reason} ===")
    set_desired("follower")
    # Fence at once, do not wait for the reconcile loop: never two nodes with zones.d.
    try:
        with FS_LOCK:
            remove_symlink()
    except Exception:
        log.exception("Failed to remove symlink during fencing")


def on_stopped_leading():
    demote_and_fence("lease renew failed (another pod may take it)")


def fence_due():
    """Leader whose lease has not been confirmed for FENCE_AFTER seconds -> fence. True if fenced."""
    if STATE.desired_role != "leader" or STATE.lease_confirmed_at <= 0:
        return False
    age = time.monotonic() - STATE.lease_confirmed_at
    if age <= FENCE_AFTER:
        return False
    demote_and_fence(f"lease not confirmed for {age:.0f}s (> FENCE_AFTER {FENCE_AFTER}s)")
    return True


def fence_watchdog():
    """Own thread: the election lib may block for RENEW_DEADLINE + 2 x LEASE_API_TIMEOUT before it
    gives up, the reconcile thread for minutes (validate / reload)."""
    while True:
        try:
            fence_due()
        except Exception:
            log.exception("Fence check failed")
        time.sleep(1)


def main():
    config.load_incluster_config()
    # No urllib3 retries (default 3): one Lease call must be bounded by its timeout
    # (lab: 4 x 10 s read timeouts on one renew). The election loops retry every RETRY_PERIOD.
    cfg = client.Configuration.get_default_copy()
    cfg.retries = 0
    client.Configuration.set_default(cfg)
    log.info(f"Election client starting on {POD_NAME}")
    if FENCE_AFTER >= LEASE_DURATION:
        log.warning(f"FENCE_AFTER {FENCE_AFTER}s >= LEASE_DURATION {LEASE_DURATION}s: both masters "
                    "may have zones.d while the leader cannot reach the API server")
    threading.Thread(target=fence_watchdog, name="fence", daemon=True).start()
    threading.Thread(target=reconcile_loop, name="reconcile", daemon=True).start()

    lock = LeaseLock(LEASE_NAME, NAMESPACE, POD_NAME)
    election_config = electionconfig.Config(
        lock=lock,
        lease_duration=LEASE_DURATION,
        renew_deadline=RENEW_DEADLINE,
        retry_period=RETRY_PERIOD,
        onstarted_leading=on_started_leading,
        onstopped_leading=on_stopped_leading,
    )
    while True:
        try:
            leaderelection.LeaderElection(election_config).run()
        except Exception:
            log.exception("Leader election loop crashed")
            if STATE.desired_role == "leader":
                demote_and_fence("election loop crashed")
            time.sleep(RETRY_PERIOD)


if __name__ == "__main__":
    main()
