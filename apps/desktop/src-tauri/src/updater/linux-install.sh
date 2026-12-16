# Passed to /bin/sh -c. All paths are positional arguments, never shell source.
parent=$1 kind=$2 app=$3 stage=$4 digest=$5
payload="$stage/update.$kind"
previous="$stage/previous"
cleanup() {
    rm -f -- "$payload" "$previous"
    rmdir -- "$stage"
}
trap cleanup EXIT
count=0
while [ -d "/proc/$parent" ]; do
    count=$((count+1))
    [ "$count" -le 300 ] || exit 1
    sleep 0.1
done

# A canceled package manager or failed verification simply reopens the old app.
sum=$(/usr/bin/sha256sum < "$payload") || sum=
if [ "${sum%% *}" = "$digest" ]; then
    # A second Studio or MCP process could have started during shutdown.
    if /usr/bin/readlink /proc/[0-9]*/exe 2>/dev/null | grep -Eq '/holodisc-(desktop|mcp)( \(deleted\))?$'; then
        exit 1
    fi
    case "$kind" in
        AppImage)
            # Refuse to overwrite a concurrent upgrade. Both files live on the
            # same filesystem so rename is atomic and the old inode survives.
            [ "$previous" -ef "$app" ] && [ ! -L "$app" ] || exit 1
            if mv -fT -- "$payload" "$app"; then
                "$app" &
                child=$!
                sleep 4
                if kill -0 "$child" 2>/dev/null || wait "$child"; then
                    exit 0
                fi
                # Preserve the backup if rollback itself fails.
                mv -fT -- "$previous" "$app" || { trap - EXIT; exit 1; }
            fi
            ;;
        deb)
            /usr/bin/pkexec /usr/bin/apt-get --no-remove --only-upgrade -y install "$payload"
            ;;
        rpm)
            /usr/bin/pkexec /usr/bin/dnf -y upgrade "$payload"
            ;;
        *) exit 1 ;;
    esac
fi
cleanup
trap - EXIT
exec "$app"
