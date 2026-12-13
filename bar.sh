#!/bin/bash
# Starship invokes this file with sh. Use Bash 3.2+ builtins on both platforms.
[ -n "$BASH_VERSION" ] || exec /bin/bash "$0" "$@"

# Draws the whole top line of the prompt at exactly the terminal width. Every piece
# is measured, and pieces are dropped or shortened in order of importance until the
# line fits, so it never wraps at any width.

# Colors
base_fg="30;30;46"
pink="244;114;182"
cyan="34;211;238"
git_bg="69;71;90"
green="52;211;153"
red="248;113;113"
orange="253;186;116"
blue="129;140;248"
purple="192;132;252"
yellow="254;240;138"
git_green="74;222;128"
git_yellow="254;240;138"
git_red="244;63;94"

# Left side: git

in_git=0 branch=""
ahead=0 behind=0 staged=0 unstaged=0 untracked=0 conflicted=0 op_state=""
probe_git() {
	local status_lines line git_dir
	status_lines="$(GIT_OPTIONAL_LOCKS=0 git "$@" --porcelain=2 --branch 2>/dev/null)" || return
	in_git=1
	while IFS= read -r line; do
		case "$line" in
			"# branch.head "*)
				branch="${line#\# branch.head }"
				if [ "$branch" = "(detached)" ]; then
					branch="$(git describe --tags --exact-match 2>/dev/null || git rev-parse --short HEAD 2>/dev/null)"
				fi
				;;
			"# branch.ab "*)
				ahead="${line#*+}"
				ahead="${ahead%% *}"
				behind="${line##*-}"
				;;
			"1 "*|"2 "*)
				[ "${line:2:1}" != "." ] && staged=$((staged + 1))
				[ "${line:3:1}" != "." ] && unstaged=$((unstaged + 1))
				;;
			"u "*) conflicted=$((conflicted + 1)) ;;
			"? "*) untracked=$((untracked + 1)) ;;
		esac
	done <<EOF
$status_lines
EOF
	git_dir="${GIT_DIR:-.git}"
	[ -d "$git_dir" ] || git_dir="$(git rev-parse --git-dir 2>/dev/null)"
	if [ -n "$git_dir" ]; then
		[ -d "$git_dir/rebase-merge" ] && op_state="rebase"
		[ -d "$git_dir/rebase-apply" ] && op_state="rebase"
		[ -f "$git_dir/MERGE_HEAD" ] && op_state="merge"
		[ -f "$git_dir/CHERRY_PICK_HEAD" ] && op_state="pick"
		[ -f "$git_dir/REVERT_HEAD" ] && op_state="revert"
		[ -f "$git_dir/BISECT_LOG" ] && op_state="bisect"
	fi
}

# Right side: segments as "bg|text" lines, most important first. Display order is
# status, duration, languages and tools, then the clock last.

# Stop at the first matching ancestor and reuse the package path for Node.
find_up() {
	local dir="$PWD" marker
	while :; do
		for marker in "$@"; do
			found="${dir%/}/$marker"
			[ -e "$found" ] && return 0
		done
		[ "$dir" = / ] && return 1
		dir="${dir%/*}"
		[ -n "$dir" ] || dir=/
	done
}

extras=""
lang_bg="$purple"
add_tool() {
	[ -n "$2" ] || return
	extras+="${3:-$lang_bg}| $1 $2 "$'\n'
	if [ "$lang_bg" = "$purple" ]; then lang_bg="$blue"; else lang_bg="$purple"; fi
}

