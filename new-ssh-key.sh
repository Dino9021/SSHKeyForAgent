#!/usr/bin/env bash
# new-ssh-key.sh - run on the LOCAL Linux or macOS machine as the normal user (not root).
# Same job as New-SshKey.ps1: one key per target, a Host entry in ~/.ssh/config, and the exact
# commands to run on the remote host. Missing values are asked for on a terminal.
# Usage: ./new-ssh-key.sh [-t target] [-u user] [-a alias] [-r]
#   -r  an existing key/config/known host for this target is deleted without asking
# Written for bash 3.2 (macOS) and BSD/GNU tools alike: no bash 4 features, no sed -i, no stat.
set -euo pipefail

usage() { echo "Usage: $0 [-t target] [-u user] [-a alias] [-r]" >&2; exit 1; }
target=''; user=''; alias=''; replace=0
while getopts 't:u:a:rh' opt; do
    case "$opt" in
        t) target="$OPTARG" ;; u) user="$OPTARG" ;; a) alias="$OPTARG" ;; r) replace=1 ;; *) usage ;;
    esac
done

if [[ $EUID -eq 0 ]]; then echo "Run as your normal user, not root (the key belongs in your own ~/.ssh)." >&2; exit 1; fi
command -v ssh-keygen >/dev/null || { echo "ssh-keygen not found - install the OpenSSH client." >&2; exit 1; }

# --- input -------------------------------------------------------------------------------------
ask() {  # ask <prompt>: one line from the terminal; empty without a terminal; fails on end of input
    local reply=''
    if [[ -t 0 ]]; then read -r -p "$1" reply || { echo >&2; return 1; }; fi
    printf '%s' "$reply"
}
trim() { printf '%s' "$1" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }

if [[ -z "$target" && ! -t 0 ]]; then usage; fi
while [[ -z "$target" ]]; do reply="$(ask 'Target host name or IP (required): ')"; target="$(trim "$reply")"; done
target="$(trim "$target")"
[[ "$target" =~ ^[A-Za-z0-9.:-]+$ ]] || { echo "Not a host name or IP: $target" >&2; exit 1; }

me="${USER:-$(id -un)}"   # USER can be unset (cron, some sudo setups)
if [[ -z "$user" ]]; then reply="$(ask "Login account on $target (Enter = $me): ")"; user="$(trim "$reply")"; fi
[[ -n "$user" ]] || user="$me"
[[ "$user" =~ ^[A-Za-z0-9._@\\-]+$ ]] || { echo "Not an account name: $user" >&2; exit 1; }

