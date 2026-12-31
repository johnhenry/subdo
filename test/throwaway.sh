# shellcheck shell=bash
# Sourced by the tests that need real users and sudo (test_run.sh, test_root.sh):
# skips them outside a throwaway container, and puts back at the end what they
# change, so that they can run in any order in the same one.
if [[ "${SUBDO_ROOT_TESTS:-}" != 1 || "$EUID" -ne 0 || "$(uname -s)" != Linux ]]; then
  echo "  skip: only in a throwaway container (see the top of this file)"
  exit 0
fi
unset SUDO_USER
export USER=root   # a container has none
KEEP="$(mktemp -d /var/tmp/subdo-test.XXXXXX)"
WATCHED=(/home /usr/local/bin /var/lib /var/mail /tmp /etc)
for d in "${WATCHED[@]}"; do ls -A "$d" > "$KEEP/list${d//\//-}" 2>/dev/null; done
mkdir "$KEEP/etc"
for f in passwd shadow group gshadow subuid subgid sudoers sudoers.d; do
  if [[ -e "/etc/$f" ]]; then cp -a "/etc/$f" "$KEEP/etc/"; fi
done
put_back() {
  local d f
  rm -rf /etc/sudoers.d
  cp -a "$KEEP/etc/." /etc/
  for d in "${WATCHED[@]}"; do
    ls -A "$d" 2>/dev/null | grep -vxF -f "$KEEP/list${d//\//-}" | while IFS= read -r f; do rm -rf "${d:?}/$f"; done
  done
  rm -rf "$KEEP"
}
trap put_back EXIT
