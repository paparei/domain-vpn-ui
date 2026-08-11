#!/bin/sh

PATH=/bin:/usr/bin:/sbin:/usr/sbin
LC_ALL=C
export PATH LC_ALL
unset CDPATH ENV BASH_ENV

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd) || exit 1
exec "$SCRIPT_DIR/www/cgi-bin/domain-vpn.cgi" --self-check