project_tools() {
	local pkg="" ver venv="" ctx
	if [ -n "$VIRTUAL_ENV" ] || find_up pyproject.toml requirements.txt Pipfile setup.py .python-version environment.yml .venv; then
		ver="$(python3 --version 2>/dev/null)"
		if [ -n "$VIRTUAL_ENV" ]; then
			venv=${VIRTUAL_ENV%/}
			venv="(${venv##*/})"
		fi
		[ -n "$ver" ] && add_tool $'\356\230\206' "${ver#* }$venv"
	fi
	if find_up package.json; then pkg="$found"; fi
	if [ -n "$pkg" ] || find_up .nvmrc bun.lock bun.lockb pnpm-lock.yaml yarn.lock; then
		ver="$(node --version 2>/dev/null)"
		add_tool $'\356\234\230' "${ver#v}"
	fi
	if find_up Cargo.toml rust-toolchain rust-toolchain.toml; then
		ver="$(rustc --version 2>/dev/null)"
		ver="${ver#* }"
		add_tool $'\356\236\250' "${ver%% *}"
	fi
	if find_up go.mod go.work; then
		ver="$(go version 2>/dev/null)"
		ver="${ver#go version go}"
		add_tool $'\356\230\247' "${ver%% *}"
	fi
	if find_up pom.xml build.gradle build.gradle.kts gradlew .java-version; then
		ver="$(java -version 2>&1 | awk -F '"' 'NR==1{print $2}')"
		add_tool $'\356\211\226' "$ver"
	fi
	if [ -n "$pkg" ] && [ "$pkg" != /package.json ] && [ -f "$pkg" ]; then
		ver="$(sed -n '/"version":[[:space:]]*"/{
			s/.*"version":[[:space:]]*"\([^"]*\)".*/\1/p
			q
		}' "$pkg")"
		add_tool $'\363\260\217\227' "$ver"
	fi
	if [ -n "$DOCKER_CONTEXT" ] || find_up Dockerfile docker-compose.yml docker-compose.yaml; then
		ctx="${DOCKER_CONTEXT:-$(docker context show 2>/dev/null)}"
		add_tool $'\357\214\210' "$ctx" "$blue"
	fi
}

# Match the physical directory, but display the logical path the user entered.
on_network() {
	local physical line mountpoint
	physical="$(pwd -P)" || return 0
	if [ -r /proc/self/mounts ]; then
		physical="$physical" awk '$3 ~ /^(cifs|smb3|smbfs|nfs|nfs4|fuse[.]sshfs)$/ {
			gsub(/\\040/, " ", $2)
			if (index(ENVIRON["physical"] "/", $2 "/") == 1) found = 1
		} END { exit !found }' /proc/self/mounts
	else
		while IFS= read -r line; do
			[ -n "$line" ] || continue
			mountpoint=${line#* on }
			case "$physical/" in "${mountpoint% (*}/"*) return 0 ;; esac
		done <<EOF
$(mount -t smbfs,nfs,afpfs 2>/dev/null)
EOF
		return 1
	fi
}

# Keep network workers off Starship's output pipe. If a worker hangs in the
# kernel, kill only its process group and return without waiting for it.
network_probes() {
	if ! command -v perl >/dev/null; then
		timeout -s KILL 0.45 /bin/bash "$0" --probe 2>/dev/null
		return
	fi
	perl -MTime::HiRes=alarm -e '
		sub read_head {
			my $git = $ENV{GIT_DIR};
			unless ($git) {
				require Cwd;
				my $dir = Cwd::getcwd() // return;
				until (-e "$dir/.git") {
					$dir =~ s{/[^/]+$}{} or return;
				}
				$git = "$dir/.git";
			}
			if (-f $git) {
				open my $link, "<", $git or return;
				<$link> =~ /^gitdir: (.+)$/ or return;
				my $target = $1;
				$git =~ s{[^/]+$}{};
				$git = $target =~ m{^/} ? $target : "$git$target";
			}
			open my $file, "<", "$git/HEAD" or return;
			my $head = <$file> // return;
			return $1 if $head =~ m{^ref: refs/heads/([^\x00-\x20\x7f]+)$};
			return substr($head, 0, 7) if $head =~ /^(?:[a-f0-9]{40}|[a-f0-9]{64})$/;
			return;
		}
		sub bounded {
			my ($budget, $run) = @_;
			pipe(my $reader, my $writer) or die;
			my $pid = fork() // die;
			if (!$pid) {
				setpgrp(0, 0) or die;
				open STDOUT, ">&", $writer or die;
				$run->();
				exit 0;
			}
			close $writer;
			my $result = "";
			local $SIG{ALRM} = sub { kill 9, -$pid; die "timeout" };
			eval {
				alarm $budget;
				$result .= $_ while <$reader>;
				waitpid $pid, 0;
			};
			alarm 0;
			return $result;
		}
		print bounded(0.45, sub { exec "/bin/bash", $ARGV[0], "--probe" })
		   || "head:" . bounded(0.06, sub {
				my $name = read_head();
				if (defined $name) { print $name; return }
				exec "/bin/sh", "-c", "git symbolic-ref --quiet --short HEAD || git rev-parse --short HEAD";
			});
	' "$0" 2>/dev/null
}

