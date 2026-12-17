# shellcheck shell=sh
# shellcheck disable=SC2034  # read by mod_apply with grep, not by the shell
SKIPUNZIP=1

# Apply the optical FOD apps only when the target device reports an optical
# in-display fingerprint sensor in its floating_feature.xml.
FLOATING_FEATURE="${STOCK_FLOATING_FEATURE:-$DEVICES_DIR/$STOCK_DEVICE/floating_feature.xml}"

if [ -f "$FLOATING_FEATURE" ] && grep -q '<SEC_FLOATING_FEATURE_BIOAUTH_CONFIG_FINGERPRINT_FEATURES>[^<]*optical' "$FLOATING_FEATURE"; then
    mod_copy_tree "$MODPATH" system || return 1
    mod_copy_tree "$MODPATH" system_ext || return 1
else
    echo "   skipped (fingerprint sensor is not optical)"
fi
