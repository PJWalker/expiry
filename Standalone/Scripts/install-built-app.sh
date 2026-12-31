#!/bin/bash
set -euo pipefail

if [[ ${CI:-} == true || ${EXPIRY_SKIP_INSTALL:-} == 1 ]]; then
    exit 0
fi

source_app="${TARGET_BUILD_DIR:?}/${FULL_PRODUCT_NAME:?}"
destination=/Applications/Expiry.app
if [[ "$source_app" == "$destination" ]]; then
    exit 0
fi

# Stage the complete bundle on the destination volume before replacing the installed copy.
staging=$(/usr/bin/mktemp -d /Applications/.expiry-install.XXXXXXXX)
previous="$staging/Previous.app"
cleanup() {
    if [[ -e "$previous" && ! -e "$destination" ]]; then
        if ! /bin/mv -h "$previous" "$destination"; then
            printf 'Expiry installation failed. The prior app is at %s\n' "$previous" >&2
            return
        fi
    fi
    /bin/rm -rf "$staging"
}
trap cleanup EXIT

/usr/bin/ditto "$source_app" "$staging/Expiry.app"
if [[ -e "$destination" || -L "$destination" ]]; then
    /bin/mv -h "$destination" "$previous"
fi
/bin/mv -h "$staging/Expiry.app" "$destination"
printf 'Installed %s\n' "$destination"