# Git and tool detection share one deadline. Write the Git row as soon as
# it is ready so a slow tool cannot discard completed status information.
if [ "$1" = --probe ]; then
	{
		# Different clients report different owners and inode metadata for the
		# same SMB files. Keep size and time checks without rereading every file.
		probe_git -c core.checkStat=minimal status --untracked-files=no
		printf 'git:%s:%s:%s:%s:%s:%s:%s:%s\n' "$in_git" "$ahead" "$behind" \
			"$staged" "$unstaged" "$conflicted" "$op_state" "$branch"
	} &
	project_tools
	wait
	printf '%s' "$extras"
	exit 0
fi

branch_fg="$git_green"
if on_network; then
	# Git ref names cannot contain colons. The remaining lines are tool segments.
	{
		IFS= read -r row
		case "$row" in
			git:*) IFS=':' read -r _ in_git ahead behind staged unstaged conflicted op_state branch <<< "$row" ;;
			head:?*) in_git=1 branch=${row#head:} branch_fg="$cyan" ;;
		esac
		IFS= read -r -d '' extras
	} <<< "$(network_probes)"
else
	probe_git status
	project_tools
fi

# Measure characters, not bytes, whatever locale the shell was started with.
case "${LC_ALL:-${LC_CTYPE:-$LANG}}" in
	*[Uu][Tt][Ff]8|*[Uu][Tt][Ff]-8) ;;
	*)
		LC_ALL="$(locale -a 2>/dev/null | awk 'tolower($0) ~ /^c\.utf-?8$/ { c = $0 } tolower($0) ~ /\.utf-?8$/ && !utf8 { utf8 = $0 } END { print c ? c : utf8 }')"
		export LC_ALL
		;;
esac

# Starship gives custom commands neither the width, the last exit status nor its
# duration; they exist only on the command line of the starship process that runs us.
args=""
pid=$PPID
while [ "${pid:-1}" -gt 1 ]; do
	if [ -r "/proc/$pid/comm" ]; then
		read -r comm <"/proc/$pid/comm" && [ "$comm" = starship ] && break
		read -r _ _ _ pid _ <"/proc/$pid/stat" 2>/dev/null || pid=1
	else
		info="$(ps -ww -o ppid=,comm=,args= -p "$pid" 2>/dev/null)" || break
		read -r parent comm command_line <<EOF
$info
EOF
		if [ "${comm##*/}" = starship ]; then
			args="$command_line"
			break
		fi
		pid="$parent"
	fi
done
status=0 duration=0 cols=""
read_arg() {
	case "$1" in
		--status=*) status=${1#*=} ;;
		--cmd-duration=*) duration=${1#*=} ;;
		--terminal-width=*) cols=${1#*=} ;;
	esac
}
if [ -r "/proc/$pid/cmdline" ]; then
	while IFS= read -r -d '' arg; do read_arg "$arg"; done <"/proc/$pid/cmdline"
else
	set -f
	for arg in $args; do read_arg "$arg"; done
	set +f
fi
cols="${MIAMI_WIND_COLS:-$cols}"
if [ -z "$cols" ]; then
	size="$(stty size 2>/dev/null </dev/tty)"
	cols="${size##* }"
