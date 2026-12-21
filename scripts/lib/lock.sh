# shellcheck shell=bash
# One native build at a time on this machine.
#
# A personal account's runners are registered per repository, so a Mac building for several
# repositories runs one runner process per repository, and a workflow's concurrency group only
# reaches within its own repository. So the lock is a directory every runner on the machine sees
# (mkdir either makes it or fails, atomically). Only the native build holds it: fingerprinting,
# submitting and publishing updates are light enough to run alongside another build.
#
# A holder that's killed outright (a cancelled job's runner gives up on a graceful exit after a few
# seconds) can't remove it, so its owner file names the process, and a waiter takes the lock over
# once that process is gone. Two waiters taking over the same stale lock at once could both end up
# building, which is only slower, not wrong: every build has its own working directory.

LOCK_DIR="$LOCAL_BUILD_HOME/build.lock"
LOCK_HELD=0
LOCK_POLL_SECONDS=10

# The process's start time, so a reused PID doesn't look like the holder. Empty when it's not running.
process_started() {
  ps -o lstart= -p "$1" 2>/dev/null | sed 's/^ *//' || true
}

lock_owner_alive() {
  local owner="$LOCK_DIR/owner" pid started
  if [ ! -f "$owner" ]; then
    # Either the holder has just made the directory and hasn't written its owner file yet, or it was
    # killed in between. Only the second leaves a directory more than a minute old.
    [ -z "$(find "$LOCK_DIR" -maxdepth 0 -mmin +1 2>/dev/null)" ]
    return
  fi
  pid=$(sed -n 1p "$owner")
  started=$(sed -n 2p "$owner")
  [ -n "$pid" ] && [ "$(process_started "$pid")" = "$started" ]
}

lock_holder() {
  sed -n 3p "$LOCK_DIR/owner" 2>/dev/null || true
}

lock_acquire() {
  mkdir -p "$LOCAL_BUILD_HOME"
  local waited=0 stale
  while ! mkdir "$LOCK_DIR" 2>/dev/null; do
    if ! lock_owner_alive; then
      log "Taking over the build lock from a build that's no longer running: $(lock_holder)"
      # Renamed first, so a waiter that saw the same stale lock can't remove one made after this.
      stale="$LOCK_DIR.stale.$$"
      if mv "$LOCK_DIR" "$stale" 2>/dev/null; then
        rm -rf "$stale"
      fi
      continue
    fi
    if [ $((waited % 60)) -eq 0 ]; then
      log "Waiting for another build on this machine to finish: $(lock_holder)"
    fi
    sleep "$LOCK_POLL_SECONDS"
    waited=$((waited + LOCK_POLL_SECONDS))
  done
  LOCK_HELD=1

  printf '%s\n%s\n%s\n' \
    "$$" \
    "$(process_started $$)" \
    "${GITHUB_REPOSITORY:-local}: ${GITHUB_WORKFLOW:-} run ${GITHUB_RUN_ID:-?} ($PWD)" \
    >"$LOCK_DIR/owner"
  if [ "$waited" -gt 0 ]; then
    log "Got the build lock after ${waited}s."
  fi
}

lock_release() {
  if [ "$LOCK_HELD" = 1 ]; then
    rm -rf "$LOCK_DIR"
    LOCK_HELD=0
  fi
}
