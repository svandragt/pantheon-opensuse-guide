#!/bin/sh
# Usage: ./smoke-test.sh [--build-base | --quick] [image] [rpm-dir]   e.g. ./smoke-test.sh images:opensuse/tumbleweed ./rpms
# Default: installs only the "pantheon" pattern in a throwaway LXD VM, logs in to both Pantheon sessions and checks them.
# --build-base: the same install, then publishes the VM as local image pantheon-base-<distro> (replacing the old one) and deletes it.
# --quick: launches from pantheon-base-<distro>, installs only rpm-dir's RPMs over it, then runs the same checks.
# rpm-dir holds local RPMs (build.sh output) that replace the repo versions. KEEP=1 keeps the VM for debugging.
# Every VM mounts the host dir ~/.cache/pantheon-smoke/zypp-<distro> as zypper's package cache, so each RPM downloads once.
set -eu
mode=full
case ${1:-} in --build-base) mode=base; shift ;; --quick) mode=quick; shift ;; esac
image=${1:-images:opensuse/16.0} rpms=${2:-}
case $image in
*tumbleweed*) distro=tumbleweed repo=openSUSE_Factory ;; # X11:Pantheon has no openSUSE_Tumbleweed repo
*) distro=${image#*opensuse/}; distro=${distro%%/*}; repo=$distro ;;
esac
[ "$mode" != base ] || [ -z "$rpms" ] || { echo "usage: $0 --build-base [image]" >&2; exit 2; }
base=pantheon-base-$distro cache=$HOME/.cache/pantheon-smoke/zypp-$distro
name=smoke-next-$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n') # smoke-next-*: apart from smoke-test.sh's smoke-* VMs
log=$(mktemp) fails=0 since=

# lxc calls have hung before (JOURNAL.md), so each gets a timeout and a FAIL line.
lx() { t=$1 what=$2; shift 2; timeout "$t" lxc "$@" >/dev/null && return; [ $? = 124 ] && why="timed out after ${t}s" || why=failed; echo "FAIL $what: lxc $1 $why"; return 1; }
vmt() { t=$1; shift; timeout "$t" lxc exec "$name" -- "$@"; }
vm() { vmt 120 "$@"; }
wait_for() { n=$1; shift; until "$@" >/dev/null 2>&1; do n=$((n - 1)); [ "$n" -gt 0 ] || return 1; sleep 1; done; }
check() { # check <timeout s> <label> <host command...>
	t=$1 label=$2; shift 2
	if wait_for "$t" "$@"; then echo "PASS $label"; else echo "FAIL $label"; fails=$((fails + 1)); fi
}
alive() { vm pgrep -u tester -f "(^|/)$1( |\$)"; }
session_type() { vm sh -c "loginctl list-sessions --no-legend | while read id uid user rest; do [ \$user = tester ] && loginctl show-session \$id -p Type --value; done | grep -qx $1"; }
no_cores() { [ "$(vm coredumpctl --no-pager --no-legend list --since "$since" 2>/dev/null | wc -l)" = 0 ]; }
# Programs run as tester get the environment of the session's panel, so they find the session's display and bus.
session_env='pid=$(pgrep -u tester -f "[w]ingpanel" | head -n1)
	e=$(tr "\0" "\n" </proc/$pid/environ | grep -E "^(HOME|PATH|DISPLAY|WAYLAND_DISPLAY|XAUTHORITY|XDG_[A-Z_]+|DBUS_SESSION_BUS_ADDRESS|LANG|LC_[A-Z_]+)=")
'
launch() { vm sh -c "$session_env"'setsid -f runuser -u tester -- env $e "$0" >/tmp/smoke-${0##*/}.log 2>&1' "$1"; }
as_tester() { vm sh -c "$session_env"'exec runuser -u tester -- env $e "$0" "$@"' "$@"; }
portal_dark() { as_tester gdbus call --session --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop --method org.freedesktop.portal.Settings.ReadOne org.freedesktop.appearance color-scheme | grep -q 'uint32 1>'; }
set_color_scheme() { as_tester gsettings set io.elementary.settings-daemon.prefers-color-scheme color-scheme "$1"; }
# The daemon hooks up its color-scheme handler a moment after it starts and misses changes made before that or in quick
# succession. Each attempt therefore makes two real changes two seconds apart, then waits for the portal to follow.
dark_style() { set_color_scheme prefer-light && sleep 2 && set_color_scheme prefer-dark && wait_for 5 portal_dark; }
# terminate-user returns at once, but the old user manager can take its 90 s stop timeout, and a session started
# meanwhile misses the 60 s process checks. Waiting for logind to forget the user would add a fixed 10 s per login.
user_stopped() { vm sh -c '! systemctl is-active user@$(id -u tester).service | grep -qE "^(active|activating|deactivating)$"'; }
wait_user_stopped() {
	t0=$(date +%s)
	wait_for 120 user_stopped && ok=stopped || ok="still running after 120 s, going on"
	n=$(($(date +%s) - t0))
	echo "INFO old tester user manager $ok ($n s)"
	if [ "$n" -ge 5 ]; then # which process held up the stop: systemd names the ones it has to kill
		vm sh -c 'journalctl -b --no-pager -u user@$(id -u tester).service | grep -iE "timed out|killing|still around|final" | cut -c1-200 | tail -6' >&2 || true
	fi
}
# LightDM autologin starts the session without a password prompt or injected input, and a drop-in selects the session
# per run. It skips the greeter's PAM login (keyring unlock), which a manual login covers.
login() {
	vm systemctl stop display-manager
	vm loginctl terminate-user tester 2>/dev/null || true
	vm pkill -u tester || true # apps from launch() run outside the session scope
	wait_user_stopped
	since=$(vm date '+%F %T')
	vm sh -c "mkdir -p /etc/lightdm/lightdm.conf.d && printf '[Seat:*]\nautologin-user=tester\nautologin-session=$1\n' >/etc/lightdm/lightdm.conf.d/99-smoke.conf"
	vm systemctl start display-manager
}

if [ "$mode" = quick ]; then
	lxc image info "$base" >/dev/null 2>&1 || { echo "FAIL no local image $base: run $0 --build-base $image first"; exit 1; }
	src=$base
else
	src=$image
fi
mkdir -p "$cache"
lx 180 "create $name" init "$src" "$name" --vm -c limits.cpu=2 -c limits.memory=4GiB -d root,size=20GiB
cleanup() {
	rm -f "$log"
	if [ -n "${KEEP:-}" ]; then echo "kept $name" >&2; return; fi
	timeout 180 lxc delete -f "$name" >/dev/null || echo "FAIL delete $name: lxc delete failed or timed out after 180s; delete it by hand" >&2
}
trap cleanup EXIT
# virtiofs: root in the VM writes as root on the host. The chmod in the VM scripts below lets the host user clear the cache.
lx 60 "attach package cache" config device add "$name" zypp-cache disk source="$cache" path=/var/cache/zypp/packages
lx 300 "start $name" start "$name"
wait_for 120 vmt 10 true || { echo "FAIL VM agent not reachable after 120 s"; exit 1; }
vm networkctl reconfigure enp5s0 2>/dev/null || true
wait_for 60 vm getent hosts download.opensuse.org || { echo "FAIL no DNS in the VM after 60 s"; exit 1; }

# run_vm <label>: runs the script on stdin in the VM as root; prints FAIL <label> and exits if it fails.
run_vm() {
	if ! vmt 1800 sh -eu >"$log" 2>&1; then tail -30 "$log" >&2; echo "FAIL $1"; exit 1; fi
}
if [ -n "$rpms" ]; then
	vm mkdir -p /root/rpms
	lx 300 "push $rpms" file push "$rpms"/*.rpm "$name/root/rpms/"
fi
if [ "$mode" = quick ]; then
	vm passwd -l tester
	run_vm "quick install${rpms:+ of $rpms} over $base" <<SH
trap 'chmod -R a+rwX /var/cache/zypp/packages' EXIT
zypper -n mr -k -a
[ -z "$rpms" ] || zypper -n ar -G -f -p 70 -t plaindir dir:/root/rpms smoke-local
zypper -n --gpg-auto-import-keys ref || true
if [ -n "$rpms" ]; then
	# Only the RPMs the base has installed: a full run installs just what the pattern pulls in. dup --from stops at
	# vendor-change prompts that -n cancels.
	names=
	for f in /root/rpms/*.rpm; do
		n=\$(rpm -qp --qf '%{NAME}' \$f)
		rpm -q \$n >/dev/null && names="\$names \$n"
	done
	# --oldpackage: Tumbleweed releases (13.1) sort above the local release 0, and in refuses a downgrade without it
	zypper -n in --allow-vendor-change --allow-downgrade --oldpackage --from smoke-local \$names
	# in can leave a package alone, and the checks would then pass on the base version
	for f in /root/rpms/*.rpm; do
		n=\$(rpm -qp --qf '%{NAME}' \$f)
		rpm -q \$n >/dev/null || continue
		[ "\$(rpm -q --qf '%{VERSION}-%{RELEASE}' \$n)" = "\$(rpm -qp --qf '%{VERSION}-%{RELEASE}' \$f)" ] || { echo "not replaced by smoke-local: \$n"; exit 1; }
	done
fi
SH
	echo "PASS quick install${rpms:+ of $rpms} over $base"
else
	run_vm "install pattern pantheon" <<SH
trap 'chmod -R a+rwX /var/cache/zypp/packages' EXIT
# Recommends must install as on a real install. The LXD image sets solver.onlyRequires = true (Leap in zypp.conf,
# Tumbleweed in a zypp.conf.d drop-in); a later-sorting drop-in overrides both.
printf '[main]\nsolver.onlyRequires = false\n' > /etc/zypp/zypp.conf.d/zz-smoke.conf
zypper -n --gpg-auto-import-keys ar -f https://download.opensuse.org/repositories/X11:/Pantheon/$repo/X11:Pantheon.repo
zypper -n --gpg-auto-import-keys ar -f -p 90 https://download.opensuse.org/repositories/home:/Pacifika:/branches:/X11:/Pantheon/$repo/home:Pacifika:branches:X11:Pantheon.repo
zypper -n mr -k -a # keep the downloaded RPMs in the shared cache; before smoke-local, which is read in place
# A repo, so the solver sees the local RPMs before the pattern install: the repo's pattern may not be installable.
[ -z "$rpms" ] || zypper -n ar -G -f -p 70 -t plaindir dir:/root/rpms smoke-local
zypper -n --gpg-auto-import-keys ref || true
zypper -n in -t pattern pantheon
zypper -n in systemd-coredump sudo-policy-wheel-auth-self # Leap's installer adds the latter; without it sudo asks for root's password
groupadd -f wheel
useradd -m -G wheel tester
passwd -l tester
systemctl set-default graphical.target
SH
	echo "PASS install pattern pantheon${rpms:+ and $rpms}"
fi

if [ "$mode" = base ]; then
	# The branch packages are the ones whose vendor is the branch project.
	vers=$(vm sh -c "rpm -qa --qf '%{VENDOR}\t%{NAME}-%{VERSION}-%{RELEASE}\n' | grep Pacifika | cut -f2 | sort | tr '\n' ' '")
	vm sh -c ': >/etc/machine-id' # empty: systemd makes a new ID at boot, so VMs from the image don't share one
	lx 180 "stop $name" stop "$name"
	lx 1200 "publish $base" publish "$name" --alias "$base" --reuse --compression none "description=pantheon $distro base, $(date +%F), branch packages: $vers"
	echo "PASS published $base (branch packages: $vers)"
	exit 0
fi
# lxc restart (and a plain stop then start) can start the VM while LXD is still cleaning up the stopped one: it fails with
# "The instance cannot be started as in Error status" or "Failed starting device zypp-cache ... busy". Retrying the start works.
lx 180 "stop $name" stop "$name"
wait_for 30 timeout 180 lxc start "$name" || { echo "FAIL start $name: lxc start kept failing for 30 s after stop"; exit 1; }
wait_for 120 vmt 10 true || { echo "FAIL VM agent not reachable after reboot"; exit 1; }

since=$(vm sh -c "date -d \"\$(cut -d. -f1 /proc/uptime) seconds ago\" '+%F %T'")
check 120 "lightdm active" vm sh -c 'systemctl is-active display-manager && pgrep -x lightdm'
check 60 "greeter running (io.elementary.greeter)" vm pgrep -f '(^|/)io\.elementary\.greeter( |$)'
check 1 "no core dumps at the greeter" no_cores

for s in pantheon-wayland:wayland pantheon:x11; do
	session=${s%:*} type=${s#*:}
	if [ "$type" = x11 ]; then # Tumbleweed's Mutter 50 has no X11 backend, so pantheon-session drops the Classic Session there
		rc=0; vm test -e /usr/share/xsessions/pantheon.desktop || rc=$?
		if [ "$rc" = 1 ]; then echo "SKIP $session: no /usr/share/xsessions/pantheon.desktop in the VM (Classic Session not shipped)"; continue; fi
	fi
	login "$session"
	check 90 "$session: logind session type is $type" session_type "$type"
	for p in gala io.elementary.wingpanel io.elementary.dock io.elementary.settings-daemon io.elementary.desktop.agent-polkit; do
		check 60 "$session: $p running" alive "$p"
	done
	check 6 "$session: dark style reaches the portal (color-scheme 1)" dark_style
	set_color_scheme no-preference || true # AccountsService keeps the value across sessions; reset so the next check can't pass on it
	launch io.elementary.files
	launch io.elementary.settings
	sleep 15
	check 5 "$session: io.elementary.files still running after 15 s" alive io.elementary.files
	check 5 "$session: io.elementary.settings still running after 15 s" alive io.elementary.settings
	check 1 "$session: no core dumps" no_cores
done

if [ "$fails" -gt 0 ]; then
	vm sh -c "echo '--- coredumpctl'; coredumpctl --no-pager --no-legend list
		echo '--- journalctl -b'; journalctl -b --no-pager | grep -E 'segfault|dumped core' | cut -c1-200 | tail -20
		echo '--- app output'; tail -n 4 /tmp/smoke-*.log
		echo '--- greeter log'; grep -hE 'WARNING|CRITICAL' /var/log/lightdm/seat0-greeter.log* | cut -c1-200 | head -6" >&2 || true
fi
exit $((fails > 0))