fi
cols="${cols:-80}"

# Glyphs
esc=$'\033'
lead_icon=$'\363\261\232\235'
sep_r=$'\356\202\260'
sep_l=$'\356\202\262'
cap_r=$'\356\202\264'
branch_icon=$'\357\220\230'

# Left side: host and path

host="${HOSTNAME:-$(uname -n)}"
host="${host%%.*}"

path="$PWD"
case "$path" in
	"$HOME") path="~" ;;
	"$HOME"/*) path="~${path#"$HOME"}" ;;
esac
path=${path//Documents/$'\363\260\210\231 '}
path=${path//Downloads/$'\357\200\231 '}
path=${path//Music/$'\357\200\201 '}
path=${path//Pictures/$'\357\200\276 '}
path=${path//Developer/$'\363\260\262\213 '}
# Keep the last three directories, like Starship's truncation_length = 3.
prefix=${path%/*/*/*}
[ -n "$prefix" ] && [ "$prefix" != "$path" ] && path="…${path#"$prefix"}"

if [ "$conflicted" -gt 0 ] || [ -n "$op_state" ]; then
	branch_fg="$git_red"
elif [ "$staged" -gt 0 ] || [ "$unstaged" -gt 0 ] || [ "$untracked" -gt 0 ] || [ "${ahead:-0}" -gt 0 ] || [ "${behind:-0}" -gt 0 ]; then
	branch_fg="$orange"
fi

counters="" counters_w=0
add_counter() {
	local text="$2"
	[ -n "$text" ] || return
	counters+="${esc}[38;2;${1}m$text "
	counters_w=$((counters_w + ${#text} + 1))
}
[ "$ahead" -gt 0 ] && add_counter "$git_green" "⇡$ahead"
[ "$staged" -gt 0 ] && add_counter "$git_green" "+$staged"
[ "$untracked" -gt 0 ] && add_counter "$git_green" "?$untracked"
[ "$unstaged" -gt 0 ] && add_counter "$git_yellow" "!$unstaged"
[ "$behind" -gt 0 ] && add_counter "$git_red" "⇣$behind"
[ "$conflicted" -gt 0 ] && add_counter "$git_red" "~$conflicted"
add_counter "$git_red" "$op_state"

add_tool $'\363\260\270\217' "$AWS_PROFILE" "$yellow"
if [ -n "$DIRENV_FILE" ] || [ -n "$DIRENV_DIR" ]; then
	add_tool $'\363\261\201\277' direnv "$cyan"
fi

if [ "$status" -eq 0 ] 2>/dev/null; then
	printf -v status_seg '%s| \357\200\214 ' "$green"
else
	printf -v status_seg '%s| \357\200\215 %s ' "$red" "$status"
fi
printf -v time_seg '%s| \357\220\272 %s ' "$pink" "$(date '+%I:%M %p')"
duration_seg=""
[ "$duration" -ge 3000 ] 2>/dev/null && printf -v duration_seg '%s| \357\211\222 %ss ' "$orange" $((duration / 1000))

# Fit: measure, then drop or shorten one thing at a time until the line fits.

show_lead=1 show_host=1 show_status=1 show_time=1 show_duration=1 show_counters=1 show_git=$in_git
max_branch=$((cols / 4))
[ "$max_branch" -lt 12 ] && max_branch=12
[ "${#branch}" -gt "$max_branch" ] && branch="${branch:0:max_branch-1}…"

total() {
	local w=3 text
	[ "$show_lead" -eq 1 ] && w=$((w + 3))
	[ "$show_host" -eq 1 ] && w=$((w + ${#host} + 1))
	{ [ "$show_lead" -eq 1 ] || [ "$show_host" -eq 1 ]; } && w=$((w + 1))
	w=$((w + ${#path} + 2))
	if [ "$show_git" -eq 1 ]; then
		w=$((w + 1 + ${#branch} + 6 + 1))
		[ "$show_counters" -eq 1 ] && w=$((w + counters_w))
	else
		w=$((w + 1))
	fi
	segs=""
	[ "$show_status" -eq 1 ] && segs="$status_seg"$'\n'
	[ "$show_duration" -eq 1 ] && [ -n "$duration_seg" ] && segs+="$duration_seg"$'\n'
	segs+="$extras"
	[ "$show_time" -eq 1 ] && segs+="$time_seg"
	[ -n "$segs" ] && w=$((w + 1))
	while IFS='|' read -r _ text; do
		[ -n "$text" ] && w=$((w + ${#text} + 1))
	done <<< "$segs"
	over=$((w - cols))
}

step=0
total
while [ "$over" -gt 0 ]; do
	step=$((step + 1))
	case "$step" in
		1|2|3|4|5|6|7|8|9)
			# Tool segments go first, the least important (last) one at a time.
			extras=${extras%$'\n'}
			extras=${extras%"${extras##*$'\n'}"}
			[ -n "$extras" ] || step=9
			;;
		10) show_duration=0 ;;
		11) show_time=0 ;;
		12) show_counters=0 ;;
		13)
			# Branch down to 8 characters.
			bw=${#branch}
			keep=$((bw - over))
			[ "$keep" -lt 8 ] && keep=8
			[ "$keep" -lt "$bw" ] && branch="${branch:0:keep-1}…"
			;;
		14)
			# Path down to its last directory.
			last="${path##*/}"
			[ "$last" != "$path" ] && path="…/$last"
			;;
		15) show_host=0 ;;
		16) show_status=0 ;;
		17) show_git=0 ;;
		18) show_lead=0 ;;
		19)
			# Whatever is left comes out of the path.
			keep=$((${#path} - over - 1))
			if [ "$keep" -gt 0 ]; then path="…${path: -keep}"; else path="…"; fi
			;;
		*) break ;;
	esac
	total
done
# A later step can free more room than it needed; bring back what still fits.
for flag in show_counters show_time show_duration; do
	[ "${!flag}" -eq 0 ] || continue
	printf -v "$flag" 1
	total
	if [ "$over" -gt 0 ]; then
		printf -v "$flag" 0
		total
	fi
done
fill=$((-over))
[ "$fill" -lt 0 ] && fill=0

# Draw

out="${esc}[38;2;${pink}m░▒▓"
if [ "$show_lead" -eq 1 ] || [ "$show_host" -eq 1 ]; then
	out="$out${esc}[48;2;${pink};38;2;${base_fg}m"
	[ "$show_lead" -eq 1 ] && out="$out $lead_icon "
	[ "$show_host" -eq 1 ] && out="$out$host "
	out="$out${esc}[38;2;${pink};48;2;${cyan}m$sep_r"
else
	out="$out${esc}[48;2;${cyan}m"
fi
out="$out${esc}[38;2;${base_fg};48;2;${cyan}m $path "
if [ "$show_git" -eq 1 ]; then
	out="$out${esc}[38;2;${cyan};48;2;${git_bg}m$sep_r${esc}[38;2;${branch_fg}m  $branch_icon $branch  "
	[ "$show_counters" -eq 1 ] && out+="$counters"
	out="$out${esc}[0m${esc}[38;2;${git_bg}m$sep_r"
else
	out="$out${esc}[0m${esc}[38;2;${cyan}m$sep_r"
fi
printf -v spaces "%${fill}s" ""
out+="${esc}[0m$spaces"

prev=""
while IFS='|' read -r bg text; do
	[ -n "$text" ] || continue
	if [ -z "$prev" ]; then
		out="$out${esc}[38;2;${bg}m$sep_l"
	else
		out="$out${esc}[38;2;${bg};48;2;${prev}m$sep_l"
	fi
	out="$out${esc}[48;2;${bg};38;2;${base_fg}m$text"
	prev="$bg"
done <<EOF
$segs
EOF
[ -n "$prev" ] && out="$out${esc}[0m${esc}[38;2;${prev}m$cap_r"
printf '%s\033[0m' "$out"
