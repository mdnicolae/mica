# Shared by the scripts.
export MACOSX_DEPLOYMENT_TARGET=26.0
# Your own settings, not in git: `export MICA_ID=com.example.mica` for another bundle id, `MICA_SIGN=...` for a certificate (`-` for none).
[[ -f local.sh ]] && source ./local.sh
export MICA_ID=${MICA_ID:-app.mica.notes}
# No paths of this Mac inside the programs.
export RUSTFLAGS="--remap-path-prefix=$HOME=~ $RUSTFLAGS"