if [[ -z "$alias" ]]; then reply="$(ask "Short name for 'ssh <name>' (Enter = $target): ")"; alias="$(trim "$reply")"; fi
[[ -n "$alias" ]] || alias="$target"
[[ "$alias" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "Alias may use letters, digits, . _ - only: $alias" >&2; exit 1; }

dir="$HOME/.ssh"
mkdir -p "$dir"; chmod 700 "$dir"
key="$dir/id_ed25519_$alias"
cfg="$dir/config"
known="$dir/known_hosts"
SEP=$'\037'

# --- existing setup for the same target: offer to delete it and start clean ---------------------
# Host blocks in ~/.ssh/config whose names include the alias or whose HostName is the target.
# Output per block: start-line SEP end-line SEP names SEP hostname SEP identityfile
find_blocks() {
    [[ -f "$cfg" ]] || return 0
    awk -v a="$alias" -v t="$target" -v sep="$SEP" '
        function flush() { if (blk && ishost && (am || hn == t)) print s sep e sep names sep hn sep idf }
        {
            k = tolower($1)
            if (k == "host" || k == "match") {
                flush(); blk = 1; ishost = (k == "host"); am = 0; hn = ""; idf = ""; names = ""; s = NR; e = NR
                for (i = 2; i <= NF; i++) { names = names (i > 2 ? " " : "") $i; if ($i == a) am = 1 }
                next
            }
            if (blk) {
                e = NR
                if (k == "hostname") hn = $2
                if (k == "identityfile") { idf = $0; sub(/^[ \t]*[^ \t]+[ \t]+/, "", idf); gsub(/"/, "", idf); sub(/[ \t]+$/, "", idf) }
            }
        }
        END { flush() }' "$cfg"
}

blocks="$(find_blocks)"
keys=''
add_key() {  # add_key <path>: keep only existing files under ~/.ssh, no duplicates
    local p="$1"
    case "$p" in "~/"*) p="$HOME/${p#\~/}" ;; esac
    case "$p" in "$dir"/*) ;; *) return 0 ;; esac
    [[ -f "$p" ]] || return 0
    if ! printf '%s\n' "$keys" | grep -qxF -- "$p"; then keys="${keys:+$keys
}$p"; fi
}
add_key "$key"
while IFS="$SEP" read -r s e names hn idf; do
    [[ -n "$s" ]] || continue
    [[ -z "$idf" ]] || add_key "$idf"
done <<EOF
$blocks
EOF
known_count=0
if [[ -f "$known" ]]; then
    known_count="$( (ssh-keygen -F "$target" -f "$known" || true) | grep -vc '^#' || true)"
fi

if [[ -n "$blocks" || -n "$keys" || "$known_count" -gt 0 ]]; then
    echo "Existing setup found for $target / $alias :"
    while IFS="$SEP" read -r s e names hn idf; do
        [[ -n "$s" ]] && echo "  ~/.ssh/config: 'Host $names' (HostName $hn)"
    done <<EOF
$blocks
EOF
    if [[ -n "$keys" ]]; then
        while IFS= read -r k; do echo "  key: $k"; done <<EOF
$keys
EOF
    fi
    [[ "$known_count" -eq 0 ]] || echo "  known_hosts: $known_count host key line(s) for $target"
    if [[ $replace -eq 1 ]]; then answer=y; else answer="$(ask 'Delete these and start fresh with a new key? [y/N] ')"; fi
    case "$(trim "$answer")" in
        y|Y|yes|YES|Yes)
            if [[ -n "$keys" ]]; then
                while IFS= read -r k; do
                    rm -f -- "$k" "$k.pub"; echo "Deleted key: $k (+ .pub)"
                done <<EOF
$keys
EOF
            fi
            if [[ -n "$blocks" ]]; then
                backup="$cfg.bak-$(date +%Y%m%d-%H%M%S)"
                cp -p "$cfg" "$backup"
                ranges="$(printf '%s\n' "$blocks" | awk -F "$SEP" 'NF { printf "%s-%s ", $1, $2 }')"
                awk -v r="$ranges" '
                    BEGIN { n = split(r, a, " "); for (i = 1; i <= n; i++) { split(a[i], b, "-"); from[i] = b[1]; to[i] = b[2] } }
                    { for (i = 1; i <= n; i++) if (NR >= from[i] + 0 && NR <= to[i] + 0) next; print }' "$backup" > "$cfg"
                chmod 600 "$cfg"
                echo "Removed $(printf '%s\n' "$blocks" | grep -c .) Host block(s) from $cfg (backup: $backup)"
            fi
            if [[ "$known_count" -gt 0 ]]; then
                ssh-keygen -R "$target" -f "$known" >/dev/null 2>&1
                echo "Removed $target from $known (backup: $known.old)"
            fi
            echo "If the target was NOT reinstalled, its authorized_keys still holds the old public key line - remove it there."
            ;;
        *) echo 'Kept as is.' ;;
    esac
fi

# --- key (one per target) ----------------------------------------------------------------------
if [[ -f "$key" ]]; then
    echo "Key already exists, NOT overwritten: $key"
else
    # The comment has no spaces or shell-special characters, so the key line pastes safely anywhere.
    host="$(uname -n)"; host="${host%%.*}"   # short host name; not every hostname(1) has -s
    comment="$(printf '%s' "$me-at-$host-for-$alias" | tr -c 'A-Za-z0-9._-' '_')"
    ssh-keygen -t ed25519 -f "$key" -C "$comment" -N '' -q
fi
chmod 600 "$key"   # OpenSSH refuses a private key others can read

# --- ~/.ssh/config entry -----------------------------------------------------------------------
touch "$cfg"; chmod 600 "$cfg"
if awk -v a="$alias" 'tolower($1) == "host" { for (i = 2; i <= NF; i++) if ($i == a) f = 1 } END { exit !f }' "$cfg"; then
    echo "~/.ssh/config already has 'Host $alias' - left unchanged (check it points at $key)."
else
    { [[ ! -s "$cfg" ]] || echo
      echo "Host $alias"
      echo "    HostName $target"
      echo "    User $user"
      echo "    IdentityFile \"$key\""
      echo "    IdentitiesOnly yes"
    } >> "$cfg"
    echo "Added 'Host $alias' to $cfg"
fi

# --- output ------------------------------------------------------------------------------------
pub="$(tr -d '\r\n' < "$key.pub")"
acct="${user##*\\}"; acct="${acct%%@*}"
echo
echo "Private key (stays here, never copy it): $key"
ssh-keygen -lf "$key.pub"
echo
echo '=== PUBLIC KEY (one line) ==='
echo "$pub"
echo
echo '=== REMOTE WINDOWS: open PowerShell (5.1 or 7) as Administrator, cd to the script, run: ==='
echo "& .\\Enable-SshKeyLogin.ps1 -User '$user' -PublicKey '$pub'"
echo
echo '=== REMOTE LINUX: run: ==='
echo "sudo ./enable-ssh-key-login.sh '$acct' '$pub'"
echo
echo "=== Then test from this machine: ssh $alias ==="
