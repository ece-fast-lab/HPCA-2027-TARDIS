# One experiment at a time: the switch registers, the upstream link and the devices are shared state.
# Sourced by the figure scripts before a live run; the lock is released when the script exits.
LOCK=${TARDIS_LOCK:-/tmp/tardis-testbed.lock}
[ -e "$LOCK" ] || ( umask 000; : > "$LOCK" ) 2>/dev/null
exec 9< "$LOCK" || { echo "cannot open the testbed lock $LOCK"; exit 1; }
flock -n 9 || { echo "another experiment is running on this testbed (lock: $LOCK). Run one at a time: try again when it has finished."; exit 1; }
